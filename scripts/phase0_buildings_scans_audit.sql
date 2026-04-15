-- ============================================================
-- Phase 0: audit — run in the BUILDINGS project
-- Project URL: https://cglsuoymdcchrxyzofjb.supabase.co
-- User: lucienmount | UUID: 2d89725a-47d7-4d00-bc4b-88ac93178274
-- Paste the ENTIRE file; each SELECT = its own result pane.
-- ============================================================

-- STEP 0: Confirm UUID
SELECT '2d89725a-47d7-4d00-bc4b-88ac93178274'::uuid AS my_uuid;

-- 1) Row counts for this user
SELECT
    count(*) AS total_scan_rows,
    count(*) FILTER (
        WHERE confirmed_bin IS NOT NULL
          AND trim(confirmed_bin::text) NOT IN ('', '0', 'null')
    ) AS rows_with_confirmed_bin,
    count(*) FILTER (
        WHERE confirmed_bin IS NULL
           OR trim(confirmed_bin::text) IN ('', '0', 'null')
    ) AS rows_without_confirmed_bin
FROM scans
WHERE user_id = '2D89725A-47D7-4D00-BC4B-88AC93178274';

-- 2) Latest 30 scans (all rows, newest first)
SELECT id, confirmed_bin, (user_photo_url IS NOT NULL) AS has_user_photo,
       user_contributed_address,
       created_at
FROM scans
WHERE user_id = '2D89725A-47D7-4D00-BC4B-88AC93178274'
ORDER BY created_at DESC
LIMIT 30;

-- 3) Distinct BINs the passport query would see (matches app filters)
SELECT count(DISTINCT trim(confirmed_bin::text)) AS distinct_bins_in_passport_query
FROM scans
WHERE user_id = '2D89725A-47D7-4D00-BC4B-88AC93178274'
  AND confirmed_bin IS NOT NULL
  AND trim(confirmed_bin::text) NOT IN ('', '0', 'null');

-- 4) Latest 15 rows that qualify for the passport scanned list
SELECT trim(confirmed_bin::text) AS confirmed_bin, created_at,
       (user_photo_url IS NOT NULL) AS has_user_photo,
       user_contributed_address
FROM scans
WHERE user_id = '2D89725A-47D7-4D00-BC4B-88AC93178274'
  AND confirmed_bin IS NOT NULL
  AND trim(confirmed_bin::text) NOT IN ('', '0', 'null')
ORDER BY created_at DESC
LIMIT 15;
