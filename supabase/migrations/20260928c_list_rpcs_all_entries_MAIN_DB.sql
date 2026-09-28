-- MAIN DB. Run by hand. Built from the live bodies (2026-09-28).
-- The three list RPCs now read buildings and places as well as venues.
-- Keys: venues keep their venue_id; buildings are 'bin:<bin>'; places
-- (park/cemetery/landmark/place lore rows) are 'place:<lore_event_id>'.
-- Signatures and return shapes are unchanged, so existing grants stay and
-- the search backend keeps working; the new keys just add rows.

CREATE OR REPLACE FUNCTION public.venue_descriptor_suggestions(p_venue_id text)
 RETURNS TABLE(descriptor text, uses integer, for_this_place boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
  with entries as (
    select v.list_id, v.venue_id as key, v.descriptors from public.user_list_venues v
    union all
    select b.list_id, 'bin:' || b.bin::text, b.descriptors from public.user_list_buildings b
    union all
    select o.list_id, 'place:' || o.lore_event_id::text, o.descriptors from public.user_list_lore o
    where lower(o.category) in ('park', 'cemetery', 'landmark', 'place')
  ), pub as (
    select e.key as venue_id, d
    from entries e
    join public.user_lists l on l.id = e.list_id and l.is_public and l.hidden_at is null
    cross join lateral unnest(e.descriptors) d
  ), here as (
    select d, count(*)::int n from pub where venue_id = p_venue_id group by d
  ), everywhere as (
    select d, count(*)::int n from pub where d not in (select d from here) group by d
  )
  select d, n, true from here
  union all
  select d, n, false from (select * from everywhere order by n desc, d limit 20) e
  order by 3 desc, 2 desc, 1
$function$;

CREATE OR REPLACE FUNCTION public.venue_list_notes()
 RETURNS TABLE(venue_id text, name text, list_count integer, lists jsonb, descriptors jsonb, comments jsonb, save_count integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
  with entries as (
    select v.list_id, v.user_id, v.venue_id, v.name, v.descriptors, v.comment
    from public.user_list_venues v
    union all
    select b.list_id, b.user_id, 'bin:' || b.bin::text, b.name, b.descriptors, b.comment
    from public.user_list_buildings b
    union all
    select o.list_id, o.user_id, 'place:' || o.lore_event_id::text, o.title, o.descriptors, o.comment
    from public.user_list_lore o
    where lower(o.category) in ('park', 'cemetery', 'landmark', 'place')
  ), pub as (
    select e.*, l.name as list_name, nullif(l.mood, '') as list_mood
    from entries e
    join public.user_lists l on l.id = e.list_id and l.is_public and l.hidden_at is null
    where cardinality(e.descriptors) > 0
  ), saves as (
    select venue_id, count(distinct user_id)::int n
    from entries group by venue_id
  ), descs as (
    select venue_id, jsonb_object_agg(d, n) j from (
      select venue_id, d, count(distinct list_id)::int n
      from pub cross join lateral unnest(descriptors) d group by venue_id, d
    ) x group by venue_id
  )
  select p.venue_id,
         min(p.name),
         count(distinct p.list_id)::int,
         jsonb_agg(distinct jsonb_strip_nulls(jsonb_build_object('name', p.list_name, 'mood', p.list_mood))),
         (select j from descs where descs.venue_id = p.venue_id),
         coalesce(jsonb_agg(p.comment) filter (where p.comment is not null and btrim(p.comment) <> ''), '[]'),
         (select case when s.n >= 5 then s.n end from saves s where s.venue_id = p.venue_id)
  from pub p
  group by p.venue_id
  union all
  select s.venue_id, null, 0, '[]', null, '[]', s.n
  from saves s
  where s.n >= 5 and not exists (select 1 from pub where pub.venue_id = s.venue_id)
$function$;

CREATE OR REPLACE FUNCTION public.venue_public_lists(p_venue_id text)
 RETURNS TABLE(list_id uuid, list_name text, mood text, author text, descriptors text[], comment text, place_count integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
  with entries as (
    select v.list_id, v.venue_id as key, v.descriptors, v.comment from public.user_list_venues v
    union all
    select b.list_id, 'bin:' || b.bin::text, b.descriptors, b.comment from public.user_list_buildings b
    union all
    select o.list_id, 'place:' || o.lore_event_id::text, o.descriptors, o.comment from public.user_list_lore o
    where lower(o.category) in ('park', 'cemetery', 'landmark', 'place')
  )
  select l.id, l.name, nullif(l.mood, ''), p.username, e.descriptors, e.comment,
         (select count(*)::int from entries x where x.list_id = l.id)
  from entries e
  join public.user_lists l on l.id = e.list_id
  left join public.profiles p on p.id = l.user_id
  where e.key = p_venue_id and l.is_public and l.hidden_at is null
    and cardinality(e.descriptors) > 0
  order by l.published_at desc nulls last
  limit 50
$function$;
