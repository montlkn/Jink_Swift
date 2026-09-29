-- BUILDINGS (cglsuoymdcchrxyzofjb): look buildings up by BBL (tax lot).
--
-- Building likes on MAIN are keyed by BBL, and the app could only look
-- buildings up by BIN, so older likes couldn't be shown on the Liked page.
-- Modelled on the live buildings_by_bins (pg_get_functiondef 2026-09-29):
-- same return type, same .0 normalizing, same 500 cap, read-only.
--
-- A lot can hold several buildings. This returns ONE per BBL: the one with
-- a name, then with a photo, then the lowest BIN, so a like always lands on
-- the same building.
--
-- HOW TO RUN: SQL editor, BUILDINGS project, whole file. One transaction.

begin;

-- Lookups compare the cleaned BBL, so index that expression.
create index if not exists buildings_full_merge_scanning_bbl_clean_idx
  on public.buildings_full_merge_scanning ((replace(bbl::text, '.0', '')));

create or replace function public.buildings_by_bbls(p_bbls text[])
 returns setof building_row
 language sql
 stable security definer
 set search_path to 'public', 'pg_temp'
as $function$
  select distinct on (replace(b.bbl::text, '.0', ''))
         b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where p_bbls is not null
     and array_length(p_bbls, 1) between 1 and 500
     and replace(b.bbl::text, '.0', '') = any (select replace(x, '.0', '') from unnest(p_bbls) as x)
   order by replace(b.bbl::text, '.0', ''),
            (b.building_name is null or b.building_name = ''),
            (b.hero_image_url is null or b.hero_image_url = ''),
            b.bin
   limit 500
$function$;

-- Same access as buildings_by_bins: app roles only, not PUBLIC.
revoke execute on function public.buildings_by_bbls(text[]) from public;
grant execute on function public.buildings_by_bbls(text[]) to anon, authenticated;

commit;

-- Check after running (expect true, true):
-- select has_function_privilege('anon', 'public.buildings_by_bbls(text[])', 'EXECUTE'),
--        to_regclass('public.buildings_full_merge_scanning_bbl_clean_idx') is not null;
