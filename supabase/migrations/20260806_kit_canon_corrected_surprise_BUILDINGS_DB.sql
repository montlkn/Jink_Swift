-- Point kit_canon_near at the corrected relational surprise.
--
-- WHY: kit_canon_near scored on `contextual_surprise_norm`, which was computed
-- over the curated 37k CSV, not over what is actually on the block. Evidence that
-- it was broken rather than merely weak: `neighbor_count_r300` had exactly ONE
-- distinct value across all 34,022 rows. The corrected column correlates 0.314
-- with the old one, so ~90% of the old column's variance was noise.
--
-- SCALE TRAP: `contextual_surprise_norm` and `architectural_merit_norm` are on a
-- 0-100 scale. `rel_contextual_surprise_r300` is a raw sigma-like value, range
-- 0-4.56. Swapping the raw column in directly would shrink the surprise term by
-- ~100x and silently reduce Kit to ranking on merit alone. So we materialize a
-- percentile-normalized 0-100 column first and swap that in. Weights unchanged.
--
-- Height check: the corrected surprise correlates 0.261 with height, vs 0.240 for
-- the column it replaces. This does not make Kit prefer tall buildings.

-- 1. Percentile-normalize onto the 0-100 scale the scorer already expects.
ALTER TABLE buildings_full_merge_scanning
  ADD COLUMN IF NOT EXISTS rel_contextual_surprise_norm double precision;

WITH ranked AS (
  SELECT bin,
         percent_rank() OVER (ORDER BY rel_contextual_surprise_r300) * 100.0 AS pct
  FROM buildings_full_merge_scanning
  WHERE rel_contextual_surprise_r300 IS NOT NULL
)
UPDATE buildings_full_merge_scanning b
SET rel_contextual_surprise_norm = r.pct
FROM ranked r
WHERE b.bin = r.bin;

-- The 1,360 rows with no relational data (BINs absent from the footprint file --
-- demolished, or synthetic entries like SYN-LI-002) keep their old value rather
-- than dropping to 0, which would demote them out of Kit's picks as a side effect
-- of a data gap.
UPDATE buildings_full_merge_scanning
SET rel_contextual_surprise_norm =
      COALESCE(NULLIF(contextual_surprise_norm, '')::double precision, 0)
WHERE rel_contextual_surprise_norm IS NULL;

COMMENT ON COLUMN buildings_full_merge_scanning.rel_contextual_surprise_norm IS
  'Percentile rank (0-100) of rel_contextual_surprise_r300, computed over 867k '
  'real NYC buildings. Replaces contextual_surprise_norm in kit_canon_near. '
  'Falls back to the old value for BINs with no footprint match.';

-- 2. Same signature, same weights. The only change is which column feeds surprise.
CREATE OR REPLACE FUNCTION public.kit_canon_near(
  in_lat double precision,
  in_lng double precision,
  in_radius_meters integer DEFAULT 4000,
  in_limit integer DEFAULT 60,
  in_user_vector vector DEFAULT NULL::vector,
  in_archetype_weight double precision DEFAULT 0.6
)
RETURNS TABLE(bin text, bbl text, building_name text, address text, architect text,
  style text, year_built text, primary_aesthetic text, secondary_aesthetic text,
  geocoded_lat text, geocoded_lng text, hero_image_url text, normalized_profile jsonb,
  landmark text, borough text, jink_score double precision, merit_score double precision,
  surprise_score double precision, fame_score double precision, is_pick boolean,
  is_ghost boolean)
LANGUAGE plpgsql
STABLE
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  total_returned integer;
BEGIN
  RETURN QUERY
  WITH base AS (
    SELECT
      b.bin, b.bbl, b.building_name, b.address, b.architect, b.style, b.year_built,
      b.primary_aesthetic, b.secondary_aesthetic, b.geocoded_lat, b.geocoded_lng, b.hero_image_url,
      b.normalized_profile, b.landmark, b.borough,
      COALESCE(NULLIF(b.architectural_merit_norm, '')::double precision, 0) AS merit_norm,
      COALESCE(b.rel_contextual_surprise_norm, 0) AS surprise_norm,
      (
        COALESCE(NULLIF(b.architectural_merit_norm, '')::double precision, 0) * 1.0
        + COALESCE(b.rel_contextual_surprise_norm, 0) * 0.4
        - COALESCE(NULLIF(b.search_interest_score, '')::double precision, 0) * 0.5
      ) AS base_score,
      (
        COALESCE(NULLIF(b.search_interest_score, '')::double precision, 0)
        + COALESCE(NULLIF(b.pageview_score, '')::double precision, 0)
      ) AS fame_raw,
      b.aesthetic_vector,
      ST_Distance(b.geog, ST_SetSRID(ST_MakePoint(in_lng, in_lat), 4326)::geography) AS dist_m
    FROM buildings_full_merge_scanning b
    WHERE (
        (b.landmark IS NOT NULL AND b.landmark NOT IN ('0', ''))
        OR b.is_iconic = '1'
      )
      AND b.building_name IS NOT NULL
      AND b.building_name NOT IN ('', 'null')
      AND COALESCE(b.is_complex_duplicate, '0') != '1'
      AND b.geog IS NOT NULL
      AND ST_DWithin(b.geog, ST_SetSRID(ST_MakePoint(in_lng, in_lat), 4326)::geography, in_radius_meters)
  ),
  scored AS (
    SELECT
      base.*,
      CASE
        WHEN in_user_vector IS NOT NULL AND base.aesthetic_vector IS NOT NULL
        THEN base.base_score + in_archetype_weight * (1.0 - (base.aesthetic_vector <=> in_user_vector)) * 50.0
        ELSE base.base_score
      END AS final_jink_score
    FROM base
  ),
  ranked AS (
    SELECT *,
      ROW_NUMBER() OVER (ORDER BY final_jink_score DESC) AS pick_rank,
      ROW_NUMBER() OVER (ORDER BY fame_raw DESC) AS fame_rank
    FROM scored
  )
  SELECT
    r.bin, r.bbl, r.building_name, r.address, r.architect, r.style, r.year_built,
    r.primary_aesthetic, r.secondary_aesthetic,
    r.geocoded_lat, r.geocoded_lng, r.hero_image_url, r.normalized_profile,
    r.landmark, r.borough,
    r.final_jink_score AS jink_score,
    r.merit_norm     AS merit_score,
    r.surprise_norm  AS surprise_score,
    r.fame_raw       AS fame_score,
    (r.pick_rank <= 30) AS is_pick,
    (r.fame_rank <= 30 AND r.pick_rank > 30) AS is_ghost
  FROM ranked r
  ORDER BY r.final_jink_score DESC
  LIMIT in_limit;
END;
$function$;
