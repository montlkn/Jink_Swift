-- MAIN DB. NOT APPLIED. Run by hand.
-- Descriptors and comments on every list entry that is somewhere to go:
-- buildings (user_list_buildings) and places (user_list_lore rows whose
-- category is park / cemetery / landmark / place). Lore, plaques and wiki
-- entries stay without. Venues (user_list_venues) already have them.
--
-- The app now selects and upserts these columns. Until this runs, list sync
-- and building/lore pushes fail, so apply it before shipping the build.

-- 1. Columns + the same checks user_list_venues uses.
alter table public.user_list_buildings
  add column if not exists descriptors text[] not null default '{}',
  add column if not exists comment     text;
alter table public.user_list_lore
  add column if not exists descriptors text[] not null default '{}',
  add column if not exists comment     text;

alter table public.user_list_buildings
  drop constraint if exists user_list_buildings_descriptors_ok,
  add constraint user_list_buildings_descriptors_ok check (public.list_descriptors_ok(descriptors)),
  drop constraint if exists user_list_buildings_comment_len,
  add constraint user_list_buildings_comment_len check (comment is null or char_length(comment) <= 280);
alter table public.user_list_lore
  drop constraint if exists user_list_lore_descriptors_ok,
  add constraint user_list_lore_descriptors_ok check (public.list_descriptors_ok(descriptors)),
  drop constraint if exists user_list_lore_comment_len,
  add constraint user_list_lore_comment_len check (comment is null or char_length(comment) <= 280);

-- 2. Publish gate. Do NOT paste a body from a migration file. Read the live
-- one first:
--   select pg_get_functiondef('public.user_lists_publish_gate'::regproc);
-- and extend its "every place needs a descriptor" EXISTS check to:
--
--   if exists (select 1 from public.user_list_venues v
--              where v.list_id = new.id and cardinality(v.descriptors) = 0)
--      or exists (select 1 from public.user_list_buildings b
--                 where b.list_id = new.id and cardinality(b.descriptors) = 0)
--      or exists (select 1 from public.user_list_lore l
--                 where l.list_id = new.id and cardinality(l.descriptors) = 0
--                   and lower(l.category) in ('park', 'cemetery', 'landmark', 'place')) then
--
-- The app checks the same rule before flipping, so the gate only has to agree.

-- 3. Search. venue_public_lists / venue_descriptor_suggestions / venue_list_notes
-- read user_list_venues only. For buildings and places to reach search, the
-- backend (nyc_scan) and those RPCs need to read the two tables above too,
-- keyed on bin and lore_event_id. Apple Maps POIs already land in
-- user_list_venues (venue_id = "apple:<lat>,<lng>:<name>").

-- 2b. Gate as written from the live body (2026-09-28).
CREATE OR REPLACE FUNCTION public.user_lists_publish_gate()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_catalog'
AS $function$
begin
  if current_user in ('anon', 'authenticated') then
    new.hidden_at := case when tg_op = 'UPDATE' then old.hidden_at end;
  end if;
  if not new.is_public then
    new.published_at := null;
  elsif tg_op = 'INSERT' or not old.is_public then
    if exists (select 1 from public.user_list_venues v
               where v.list_id = new.id and cardinality(v.descriptors) = 0)
       or exists (select 1 from public.user_list_buildings b
                  where b.list_id = new.id and cardinality(b.descriptors) = 0)
       or exists (select 1 from public.user_list_lore l
                  where l.list_id = new.id and cardinality(l.descriptors) = 0
                    and lower(l.category) in ('park', 'cemetery', 'landmark', 'place')) then
      raise exception 'every place needs at least one descriptor before the list is public'
        using errcode = '23514';
    end if;
    new.published_at := now();
  end if;
  return new;
end $function$;
