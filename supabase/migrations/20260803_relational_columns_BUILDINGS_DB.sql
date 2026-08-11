-- Roadmap item 5 step 5: receive the relational rebuild's output.  BUILDINGS DB.
--
-- Computed on Railway over 867,438 real NYC buildings (feature_code 2100) joined to
-- PLUTO, not over the 35k curated set. See scripts/relational_rebuild/.
--
-- NEW COLUMNS ARE PREFIXED rel_ AND THE LEGACY COLUMNS ARE LEFT IN PLACE.
-- Reasons: the legacy columns are TEXT and something may still read them; keeping
-- both side by side makes the before/after comparison auditable; and rollback is
-- "stop reading rel_*" rather than a restore.
--
-- The legacy columns are known broken and are now deprecated:
--   neighbor_count_r300 / _r1000      -- the constant 20 on all 35,382 rows
--   contextual_surprise_r300 / _r1000 -- one number stored twice, differ on 0 rows
--   height_surprise_*, year_surprise_* -- computed vs k-nearest-20 curated rows
--
-- NOTE: kit_canon_near() ranks on contextual_surprise_norm, which is derived from the
-- broken contextual_surprise. It should be repointed at rel_contextual_surprise_r300
-- once these values are verified. Not done here -- that changes live ranking.

ALTER TABLE buildings_full_merge_scanning
  ADD COLUMN IF NOT EXISTS rel_run_id                   text,
  ADD COLUMN IF NOT EXISTS rel_run_len                  integer,
  ADD COLUMN IF NOT EXISTS rel_neighbor_count_r300      integer,
  ADD COLUMN IF NOT EXISTS rel_neighbor_count_r1000     bigint,
  ADD COLUMN IF NOT EXISTS rel_height_surprise_r300     numeric,
  ADD COLUMN IF NOT EXISTS rel_height_surprise_r1000    numeric,
  ADD COLUMN IF NOT EXISTS rel_year_surprise_r300       numeric,
  ADD COLUMN IF NOT EXISTS rel_year_surprise_r1000      numeric,
  ADD COLUMN IF NOT EXISTS rel_local_class_contrast     numeric,
  ADD COLUMN IF NOT EXISTS rel_local_use_contrast       numeric,
  ADD COLUMN IF NOT EXISTS rel_local_class_variety      integer,
  ADD COLUMN IF NOT EXISTS rel_contextual_surprise_r300 numeric,
  ADD COLUMN IF NOT EXISTS rel_run_height_deviation     numeric,
  ADD COLUMN IF NOT EXISTS rel_run_year_deviation       numeric,
  ADD COLUMN IF NOT EXISTS rel_is_freestanding          boolean,
  ADD COLUMN IF NOT EXISTS rel_built_far                numeric,
  ADD COLUMN IF NOT EXISTS rel_development_pressure     numeric;

-- Staging table the Railway export lands in, keyed on clean BIN.
CREATE TABLE IF NOT EXISTS rel_import (
  bin                          text PRIMARY KEY,
  run_id                       text,
  run_len                      integer,
  neighbor_count_r300          integer,
  neighbor_count_r1000         bigint,
  height_surprise_r300         numeric,
  height_surprise_r1000        numeric,
  year_surprise_r300           numeric,
  year_surprise_r1000          numeric,
  local_class_contrast         numeric,
  local_use_contrast           numeric,
  local_class_variety          integer,
  contextual_surprise_r300     numeric,
  run_height_deviation         numeric,
  run_year_deviation           numeric,
  is_freestanding              boolean,
  built_far                    numeric,
  development_pressure         numeric,
  height_ft                    numeric,
  year_built                   integer,
  bldg_class                   text,
  land_use                     text
);

-- Run AFTER loading rel_import.
-- Join on cleaned BIN: the curated table stores BIN as text with a '.0' suffix.
-- CREATE INDEX IF NOT EXISTS idx_rel_import_bin ON rel_import(bin);
--
-- UPDATE buildings_full_merge_scanning b SET
--   rel_run_id                   = i.run_id,
--   rel_run_len                  = i.run_len,
--   rel_neighbor_count_r300      = i.neighbor_count_r300,
--   rel_neighbor_count_r1000     = i.neighbor_count_r1000,
--   rel_height_surprise_r300     = i.height_surprise_r300,
--   rel_height_surprise_r1000    = i.height_surprise_r1000,
--   rel_year_surprise_r300       = i.year_surprise_r300,
--   rel_year_surprise_r1000      = i.year_surprise_r1000,
--   rel_local_class_contrast     = i.local_class_contrast,
--   rel_local_use_contrast       = i.local_use_contrast,
--   rel_local_class_variety      = i.local_class_variety,
--   rel_contextual_surprise_r300 = i.contextual_surprise_r300,
--   rel_run_height_deviation     = i.run_height_deviation,
--   rel_run_year_deviation       = i.run_year_deviation,
--   rel_is_freestanding          = i.is_freestanding,
--   rel_built_far                = i.built_far,
--   rel_development_pressure     = i.development_pressure
-- FROM rel_import i
-- WHERE replace(b.bin, '.0', '') = i.bin;
--
-- CREATE INDEX IF NOT EXISTS idx_buildings_rel_run_id ON buildings_full_merge_scanning(rel_run_id);
