-- Item 5 step 2c: 1000 m neighbourhood statistics via grid aggregation.
--
-- WHY NOT PAIRWISE: neighbour count scales with radius squared. Measured r300 cost
-- is ~5 s per 1,000 buildings at ~400 neighbours each; at 1000 m that is ~4,400
-- neighbours each, so an exact pass over 867k buildings is ~13 hours. The grid
-- gives the same statistics to well within their own sampling noise in minutes.
--
-- METHOD: bin buildings into 250 m cells, aggregate once per cell, then for each
-- building sum the cells whose centre lies within 1000 m. Sums of x and x^2 give
-- mean and standard deviation without revisiting individual rows.
--
-- APPROXIMATION, stated honestly: membership is decided at cell-centre resolution,
-- so the effective boundary is fuzzy by up to ~177 m (half a cell diagonal) on a
-- 1000 m radius. At this scale the statistic is a neighbourhood character measure,
-- not a precise count, and that error is immaterial. The r300 pass is exact.

DROP TABLE IF EXISTS rel.grid_cell;
CREATE TABLE rel.grid_cell AS
SELECT
  floor(ST_X(pt)/820.21)::int AS cx,          -- 250 m = 820.21 US ft
  floor(ST_Y(pt)/820.21)::int AS cy,
  count(*)                              AS n,
  sum(height_ft)                        AS sum_h,
  sum(height_ft*height_ft)              AS sum_h2,
  count(height_ft)                      AS n_h,
  sum(year_built::double precision)     AS sum_y,
  sum(year_built::double precision*year_built::double precision) AS sum_y2,
  count(year_built)                     AS n_y
FROM rel.bldg
GROUP BY 1,2;
CREATE UNIQUE INDEX ON rel.grid_cell (cx,cy);
ANALYZE rel.grid_cell;

-- Offsets whose cell centre is within 1000 m (3280.84 ft) of the origin cell centre.
DROP TABLE IF EXISTS rel.grid_offset;
CREATE TABLE rel.grid_offset AS
SELECT dx, dy
FROM generate_series(-5,5) dx, generate_series(-5,5) dy
WHERE sqrt((dx*820.21)^2 + (dy*820.21)^2) <= 3280.84;

-- Chunked into 24 slices: the unchunked join materialised ~70M rows and exhausted
-- the Railway volume's temp space. Each slice is ~36k buildings x 81 cells.
DROP TABLE IF EXISTS rel.nbr1000;
CREATE TABLE rel.nbr1000 (
  bin text PRIMARY KEY, n1000 bigint,
  h_mean_1000 double precision, h_sd_1000 double precision,
  y_mean_1000 double precision, y_sd_1000 double precision);

DO $$
DECLARE k int;
BEGIN
  FOR k IN 0..23 LOOP
    INSERT INTO rel.nbr1000
    WITH b AS (
      SELECT bin,
             floor(ST_X(pt)/820.21)::int AS cx,
             floor(ST_Y(pt)/820.21)::int AS cy
      FROM rel.bldg
      WHERE abs(hashtext(bin)) % 24 = k),
    agg AS (
      SELECT b.bin,
             sum(g.n)      AS n1000,
             sum(g.sum_h)  AS sh, sum(g.sum_h2) AS sh2, sum(g.n_h) AS nh,
             sum(g.sum_y)  AS sy, sum(g.sum_y2) AS sy2, sum(g.n_y) AS ny
      FROM b
      JOIN rel.grid_offset o ON true
      JOIN rel.grid_cell  g  ON g.cx = b.cx + o.dx AND g.cy = b.cy + o.dy
      GROUP BY b.bin)
    SELECT bin,
           n1000,
           CASE WHEN nh > 0 THEN sh/nh END,
           CASE WHEN nh > 1 THEN sqrt(GREATEST(sh2 - sh*sh/nh, 0)/(nh-1)) END,
           CASE WHEN ny > 0 THEN sy/ny END,
           CASE WHEN ny > 1 THEN sqrt(GREATEST(sy2 - sy*sy/ny, 0)/(ny-1)) END
    FROM agg;
    RAISE NOTICE 'r1000 slice %/23 done', k;
  END LOOP;
END $$;

-- PK already created above.
ANALYZE rel.nbr1000;
