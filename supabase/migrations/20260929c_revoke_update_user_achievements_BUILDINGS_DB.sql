-- BUILDINGS (cglsuoymdcchrxyzofjb): lock down update_user_achievements.
--
-- The 2026-09-28 discovery showed EXECUTE granted to PUBLIC and anon, so
-- anyone holding the public anon key (i.e. anyone, logged in or not) could
-- call it. Nothing in this repo (app, edge functions, SQL) calls it
-- (search 2026-09-29), so every app role loses it. The service role keeps
-- it. Trigger functions don't need EXECUTE, so a trigger that uses it keeps
-- working. If the Railway scan API calls it with the anon key, scans would
-- show an error after this; it should use the service role anyway.
--
-- Covers every overload by name, so the exact argument list doesn't matter.
-- Revokes from PUBLIC *and* anon (either one alone still grants access) and
-- from authenticated.
--
-- HOW TO RUN: SQL editor, BUILDINGS project, whole file.

begin;

do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'update_user_achievements'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.sig);
  end loop;
end $$;

commit;

-- Check (expect false, false, false on every row):
-- select p.oid::regprocedure,
--        has_function_privilege('anon', p.oid, 'EXECUTE')          as anon,
--        has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated,
--        has_function_privilege('public', p.oid, 'EXECUTE')        as public
-- from pg_proc p join pg_namespace n on n.oid = p.pronamespace
-- where n.nspname = 'public' and p.proname = 'update_user_achievements';
