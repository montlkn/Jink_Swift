-- Item 5 step 2a: build the working universe on Railway.
-- Real buildings only (feature_code 2100 excludes 213k garages/sheds), projected to
-- SRID 2263 (NY State Plane Long Island, US feet) so distance work is planar and fast.
CREATE SCHEMA IF NOT EXISTS rel;

DROP TABLE IF EXISTS rel.bldg CASCADE;
CREATE TABLE rel.bldg AS
SELECT
  f.bin,
  f.bbl,
  substring(f.bbl,1,6)                      AS block_key,
  ST_Transform(f.centroid,  2263)           AS pt,
  ST_Transform(f.footprint, 2263)           AS poly,
  NULLIF(f.height_roof,0)                   AS height_ft,
  -- PLUTO year is better sourced; footprint year is the fallback.
  COALESCE(NULLIF(p.year_built,0), NULLIF(f.construction_year,0)) AS year_built,
  f.shape_area                              AS area_m2,
  p.bldg_class,
  p.land_use,
  p.zoning,
  p.num_floors,
  p.bldg_area,
  p.lot_area,
  CASE WHEN p.lot_area > 0 AND p.bldg_area > 0
       THEN p.bldg_area / p.lot_area END    AS built_far
FROM building_footprints f
LEFT JOIN pluto_buildings p ON p.bbl = f.bbl
WHERE f.feature_code = 2100;

ALTER TABLE rel.bldg ADD PRIMARY KEY (bin);
CREATE INDEX bldg_pt_gix   ON rel.bldg USING gist (pt);
CREATE INDEX bldg_poly_gix ON rel.bldg USING gist (poly);
CREATE INDEX bldg_block_ix ON rel.bldg (block_key);
ANALYZE rel.bldg;

SELECT count(*) AS buildings,
       count(*) FILTER (WHERE height_ft  IS NOT NULL) AS with_height,
       count(*) FILTER (WHERE year_built IS NOT NULL) AS with_year,
       count(*) FILTER (WHERE bldg_class IS NOT NULL) AS with_class,
       count(*) FILTER (WHERE built_far  IS NOT NULL) AS with_far
FROM rel.bldg;
