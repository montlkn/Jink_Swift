-- BOUNDED BUILDING RPCs — BUILDINGS DB.
--
-- PROBLEM: 14 call sites do `.from("buildings_full_merge_scanning").select(...)`
-- with the anon key. PostgREST honours limit/offset, so anyone holding that key
-- walks the entire dataset in a paginated loop. The dataset is the asset.
--
-- FIX: replace every direct table read with a SECURITY DEFINER RPC that caps
-- its own row count server-side, then revoke table SELECT (STEP 2 file).
-- Existing bounded RPCs (nearby_buildings, similar_buildings_v2,
-- buildings_by_archetype, places_near, kit_canon_near) already follow this
-- pattern and are unaffected.
--
-- RETURNS SETOF jsonb, not RETURNS TABLE, deliberately: the underlying column
-- types are mixed (geocoded_lat/lng are text, year_built is float-like) and
-- jsonb_build_object is type-agnostic, so these compile without depending on a
-- schema audit. PostgREST serialises SETOF jsonb as an array of objects, which
-- decodes identically to the current table selects. No Swift model changes.
--
-- APPLY THIS FILE FIRST. Ship the client changes. Only then run STEP 2.

BEGIN;

-- Shared column projection. Mirrors BuildingCacheService.swift `fields`.
CREATE OR REPLACE FUNCTION public._building_json(b buildings_full_merge_scanning)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object(
    'bin', b.bin, 'bbl', b.bbl, 'building_name', b.building_name,
    'address', b.address, 'architect', b.architect, 'year_built', b.year_built,
    'style', b.style, 'storytelling', b.storytelling, 'landmark', b.landmark,
    'mat_prim', b.mat_prim, 'building_type', b.building_type,
    'geocoded_lat', b.geocoded_lat, 'geocoded_lng', b.geocoded_lng,
    'primary_aesthetic', b.primary_aesthetic,
    'secondary_aesthetic', b.secondary_aesthetic,
    'normalized_profile', b.normalized_profile,
    'hero_image_url', b.hero_image_url, 'colloquial_names', b.colloquial_names
  );
$$;

-- Rows that are real buildings, not placeholder junk. Repeated in every caller
-- today as three chained neq/not filters.
CREATE OR REPLACE FUNCTION public._building_is_named(b buildings_full_merge_scanning)
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
  SELECT b.building_name IS NOT NULL
     AND b.building_name <> '' AND b.building_name <> '0';
$$;

-- 1. BuildingCacheService: exact BIN, tolerating the ".0" suffix variant.
--    Replaces the two parallel eq() fetches with one call.
CREATE OR REPLACE FUNCTION public.building_by_bin(p_bin text)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT public._building_json(b) FROM buildings_full_merge_scanning b
  WHERE b.bin::text IN (p_bin, p_bin || '.0')
  LIMIT 1;
$$;

-- 2. BuildingCacheService fallback: exact name match.
CREATE OR REPLACE FUNCTION public.building_by_name(p_name text)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT public._building_json(b) FROM buildings_full_merge_scanning b
  WHERE b.building_name = p_name
  LIMIT 1;
$$;

-- 3. BuildingCacheService fallback: tight coordinate box (±0.0005 today).
--    Delta is clamped so this cannot be widened into a bulk region scrape.
CREATE OR REPLACE FUNCTION public.building_near_point(
  p_lat float8, p_lng float8, p_delta float8 DEFAULT 0.0005
)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT public._building_json(b) FROM buildings_full_merge_scanning b
  WHERE b.geocoded_lat::float8 BETWEEN p_lat - LEAST(p_delta, 0.002) AND p_lat + LEAST(p_delta, 0.002)
    AND b.geocoded_lng::float8 BETWEEN p_lng - LEAST(p_delta, 0.002) AND p_lng + LEAST(p_delta, 0.002)
  LIMIT 1;
$$;

