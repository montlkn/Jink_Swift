-- ⚠️ SUPERSEDED — DO NOT RUN. Applied instead by
-- 20260810_kit_canon_drop_weight_param_APPLIED_BUILDINGS_DB.sql on 2026-08-10.
-- This version recreates kit_canon_near reading the BROKEN contextual_surprise_norm
-- (reverting 20260806_kit_canon_corrected_surprise) and WITHOUT SECURITY DEFINER,
-- which after the 2026-08-10 lockdown means the function cannot read the table and
-- the map renders with no picks. Neither failure shows up in its own verification.
--
-- Ranking-input leak cleanup, item 4. Target: BUILDINGS (cglsuoymdcchrxyzofjb).
--
-- NOT APPLIED. Written only — run it by hand.
--
-- WHAT WAS WRONG
-- `kit_canon_near` took `in_archetype_weight double precision DEFAULT 0.6` and
-- granted EXECUTE to anon. That is a caller-controlled coefficient on the
-- ranking function, which turns the ordering into a readout of the hidden
-- score:
--
--   final_jink_score = base_score + w * (1 - cosine(vec, user_vec)) * 50
--
-- Hold `in_user_vector` fixed and sweep `w`. Each building's score is an affine
-- function of w with intercept `base_score` and slope
-- `(1 - cosine) * 50`. Every pair of buildings whose lines cross does so at a
-- known w, and the crossing point yields the difference of both the intercepts
-- and the slopes. A handful of sweeps recovers, per building, the composite
-- `architectural_merit_norm * 1.0 + contextual_surprise_norm * 0.4 -
-- search_interest_score * 0.5` and the cosine against a chosen probe vector —
-- neither of which is a returned column, and the merit/surprise/fame norms are
-- exactly the curated signal this project's value sits in. Two-parameter
-- probing (vector AND weight) is strictly more powerful than the vector alone,
-- because the weight separates the base term from the similarity term that
-- would otherwise be confounded in a single number.
--
-- WHY THIS IS THE CHEAP FIX
-- `KitCanonService.fetchCanon` is the only caller and only ever sends 0.6
-- (KitCanonService.swift, the `params["in_archetype_weight"]` line). So the
-- parameter has never carried information — removing it costs nothing and
-- collapses the probe from two dimensions to one.
--
-- NOTE ON THE DROP
-- Removing a parameter changes the signature, and Postgres treats the new
-- definition as a SEPARATE overload rather than a replacement. If the old one
-- is left in place, PostgREST resolves an RPC call by the named arguments in
-- the JSON body and would keep routing any request that still sends
-- `in_archetype_weight` to the stale 6-arg function — the hole would stay open
-- while looking closed. So the old arg-list is dropped EXPLICITLY, by full
-- signature, before the new one is created. The 5-arg form is also dropped
-- first so this file is re-runnable.
--
-- ORDERING vs THE CLIENT
-- Safe either way, but do the client first if you can. An old build that still
-- sends `in_archetype_weight` gets PGRST202 (no function matches) after this
-- runs, and `fetchCanon` returns nil -> the map renders with no picks (it
-- already logs exactly that). A new build that omits the argument works against
-- both the old and the new function, because the old one defaulted it to 0.6.
-- So: ship the client change, then run this.
--
-- WHAT THIS DOES NOT CHANGE
-- The RETURNS TABLE shape, the scoring maths, the filters, the pick/ghost
-- ranks, and the grants are all carried over verbatim. The only difference is
-- that 0.6 is now a literal in the body. Keep this in sync with
-- supabase/buildings_kit_canon.sql, which is the install-from-scratch copy.

begin;

-- Explicit, by full signature. `DROP ... IF EXISTS` without the arg list is not
-- valid for overloaded functions, and a bare CREATE OR REPLACE would leave the
-- old one callable. See "NOTE ON THE DROP" above.
DROP FUNCTION IF EXISTS kit_canon_near(double precision, double precision, integer, integer, vector, double precision);
DROP FUNCTION IF EXISTS kit_canon_near(double precision, double precision, integer, integer, vector);

CREATE FUNCTION kit_canon_near(
  in_lat double precision,
  in_lng double precision,
  in_radius_meters integer DEFAULT 4000,
  in_limit integer DEFAULT 60,
  in_user_vector vector DEFAULT NULL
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
  -- Was the `in_archetype_weight` parameter. Server-owned now: how much the
  -- archetype match is worth relative to merit/surprise/fame is a property of
  -- the ranking model, not of the request. Retune here, in SQL.
  v_archetype_weight constant double precision := 0.6;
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
             + v_archetype_weight * (1.0 - (base.aesthetic_vector <=> in_user_vector)) * 50.0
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

COMMENT ON FUNCTION kit_canon_near(double precision, double precision, integer, integer, vector) IS
  'Kit canon ranking. The archetype weight is a server-owned constant (0.6) — it was a caller-supplied parameter until 20260803, which let a caller sweep it against a fixed vector and solve out each building''s hidden base_score and cosine from the ordering deltas.';

-- Grants carried over from the dropped definition. DROP removed them with the
-- old function, so they must be re-issued against the new signature.
GRANT EXECUTE ON FUNCTION kit_canon_near(double precision, double precision, integer, integer, vector) TO anon;
GRANT EXECUTE ON FUNCTION kit_canon_near(double precision, double precision, integer, integer, vector) TO authenticated;

commit;

-- ---------------------------------------------------------
-- VERIFY
--
-- 1. Exactly one overload, with five arguments and no weight:
--      SELECT p.oid::regprocedure AS signature
--      FROM pg_proc p
--      JOIN pg_namespace n ON n.oid = p.pronamespace
--      WHERE p.proname = 'kit_canon_near' AND n.nspname = 'public';
--    Expect ONE row:
--      kit_canon_near(double precision,double precision,integer,integer,vector)
--    If a second row ending in `,double precision)` is still listed, the DROP
--    did not match — drop it by the signature printed here and re-run.
--
-- 2. The parameter is gone (expect: ERROR, no function matches):
--      SELECT * FROM kit_canon_near(40.7484, -73.9857, 1000, 5, NULL, 5000);
--
-- 3. The function still works and the return shape is unchanged (21 columns):
--      SELECT bin, building_name, jink_score, is_pick, is_ghost
--      FROM kit_canon_near(40.7484, -73.9857, 1000, 5);
--
-- 4. Grants survived the DROP:
--      SELECT has_function_privilege('anon',
--        'kit_canon_near(double precision,double precision,integer,integer,vector)',
--        'EXECUTE');
--    Expect: true.
-- ---------------------------------------------------------
