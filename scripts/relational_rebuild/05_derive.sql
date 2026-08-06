-- Item 5 step 3: derive the surprise family from the raw neighbourhood aggregates.
-- Kept separate from the expensive passes so a formula change is seconds, not hours.

-- ── Max allowable FAR by zoning district ─────────────────────────────────────
-- Published NYC zoning constants, not a curated vocabulary. Residential districts
-- dominate the city (792k of 843k zoned rows), so the R table carries the signal.
-- APPROXIMATE: real max FAR varies by suffix (A/B/D/X), by Quality Housing election,
-- by special district and by inclusionary-housing bonus. Treat development_pressure
-- as a ranking signal, never as a planning claim.
DROP TABLE IF EXISTS rel.far_max;
CREATE TABLE rel.far_max (zone_prefix text PRIMARY KEY, max_far double precision);
INSERT INTO rel.far_max VALUES
  ('R1',0.50),('R2',0.50),('R3',0.60),('R4',0.90),('R5',1.25),
  ('R6',2.43),('R7',3.44),('R8',6.02),('R9',7.52),('R10',10.00),
  ('C1',2.43),('C2',2.43),('C3',0.50),('C4',3.40),('C5',10.00),
  ('C6',10.00),('C7',2.00),('C8',2.00),
  ('M1',2.00),('M2',2.00),('M3',2.00);

DROP TABLE IF EXISTS rel.derived;
CREATE TABLE rel.derived AS
WITH z AS (
  SELECT b.bin, b.bbl, b.block_key, b.height_ft, b.year_built, b.area_m2,
         b.bldg_class, b.land_use, b.zoning, b.built_far,
         n3.n300, n3.h_mean, n3.h_sd, n3.y_mean, n3.y_sd,
         n3.same_class_frac, n3.same_use_frac, n3.distinct_classes, n3.far_mean,
         n10.n1000, n10.h_mean_1000, n10.h_sd_1000, n10.y_mean_1000, n10.y_sd_1000,
         rl.label AS run_id, r.run_len, r.h_mean AS run_h_mean, r.h_sd AS run_h_sd,
         r.yr_mean AS run_yr_mean,
         -- longest zoning prefix that matches the district code
         (SELECT f.max_far FROM rel.far_max f
          WHERE b.zoning LIKE f.zone_prefix || '%'
          ORDER BY length(f.zone_prefix) DESC LIMIT 1) AS max_far
  FROM rel.bldg b
  LEFT JOIN rel.nbr300   n3  ON n3.bin  = b.bin
  LEFT JOIN rel.nbr1000  n10 ON n10.bin = b.bin
  LEFT JOIN rel.run_label rl ON rl.bin  = b.bin
  LEFT JOIN rel.runs      r  ON r.run_id = rl.label
)
SELECT
  bin, bbl, block_key, run_id, run_len,

  -- TRUE neighbour counts. The columns these replace were the constant 20.
  n300  AS neighbor_count_r300,
  n1000 AS neighbor_count_r1000,

  -- Height / year surprise as z-scores against the real neighbourhood.
  CASE WHEN h_sd > 0.5 THEN (height_ft - h_mean)/h_sd END        AS height_surprise_r300,
  CASE WHEN h_sd_1000 > 0.5 THEN (height_ft - h_mean_1000)/h_sd_1000 END AS height_surprise_r1000,
  CASE WHEN y_sd > 0.5 THEN (year_built - y_mean)/y_sd END       AS year_surprise_r300,
  CASE WHEN y_sd_1000 > 0.5 THEN (year_built - y_mean_1000)/y_sd_1000 END AS year_surprise_r1000,

  -- Contrast: how much this building's use differs from what surrounds it.
  1.0 - same_class_frac AS local_class_contrast,
  1.0 - same_use_frac   AS local_use_contrast,
  distinct_classes      AS local_class_variety,

  -- Composite contextual surprise: mean of the available |z| terms plus use contrast.
  (
    COALESCE(abs(CASE WHEN h_sd > 0.5 THEN (height_ft - h_mean)/h_sd END), 0)
  + COALESCE(abs(CASE WHEN y_sd > 0.5 THEN (year_built - y_mean)/y_sd END), 0)
  + COALESCE(2.0*(1.0 - same_class_frac), 0)
  ) / NULLIF(
      (CASE WHEN h_sd > 0.5 AND height_ft IS NOT NULL THEN 1 ELSE 0 END)
    + (CASE WHEN y_sd > 0.5 AND year_built IS NOT NULL THEN 1 ELSE 0 END)
    + (CASE WHEN same_class_frac IS NOT NULL THEN 2 ELSE 0 END), 0)
  AS contextual_surprise_r300,

  -- RUN-RELATIVE ANOMALY: how much this building differs from the thing it is
  -- physically attached to. Closer to what a person perceives walking a block
  -- than any radius statistic, which blurs across streets and around corners.
  CASE WHEN run_len > 2 AND run_h_sd > 0.5
       THEN (height_ft - run_h_mean)/run_h_sd END AS run_height_deviation,
  CASE WHEN run_len > 2 THEN year_built - run_yr_mean END AS run_year_deviation,
  CASE WHEN run_len = 1 THEN true ELSE false END          AS is_freestanding,

  -- DEVELOPMENT PRESSURE: built FAR against what zoning allows. A low building on
  -- a high-FAR lot is economically endangered. Approximate; see the note above.
  built_far,
  max_far,
  CASE WHEN max_far > 0 AND built_far IS NOT NULL
       THEN GREATEST(0, 1.0 - built_far/max_far) END AS development_pressure,

  height_ft, year_built, area_m2, bldg_class, land_use, zoning
FROM z;

CREATE UNIQUE INDEX ON rel.derived (bin);
CREATE INDEX ON rel.derived (bbl);
CREATE INDEX ON rel.derived (run_id);
ANALYZE rel.derived;
