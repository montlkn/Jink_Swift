-- Saving someone else's public list to your lists. Run on MAIN (gzzvhmmywaaxljpmoacm).
--
-- A save is a live reference, not a copy: the saver sees the owner's edits.
-- The owner sees how many people saved each list; nobody sees who.

create table if not exists public.list_saves (
  user_id    uuid not null references auth.users(id) on delete cascade,
  list_id    uuid not null references public.user_lists(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, list_id)
);
create index if not exists list_saves_list_idx on public.list_saves (list_id);
alter table public.list_saves enable row level security;

-- Your own saves only. Inserts go through save_list() so the public/visible
-- check can't be skipped.
drop policy if exists list_saves_select_own on public.list_saves;
create policy list_saves_select_own on public.list_saves
  for select using (auth.uid() = user_id);
drop policy if exists list_saves_delete_own on public.list_saves;
create policy list_saves_delete_own on public.list_saves
  for delete using (auth.uid() = user_id);
revoke insert, update on public.list_saves from anon, authenticated;
grant select, delete on public.list_saves to authenticated;

-- Save a public list you can see, that isn't yours.
create or replace function public.save_list(p_list_id uuid)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
begin
  if auth.uid() is null or coalesce((auth.jwt()->>'is_anonymous')::boolean, false) then
    raise exception 'not_authenticated';
  end if;
  if not exists (
    select 1 from public.user_lists l
     where l.id = p_list_id and l.is_public and l.hidden_at is null
       and l.user_id <> auth.uid()
       and public.can_view_user_content(l.user_id)
  ) then
    raise exception 'list_not_saveable';
  end if;
  insert into public.list_saves (user_id, list_id) values (auth.uid(), p_list_id)
  on conflict do nothing;
end;
$function$;

-- How many people saved a list. The owner only.
create or replace function public.list_save_count(p_list_id uuid)
returns int language sql stable security definer set search_path to 'public', 'pg_temp'
as $function$
  select count(*)::int from public.list_saves s
   where s.list_id = p_list_id
     and exists (select 1 from public.user_lists l where l.id = p_list_id and l.user_id = auth.uid());
$function$;

-- Lists you saved that are still public and visible, with their owners,
-- newest save first. Same columns as profile_lists, plus the owner.
create or replace function public.my_saved_lists()
returns table (id uuid, name text, tagline text, mood text, published_at timestamptz,
               building_count int, lore_count int, venue_count int,
               owner_id uuid, owner_username text)
language sql stable security definer set search_path to 'public', 'pg_temp'
as $function$
  select l.id, l.name, l.tagline, l.mood, l.published_at,
    (select count(*)::int from public.user_list_buildings b where b.list_id = l.id),
    (select count(*)::int from public.user_list_lore r where r.list_id = l.id),
    (select count(*)::int from public.user_list_venues v where v.list_id = l.id),
    l.user_id, p.username
  from public.list_saves s
  join public.user_lists l on l.id = s.list_id
  left join public.profiles p on p.id = l.user_id
  where s.user_id = auth.uid()
    and l.is_public and l.hidden_at is null
    and public.can_view_user_content(l.user_id)
  order by s.created_at desc;
$function$;

-- Signed-in users only: revoke from BOTH public and anon (see CLAUDE.md).
revoke execute on function public.save_list(uuid)       from public, anon;
revoke execute on function public.list_save_count(uuid) from public, anon;
revoke execute on function public.my_saved_lists()      from public, anon;
grant  execute on function public.save_list(uuid)       to authenticated;
grant  execute on function public.list_save_count(uuid) to authenticated;
grant  execute on function public.my_saved_lists()      to authenticated;
