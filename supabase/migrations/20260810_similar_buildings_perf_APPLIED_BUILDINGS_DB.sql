-- similar_buildings_v2 was timing out for every real user. APPLIED 2026-08-10.
-- Target: BUILDINGS. Found by field-testing in the simulator, not by SQL.
--
-- THE BUG
-- [SimilarBuildingsViewModel] v2 RPC failed, falling back:
--   PostgrestError code 57014 "canceling statement due to statement timeout"
--
-- The `anon` role carries `statement_timeout=3s` (authenticated gets 8s). The
-- function took 3.7s warm, so EVERY similar-structures request from the app
-- silently fell back to the client-side cosine path — which sets same_style /
-- same_architect / same_type / same_material all false and scale to nil, so all
-- ten rows rendered the same "different schooling, same instincts" line. The
-- server ranking has never once been seen in the product.
--
-- WHY IT WAS NEVER CAUGHT
-- Every previous verification ran as `postgres` via MCP, which has no
-- statement_timeout. `SET ROLE anon` does NOT pick it up either — role
-- statement_timeout is applied at login, not at SET ROLE. Only a real PostgREST
-- request as anon exercises it, i.e. only a field test.
--
-- THE COST, MEASURED
-- Not the maths. The candidate set is 3,913 rows and the vector is 9-dim, but
-- the table is ~5.8 KB/row, so each candidate sits on its own heap page: 20,827
-- buffers of effectively random I/O to compute a handful of floats per row.
--
-- THE FIX
-- `similar_candidates`, a materialized view holding ONLY the scoring columns
-- (vector, lowercased style/architect/type/material, pre-parsed year_int and
-- height_num, merit). 3,913 rows / 1.1 MB, so the whole scoring pass is a few
-- pages. Score there, take the top N, then join back to the base table for
-- display columns — the wide row is touched 10 times instead of 3,913.
--
-- Pre-parsing year and height in the view also removes a per-row regex
-- (substring(year_built from '^\d{4}')) and repeated text->double casts.
--
--   before: 3704 ms, 20827 buffers
--   after:   101 ms,   750 buffers      (37x)
--
-- Ranking is unchanged — same weights, same order. Chrysler still returns
-- Manhattan Company 0.752 | Cities Service 0.751 | RCA 0.748 | 500 Fifth 0.727 |
-- Empire State 0.721. Excelsior Hotel now returns actual peers (Hyde Park Hotel,
-- The Selkirk, The Lincoln Hotel) where the fallback had been showing unrelated
-- Brooklyn results at 24%.
--
-- ⚠️ THE MATERIALIZED VIEW GOES STALE.
-- It does not track writes to buildings_full_merge_scanning. After any edit to
-- style / architect / building_type / mat_prim / year_built / height /
-- architectural_merit_norm / aesthetic_vector, or any insert or delete, run:
--
--   REFRESH MATERIALIZED VIEW CONCURRENTLY public.similar_candidates;
--
-- CONCURRENTLY is safe here because of the unique index on bin_clean and avoids
-- locking readers. A new building will not appear in similar-structures until
-- this runs. If edits become frequent, put it on pg_cron rather than trusting
-- anyone to remember.
--
-- No client grants on the view: it is read only by this SECURITY DEFINER
-- function, so the scoring columns never leave the server.
--
-- ── Verify ─────────────────────────────────────────────────────────────────
select count(*) as candidate_rows,
       pg_size_pretty(pg_total_relation_size('public.similar_candidates')) as size
from public.similar_candidates;

select has_table_privilege('anon','public.similar_candidates','SELECT') as anon_reads_MUST_BE_FALSE;

-- Must complete well under 3s:
explain analyze select * from public.similar_buildings_v2('1036156', 10);

-- Also applied: a partial index that cut the pre-fix scan roughly in half. Kept
-- because other paths still filter on the same predicate.
-- CREATE INDEX idx_bfms_similar_candidates ON buildings_full_merge_scanning (bin)
--   WHERE aesthetic_vector IS NOT NULL AND building_name IS NOT NULL
--     AND building_name NOT IN ('', '0');
