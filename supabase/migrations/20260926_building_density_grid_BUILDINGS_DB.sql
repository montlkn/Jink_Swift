-- BUILDINGS DB (cglsuoymdcchrxyzofjb). Run by hand in the SQL editor.
--
-- Archive heatmap density. The map's archive fetch (buildings_in_box) keeps
-- 3 rows per cell at wide zoom, capped at 400-700, so a heatmap built from it
-- is flat: equal counts per cell is exactly what erases density. Measured
-- 2026-09-26: 100-350 buildings fed the city-wide heatmap out of ~35k.
--
-- This ships COUNTS per ~110m cell, never building rows, so it adds nothing
-- scrapeable. Narrow matview on purpose: counting through the 187-column table
-- pays wide-row heap fetches and can blow anon's 3s statement_timeout.
--
-- The matview does NOT track writes. After adding buildings:
--   REFRESH MATERIALIZED VIEW CONCURRENTLY public.building_density_grid;

CREATE MATERIALIZED VIEW IF NOT EXISTS public.building_density_grid AS
WITH pts AS (
  SELECT
    st_y(geog::geometry) AS lat,
    st_x(geog::geometry) AS lng,
    -- Same buckets as the Swift `Era` enum (rawValue). No parsable year stays
    -- 'unknown', which the client always includes, matching filteredByEra.
    CASE
      WHEN y IS NULL OR y <= 0 THEN 'unknown'
      WHEN y < 1900 THEN 'pre1900'
      WHEN y < 1945 THEN 'prewar'
      WHEN y < 1975 THEN 'midcentury'
      ELSE 'contemporary'
    END AS era
  FROM (
    SELECT geog, substring(year_built FROM '^[0-9]+')::int AS y
    FROM public.buildings_full_merge_scanning
    WHERE geog IS NOT NULL
  ) s
)
SELECT
  floor(lat / 0.001)::int AS gy,
  floor(lng / 0.001)::int AS gx,
  era,
  count(*)::int AS n,
  avg(lat) AS lat,
  avg(lng) AS lng
FROM pts
GROUP BY 1, 2, 3;

CREATE UNIQUE INDEX IF NOT EXISTS building_density_grid_key
  ON public.building_density_grid (gy, gx, era);

-- Cells in a box, re-bucketed to `in_cell_deg` (>= 0.001) so a borough-wide
-- view returns a few thousand rows, not every 110m cell.
CREATE OR REPLACE FUNCTION public.building_density_in_box(
  in_min_lat double precision,
  in_min_lng double precision,
  in_max_lat double precision,
  in_max_lng double precision,
  in_cell_deg double precision DEFAULT 0.001,
  in_eras text[] DEFAULT NULL
)
RETURNS TABLE (lat double precision, lng double precision, n int)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH c AS (
    SELECT g.lat, g.lng, g.n,
           floor(g.lat / greatest(in_cell_deg, 0.001)) AS cy,
           floor(g.lng / greatest(in_cell_deg, 0.001)) AS cx
    FROM public.building_density_grid g
    WHERE g.gy BETWEEN floor(in_min_lat / 0.001)::int AND floor(in_max_lat / 0.001)::int
      AND g.gx BETWEEN floor(in_min_lng / 0.001)::int AND floor(in_max_lng / 0.001)::int
      AND (in_eras IS NULL OR g.era = 'unknown' OR g.era = ANY (in_eras))
  )
  SELECT sum(lat * n) / sum(n), sum(lng * n) / sum(n), sum(n)::int
  FROM c
  GROUP BY cy, cx
  LIMIT 8000;
$$;

-- Guests read the map through the anon key, so anon keeps EXECUTE. The grid
-- itself is reachable only through the function.
REVOKE ALL ON public.building_density_grid FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.building_density_in_box(double precision, double precision, double precision, double precision, double precision, text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.building_density_in_box(double precision, double precision, double precision, double precision, double precision, text[]) TO anon, authenticated;

-- Checks:
--   SELECT count(*), sum(n) FROM public.building_density_grid;          -- sum(n) ~ 35k
--   SELECT count(*), sum(n) FROM public.building_density_in_box(40.70, -74.02, 40.80, -73.93, 0.002);
