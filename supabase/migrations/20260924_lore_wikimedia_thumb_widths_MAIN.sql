-- MAIN (gzzvhmmywaaxljpmoacm). 2026-09-24.
--
-- Wikimedia's CDN now renders thumbnails only at fixed widths
-- (20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840; https://w.wiki/GHai).
-- scripts/enrich_wikimedia_images.py hand-built `/800px-` URLs, and every one
-- answers HTTP 400 "Use thumbnail sizes listed". 336 lore_events rows (331
-- visible) and 1 user_list_lore row carry one. The app now snaps widths on
-- load, so this is data hygiene for other readers (share cards, web, Worker).
--
-- Snap to the next allowed step up. 800 -> 960 is the only width present
-- today, but the CASE covers any non-step width. Idempotent.

BEGIN;

CREATE TEMP TABLE _thumb_fix ON COMMIT DROP AS
SELECT 'lore_events'::text AS t, id::text AS id, image_url AS old_url
FROM public.lore_events
WHERE image_url ~ '^https://upload\.wikimedia\.org/.*/thumb/.*/\d+px-[^/]*$'
  AND substring(image_url FROM '/(\d+)px-[^/]*$')::int
      NOT IN (20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840)
UNION ALL
SELECT 'user_list_lore', id::text, image_url
FROM public.user_list_lore
WHERE image_url ~ '^https://upload\.wikimedia\.org/.*/thumb/.*/\d+px-[^/]*$'
  AND substring(image_url FROM '/(\d+)px-[^/]*$')::int
      NOT IN (20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840);

-- Expect 337 (336 lore_events + 1 user_list_lore) on 2026-09-24.
SELECT t, count(*) FROM _thumb_fix GROUP BY t;

CREATE OR REPLACE FUNCTION pg_temp.snap_thumb(u text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT regexp_replace(
    u, '/(\d+)px-([^/]*)$',
    '/' || (SELECT min(s) FROM unnest(ARRAY[20,40,60,120,250,330,500,960,1280,1920,3840]) s
            WHERE s >= substring(u FROM '/(\d+)px-[^/]*$')::int)::text || 'px-\2')
$$;

UPDATE public.lore_events e
SET image_url = pg_temp.snap_thumb(e.image_url)
FROM _thumb_fix f
WHERE f.t = 'lore_events' AND e.id::text = f.id;

UPDATE public.user_list_lore l
SET image_url = pg_temp.snap_thumb(l.image_url)
FROM _thumb_fix f
WHERE f.t = 'user_list_lore' AND l.id::text = f.id;

-- Must be 0.
SELECT count(*) AS remaining
FROM public.lore_events
WHERE image_url ~ '/\d+px-[^/]*$' AND image_url LIKE '%upload.wikimedia.org%/thumb/%'
  AND substring(image_url FROM '/(\d+)px-[^/]*$')::int
      NOT IN (20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840);

COMMIT;
