-- Stop returning the ranking's own inputs alongside its output.
-- Target: BUILDINGS. APPLIED 2026-08-10, verified as anon. Needs the paired
-- client ship (KitCanonService, MapView, SimilarBuildingsView, MoodReranker
-- deleted) — the return shapes changed, so an old build decodes nils.
--
-- THE PRINCIPLE
-- "Ship rankings, not features." A client handed `merit=82, surprise=91,
-- fame=12` next to `jink_score` can solve the weighting out from a few hundred
-- rows. A client handed `high / high / low` and an order cannot.
--
-- ── kit_canon_near ──────────────────────────────────────────────────────────
-- merit_score / surprise_score / fame_score (raw 0-100 doubles)
--   -> merit_band / surprise_band / fame_band ('high' >= 70, 'low' < 25, else 'mid')
-- Lossless for the client: kitReadLine only ever compared them against exactly
-- those thresholds.
--
-- New arg `in_mood text DEFAULT NULL`. Mood re-ranking used to run in
-- MoodReranker.swift — a second complete ranking model in the binary, with
-- per-mood coefficients, archetype boosts and use boosts, which is why it
-- needed the raw components in the first place. Coefficients now live in
-- `kit_mood_weights` (no client grants; read only by this DEFINER function).
-- An unknown mood degrades to pure-aesthetic picks rather than erroring.
--
-- ── similar_buildings_v2 ────────────────────────────────────────────────────
-- aesthetic_sim -> aesthetic_band ('high' >= 0.75, 'mid' >= 0.50, else 'low')
-- scale_sim     -> scale_band     ('high' >= 0.9,  'mid' >= 0.7,  else 'low')
-- Kept: similarity (the composite the % MATCH badge shows — it is the output,
-- not an input), the four same_* booleans, height_ft and year_gap. Those last
-- two are facts about the building, not ranking components.
--
-- Verified as anon: Chrysler still returns Manhattan Company / Cities Service /
-- RCA / 500 Fifth / Empire State at 0.752 → 0.721. Ranking is unchanged; only
-- the shape of what is handed back changed.
--
-- ── WHAT THIS DOES NOT CLOSE (be honest about it) ──────────────────────────
-- `normalized_profile` is still returned by these RPCs, so the client holds
-- every building's archetype vector and can compute cosine similarity itself —
-- which the SimilarBuildingsView fallback path still does. Banding aesthetic_sim
-- narrows the server's disclosure; it does not make the vector private. Closing
-- that means not shipping normalized_profile, which the orb and archetype UI
-- currently render. Separate decision, larger blast radius.
--
-- ── Verify ─────────────────────────────────────────────────────────────────
select p.proname, pg_get_function_identity_arguments(p.oid) as args,
       case when p.prosecdef then 'DEFINER' else 'INVOKER' end as secmode,
       (position('merit_score' in pg_get_function_result(p.oid)) > 0
        or position('aesthetic_sim' in pg_get_function_result(p.oid)) > 0
        or position('scale_sim' in pg_get_function_result(p.oid)) > 0) as still_leaks_components
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname in ('kit_canon_near','similar_buildings_v2')
order by 1;
-- Expect still_leaks_components = false for both.

select has_table_privilege('anon','public.kit_mood_weights','SELECT') as anon_reads_mood_weights_MUST_BE_FALSE;
