-- SECURITY DEFINER lockdown. Target: MAIN (gzzvhmmywaaxljpmoacm).
--
-- ===== APPLIED to MAIN on 2026-08-10 via MCP. =====
--
-- ---------------------------------------------------------------------------
-- WHAT WAS WRONG
--
-- `ALTER DEFAULT PRIVILEGES` on schema public grants `anon` and `authenticated`
-- EXECUTE on EVERY new function, and ALL privileges (arwdDxtm) on every new
-- table. The function half is the hole: SECURITY DEFINER bypasses RLS by
-- design, so 26 definer functions were reachable with nothing but the shipped
-- anon key, none of them checking auth.uid(), 21 of them taking a p_user_id
-- argument that the caller chooses.
--
-- The sharpest was 143 characters long:
--
--   seed_quiz_into_raw_scores(p_user_id uuid, p_raw jsonb)
--     UPDATE user_aesthetic_profiles SET raw_scores = p_raw WHERE user_id = p_user_id;
--
-- i.e. an unauthenticated arbitrary write of any user's taste vector. That is
-- strictly worse than the client-authored final_weight removed the same day:
-- that could only nudge a profile, this one replaces it. Alongside it,
-- reprocess_all_aesthetic_profiles() destroys every user's quiz seed globally,
-- award_xp mints XP for any user id, and flag_lore_event /
-- flag_community_contribution let anyone push any content toward its auto-hide
-- threshold.
--
-- This also explains why the REVOKE ... FROM PUBLIC written into the 6b
-- migration did nothing: the grant to anon is EXPLICIT, not inherited from
-- PUBLIC, so revoking PUBLIC leaves it untouched. Any future hardening written
-- that way will fail the same silent way.
--
-- Tables are NOT similarly exposed. Verified: zero tables in public have RLS
-- disabled with anon SELECT, so RLS is holding that line. Left alone
-- deliberately — revoking anon's default table grants would break legitimately
-- public reads that rely on a permissive policy.
--
-- ---------------------------------------------------------------------------
-- WHY THE GUARD KEYS ON HOW THE CALL ARRIVED
--
-- The obvious guard — "p_user_id must equal auth.uid(), except for
-- service_role" — is wrong here, and the way it is wrong is worth recording.
--
-- rebuild_aesthetic_profiles_preserving_quiz() and
-- reprocess_all_aesthetic_profiles() loop over EVERY user calling
-- calculate_aesthetic_profile(v_user) and
-- process_aesthetic_events_for_user(v_user, ...). Run from the SQL editor or
-- MCP there is no JWT at all, so auth.uid() is NULL and auth.role() is NULL —
-- neither 'service_role' nor the loop's user. That guard would abort the replay
-- on its first iteration, breaking the one tool that rebuilds profiles safely.
--
-- So the guard applies only when the call actually arrived through PostgREST as
-- anon or authenticated. A direct connection (SQL editor, MCP, a migration,
-- service_role) has no request.jwt claims and has nothing to impersonate: it
-- already has full table access without going through these functions at all.
--
-- Nested calls are unaffected because they inherit the caller's claims and pass
-- the same user id: process_aesthetic_events_for_user -> calculate_aesthetic_profile,
-- check_building_achievements -> award_xp, update_quest_progress -> award_xp.
-- ---------------------------------------------------------------------------

begin;

