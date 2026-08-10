#!/usr/bin/env bash
# Item 5 step 5: move the derived columns from Railway to Supabase.
# Needs SUPABASE_DB_URL (Dashboard -> Settings -> Database -> Connection string, URI).
# Everything else is already built; this is the only step that crosses the boundary.
set -euo pipefail
: "${SUPABASE_DB_URL:?set SUPABASE_DB_URL}"
RAILWAY_URL="${RAILWAY_DB_URL:?set RAILWAY_DB_URL}"
COLS="bin,run_id,run_len,neighbor_count_r300,neighbor_count_r1000,height_surprise_r300,height_surprise_r1000,year_surprise_r300,year_surprise_r1000,local_class_contrast,local_use_contrast,local_class_variety,contextual_surprise_r300,run_height_deviation,run_year_deviation,is_freestanding,built_far,development_pressure"

echo "1/3 dumping from Railway..."
psql "$RAILWAY_URL" -c "\copy (SELECT $COLS FROM rel.export_to_supabase) TO 'rel_export.csv' WITH (FORMAT csv)"

echo "2/3 loading into Supabase rel_import (full 867k; the join filters to the curated set)..."
psql "$SUPABASE_DB_URL" -c "TRUNCATE rel_import;"
psql "$SUPABASE_DB_URL" -c "\copy rel_import ($COLS) FROM 'rel_export.csv' WITH (FORMAT csv)"

echo "3/3 joining onto buildings_full_merge_scanning..."
psql "$SUPABASE_DB_URL" <<'SQL'
UPDATE buildings_full_merge_scanning b SET
  rel_run_id=i.run_id, rel_run_len=i.run_len,
  rel_neighbor_count_r300=i.neighbor_count_r300,
  rel_neighbor_count_r1000=i.neighbor_count_r1000,
  rel_height_surprise_r300=i.height_surprise_r300,
  rel_height_surprise_r1000=i.height_surprise_r1000,
  rel_year_surprise_r300=i.year_surprise_r300,
  rel_year_surprise_r1000=i.year_surprise_r1000,
  rel_local_class_contrast=i.local_class_contrast,
  rel_local_use_contrast=i.local_use_contrast,
  rel_local_class_variety=i.local_class_variety,
  rel_contextual_surprise_r300=i.contextual_surprise_r300,
  rel_run_height_deviation=i.run_height_deviation,
  rel_run_year_deviation=i.run_year_deviation,
  rel_is_freestanding=i.is_freestanding,
  rel_built_far=i.built_far,
  rel_development_pressure=i.development_pressure
FROM rel_import i WHERE replace(b.bin,'.0','') = i.bin;

CREATE INDEX IF NOT EXISTS idx_buildings_rel_run_id ON buildings_full_merge_scanning(rel_run_id);

SELECT count(*) FILTER (WHERE rel_neighbor_count_r300 IS NOT NULL) AS matched,
       count(DISTINCT rel_neighbor_count_r300) AS distinct_n300,
       count(DISTINCT rel_run_id) AS distinct_runs
FROM buildings_full_merge_scanning;
SQL
echo "done."
