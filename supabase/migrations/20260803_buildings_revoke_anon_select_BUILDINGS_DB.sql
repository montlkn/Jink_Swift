-- ⚠️ SUPERSEDED — DO NOT RUN. Applied instead by
-- 20260810_buildings_lockdown_APPLIED_BUILDINGS_DB.sql on 2026-08-10.
-- This version revokes SELECT while eight anon-executable functions still read
-- the table as SECURITY INVOKER, so they run as anon and lose the read. Its own
-- verification block only tests the four SECURITY DEFINER RPCs, so it passes its
-- own check while the map goes blank. It also misses `authenticated`, which is
-- reachable by anyone who calls this project's /auth/v1/signup with the shipped
-- anon key.
--
-- Final step of roadmap item 3. Target: BUILDINGS (cglsuoymdcchrxyzofjb).
--
-- NOT APPLIED YET — ON PURPOSE. Read the preconditions before running it.
--
-- The iOS client no longer touches the table directly: all 29 call sites now go
-- through the RPCs in 20260803_buildings_rpcs_BUILDINGS_DB.sql, verified by
-- `grep -r 'from("buildings_full_merge_scanning")'` returning only comments, a
-- clean build, and a cold-container simulator run that loaded 397 buildings
-- with zero permission errors.
--
-- WHAT IS NOT VERIFIED, AND WHY THIS IS NOT APPLIED
-- The app is not the only thing holding the BUILDINGS anon key. Before running
-- this, confirm none of these read the table directly with anon:
--
--   1. The Railway scan/search backend (SCAN_API_URL). Memory says the search
--      index is a separate pgvector database, but "says" is not "checked".
--   2. The nyc_scan tooling / footprint tile generator.
--   3. The Cloudflare Worker (GROK_PROXY_URL) and any lore resolver.
--   4. Any notebook, dashboard, or one-off script using the anon key.
--
-- If any of them does, this migration takes it down silently — the failure mode
-- is an empty result set, not an error, which is exactly the class of bug this
-- whole pass has been cleaning up. Check first.
--
-- Note also that RLS is not the mechanism here. `buildingsClient` is anon-only
-- by architecture (MAIN and BUILDINGS have different JWT issuers, so auth.uid()
-- is always NULL on this project). Column/table grants are the only lever, same
-- conclusion as the 2026-07-27 security pass.
--
-- BE HONEST ABOUT WHAT THIS BUYS
-- Not much against a determined adversary: the RPCs return up to 200-3000 rows
-- a call and the anon key ships in the binary, so the full 35,382 rows is a few
-- hundred scripted calls. What it does buy is that the shape of every read is
-- now fixed server-side, casual scraping via a bare PostgREST GET stops working,
-- and the column list is no longer the caller's choice. The dataset is derived
-- from PLUTO/LPC/Wikipedia/Atlas Obscura and is re-derivable — it is not the
-- moat, and item 3's own notes say to stop treating it as one.

begin;

revoke select on public.buildings_full_merge_scanning from anon;

-- `authenticated` is deliberately left alone: on this project no user ever
-- authenticates (different JWT issuer), so the role is unused by the app and
-- revoking it would only obscure what changed.

commit;

-- ── Verification, run as anon after committing ──────────────────────────────
-- Expect: direct select DENIED, every RPC still returns rows.
--
--   set local role anon;
--   select count(*) from public.buildings_full_merge_scanning;  -- must ERROR
--   select count(*) from buildings_by_bins(array['1001394']);   -- must return 1
--   select count(*) from buildings_in_bbox(40.747,40.763,-73.99,-73.978,200);
--   select count(*) from buildings_text_search('chrysler',20,false);
--   select count(*) from buildings_map_prefill(3000);
--
-- ── Rollback ────────────────────────────────────────────────────────────────
--   grant select on public.buildings_full_merge_scanning to anon;
