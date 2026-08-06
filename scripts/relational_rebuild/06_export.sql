-- Item 5 step 5: build the payload that goes back to Supabase.
--
-- Only derived numeric columns plus run_id cross the boundary. The 867k-row
-- universe, the party-wall graph and the grid stay on Railway. This is the
-- roadmap's "ship rankings, not features" line applied to our own infrastructure:
-- Supabase gets the answers, not the machinery.

DROP TABLE IF EXISTS rel.export_to_supabase;
CREATE TABLE rel.export_to_supabase AS
SELECT
  bin,
  run_id,
  run_len,
  neighbor_count_r300,
  neighbor_count_r1000,
  round(height_surprise_r300::numeric,4)   AS height_surprise_r300,
  round(height_surprise_r1000::numeric,4)  AS height_surprise_r1000,
  round(year_surprise_r300::numeric,4)     AS year_surprise_r300,
  round(year_surprise_r1000::numeric,4)    AS year_surprise_r1000,
  round(local_class_contrast::numeric,4)   AS local_class_contrast,
  round(local_use_contrast::numeric,4)     AS local_use_contrast,
  local_class_variety,
  round(contextual_surprise_r300::numeric,4) AS contextual_surprise_r300,
  round(run_height_deviation::numeric,4)   AS run_height_deviation,
  round(run_year_deviation::numeric,2)     AS run_year_deviation,
  is_freestanding,
  round(built_far::numeric,3)              AS built_far,
  round(development_pressure::numeric,4)   AS development_pressure,
  round(height_ft::numeric,2)              AS height_ft,
  year_built,
  bldg_class,
  land_use
FROM rel.derived;

CREATE UNIQUE INDEX ON rel.export_to_supabase (bin);
ANALYZE rel.export_to_supabase;

-- Sanity: the columns that were previously constants must now have real spread.
SELECT
  count(*)                                       AS rows,
  count(DISTINCT neighbor_count_r300)            AS distinct_n300,
  count(DISTINCT neighbor_count_r1000)           AS distinct_n1000,
  min(neighbor_count_r300)                       AS n300_min,
  max(neighbor_count_r300)                       AS n300_max,
  count(DISTINCT run_id)                         AS distinct_runs,
  count(*) FILTER (WHERE is_freestanding)        AS freestanding,
  round(avg(run_len),2)                          AS avg_run_len
FROM rel.export_to_supabase;