-- ---------------------------------------------------------
-- STEP 1: the guard.
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public.assert_self(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_catalog
AS $$
DECLARE
  v_role   text;
  v_claims text;
BEGIN
  -- The role as PostgREST set it for this request. NULL means the call did not
  -- come over the API, so there is no identity to impersonate — see the header.
  v_role := nullif(current_setting('request.jwt.claim.role', true), '');

  IF v_role IS NULL THEN
    v_claims := nullif(current_setting('request.jwt.claims', true), '');
    IF v_claims IS NOT NULL THEN
      BEGIN
        v_role := v_claims::jsonb ->> 'role';
      EXCEPTION WHEN others THEN
        -- Malformed claims are treated as no claims, which is the strict
        -- reading: an API caller always has well-formed ones.
        v_role := NULL;
      END;
    END IF;
  END IF;

  IF v_role IN ('anon', 'authenticated') THEN
    IF auth.uid() IS NULL OR p_user_id IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'forbidden: caller may only act on their own user_id'
        USING ERRCODE = '42501';
    END IF;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.assert_self(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assert_self(uuid) TO authenticated, service_role;

COMMENT ON FUNCTION public.assert_self IS
  'Guard for SECURITY DEFINER functions that take a caller-supplied user id. Enforced only for calls arriving through PostgREST as anon/authenticated; direct SQL and service_role pass, so admin replays like rebuild_aesthetic_profiles_preserving_quiz() still work.';

-- ---------------------------------------------------------
-- STEP 2: guard the ten functions the client actually calls.
--
-- Signatures are unchanged, so no client rebuild is needed.
--
-- The bodies are NOT retyped from this repo. Each is read live with
-- pg_get_functiondef() and re-emitted with exactly one line inserted after its
-- opening BEGIN. This is deliberate: earlier the same day, rewriting
-- process_aesthetic_events_for_user from an older copy in this same migrations
-- folder silently reverted a confidence floor that had been added hours before.
-- The repo is not the source of truth for what is deployed; pg_proc is.
--
-- The regex is case-insensitive (flag_community_contribution uses lowercase
-- `begin`) and matches only spaces/tabs around it, never \s, which would span
-- newlines. It replaces the FIRST match only — the body's own BEGIN, since
-- pg_get_functiondef emits no standalone BEGIN line before it.
--
-- Both award_xp overloads are picked up by matching on name: there is a legacy
-- award_xp(uuid,int) writing profiles.xp alongside the
-- award_xp(uuid,int,text) the client calls, and both were anon-executable.
-- ---------------------------------------------------------
DO $mig$
DECLARE
  r     RECORD;
  v_def TEXT;
  v_new TEXT;
  v_n   INT := 0;
BEGIN
  FOR r IN
    SELECT p.oid, p.proname, pg_get_function_identity_arguments(p.oid) AS args
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'award_xp', 'update_daily_streak', 'check_building_achievements',
        'toggle_post_like', 'flag_lore_event', 'flag_community_contribution',
        'complete_walk_session', 'process_aesthetic_events_for_user',
        'calculate_aesthetic_profile', 'get_user_aesthetic_profile')
      AND p.prosrc NOT LIKE '%assert_self%'
  LOOP
    v_def := pg_get_functiondef(r.oid);
    v_new := regexp_replace(
               v_def,
               '^([ \t]*BEGIN[ \t]*)$',
               E'\\1\n  PERFORM public.assert_self(p_user_id);',
               'ni');

    IF v_new = v_def THEN
      RAISE EXCEPTION 'assert_self insertion found no BEGIN for %(%)', r.proname, r.args;
    END IF;

    EXECUTE v_new;
    v_n := v_n + 1;
    RAISE NOTICE 'guarded %(%)', r.proname, r.args;
  END LOOP;

  RAISE NOTICE 'STEP 2: guarded % function(s)', v_n;
END
$mig$;

-- Defence in depth: the guard already blocks anon (auth.uid() is NULL there),
-- but the client is authenticated for all ten, so anon has no business holding
-- EXECUTE either. CREATE OR REPLACE above preserved the old ACL, so this runs
-- after.
--
-- REVOKE FROM **PUBLIC, anon** -- both, every time. Revoking one and not the
-- other is a silent no-op, and this codebase has now made the mistake in both
-- directions on consecutive migrations: 6b revoked PUBLIC and anon kept its
-- explicit grant; the first pass of THIS migration revoked anon and PUBLIC kept
-- `=X`. has_function_privilege() reports true through either path, so a partial
-- revoke looks exactly like no revoke at all.
DO $mig$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS sig
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'award_xp', 'update_daily_streak', 'check_building_achievements',
        'toggle_post_like', 'flag_lore_event', 'flag_community_contribution',
        'complete_walk_session', 'process_aesthetic_events_for_user',
        'calculate_aesthetic_profile', 'get_user_aesthetic_profile')
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', r.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.sig);
  END LOOP;
