-- RUN BY HAND ON MAIN before the beta goes out. Two gaps the first pass missed.

-- 1. BLOCKER. Another leftover snapshot holding user_id + normalized_scores —
--    the same per-user taste data as the _bak_20260920 set, but this one still
--    has RLS off entirely, so anyone with the anon key can read every row.
--    Same treatment: locked to the postgres role, kept as a before-image.
alter table public._before_scanfill enable row level security;

-- 2. app_events already denies reads (RLS is on and there is no SELECT policy —
--    verified: `authenticated` gets 0 rows). But anon and authenticated still
--    hold the SELECT *grant*, which publishes the table and its column names
--    through the auto-generated GraphQL schema. The data is safe; the shape of
--    the analytics log is not, and there is no reason for a client to see it.
--    Revoke from BOTH roles and PUBLIC: any one of the three is sufficient
--    access, so a partial revoke reads as done while changing nothing.
revoke select on public.app_events from public, anon, authenticated;

-- VERIFY. Expect: _before_scanfill rls=true, and no select grant on app_events.
select c.relname, c.relrowsecurity as rls
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relname in ('_before_scanfill', 'app_events');

select grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public' and table_name = 'app_events'
  and grantee in ('anon','authenticated','PUBLIC');
