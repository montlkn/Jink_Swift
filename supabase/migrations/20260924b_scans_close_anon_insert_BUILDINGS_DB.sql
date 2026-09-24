-- BUILDINGS (cglsuoymdcchrxyzofjb). RUN ONLY AFTER a scan from the new build
-- lands through the `record-scan` edge function (the app no longer inserts
-- directly). Closes the hole where the anon key could log scans under any
-- user_id. Old builds still inserting directly will stop recording scans.
drop policy if exists "anon_insert_scans" on public.scans;
-- Catch-all: remove every INSERT policy for anon/authenticated on scans.
do $$
declare p record;
begin
  for p in select policyname from pg_policies
           where schemaname='public' and tablename='scans' and cmd='INSERT'
             and (roles::text like '%anon%' or roles::text like '%authenticated%')
  loop
    execute format('drop policy %I on public.scans', p.policyname);
  end loop;
end $$;
revoke insert on public.scans from anon, authenticated;