-- 4. ExploreViewModel name autocomplete (was ilike, limit 6).
--    Minimum query length stops '%' from returning the head of the table.
CREATE OR REPLACE FUNCTION public.buildings_search_by_name(p_query text)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT public._building_json(b) FROM buildings_full_merge_scanning b
  WHERE length(btrim(p_query)) >= 2
    AND b.building_name ILIKE '%' || p_query || '%'
    AND b.geocoded_lat IS NOT NULL
  LIMIT 6;
$$;

-- 5. PassagesView geocodePlace (was or(...) across three columns, limit 1).
CREATE OR REPLACE FUNCTION public.geocode_place_by_text(p_query text)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT jsonb_build_object(
           'geocoded_lat', b.geocoded_lat, 'geocoded_lng', b.geocoded_lng,
           'latitude', b.latitude, 'longitude', b.longitude)
  FROM buildings_full_merge_scanning b
  WHERE length(btrim(p_query)) >= 2
    AND (b.building_name ILIKE '%' || p_query || '%'
      OR b.colloquial_names_text ILIKE '%' || p_query || '%'
      OR b.address ILIKE '%' || p_query || '%')
  LIMIT 1;
$$;

-- 6. PassportViewModel landmark reel (was landmark filter, limit 30).
CREATE OR REPLACE FUNCTION public.buildings_landmarks(p_limit int DEFAULT 30)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT public._building_json(b) FROM buildings_full_merge_scanning b
  WHERE b.landmark IS NOT NULL AND b.landmark::text <> '0'
    AND public._building_is_named(b)
  ORDER BY b.bin
  LIMIT LEAST(COALESCE(p_limit, 30), 50);
$$;

-- 7. FilteredBuildingsView (was a DYNAMIC column name from the client into
--    eq(column, value) — the worst of the fourteen). Column is whitelisted
--    here instead, so the client can no longer choose what it filters on.
CREATE OR REPLACE FUNCTION public.buildings_by_facet(
  p_column text, p_value text, p_limit int DEFAULT 100
)
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public AS $$
BEGIN
  IF p_column NOT IN ('style','style_family','architect','primary_aesthetic',
                      'mat_prim','building_type','borough','neighborhood') THEN
    RAISE EXCEPTION 'unsupported facet column: %', p_column;
  END IF;
  RETURN QUERY EXECUTE format(
    'SELECT public._building_json(b) FROM buildings_full_merge_scanning b
       WHERE b.%I::text = $1 AND public._building_is_named(b) LIMIT $2', p_column)
    USING p_value, LEAST(COALESCE(p_limit, 100), 100);
END;
$$;

-- 8. ExploreViewModel hint index. This one pulled 3,000 rows in a single call,
--    which is a bulk export the client happens to perform on itself. Capped and
--    restricted to authenticated only. It should move behind the Railway
--    backend and be served as a prebuilt, cached artifact — a search index does
--    not belong in a client round trip. Tracked as follow-up.
CREATE OR REPLACE FUNCTION public.buildings_hint_index(p_limit int DEFAULT 1500)
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT jsonb_build_object(
           'bin', b.bin, 'building_name', b.building_name,
           'style_family', b.style_family, 'geocoded_lat', b.geocoded_lat,
           'geocoded_lng', b.geocoded_lng, 'colloquial_names', b.colloquial_names,
           'landmark', b.landmark)
  FROM buildings_full_merge_scanning b
  WHERE b.geocoded_lat IS NOT NULL AND public._building_is_named(b)
  ORDER BY b.landmark DESC NULLS LAST
  LIMIT LEAST(COALESCE(p_limit, 1500), 1500);
$$;

-- Grants. Read RPCs stay open to anon so guest mode keeps working; the hint
-- index does not, because it is the largest single payload in the app.
GRANT EXECUTE ON FUNCTION public.building_by_bin,          public.building_by_name,
                          public.building_near_point,      public.buildings_search_by_name,
                          public.geocode_place_by_text,    public.buildings_landmarks,
                          public.buildings_by_facet
  TO anon, authenticated;

GRANT EXECUTE ON FUNCTION public.buildings_hint_index TO authenticated;
REVOKE EXECUTE ON FUNCTION public.buildings_hint_index FROM anon;

COMMIT;
