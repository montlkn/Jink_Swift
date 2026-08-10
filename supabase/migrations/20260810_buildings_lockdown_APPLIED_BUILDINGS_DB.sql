-- Close the buildings-table read leak. Target: BUILDINGS (cglsuoymdcchrxyzofjb).
-- APPLIED 2026-08-10 by Claude via MCP and verified as role `anon`. This file is
-- the record; do not re-run blindly. Supersedes
-- 20260803_buildings_revoke_anon_select_BUILDINGS_DB.sql, which was unsafe.
--
-- WHY THE 2026-08-03 VERSION WAS UNSAFE
-- It revoked SELECT while eight anon-executable functions still read the table as
-- SECURITY INVOKER — they run AS anon and would have lost the read. Its own
-- verification block only tested the four SECURITY DEFINER RPCs, so it passed its
-- own check while the map went blank. The handoff said five such functions; the
-- live audit found eight.
--
-- ── 1. Convert the four read-only INVOKER functions with live Swift callers ──
-- ALTER FUNCTION, not a rewrite: the bodies are untouched, only the security mode
-- changes, so there is no chance of a transcription error in a live RPC.
--   kit_canon_near          -> KitCanonService.swift
--   similar_buildings_v2    -> SimilarBuildingsView.swift   (also had NO search_path)
--   buildings_by_archetype  -> FilteredBuildingsView.swift
--   nearby_buildings        -> WalkViewModel / ExploreViewModel / GPSGridCacheService
--
-- ALTER FUNCTION public.kit_canon_near(double precision, double precision, integer, integer, vector, double precision) SECURITY DEFINER;
-- ALTER FUNCTION public.similar_buildings_v2(text, integer) SECURITY DEFINER;
-- ALTER FUNCTION public.similar_buildings_v2(text, integer) SET search_path TO 'public', 'pg_temp';
-- ALTER FUNCTION public.buildings_by_archetype(text, integer, double precision, double precision) SECURITY DEFINER;
-- ALTER FUNCTION public.nearby_buildings(double precision, double precision, double precision, integer) SECURITY DEFINER;
--
-- ── 2. Revoke the three INVOKER functions with NO callers ────────────────────
-- Revoked rather than dropped, so it is reversible. suggest_buildings_by_profile
-- takes a full nine-archetype taste vector as parameters — the same probe shape
-- as match_buildings_by_aesthetic, which was dropped on 2026-08-03 for exactly
-- that reason.
-- NOTE: EXECUTE was granted to PUBLIC, not to anon. `REVOKE ... FROM anon` is a
-- silent no-op here; it must name PUBLIC.
--
-- REVOKE EXECUTE ON FUNCTION public.get_recommended_buildings(uuid, double precision, double precision, integer, integer) FROM PUBLIC, anon, authenticated;
-- REVOKE EXECUTE ON FUNCTION public.search_buildings_by_vector(vector, double precision, double precision, double precision) FROM PUBLIC, anon, authenticated;
-- REVOKE EXECUTE ON FUNCTION public.suggest_buildings_by_profile(double precision, double precision, double precision, double precision, double precision, double precision, double precision, double precision, double precision, text[], text[], integer) FROM PUBLIC, anon, authenticated;
--
-- ── 3. NOT converted: enrich_building_facts ─────────────────────────────────
-- It is the one WRITE path, and converting it to DEFINER would let an
-- unauthenticated caller write architect / year_built / mat_prim into the curated
-- dataset. It is fill-only (COALESCE(NULLIF(existing,''), incoming) never
-- overwrites a populated value), but "anon can write to the moat" is not a
-- property to create on purpose.
--
-- It has also never worked: anon has no UPDATE grant, and authenticated has the
-- grant but RLS denies it (there is no UPDATE policy). Exactly 1 row of 35,382
-- has enriched_by_grok_at set. So Grok enrichment has never persisted from the
-- client. Left as-is; if that path is wanted it belongs server-side under
-- service_role, not as an anon-callable DEFINER write.
--
-- ── 4. The revoke ───────────────────────────────────────────────────────────
-- REVOKE ALL ON TABLE public.buildings_full_merge_scanning FROM anon;
-- REVOKE ALL ON TABLE public.buildings_full_merge_scanning FROM authenticated;
--
-- authenticated matters as much as anon here. Anyone holding the shipped anon key
-- can call this project's /auth/v1/signup and become `authenticated`, so leaving
-- that role with SELECT would have left the whole extraction path open behind one
-- signup call. Nothing in the app relies on it: buildingsClient is anon-only by
-- architecture (MAIN and BUILDINGS are separate projects with separate JWT
-- secrets, so a MAIN session token is not an identity here).
--
-- anon also held TRUNCATE and TRIGGER on this table. Not reachable through
-- PostgREST, but there is no reason for them to exist.
--
-- ── 5. Adjacent grants cleaned in the same pass ─────────────────────────────
-- Inert under RLS today — every one of these is denied because no matching policy
-- exists — but they are one accidental policy away from being live, and they are
-- what the 2026-07-27 hardening intended to remove.
--
-- REVOKE UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.scans FROM authenticated, anon;
-- REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.places FROM authenticated, anon;
-- REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.building_footprints FROM authenticated, anon;
--
-- scans keeps INSERT (there is an INSERT policy and the app writes scans) and
-- keeps authenticated SELECT (policy is user_id = auth.uid(), so a fresh signup
-- sees only its own empty set — the enumeration leak stays closed).
-- places and building_footprints keep public SELECT: they are reference data.
--
-- ── VERIFICATION, run as role anon after the revoke ─────────────────────────
-- All twelve anon-facing RPCs returned rows on 2026-08-10:
--   kit_canon_near 20, similar_buildings_v2 5, nearby_buildings 20,
--   buildings_by_archetype 10, buildings_in_bbox 20, buildings_by_bins 1,
--   buildings_text_search 5, buildings_by_facet 1, buildings_landmarks 10,
--   buildings_map_prefill 10, buildings_by_archetypes 10,
--   buildings_with_storytelling 10
--
-- Re-run this to confirm the lockdown still holds:
select has_table_privilege('anon','public.buildings_full_merge_scanning','SELECT')          as anon_select_MUST_BE_FALSE,
       has_table_privilege('authenticated','public.buildings_full_merge_scanning','SELECT') as auth_select_MUST_BE_FALSE,
       has_column_privilege('anon','public.buildings_full_merge_scanning','rel_contextual_surprise_r300','SELECT') as anon_rel_MUST_BE_FALSE,
       has_table_privilege('service_role','public.buildings_full_merge_scanning','SELECT')  as service_select_MUST_BE_TRUE;

-- And that nothing regressed to INVOKER:
select p.proname,
       case when p.prosecdef then 'DEFINER' else 'INVOKER' end as secmode,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_can_exec
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and position('buildings_full_merge_scanning' in p.prosrc) > 0
order by anon_can_exec desc, secmode, p.proname;

-- ── STILL OPEN after this migration ─────────────────────────────────────────
-- The revoke closes bulk extraction of the table. It does NOT close the ranking
-- leaks, which are a separate class:
--   * kit_canon_near returns merit_score, surprise_score and fame_score
--     alongside jink_score — the components, not just the order.
--   * similar_buildings_v2 returns aesthetic_sim, scale_sim, same_style,
--     same_architect, same_type, year_gap.
--   * MoodReranker.swift is a second ranking model living in the binary;
--     ListsViewModel, ExploreViewModel, SimilarBuildingsView and WalkViewModel
--     all rank client-side.
-- Order to fix: move the client rankers -> narrow the return shapes. Both need a
-- client ship, so neither belongs in this migration.
