-- Run this in the BUILDINGS DB (not the main DB)
-- aesthetic_vector column already exists as vector(9) type — no migration needed.
-- Order: classicist, romantic, stylist, modernist, industrialist,
--        visionary, pop_culturalist, vernacularist, austerist

-- 1. IVFFlat index for fast cosine similarity search
CREATE INDEX IF NOT EXISTS idx_buildings_aesthetic_vec
  ON buildings_full_merge_scanning
  USING ivfflat (aesthetic_vector vector_cosine_ops)
  WITH (lists = 100);

-- 2. RPC function: find similar buildings across the whole DB by aesthetic vector
CREATE OR REPLACE FUNCTION match_buildings_by_aesthetic(
  query_vector float8[],
  match_count int DEFAULT 20,
  exclude_bin text DEFAULT NULL
)
RETURNS TABLE (
  bin text, building_name text, address text,
  primary_aesthetic text, year_built text,
  geocoded_lat text, geocoded_lng text,
  normalized_profile jsonb, similarity float8
)
LANGUAGE sql STABLE AS $$
  SELECT b.bin::text, b.building_name, b.address, b.primary_aesthetic,
    b.year_built::text, b.geocoded_lat::text, b.geocoded_lng::text,
    b.normalized_profile,
    1 - (b.aesthetic_vector <=> query_vector::vector(9)) AS similarity
  FROM buildings_full_merge_scanning b
  WHERE b.aesthetic_vector IS NOT NULL
    AND b.building_name IS NOT NULL AND b.building_name != '0'
    AND (exclude_bin IS NULL OR b.bin::text != exclude_bin)
  ORDER BY b.aesthetic_vector <=> query_vector::vector(9)
  LIMIT match_count;
$$;

GRANT EXECUTE ON FUNCTION match_buildings_by_aesthetic TO anon, authenticated;