END
$mig$;

-- ---------------------------------------------------------
-- STEP 3: revoke the sixteen the client never calls.
--
-- Verified unreferenced across jink/JinkApp, including via the dynamic
-- ProgressService.callRPC helper (a plain `.rpc("name"` grep misses those).
-- user_needs_onboarding and rebuild_aesthetic_profiles_preserving_quiz appear
-- in comments only.
--
-- postgres and service_role keep EXECUTE, so maintenance and any backend caller
-- are unaffected. Revoking by name covers every overload.
-- ---------------------------------------------------------
DO $mig$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS sig
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'seed_quiz_into_raw_scores', 'reprocess_all_aesthetic_profiles',
        'rebuild_aesthetic_profiles_preserving_quiz', 'award_scan_xp',
        'check_and_award_achievements', 'check_and_award_visas',
        'assign_new_quest_to_user', 'generate_quest_for_user',
        'ensure_user_has_active_quests', 'get_quest_progress',
        'record_quest_event', 'verify_quest_scan', 'user_needs_onboarding',
        'get_nearby_scans', 'match_building_by_landmark', 'handle_new_user',
        'update_quest_progress')
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon, authenticated', r.sig);
    RAISE NOTICE 'revoked %', r.sig;
  END LOOP;
END
$mig$;

COMMENT ON FUNCTION public.reprocess_all_aesthetic_profiles IS
  'DESTRUCTIVE — zeroes raw_scores, which under EWMA is where the quiz seed lives. Use rebuild_aesthetic_profiles_preserving_quiz() instead. Not executable by anon or authenticated.';

-- ---------------------------------------------------------
-- STEP 4: the four that already guard on auth.uid() — drop anon, keep
-- authenticated. They are correct today; anon simply has no use for them.
-- ---------------------------------------------------------
DO $mig$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS sig
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('get_user_taste_affinity', 'delete_opposing_aesthetic_event',
                        'get_passport_stamps', 'get_list_buildings')
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', r.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.sig);
  END LOOP;
END
$mig$;

-- ---------------------------------------------------------
-- STEP 5: the root cause — enforced by the database, not by a rule.
--
-- ALTER DEFAULT PRIVILEGES CANNOT EXPRESS THIS, and quietly pretends it can.
-- The stored default for (postgres, public, functions) is already
-- {postgres,authenticated,service_role} with no PUBLIC entry, so
--   ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC
-- has nothing to remove and succeeds as a no-op — yet every newly created
-- function still comes out carrying `=X/postgres`, because Postgres applies the
-- built-in world default for functions (EXECUTE TO PUBLIC) at creation on top
-- of the stored ACL. Confirmed with three throwaway probe functions before
-- abandoning the approach.
--
-- anon reaches a function through PUBLIC just as readily as through its own
-- grant, so half a revoke is no revoke. This codebase has now made that mistake
-- in both directions on consecutive migrations — 6b revoked PUBLIC and left
-- anon; the first pass of this file revoked anon and left PUBLIC. A rule in a
-- doc would be the third.
--
-- So the invariant is enforced at DDL time instead: a function created in
-- public is executable by its owner, service_role and authenticated, never by
-- PUBLIC or anon. A function that genuinely needs anon gets an explicit GRANT
-- afterwards, which the trigger does not touch.
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public.revoke_public_execute_on_new_functions()
RETURNS event_trigger
LANGUAGE plpgsql
AS $$
DECLARE
  cmd record;
BEGIN
  FOR cmd IN SELECT * FROM pg_event_trigger_ddl_commands() LOOP
    IF cmd.schema_name = 'public'
       AND cmd.object_type = 'function'
       -- Extension-owned functions are left alone: revoking PUBLIC EXECUTE on a
       -- PostGIS function would break things that have nothing to do with us.
       AND NOT EXISTS (
         SELECT 1 FROM pg_depend d WHERE d.objid = cmd.objid AND d.deptype = 'e'
       )
    THEN
      BEGIN
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', cmd.object_identity);
      EXCEPTION WHEN others THEN
        -- Never abort someone's migration over this. A missed revoke is caught
        -- by verification query 1 below; a broken DDL path is worse.
        RAISE WARNING 'could not revoke PUBLIC/anon EXECUTE on %: %', cmd.object_identity, SQLERRM;
      END;
    END IF;
  END LOOP;
