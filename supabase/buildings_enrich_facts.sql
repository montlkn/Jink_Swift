-- Grok-derived fact write-back for buildings_full_merge_scanning.
--
-- When BuildingNarrativeService runs a fresh Grok call with web search, the
-- narrative often surfaces an architect / year / primary material that the
-- DB doesn't have. This RPC closes that loop: it fills nulls-only on the
-- target row and records provenance so a future migration can audit (or
-- revert) Grok-sourced enrichments separately from hand-curated data.
--
-- Idempotency: COALESCE means a second call with the same fields is a no-op
-- (the row's columns are already non-null after the first successful write).
-- The `enriched_by_grok_at` timestamp gets bumped on every call where at
-- least one field actually changed.
--
-- Install on the BUILDINGS_SUPABASE project (the one holding
-- buildings_full_merge_scanning + scans).

-- One-time column additions for provenance. Safe to re-run.
ALTER TABLE buildings_full_merge_scanning
  ADD COLUMN IF NOT EXISTS enriched_by text,
  ADD COLUMN IF NOT EXISTS enriched_by_grok_at timestamptz;

DROP FUNCTION IF EXISTS enrich_building_facts(text, text, text, text);

CREATE OR REPLACE FUNCTION enrich_building_facts(
  in_bin text,
  in_architect text DEFAULT NULL,
  in_year_built text DEFAULT NULL,
  in_mat_prim text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
AS $$
DECLARE
  updated_rows integer;
BEGIN
  -- Normalize the incoming BIN the same way the rest of the app does — the
  -- column is text but a handful of rows still carry the `.0` float-cast
  -- suffix. The replace() index on (bin, '.0', '') matches.
  UPDATE buildings_full_merge_scanning
  SET
    architect = COALESCE(NULLIF(architect, ''), NULLIF(in_architect, '')),
    year_built = COALESCE(NULLIF(year_built, ''), NULLIF(in_year_built, '')),
    mat_prim = COALESCE(NULLIF(mat_prim, ''), NULLIF(in_mat_prim, '')),
    enriched_by = CASE
      WHEN (architect IS NULL OR architect = '') AND NULLIF(in_architect, '') IS NOT NULL THEN 'grok'
      WHEN (year_built IS NULL OR year_built = '') AND NULLIF(in_year_built, '') IS NOT NULL THEN 'grok'
      WHEN (mat_prim IS NULL OR mat_prim = '') AND NULLIF(in_mat_prim, '') IS NOT NULL THEN 'grok'
      ELSE enriched_by
    END,
    enriched_by_grok_at = CASE
      WHEN (architect IS NULL OR architect = '') AND NULLIF(in_architect, '') IS NOT NULL THEN now()
      WHEN (year_built IS NULL OR year_built = '') AND NULLIF(in_year_built, '') IS NOT NULL THEN now()
      WHEN (mat_prim IS NULL OR mat_prim = '') AND NULLIF(in_mat_prim, '') IS NOT NULL THEN now()
      ELSE enriched_by_grok_at
    END
  WHERE replace(bin, '.0', '') = replace(in_bin, '.0', '');

  GET DIAGNOSTICS updated_rows = ROW_COUNT;
  RETURN updated_rows > 0;
END;
$$;

GRANT EXECUTE ON FUNCTION enrich_building_facts(text, text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION enrich_building_facts(text, text, text, text) TO authenticated;
