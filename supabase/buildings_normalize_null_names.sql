-- Normalize literal-string 'null' (and assorted variants) in building_name
-- to actual SQL NULL. These rows sneaked in during the merge that built
-- buildings_full_merge_scanning — pandas wrote the string 'null' for missing
-- values instead of true NULL.
--
-- Canon ranking (kit_canon_near) already filters them via NOT IN ('', 'null')
-- so this is not blocking. Fixing it now means downstream callers that DON'T
-- filter (semantic search, contribution lookups, scan name-matching) get a
-- single uniform "no name" representation rather than three.
--
-- Reversible only via backup. Affects only rows where the name has no real
-- value — the trim() guards an accidental "Null Avenue" type collision.
--
-- Install on the BUILDINGS_SUPABASE project.

-- Audit first (no-op count). Run this alone to see the blast radius:
-- SELECT count(*) FROM buildings_full_merge_scanning
--  WHERE lower(trim(building_name)) IN ('null', 'none', 'nan', '0', '');

UPDATE buildings_full_merge_scanning
SET building_name = NULL
WHERE lower(trim(building_name)) IN ('null', 'none', 'nan', '0', '');

-- Mirror the cleanup on address — same pattern, same merge artifact.
UPDATE buildings_full_merge_scanning
SET address = NULL
WHERE lower(trim(address)) IN ('null', 'none', 'nan', '0', '');

-- Architect and style suffer the same problem and feed the FACTS-enrichment
-- gap-detection logic (Phase 3.3.y). Cleaning them up makes the
-- "isEmpty / NULL" check on the Swift side actually catch all missing values.
UPDATE buildings_full_merge_scanning
SET architect = NULL
WHERE lower(trim(architect)) IN ('null', 'none', 'nan', '0', '');

UPDATE buildings_full_merge_scanning
SET style = NULL
WHERE lower(trim(style)) IN ('null', 'none', 'nan', '0', '');

UPDATE buildings_full_merge_scanning
SET year_built = NULL
WHERE lower(trim(year_built)) IN ('null', 'none', 'nan', '0', '');

UPDATE buildings_full_merge_scanning
SET mat_prim = NULL
WHERE lower(trim(mat_prim)) IN ('null', 'none', 'nan', '0', '');
