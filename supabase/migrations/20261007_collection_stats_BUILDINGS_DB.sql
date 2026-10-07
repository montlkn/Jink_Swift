-- Run on BUILDINGS (cglsuoymdcchrxyzofjb). Two read-only aggregates for the
-- Collected page. Both return counts only: no user ids, no rows from scans,
-- so they are safe to call with the anon key (same rule as the scans RPCs in
-- 20260803_scans_enumeration_fix_BUILDINGS_DB.sql).
begin;

-- How many distinct people have collected each building.
-- Feeds "Only 3 people have this one".
create or replace function public.collector_counts(p_bins text[])
returns table(bin text, collectors int)
language sql stable security definer
set search_path = public
as $$
  select regexp_replace(s.confirmed_bin::text, '\.0$', '') as bin,
         count(distinct lower(s.user_id::text))::int as collectors
  from public.scans s
  where s.confirmed_bin is not null
    and regexp_replace(s.confirmed_bin::text, '\.0$', '') = any(p_bins)
  group by 1;
$$;

-- Set sizes for collection progress ("West Village HD 7 / 41").
-- District sets count named buildings only, so the total is buildings worth
-- collecting, not every lot. Architect sets count every attributed building.
create or replace function public.collection_set_totals(p_districts text[], p_architects text[])
returns table(kind text, name text, total int)
language sql stable security definer
set search_path = public
as $$
  select 'district'::text, b.historic_district, count(*)::int
  from public.buildings_full_merge_scanning b
  where b.historic_district = any(p_districts)
    and nullif(trim(b.building_name), '') is not null
  group by b.historic_district
  union all
  select 'architect'::text, b.architect, count(*)::int
  from public.buildings_full_merge_scanning b
  where b.architect = any(p_architects)
  group by b.architect;
$$;

revoke all on function public.collector_counts(text[]) from public;
revoke all on function public.collection_set_totals(text[], text[]) from public;
grant execute on function public.collector_counts(text[]) to anon, authenticated;
grant execute on function public.collection_set_totals(text[], text[]) to anon, authenticated;

commit;
notify pgrst, 'reload schema';
