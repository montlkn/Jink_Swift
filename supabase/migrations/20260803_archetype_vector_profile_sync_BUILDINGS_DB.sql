-- Roadmap item 4b: the archetype shown and the archetype ranked disagree.  BUILDINGS DB.
--
-- Supersedes the withdrawn draft 20260803_archetype_label_score_sync_BUILDINGS_DB.sql,
-- which was based on a wrong diagnosis (it blamed the *_score text columns, which are a
-- different scale entirely -- they sum to ~9.7 while the profile and vector sum to 100).
--
-- MEASURED STATE 2026-08-03
--   normalized_profile (jsonb, 9 keys, sums to 100) -- primary_aesthetic follows its
--     argmax on 99.94% of rows. This is what the USER SEES: orb colour,
--     ArchetypeLegend, buildings_by_archetype filtering.
--   aesthetic_vector (9-dim, sums to 100) -- what SIMILARITY RANKS ON via the HNSW
--     index and similar_buildings_v3.
--   These are NOT the same object: mean L2 between them is 19.9, and only 3 of
--     35,219 rows are within 0.01.
--   primary_aesthetic disagrees with argmax(aesthetic_vector) on 5,326 / 35,219 = 15.1%.
--
-- ROOT CAUSE: two independent derivations of one concept.
--   compute_aesthetic_profile(style, year_built, building_type) fills the profile and
--   label in-database. aesthetic_vector came from the offline Python scorer, which used
--   five inputs including architect and scale. Nothing keeps them in sync, and trigger
--   auto_aesthetic_profile refills profile+label on any row whose primary_aesthetic is
--   NULL/'' while never writing aesthetic_vector.
--
-- FIX DIRECTION: align the vector to the profile, not the reverse. The profile is what
--   the label already follows and what every deliberate correction was written into
--   (complex-inherit, style-less Tier A/B). Recomputing the label from the stale vector
--   would silently revert those.
--
-- RISK: low. similar_buildings_v3 weights cosine at only 0.07 (log-height 0.22, style
--   0.20, architect 0.15, type 0.15, era 0.09, material 0.06, merit 0.06), so moving
--   5,326 vectors barely perturbs ranking. Item 6a will rebuild the vector wholesale on
--   relational dimensions; this is the interim coherence fix, and STEP 2 survives it.
--
-- Idempotent. Safe to re-run.

BEGIN;

-- ── Snapshot (only the rows this touches) ────────────────────────────────────
DROP TABLE IF EXISTS archetype_vector_sync_backup_20260803;
CREATE TABLE archetype_vector_sync_backup_20260803 AS
WITH s AS (
  SELECT id, primary_aesthetic, aesthetic_vector, normalized_profile,
    (ARRAY['classicist','romantic','stylist','modernist','industrialist',
           'visionary','pop_culturalist','vernacularist','austerist'])[
      (SELECT i FROM unnest(aesthetic_vector::real[]) WITH ORDINALITY AS t(v,i)
       ORDER BY v DESC NULLS LAST, i LIMIT 1)] AS argmax_vector
  FROM buildings_full_merge_scanning WHERE aesthetic_vector IS NOT NULL)
SELECT id, primary_aesthetic, aesthetic_vector, normalized_profile
FROM s WHERE primary_aesthetic <> argmax_vector;

-- ── STEP 1: rebuild the vector from the profile, only where they disagree ────
-- Key order must match the 9 archetype dimensions used everywhere else.
WITH s AS (
  SELECT id, normalized_profile,
    (ARRAY['classicist','romantic','stylist','modernist','industrialist',
           'visionary','pop_culturalist','vernacularist','austerist'])[
      (SELECT i FROM unnest(aesthetic_vector::real[]) WITH ORDINALITY AS t(v,i)
       ORDER BY v DESC NULLS LAST, i LIMIT 1)] AS argmax_vector,
    primary_aesthetic
  FROM buildings_full_merge_scanning WHERE aesthetic_vector IS NOT NULL),
target AS (
  SELECT id, normalized_profile FROM s WHERE primary_aesthetic <> argmax_vector)
UPDATE buildings_full_merge_scanning b
SET aesthetic_vector = (
      '[' || (t.normalized_profile->>'classicist')     || ','
           || (t.normalized_profile->>'romantic')      || ','
           || (t.normalized_profile->>'stylist')       || ','
           || (t.normalized_profile->>'modernist')     || ','
           || (t.normalized_profile->>'industrialist') || ','
           || (t.normalized_profile->>'visionary')     || ','
           || (t.normalized_profile->>'pop_culturalist')|| ','
           || (t.normalized_profile->>'vernacularist') || ','
           || (t.normalized_profile->>'austerist')     || ']')::vector
FROM target t
WHERE b.id = t.id;

-- ── STEP 2: stop the trigger reintroducing the divergence ────────────────────
-- It previously wrote profile + label and left aesthetic_vector stale. Now it writes
-- all three from the same computation, so a row can never be internally inconsistent.
CREATE OR REPLACE FUNCTION public.trg_auto_aesthetic_profile()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  r record;
BEGIN
  IF NEW.primary_aesthetic IS NULL OR NEW.primary_aesthetic = '' THEN
    SELECT * INTO r FROM public.compute_aesthetic_profile(NEW.style, NEW.year_built, NEW.building_type);
    NEW.primary_aesthetic   := r.primary_aesthetic;
    NEW.secondary_aesthetic := r.secondary_aesthetic;
    NEW.normalized_profile  := r.normalized_profile;
    -- Keep the ranked vector consistent with the displayed profile.
    IF r.normalized_profile IS NOT NULL THEN
      NEW.aesthetic_vector := (
        '[' || (r.normalized_profile->>'classicist')      || ','
             || (r.normalized_profile->>'romantic')       || ','
             || (r.normalized_profile->>'stylist')        || ','
             || (r.normalized_profile->>'modernist')      || ','
             || (r.normalized_profile->>'industrialist')  || ','
             || (r.normalized_profile->>'visionary')      || ','
             || (r.normalized_profile->>'pop_culturalist')|| ','
             || (r.normalized_profile->>'vernacularist')  || ','
             || (r.normalized_profile->>'austerist')      || ']')::vector;
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

COMMIT;

-- ── Verify: must return 0 ────────────────────────────────────────────────────
-- WITH s AS (
--   SELECT primary_aesthetic,
--     (ARRAY['classicist','romantic','stylist','modernist','industrialist',
--            'visionary','pop_culturalist','vernacularist','austerist'])[
--       (SELECT i FROM unnest(aesthetic_vector::real[]) WITH ORDINALITY AS t(v,i)
--        ORDER BY v DESC NULLS LAST, i LIMIT 1)] AS argmax_vector
--   FROM buildings_full_merge_scanning WHERE aesthetic_vector IS NOT NULL)
-- SELECT count(*) FROM s WHERE primary_aesthetic <> argmax_vector;

-- ── Rollback ─────────────────────────────────────────────────────────────────
-- UPDATE buildings_full_merge_scanning b SET aesthetic_vector = k.aesthetic_vector
-- FROM archetype_vector_sync_backup_20260803 k WHERE b.id = k.id;
--
-- NOTE: the HNSW / ivfflat indexes on aesthetic_vector update automatically, but
-- consider REINDEX if similarity recall looks off after a large change.
