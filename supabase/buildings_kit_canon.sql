-- Kit canon ranking function.
--
-- SUPERSEDED SIGNATURE — DO NOT RUN THIS FILE AS-IS ON A LIVE PROJECT.
-- `in_archetype_weight` below is a caller-supplied ranking coefficient and was
-- removed by supabase/migrations/20260803_kit_canon_drop_weight_param_BUILDINGS_DB.sql
-- (sweeping it against a fixed vector reads out each building's hidden base
-- score). Running this file re-creates the 6-arg overload and reopens that.
-- Install the migration instead; it is the current definition.
--
-- NOTE: when modifying the RETURNS TABLE shape, you MUST DROP the prior
-- definition before CREATE OR REPLACE — Postgres rejects in-place changes to
-- the returned column set. The DROP at the top handles this.

DROP FUNCTION IF EXISTS kit_canon_near(double precision, double precision, integer, integer, vector, double precision);


-- Returns the top N landmark buildings within a radius of (lat, lng), scored by
-- a Jink-flavored composite (architectural merit + contextual surprise, with a
-- search-interest penalty so tourist-bait sinks). Optionally biased by an
-- aesthetic vector for archetype-weighted personalization.
--
-- Install on the BUILDINGS_SUPABASE project (the one holding
-- buildings_full_merge_scanning).

CREATE OR REPLACE FUNCTION kit_canon_near(
  in_lat double precision,
  in_lng double precision,
  in_radius_meters integer DEFAULT 4000,
  in_limit integer DEFAULT 60,
  in_user_vector vector DEFAULT NULL,
  in_archetype_weight double precision DEFAULT 0.6
)
RETURNS TABLE (
  bin text,
  bbl text,
  building_name text,
  address text,
  architect text,
  style text,
  year_built text,
  primary_aesthetic text,
  secondary_aesthetic text,
  geocoded_lat text,
  geocoded_lng text,
  hero_image_url text,
  normalized_profile jsonb,
  landmark text,
  borough text,
  jink_score double precision,
  merit_score double precision,
  surprise_score double precision,
  fame_score double precision,
  is_pick boolean,
  is_ghost boolean
)
LANGUAGE plpgsql STABLE
AS $$
DECLARE
  total_returned integer;
BEGIN
  RETURN QUERY
  WITH base AS (
    SELECT
      b.bin,
      b.bbl,
      b.building_name,
      b.address,
      b.architect,
      b.style,
      b.year_built,
      b.primary_aesthetic,
      b.secondary_aesthetic,
      b.geocoded_lat,
      b.geocoded_lng,
      b.hero_image_url,
      b.normalized_profile,
      b.landmark,
      b.borough,
      -- Component norms surfaced so Swift can render "Kit's read" lines
      -- ("An architect's building", "Out of place here") without another
      -- round trip. These are the raw inputs; the composite below is what
      -- ranks the canon.
      COALESCE(NULLIF(b.architectural_merit_norm, '')::double precision, 0) AS merit_norm,
      COALESCE(NULLIF(b.contextual_surprise_norm, '')::double precision, 0) AS surprise_norm,
      -- merit + surprise composite, minus search-interest fame penalty.
      (
        COALESCE(NULLIF(b.architectural_merit_norm, '')::double precision, 0) * 1.0
        + COALESCE(NULLIF(b.contextual_surprise_norm, '')::double precision, 0) * 0.4
        - COALESCE(NULLIF(b.search_interest_score, '')::double precision, 0) * 0.5
      ) AS base_score,
      -- separate fame signal for ghost detection.
      (
        COALESCE(NULLIF(b.search_interest_score, '')::double precision, 0)
        + COALESCE(NULLIF(b.pageview_score, '')::double precision, 0)
      ) AS fame_raw,
      b.aesthetic_vector,
      ST_Distance(
        b.geog,
        ST_SetSRID(ST_MakePoint(in_lng, in_lat), 4326)::geography
      ) AS dist_m
    FROM buildings_full_merge_scanning b
    WHERE b.landmark IS NOT NULL
      AND b.landmark NOT IN ('0', '')
      AND b.building_name IS NOT NULL
      AND b.building_name NOT IN ('', 'null')
      AND COALESCE(b.is_complex_duplicate, '0') != '1'
      AND b.geog IS NOT NULL
      AND ST_DWithin(
        b.geog,
        ST_SetSRID(ST_MakePoint(in_lng, in_lat), 4326)::geography,
        in_radius_meters
      )
  ),
  scored AS (
    SELECT
      base.*,
      CASE
        WHEN in_user_vector IS NOT NULL AND base.aesthetic_vector IS NOT NULL
        THEN base.base_score
             + in_archetype_weight * (1.0 - (base.aesthetic_vector <=> in_user_vector)) * 50.0
        ELSE base.base_score
      END AS final_jink_score
    FROM base
  ),
  ranked AS (
    SELECT
      *,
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
    -- Top 30 by jink_score within the visible radius are Kit's picks.
    (r.pick_rank <= 30) AS is_pick,
    -- Top 30 by fame, excluding anything already in Kit's picks, become ghosts.
    (r.fame_rank <= 30 AND r.pick_rank > 30) AS is_ghost
  FROM ranked r
  ORDER BY r.final_jink_score DESC
  LIMIT in_limit;
END;
$$;

-- Grant execute to the anon role used by the buildings client.
GRANT EXECUTE ON FUNCTION kit_canon_near(double precision, double precision, integer, integer, vector, double precision) TO anon;
GRANT EXECUTE ON FUNCTION kit_canon_near(double precision, double precision, integer, integer, vector, double precision) TO authenticated;