END;
$$;

DROP EVENT TRIGGER IF EXISTS trg_revoke_public_execute;
CREATE EVENT TRIGGER trg_revoke_public_execute
  ON ddl_command_end
  WHEN TAG IN ('CREATE FUNCTION', 'ALTER FUNCTION')
  EXECUTE FUNCTION public.revoke_public_execute_on_new_functions();

COMMENT ON FUNCTION public.revoke_public_execute_on_new_functions IS
  'Enforces: no function in public is executable by PUBLIC or anon at creation time. ALTER DEFAULT PRIVILEGES cannot express this (the built-in world default for functions is applied on top of the stored default ACL). Explicit post-creation GRANTs are untouched.';

-- THE RULE THIS SETS, for anything added later:
--   * a new SECURITY DEFINER function taking a user id MUST call
--     public.assert_self(p_user_id) as its first statement — the trigger stops
--     anon, but it cannot stop one authenticated user passing another's uuid;
--   * a new function for the client needs no GRANT (authenticated still gets it
--     by default) and must never be granted to anon.
-- ---------------------------------------------------------

commit;

-- ---------------------------------------------------------
-- VERIFY
--
-- 1. Only guarded functions remain anon-executable. Expect ZERO rows:
--      SELECT p.proname
--      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--      WHERE n.nspname = 'public' AND p.prosecdef
--        AND has_function_privilege('anon', p.oid, 'EXECUTE');
--
-- 2. All ten carry the guard. Expect 11 rows (award_xp has two overloads),
--    every one true:
--      SELECT proname, prosrc LIKE '%assert_self%' AS guarded
--      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--      WHERE n.nspname = 'public' AND proname IN (...the ten...);
--
-- 3. The body diff. For each of the ten, the only textual difference from the
--    captured `before` must be the inserted PERFORM line. This is the analogue
--    of the profile snapshot that caught the confidence-floor regression, and
--    it is the step that makes a mechanical rewrite of live code defensible.
--
-- 4. Negative test — anon cannot reach the arbitrary-write primitive:
--      SET ROLE anon;
--      SELECT public.seed_quiz_into_raw_scores(
--        '00000000-0000-0000-0000-000000000000'::uuid, '{}'::jsonb);
--      -- expect: permission denied for function seed_quiz_into_raw_scores
--      RESET ROLE;
--
-- 5. Impersonation test — an authenticated user acting as someone else:
--      BEGIN;
--      SET LOCAL role authenticated;
--      SET LOCAL request.jwt.claims = '{"role":"authenticated","sub":"<user A>"}';
--      SELECT public.award_xp('<user B>'::uuid, 1000, 'test');  -- expect 42501
--      SELECT public.award_xp('<user A>'::uuid, 0, 'test');     -- expect success
--      ROLLBACK;
--
-- 6. The admin path still works — this is what the header's role check exists
--    for, and it is the check most likely to catch a bad guard:
--      SELECT COUNT(*) FROM rebuild_aesthetic_profiles_preserving_quiz();
--
-- 7. The DDL-time guard actually fires. Expect acl {postgres, authenticated,
--    service_role} with no `=X`, anon false, authenticated true:
--      CREATE FUNCTION public._acl_probe() RETURNS int LANGUAGE sql AS 'SELECT 1';
--      SELECT proacl::text,
--             has_function_privilege('anon', oid, 'EXECUTE'),
--             has_function_privilege('authenticated', oid, 'EXECUTE')
--      FROM pg_proc WHERE proname = '_acl_probe';
--      DROP FUNCTION public._acl_probe();
--
-- 8. SMOKE-TEST THE REAL APP. These RPC errors are swallowed by
--    ProgressService.callRPC and AestheticService, so a guard misfire is
--    invisible from the UI. Scan a building, complete a walk, like a post, flag
--    a lore event, then check the Postgres logs for 42501.
-- ---------------------------------------------------------
