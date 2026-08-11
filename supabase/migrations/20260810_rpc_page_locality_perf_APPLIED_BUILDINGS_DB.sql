-- Three map RPCs were timing out against anon's 3s limit. APPLIED 2026-08-10.
-- Target: BUILDINGS. All three found by field-testing in the simulator.
--
-- THE SHARED ROOT CAUSE
-- buildings_full_merge_scanning has 187 columns at roughly 5.8 KB/row, so a
-- candidate set of a few thousand rows means a few thousand mostly-random heap
-- pages just to read a handful of numeric columns off each. The maths was never
-- the cost; page locality was.
--
-- The `anon` role carries statement_timeout=3s (authenticated 8s). Warm timings
-- sat just under it and cold launches blew past, so the app's behaviour was
-- intermittent — which is why SQL verification kept saying everything was fine.
--
-- WHY NONE OF THIS WAS CAUGHT EARLIER
-- Every prior verification ran as `postgres` via MCP, which has NO
-- statement_timeout. `SET ROLE anon` does not pick one up either — role
-- statement_timeout is applied at login, not at SET ROLE. Only a real PostgREST
-- request as anon exercises it. This whole class of bug is invisible to SQL
-- testing and shows up on the first tap in a simulator.
--
-- THE SHARED FIX
-- A narrow materialized view holding ONLY the columns needed to select and rank,
-- then a join back to the wide table for display columns on the winners alone.
--
--   nearby_buildings       1889 ms -> 640 ms   (buildings_geo, 6.2 MB)
--   kit_canon_near         2719 ms -> 493 ms   (kit_canon_candidates, 1.4 MB)
--   similar_buildings_v2   3704 ms -> 101 ms   (similar_candidates, 1.1 MB)
--
-- Rankings are unchanged in all three. Verified as anon: Chrysler still returns
-- Manhattan Company 0.752 | Cities Service 0.751 | RCA 0.748 | 500 Fifth 0.727 |
-- Empire State 0.721, and the UWS pick order and all three moods are identical.
--
-- TWO DATA-QUALITY FINDINGS, surfaced by the unique indexes
--   * 10 pickable rows have bin = '0'. They all collapse to the same client-side
--     key, so at most one could ever render and tapping it is ambiguous. Excluded.
--   * 19 pickable rows are duplicate BINs (3,856 rows -> 3,837 distinct). The
--     views keep the highest-merit row per BIN, which also removes duplicate pins.
--
-- ⚠️ ALL THREE VIEWS GO STALE — THEY DO NOT TRACK WRITES.
-- After any insert, delete, or edit to a column any view reads, run:
--
--   REFRESH MATERIALIZED VIEW CONCURRENTLY public.buildings_geo;
--   REFRESH MATERIALIZED VIEW CONCURRENTLY public.kit_canon_candidates;
--   REFRESH MATERIALIZED VIEW CONCURRENTLY public.similar_candidates;
--
-- CONCURRENTLY is safe (each has a unique index) and does not lock readers.
-- A newly added building will not appear on the map or in similar-structures
-- until this runs. If edits become routine, move it to pg_cron rather than
-- relying on anyone remembering.
--
-- No client grants on any view — read only by the SECURITY DEFINER functions,
-- so the scoring columns never leave the server.
--
-- ── Verify ─────────────────────────────────────────────────────────────────
select matviewname, pg_size_pretty(pg_total_relation_size(('public.'||matviewname)::regclass)) as size,
       has_table_privilege('anon','public.'||matviewname,'SELECT') as anon_reads_MUST_BE_FALSE
from pg_matviews where schemaname='public'
  and matviewname in ('buildings_geo','kit_canon_candidates','similar_candidates')
order by 1;

-- All three must finish well under 3s at the parameters the app actually sends:
explain analyze select * from public.nearby_buildings(40.7870,-73.9760,2.5,400);
explain analyze select * from public.kit_canon_near(40.7870,-73.9760,4000,500);
explain analyze select * from public.similar_buildings_v2('1036156',10);
