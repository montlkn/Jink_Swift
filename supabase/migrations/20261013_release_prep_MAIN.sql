-- Release prep. Run on MAIN (gzzvhmmywaaxljpmoacm), in the SQL editor,
-- one section at a time. Read each result before the next.

-- ── 1. Is the headline story table there and filled? ───────────────────
-- Error = table missing: run 20261007_building_hooks_MAIN.sql first.
-- 0 = the backend voice-layer job hasn't run (story card uses its fallback).
select count(*) as hooks, max(created_at) as newest from public.building_hooks;

-- ── 2. Allow custom spot categories ("+ Other" in the post form) ──────
begin;
alter table public.community_posts
  drop constraint if exists community_posts_tag_check,
  add constraint community_posts_tag_check check (
    tag is null or char_length(tag) between 2 and 24
  );
commit;

-- Does any function on MAIN still check the old tag list? Any row here
-- needs the hard-coded list removed from its live body.
select p.proname
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.prokind = 'f'   -- aggregates have no body to read
  and pg_get_functiondef(p.oid) ilike '%smoke_spot%';

-- 3. Testers: no longer needed. Spots tags, Tonight and "Walk these" are on
-- for every account from the Oct 2026 TestFlight build.
