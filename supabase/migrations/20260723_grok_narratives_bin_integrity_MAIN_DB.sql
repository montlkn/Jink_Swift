-- grok_narratives BIN integrity — run on the MAIN Supabase project
-- (gzzvhmmywaaxljpmoacm), NOT buildings. Claude has no SQL access to Main, so
-- run this by hand in the SQL editor.
--
-- WHY: the narrative cache is keyed purely on `bin`. Rows written under a
-- degenerate bin ('' from a bin-less building, or the '0' junk sentinel) all
-- collapse onto ONE key, so one building's writeup (and its SOURCES) was served
-- for another — the Soho-shows-Brooklyn bug. The app now refuses to read/write
-- such rows (BuildingNarrativeService + Building.isValidBin), but the already-
-- contaminated rows must be purged and future bad writes blocked at the DB.

begin;

-- 1. Purge contaminated rows: null / empty / whitespace / '0'* / non-numeric.
--    These hold cross-building narratives that will otherwise keep being served
--    to any bin-less building until removed.
delete from public.grok_narratives
where bin is null
   or btrim(bin) = ''
   or btrim(bin) ~ '^0+$'
   or btrim(bin) !~ '^[0-9]+$';

-- 2. Backstop constraint: reject any future insert/upsert with a degenerate bin.
--    Belt-and-suspenders — the app already guards this, but the DB is the last
--    line so a stray writer can never re-contaminate the cache. Drop first so
--    the migration is re-runnable.
alter table public.grok_narratives
  drop constraint if exists grok_narratives_bin_valid;

alter table public.grok_narratives
  add constraint grok_narratives_bin_valid
  check (bin ~ '^[0-9]+$' and bin !~ '^0+$');

-- 3. (Optional, forward-looking) identity column so a future app version can
--    store the bbl/coords a narrative was written for and cross-check a cache
--    hit against the building on screen. Nullable, unpopulated today — safe to
--    add now; harmless if left unused. Comment out if you'd rather not.
alter table public.grok_narratives
  add column if not exists bbl text;

commit;

-- Sanity check after running:
--   select count(*) as bad from public.grok_narratives
--   where bin is null or btrim(bin) = '' or btrim(bin) ~ '^0+$' or btrim(bin) !~ '^[0-9]+$';
--   -- expect 0
