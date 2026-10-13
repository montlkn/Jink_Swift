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
  and pg_get_functiondef(p.oid) ilike '%smoke_spot%';

-- ── 3. Testers ─────────────────────────────────────────────────────────
-- Who has used the app, most recent first, so you can pick testers.
select u.id, u.email, pr.username, max(e.occurred_at) as last_seen,
       count(e.*) filter (where e.event ilike '%scan%') as scan_events
from auth.users u
left join public.profiles pr on pr.id = u.id
left join public.app_events e on e.user_id::text = u.id::text
group by u.id, u.email, pr.username
order by last_seen desc nulls last
limit 50;

-- Add testers by email. Edit the list, then run.
insert into public.beta_testers (user_id, note)
select id, 'relaunch test group, Oct 2026'
from auth.users
where lower(email) in (
  'lucienmount@gmail.com'
  -- , 'friend@example.com'
)
on conflict (user_id) do nothing;

-- Check who is in.
select b.user_id, u.email, b.added_at, b.note
from public.beta_testers b join auth.users u on u.id = b.user_id
order by b.added_at desc;
