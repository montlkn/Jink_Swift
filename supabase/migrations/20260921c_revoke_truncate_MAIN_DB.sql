-- RUN BY HAND ON MAIN. Pre-launch blocker.
--
-- `anon` and `authenticated` hold TRUNCATE on all 84 tables in public — the
-- Supabase default GRANT ALL. RLS does NOT apply to TRUNCATE: row-level
-- security filters SELECT/INSERT/UPDATE/DELETE only, and TRUNCATE is checked
-- against table privileges alone. The anon key ships in the app binary and is
-- public by design, so as things stand anyone who reads it out of the .app can
-- empty profiles, walks, lore_events, community_posts and every other table,
-- and no policy written on those tables can stop it.
--
-- TRUNCATE is never something a client does. Neither is REFERENCES (add a
-- foreign key) or TRIGGER (attach a trigger — arbitrary code on write, running
-- as the table owner). All three are schema authority handed to the two roles
-- that should have none.
--
-- Revoked from PUBLIC as well as both roles: any one of the three grants is
-- sufficient access on its own, and revoking from PUBLIC alone leaves the
-- role-level grants intact while `has_table_privilege` reports the same either
-- way — the half-revoke that has bitten this project before.
do $$
declare t record;
begin
  for t in
    select c.relname
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r','p')   -- tables, partitioned tables
  loop
    execute format(
      'revoke truncate, references, trigger on public.%I from public, anon, authenticated',
      t.relname);
  end loop;
end $$;

-- Stop it coming back on the next table anyone creates. Supabase's default
-- privileges re-grant ALL to these roles, so a table added tomorrow would
-- arrive with TRUNCATE open again.
alter default privileges in schema public
  revoke truncate, references, trigger on tables from anon, authenticated;

-- VERIFY. Both queries must return zero rows.
select grantee, table_name, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and privilege_type in ('TRUNCATE','REFERENCES','TRIGGER')
  and grantee in ('anon','authenticated','PUBLIC');

-- And confirm the app still has what it actually needs (SELECT/INSERT/UPDATE/
-- DELETE, each still gated by RLS). Expect app_events: INSERT only.
select table_name, grantee, string_agg(privilege_type, ', ' order by privilege_type) as privs
from information_schema.role_table_grants
where table_schema = 'public' and grantee in ('anon','authenticated')
  and table_name in ('app_events','profiles','community_posts','walks')
group by table_name, grantee order by table_name, grantee;
