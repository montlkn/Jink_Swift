-- =============================================================================
-- Aesthetic re-score for style-less buildings                     (BUILDINGS DB)
-- Project: cglsuoymdcchrxyzofjb  (buildings_full_merge_scanning)
-- =============================================================================
-- Problem: buildings with style = 'not determined' were assigned a low-signal
-- aesthetic profile by the upstream Python pipeline (material + build_type +
-- era fallback in aesthetic-scoring/src/aesthetic_categorization_v2.py). That
-- fallback leans austerist whenever there is no real signal, mislabelling e.g.
-- Tudor City Gardens (BIN 1038646) as austerist 42 / modernist 39 despite it
-- sitting in the same Tudor-revival complex as Windsor/Tudor/Prospect Towers,
-- all correctly scored romantic from the style_archetype_map.
--
-- Two tiers, both idempotent:
--   A. Complex inheritance — for a style-less building in a complex that ALSO
--      contains a style-DERIVED (authoritative) sibling, copy the modal sibling
--      profile. Precise; ~485 rows. Fixes the Tudor City Gardens class exactly.
--   B. Null the residual — style-less buildings still primary_aesthetic =
--      'austerist' after A have no style and no complex to inherit from; that
--      austerist is the pipeline's "no signal" default, not a real read.
--      Re-running era/type would only reproduce it, so NULL the profile and let
--      the app fall back to its honest "No reading on this one." (~72 rows.)
-- =============================================================================

-- ── Tier A: complex inheritance ──────────────────────────────────────────────
WITH styled AS (
    SELECT complex_id, normalized_profile, primary_aesthetic, secondary_aesthetic
    FROM buildings_full_merge_scanning
    WHERE complex_id IS NOT NULL AND TRIM(complex_id) NOT IN ('', 'nan')
      AND style IS NOT NULL AND LOWER(TRIM(style)) NOT IN ('', 'nan', 'not determined')
      AND normalized_profile IS NOT NULL
),
freq AS (
    SELECT complex_id, normalized_profile, primary_aesthetic, secondary_aesthetic,
           COUNT(*) AS profile_freq
    FROM styled
    GROUP BY complex_id, normalized_profile, primary_aesthetic, secondary_aesthetic
),
ranked AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY complex_id ORDER BY profile_freq DESC) AS rn
    FROM freq
),
complex_profile AS (
    SELECT complex_id, normalized_profile, primary_aesthetic, secondary_aesthetic
    FROM ranked WHERE rn = 1
)
UPDATE buildings_full_merge_scanning b
SET normalized_profile  = cp.normalized_profile,
    primary_aesthetic   = cp.primary_aesthetic,
    secondary_aesthetic = cp.secondary_aesthetic
FROM complex_profile cp
WHERE b.complex_id = cp.complex_id
  AND (b.style IS NULL OR LOWER(TRIM(b.style)) IN ('', 'nan', 'not determined'));

-- ── Tier B: null the residual style-less austerist defaults ───────────────────
UPDATE buildings_full_merge_scanning
SET normalized_profile = NULL, primary_aesthetic = NULL, secondary_aesthetic = NULL
WHERE (style IS NULL OR LOWER(TRIM(style)) IN ('', 'nan', 'not determined'))
  AND primary_aesthetic = 'austerist';
