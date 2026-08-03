-- STEP 3 of the bbl/bin key fix (roadmap item 2). Target: MAIN (gzzvhmmywaaxljpmoacm).
-- Run AFTER 20260803_aesthetic_key_backfill_MAIN_DB.sql has been committed.
--
-- WHY A REBUILD IS NEEDED AT ALL
-- Rewriting event keys does not fix `user_aesthetic_profiles`. Those were built
-- by an order-dependent EWMA over events that were double-counted under two
-- keys (a like under BBL and a save under BIN for the same building never saw
-- each other, so the insert-time idempotency guard and the like/unlike
-- opposing-delete both silently missed). The stored profile already reflects
-- that, and no amount of key rewriting un-mixes it. It has to be replayed.
--
-- DO NOT USE THE EXISTING reprocess_all_aesthetic_profiles().
-- It zeroes raw_scores and then goes straight to replaying events. But under
-- the EWMA model (20260718), raw_scores is ALSO where the quiz seed lives —
-- calculate_aesthetic_profile writes the quiz in as pseudo-observations of mass
-- P_SEED=70. Zeroing raw_scores therefore DESTROYS every user's quiz seed, and
-- nothing puts it back. That is precisely the "quiz wiped by the first event"
-- bug the EWMA migration was written to fix, reintroduced from the admin side.
--
-- It has two further problems:
--   * it only iterates users who already have a user_aesthetic_profiles row, so
--     a user with events but no profile row is skipped entirely;
--   * it leaves `confidence` untouched. Confidence selects the EWMA forget
--     factor lambda (0.985..0.995) ONCE per call, so replaying a veteran's
--     history with their final confidence applies a veteran's slow-forgetting
--     window to their very first events. The replay would not reproduce the
--     history even if the events were perfect.
--
-- CORRECT ORDER, which this implements:
--   1. zero raw_scores / action_counts / total_events_processed, and drop
--      confidence to the cold-start floor so lambda starts where it should;
--   2. mark events unprocessed;
--   3. RE-SEED THE QUIZ via calculate_aesthetic_profile — with sum(raw)=0 it
--      takes its cold-start branch and rewrites the seed (and sets confidence
--      to its 30 floor). Users with no quiz responses are left at the 10 floor;
--   4. replay events on top, looping until the batch drains.

begin;

create or replace function public.rebuild_aesthetic_profiles_preserving_quiz(
  p_batch_size int default 1000,
  p_max_batches int default 50
)
returns table(
  out_user_id       uuid,
  out_events        int,
  out_quiz_seeded   boolean,
  out_dominant      text,
  out_confidence    double precision
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
DECLARE
  v_user      uuid;
  v_result    jsonb;
  v_total     int;
  v_batch     int;
  v_i         int;
  v_seeded    boolean;
  v_raw_sum   double precision;
  v_zero      jsonb := '{"classicist":0,"romantic":0,"stylist":0,"modernist":0,"industrialist":0,"visionary":0,"pop_culturalist":0,"vernacularist":0,"austerist":0}'::jsonb;
BEGIN
  -- 1 + 2. Reset. confidence -> 10 (the processor's own no-quiz floor) so the
  -- adaptive lambda starts at the new-user end instead of the veteran end.
  UPDATE public.user_aesthetic_profiles
     SET raw_scores             = v_zero,
         action_counts          = '{}'::jsonb,
         total_events_processed = 0,
         confidence             = 10;

  UPDATE public.user_aesthetic_events
     SET processed = FALSE, processed_at = NULL;

  -- Union, not just the profiles table: a user can have events without ever
  -- having had a profile row written.
  FOR v_user IN
    SELECT uap.user_id FROM public.user_aesthetic_profiles uap
    UNION
    SELECT DISTINCT uae.user_id FROM public.user_aesthetic_events uae
     WHERE uae.user_id IS NOT NULL
  LOOP
    -- 3. Quiz seed first. Returns without touching anything when the user has
    -- no quiz responses, which is the correct no-op.
    PERFORM public.calculate_aesthetic_profile(v_user);

    SELECT COALESCE(
             (SELECT SUM(value::double precision)
                FROM public.user_aesthetic_profiles p,
                     jsonb_each_text(p.raw_scores)
               WHERE p.user_id = v_user), 0)
      INTO v_raw_sum;
    v_seeded := v_raw_sum > 0.0001;

    -- 4. Replay. Loop because one call only drains p_batch_size events.
    v_total := 0;
    FOR v_i IN 1..p_max_batches LOOP
      v_result := public.process_aesthetic_events_for_user(v_user, p_batch_size);
      v_batch  := COALESCE((v_result->>'events_processed')::int, 0);
      v_total  := v_total + v_batch;
      EXIT WHEN v_batch = 0;
    END LOOP;

    RETURN QUERY
    SELECT v_user,
           v_total,
           v_seeded,
           (SELECT k FROM public.user_aesthetic_profiles p,
                         jsonb_each_text(p.normalized_scores) AS e(k, val)
             WHERE p.user_id = v_user
             ORDER BY val::numeric DESC
             LIMIT 1),
           (SELECT p.confidence FROM public.user_aesthetic_profiles p WHERE p.user_id = v_user);
  END LOOP;
END;
$$;

comment on function public.rebuild_aesthetic_profiles_preserving_quiz is
  'Full profile replay that re-seeds the quiz between the reset and the event replay. Use this instead of reprocess_all_aesthetic_profiles, which zeroes raw_scores and thereby destroys the EWMA quiz seed.';

commit;

-- ── Run it ──────────────────────────────────────────────────────────────────
-- Take a backup first; this rewrites every profile.
--
--   drop table if exists public.user_aesthetic_profiles_backup_20260803;
--   create table public.user_aesthetic_profiles_backup_20260803 as
--     select * from public.user_aesthetic_profiles;
--
--   select * from public.rebuild_aesthetic_profiles_preserving_quiz();
--
-- Expect one row per user. Sanity-check the output:
--   * out_quiz_seeded = false for a user who DID take the quiz means the seed
--     did not land — stop and investigate rather than shipping it;
--   * out_confidence should track out_events (10 at zero events, ~95 for a
--     heavy user), not sit flat at 10 for everyone;
--   * out_dominant flipping for most users is expected and is the point — the
--     old values were computed over double-counted events.
--
-- Compare before/after:
--   select b.user_id,
--          b.normalized_scores as before,
--          p.normalized_scores as after
--     from public.user_aesthetic_profiles_backup_20260803 b
--     join public.user_aesthetic_profiles p using (user_id);
--
-- Rollback:
--   begin;
--   delete from public.user_aesthetic_profiles;
--   insert into public.user_aesthetic_profiles
--     select * from public.user_aesthetic_profiles_backup_20260803;
--   commit;
--
-- ── Consider deleting the old admin RPC ─────────────────────────────────────
-- reprocess_all_aesthetic_profiles() is now a footgun: anyone running it after
-- an algorithm change silently wipes every quiz seed. Either drop it or make it
-- delegate here.
--   drop function if exists public.reprocess_all_aesthetic_profiles();
