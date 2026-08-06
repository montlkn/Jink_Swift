-- Item 5 step 4: party-wall graph -> runs.
--
-- WHY NOT CONNECTED COMPONENTS ON RAW ADJACENCY: measured 2026-08-03 on Greenwich
-- Village block 100553, naive components swallowed all 28 buildings into one
-- "run" spanning 1840-1956 and 16-105 ft, because attachment wraps continuously
-- around the block perimeter. Components find blocks, not rows.
--
-- FIX: cut the edges that represent a visible break BEFORE taking components.
-- A run is then a maximal set of mutually attached buildings with no break
-- between any adjacent pair. This is equivalent to chain segmentation but avoids
-- having to linearly order each block face, which is fragile at corners and at
-- the degree>=3 branch nodes (rare, but real: 6 of 28 on block 100553).

-- ── 1. Adjacency: shared party wall > 3 m (9.84 ft in SRID 2263) ─────────────
-- 3 m rejects corner touches and slivers. Restricted to same tax block: buildings
-- on opposite sides of a street never share a wall, and this keeps the join small.
-- Chunked by borough: the unchunked version spilled enough temp to exhaust the
-- Railway volume. Each borough is committed before the next starts.
DROP TABLE IF EXISTS rel.adj;
CREATE TABLE rel.adj (x text, y text, wall_ft double precision);

DO $$
DECLARE bo text;
BEGIN
  FOREACH bo IN ARRAY ARRAY['1','2','3','4','5'] LOOP
    INSERT INTO rel.adj
    SELECT a.bin, b.bin,
           ST_Length(ST_Intersection(ST_Boundary(a.poly), ST_Boundary(b.poly)))
    FROM rel.bldg a
    JOIN rel.bldg b
      ON a.block_key = b.block_key
     AND a.bin < b.bin
     AND ST_DWithin(a.poly, b.poly, 0.5)
    WHERE left(a.bbl,1) = bo
      AND ST_Length(ST_Intersection(ST_Boundary(a.poly), ST_Boundary(b.poly))) > 9.84;
    RAISE NOTICE 'adjacency borough % done', bo;
  END LOOP;
END $$;

CREATE INDEX ON rel.adj (x);
CREATE INDEX ON rel.adj (y);
ANALYZE rel.adj;

-- ── 2. Keep only edges with no visible break ─────────────────────────────────
-- Thresholds are the tuning surface, tuned 2026-08-03 against Greenwich Village
-- block 100553 (28 buildings, mixed 1840-1956). Measured results per variant:
--
--   height  year  area  class-cut | runs  singletons  longest
--   1.4     25    2.5   yes       |  20      14          3     over-fragmented
--   1.4     25    2.5   no        |  15       9          8
--   1.5     30    3.0   no        |  14       7          8   <- chosen
--   1.6     40    3.5   no        |  12       6         10     merges eras
--
-- BUILDING CLASS IS DELIBERATELY NOT A CUT. It was the single biggest edge killer
-- (13 of 27 edges on the test block) and it cuts things that are visually one row:
-- a rowhouse with a shop on the ground floor is class K, its identical neighbour is
-- class C, and they are plainly the same row. Height, era and footprint size carry
-- the visual break; use does not.
DROP TABLE IF EXISTS rel.edge_keep;
CREATE TABLE rel.edge_keep AS
SELECT e.x, e.y, e.wall_ft
FROM rel.adj e
JOIN rel.bldg a ON a.bin = e.x
JOIN rel.bldg b ON b.bin = e.y
WHERE
  -- height: taller/shorter ratio under 1.5
  (a.height_ft IS NULL OR b.height_ft IS NULL
   OR greatest(a.height_ft,b.height_ft) / NULLIF(least(a.height_ft,b.height_ft),0) < 1.5)
  -- era: built within 30 years of each other
  AND (a.year_built IS NULL OR b.year_built IS NULL
       OR abs(a.year_built - b.year_built) <= 30)
  -- footprint: within 3x of each other
  AND (a.area_m2 IS NULL OR b.area_m2 IS NULL
       OR greatest(a.area_m2,b.area_m2) / NULLIF(least(a.area_m2,b.area_m2),0) < 3.0);

CREATE INDEX ON rel.edge_keep (x);
CREATE INDEX ON rel.edge_keep (y);
ANALYZE rel.edge_keep;

-- ── 3. Connected components by label propagation ─────────────────────────────
-- Components never span a tax block, so these are many tiny graphs and the
-- min-label iteration converges in about the length of the longest run.
DROP TABLE IF EXISTS rel.run_label;
CREATE TABLE rel.run_label AS SELECT bin, bin AS label FROM rel.bldg;
CREATE UNIQUE INDEX ON rel.run_label (bin);
CREATE INDEX ON rel.run_label (label);

DO $$
DECLARE changed bigint := 1; iter int := 0;
BEGIN
  WHILE changed > 0 AND iter < 60 LOOP
    iter := iter + 1;
    WITH nbr AS (
      SELECT e.x AS bin, l.label FROM rel.edge_keep e JOIN rel.run_label l ON l.bin = e.y
      UNION ALL
      SELECT e.y AS bin, l.label FROM rel.edge_keep e JOIN rel.run_label l ON l.bin = e.x
    ),
    best AS (SELECT bin, min(label) AS label FROM nbr GROUP BY bin)
    UPDATE rel.run_label r
    SET label = LEAST(r.label, b.label)
    FROM best b
    WHERE r.bin = b.bin AND b.label < r.label;
    GET DIAGNOSTICS changed = ROW_COUNT;
    RAISE NOTICE 'iter % changed %', iter, changed;
  END LOOP;
END $$;

-- ── 4. Materialise runs ──────────────────────────────────────────────────────
DROP TABLE IF EXISTS rel.runs;
CREATE TABLE rel.runs AS
SELECT l.label                                   AS run_id,
       count(*)                                  AS run_len,
       min(b.block_key)                          AS block_key,
       min(b.year_built)                         AS yr_min,
       max(b.year_built)                         AS yr_max,
       round(avg(b.year_built))                  AS yr_mean,
       min(b.height_ft)                          AS h_min,
       max(b.height_ft)                          AS h_max,
       avg(b.height_ft)                          AS h_mean,
       stddev_samp(b.height_ft)                  AS h_sd,
       avg(b.area_m2)                            AS area_mean,
       mode() WITHIN GROUP (ORDER BY b.bldg_class) AS class_mode,
       ST_Union(b.poly)                          AS geom
FROM rel.run_label l JOIN rel.bldg b ON b.bin = l.bin
GROUP BY l.label;

CREATE UNIQUE INDEX ON rel.runs (run_id);
CREATE INDEX ON rel.runs (run_len);
ANALYZE rel.runs;
