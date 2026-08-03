-- Security hardening pass. Target: BUILDINGS project (cglsuoymdcchrxyzofjb).
--
-- THREAT MODEL
-- The anon key ships inside every copy of the app (Info.plist substitution
-- from Secrets.xcconfig). Assume a well-resourced adversary extracts it from
-- an IPA in minutes. Everything reachable with that key is public.
--
-- WHAT WAS FOUND (verified against pg_policies + information_schema, 2026-08-03)
--
--   1. LIVE ENUMERATION LEAK on `scans`.
--      Policy "Anon can read scans by user_id" is cmd=SELECT, roles={public},
--      qual=true. It does NOT filter by user despite the name. Combined with
--      anon's column grants (confirmed_bin, created_at, id,
--      user_contributed_address, user_id, user_photo_url) this means an
--      unfiltered GET /rest/v1/scans returns EVERY user's row.
--      Exposed today: the full scan-photo index (300/300 rows have photos),
--      plus a per-user building+timestamp trace. GPS columns are NOT exposed
--      (the July column-grant remediation held on those).
--      NOT FIXED HERE. See "REMAINING" below — it cannot be closed in SQL.
--
--   2. anon holds UPDATE on all 35 columns of `scans`.
--      RLS denies it (no UPDATE policy exists), so it is not exploitable, but
--      the grant is one accidental policy away from being a write hole.
--      The app never updates `scans`: ScanRecordService inserts the row and
--      the Railway /api/scan-photo endpoint patches user_photo_url with the
--      service key. Safe to revoke.
--
--   3. anon holds INSERT/UPDATE/DELETE on pure-reference tables.
--      Same situation: RLS denies (SELECT-only policies), grants are stale.
--
--   4. Duplicate policies on user_aesthetic_events (two identical SELECT, two
--      identical INSERT). Not a hole, but they make the policy set hard to
--      audit, which is how real holes hide.
--
-- Everything in this file is zero-risk to the client: each revoked privilege
-- is already denied by RLS, and no app code path uses it.

begin;

-- 2. scans: drop the unused write grants. Insert stays (ScanRecordService
--    needs it); service_role is unaffected and keeps patching photos.
revoke update on public.scans from anon;
revoke references on public.scans from anon;

-- 3. Reference tables the client only ever reads.
revoke insert, update, delete on public.buildings_full_merge_scanning from anon;
revoke insert, update, delete on public.buildings_backup                from anon;
revoke insert, update, delete on public.building_footprints             from anon;
revoke insert, update, delete on public.aesthetic_style_map             from anon;
revoke insert, update, delete on public.aesthetic_type_map              from anon;
revoke insert, update, delete on public.nrhp_staging                    from anon;
revoke insert, update, delete on public.cache_stats                     from anon;
revoke insert, update, delete on public.places                          from anon;
revoke insert, update, delete on public.plaques                         from anon;

-- 4. Collapse the duplicate policy pairs. The surviving policy in each pair is
--    byte-identical to the one dropped.
drop policy if exists "Users can view their own events"   on public.user_aesthetic_events;
drop policy if exists "Users can insert their own events" on public.user_aesthetic_events;

commit;

-- REMAINING — cannot be fixed in SQL, needs an architecture decision.
--
-- Finding 1 stays open because `buildingsClient` authenticates as anon and
-- nothing else. MAIN and BUILDINGS are separate projects with separate JWT
-- secrets, so the user's MAIN session token is not a valid identity here.
-- auth.uid() is therefore always NULL on this project and no RLS policy can
-- distinguish "my scans" from "everyone's scans". A SECURITY DEFINER RPC does
-- not help either: anon would simply pass someone else's user_id.
--
-- Two real fixes, pick one:
--
--   A. Proxy `scans` reads through the Railway backend. It already holds the
--      service key and already terminates /api/scan-photo. Verify the MAIN JWT
--      server-side, then query with the service key and return only that
--      user's rows. Revoke anon SELECT on `scans` entirely once the 12 Swift
--      call sites are moved. ~2-3 days. Correct, and it composes with the
--      buildings-table lockdown below.
--
--   B. Configure BUILDINGS to trust MAIN as a third-party auth issuer so
--      auth.uid() resolves, then scope every policy to it. Cleaner long-term,
--      but it is a project-level auth change that needs testing against every
--      existing anon call path.
--
-- SEPARATELY: `buildings_full_merge_scanning` is anon-readable with
-- qual=true (policy "Allow public read"), 35,382 rows x 150+ columns,
-- paginable. Same for places / plaques / building_footprints. This is the
-- dataset-extraction exposure. Fix is the same shape as A: bounded RPCs for
-- the 22 direct selects (the pattern already exists — nearby_buildings,
-- similar_buildings_v2, buildings_by_archetype, places_near, kit_canon_near),
-- then revoke table SELECT. Do it before any wider distribution.
