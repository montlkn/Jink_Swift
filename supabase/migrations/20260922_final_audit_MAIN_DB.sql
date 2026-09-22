-- RUN BY HAND ON MAIN. Final pre-beta audit. Three real exposures.
-- (BUILDINGS was audited in the same pass and is already fixed.)

-- 1. BLOCKER. `buildings` (24,701 rows) carries a policy literally named
--    "Enable all actions for all users": cmd=ALL, roles=anon+authenticated,
--    USING true, WITH CHECK true. Anyone holding the anon key — which ships in
--    the app binary — can DELETE or rewrite every row. No client code
--    references this table (the live corpus is buildings_full_merge_scanning on
--    BUILDINGS), so it is legacy, and dropping the write path breaks nothing.
--    Read is left open: it was already public and the data is not sensitive.
drop policy if exists "Enable all actions for all users" on public.buildings;

-- 2. `scan_telemetry` carries a policy named "service role reads all" that is
--    NOT scoped to service_role — polroles is empty, which means PUBLIC. So
--    SELECT USING (true) applies to anon. The table holds user_id, method,
--    matched, confidence and timestamps: a per-user scan trace, enumerable by
--    anyone. This is the same leak class as the 2026-08-03 `scans` incident,
--    reintroduced by a policy whose NAME described intent the SQL never had.
--    Replaced with one that means what it says.
drop policy if exists "service role reads all" on public.scan_telemetry;
create policy scan_telemetry_service_read on public.scan_telemetry
  for select to service_role using (true);

-- 3. Created 2026-09-21 with RLS off; anon holds read and write. No user data,
--    but it is the lore narrative cache — anon could wipe it or poison what
--    gets served back to users as history.
alter table public.grok_narratives_archive_20260921 enable row level security;

-- VERIFY. All three queries must return zero rows.
select polname from pg_policy
where polrelid = 'public.buildings'::regclass and polcmd = '*';

select polname,
       (select count(*) from pg_roles r where r.oid = any(polroles)) as role_count
from pg_policy where polrelid = 'public.scan_telemetry'::regclass
  and (select count(*) from pg_roles r where r.oid = any(polroles)) = 0;

select relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') and not c.relrowsecurity;
