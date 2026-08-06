-- Item 5 step 2b: TRUE fixed-radius 300 m neighbourhood statistics.
-- Replaces the k-nearest-20-over-curated-rows number that shipped as "r300".
-- 300 m = 984.252 US survey feet in SRID 2263. Universe = real buildings only.
-- Raw aggregates are stored; z-scores/surprise are derived in step 04 so the
-- expensive pass never has to be repeated when a formula changes.
DROP TABLE IF EXISTS rel.nbr300;
CREATE TABLE rel.nbr300 (
  bin              text PRIMARY KEY,
  n300             int,
  h_mean           double precision,
  h_sd             double precision,
  y_mean           double precision,
  y_sd             double precision,
  area_mean        double precision,
  far_mean         double precision,
  same_class_frac  double precision,
  same_use_frac    double precision,
  distinct_classes int
);

DO $$
DECLARE b text;
BEGIN
  FOREACH b IN ARRAY ARRAY['1','2','3','4','5'] LOOP
    RAISE NOTICE 'borough % starting', b;
    INSERT INTO rel.nbr300
    SELECT t.bin,
           count(*)                                   AS n300,
           avg(n.height_ft)                           AS h_mean,
           stddev_samp(n.height_ft)                   AS h_sd,
           avg(n.year_built)                          AS y_mean,
           stddev_samp(n.year_built)                  AS y_sd,
           avg(n.area_m2)                             AS area_mean,
           avg(n.built_far)                           AS far_mean,
           avg(CASE WHEN n.bldg_class IS NOT NULL AND n.bldg_class = t.bldg_class
                    THEN 1.0 ELSE 0.0 END)            AS same_class_frac,
           avg(CASE WHEN n.land_use IS NOT NULL AND n.land_use = t.land_use
                    THEN 1.0 ELSE 0.0 END)            AS same_use_frac,
           count(DISTINCT n.bldg_class)               AS distinct_classes
    FROM rel.bldg t
    JOIN rel.bldg n ON ST_DWithin(n.pt, t.pt, 984.252)
    WHERE left(t.bbl,1) = b
    GROUP BY t.bin, t.bldg_class, t.land_use;
    RAISE NOTICE 'borough % done', b;
  END LOOP;
END $$;

CREATE INDEX ON rel.nbr300 (n300);
ANALYZE rel.nbr300;
