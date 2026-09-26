-- Curator lists v1 (MAIN). Design: nyc_scan/backend/docs/VIBE_SEARCH.md, "Curator lists".
--
-- Lists can hold venues (bars, restaurants; keyed on the search backend's fsq_id)
-- and can be made public. A public list is a curator: each venue on it carries
-- 1-5 short descriptors and an optional comment, and the search backend reads
-- them through venue_list_notes().
--
-- Privacy: a private list's title, descriptors and comments never leave it.
-- Private lists only feed an anonymous save count, and only once 5 different
-- people have saved a place.

-- 1. Public toggle and moderation state on lists ----------------------------
alter table public.user_lists
  add column if not exists is_public    boolean not null default false,
  add column if not exists published_at timestamptz,
  add column if not exists hidden_at    timestamptz;

-- 2. Descriptor shape: lowercase, trimmed, 1-3 words, at most 32 characters.
create or replace function public.list_descriptors_ok(d text[])
returns boolean language sql immutable set search_path = pg_catalog as $$
  select coalesce(cardinality(d), 0) <= 5
     and coalesce(bool_and(
           x = lower(btrim(x))
           and char_length(x) between 1 and 32
           and array_length(regexp_split_to_array(x, '\s+'), 1) <= 3
         ), true)
  from unnest(d) x
$$;

-- 3. Venues on lists --------------------------------------------------------
create table if not exists public.user_list_venues (
  id          uuid primary key,
  list_id     uuid not null references public.user_lists(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  venue_id    text not null,
  name        text not null,
  category    text,
  lat         double precision,
  lng         double precision,
  photo_url   text,
  descriptors text[] not null default '{}',
  comment     text,
  position    integer default 0,
  added_at    timestamptz default now(),
  constraint user_list_venues_list_venue_key unique (list_id, venue_id),
  constraint user_list_venues_descriptors_ok check (public.list_descriptors_ok(descriptors)),
  constraint user_list_venues_comment_len check (comment is null or char_length(comment) <= 280)
);
create index if not exists user_list_venues_venue_idx on public.user_list_venues (venue_id);
create index if not exists user_list_venues_user_idx on public.user_list_venues (user_id);

alter table public.user_list_venues enable row level security;
create policy "own list venues" on public.user_list_venues
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy no_anon_insert on public.user_list_venues as restrictive for insert to authenticated
  with check (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false);
create policy no_anon_update on public.user_list_venues as restrictive for update to authenticated
  using (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false)
  with check (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false);
create policy no_anon_delete on public.user_list_venues as restrictive for delete to authenticated
  using (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false);
revoke all on public.user_list_venues from anon;
grant select, insert, update, delete on public.user_list_venues to authenticated;

-- 4. Publish gate: a list goes public only when every venue on it has at least
-- one descriptor. Venues added to an already-public list without descriptors
-- are allowed (the client gates it) but stay out of search until described.
create or replace function public.user_lists_publish_gate()
returns trigger language plpgsql set search_path = public, pg_catalog as $$
begin
  -- Moderation state belongs to flag_user_list (definer), never the owner:
  -- otherwise a flagged list could simply be un-hidden.
  if current_user in ('anon', 'authenticated') then
    new.hidden_at := case when tg_op = 'UPDATE' then old.hidden_at end;
  end if;
  if not new.is_public then
    new.published_at := null;
  elsif tg_op = 'INSERT' or not old.is_public then
    if exists (select 1 from public.user_list_venues v
               where v.list_id = new.id and cardinality(v.descriptors) = 0) then
      raise exception 'every place needs at least one descriptor before the list is public'
        using errcode = '23514';
    end if;
    new.published_at := now();
  end if;
  return new;
end $$;
drop trigger if exists user_lists_publish_gate on public.user_lists;
create trigger user_lists_publish_gate before insert or update on public.user_lists
  for each row execute function public.user_lists_publish_gate();

-- 5. Rate limit: 150 venue rows per user per day. A judgment call, well above
-- any real list, low enough to stop a script flooding search.
create or replace function public.user_list_venues_rate_limit()
returns trigger language plpgsql security definer set search_path = public, pg_catalog as $$
begin
  if (select count(*) from public.user_list_venues
      where user_id = new.user_id and added_at > now() - interval '1 day') >= 150 then
    raise exception 'too many list additions today' using errcode = '54000';
  end if;
  return new;
end $$;
drop trigger if exists user_list_venues_rate_limit on public.user_list_venues;
create trigger user_list_venues_rate_limit before insert on public.user_list_venues
  for each row execute function public.user_list_venues_rate_limit();

-- 6. Flag-to-hide, mirroring flag_community_contribution.
create table if not exists public.user_list_flags (
  list_id    uuid not null references public.user_lists(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  reason     text check (reason is null or char_length(reason) <= 200),
  created_at timestamptz default now(),
  primary key (list_id, user_id)
);
alter table public.user_list_flags enable row level security;
revoke all on public.user_list_flags from anon, authenticated;

create or replace function public.flag_user_list(p_list_id uuid, p_user_id uuid, p_reason text)
returns text language plpgsql security definer set search_path = public, pg_catalog as $$
declare v_count int;
begin
  perform public.assert_self(p_user_id);
  insert into public.user_list_flags (list_id, user_id, reason)
  values (p_list_id, p_user_id, left(p_reason, 200))
  on conflict (list_id, user_id) do nothing;
  get diagnostics v_count = row_count;
  if v_count = 0 then return 'already_flagged'; end if;
  select count(*) into v_count from public.user_list_flags where list_id = p_list_id;
  if v_count >= 3 then
    update public.user_lists set hidden_at = now() where id = p_list_id and hidden_at is null;
    return 'unpublished';
  end if;
  return 'recorded';
end $$;

-- 7. Reads. All return public, unhidden lists only.

-- The public lists a venue is on, for the venue page.
create or replace function public.venue_public_lists(p_venue_id text)
returns table (list_id uuid, list_name text, mood text, author text,
               descriptors text[], comment text, place_count int)
language sql stable security definer set search_path = public, pg_catalog as $$
  select l.id, l.name, nullif(l.mood, ''), p.username, v.descriptors, v.comment,
         (select count(*)::int from public.user_list_venues x where x.list_id = l.id)
  from public.user_list_venues v
  join public.user_lists l on l.id = v.list_id
  left join public.profiles p on p.id = l.user_id
  where v.venue_id = p_venue_id and l.is_public and l.hidden_at is null
    and cardinality(v.descriptors) > 0
  order by l.published_at desc nulls last
  limit 50
$$;

-- Descriptor suggestions: what others used for this venue first, then what is
-- used most across public lists. Data-derived; no word list.
create or replace function public.venue_descriptor_suggestions(p_venue_id text)
returns table (descriptor text, uses int, for_this_place boolean)
language sql stable security definer set search_path = public, pg_catalog as $$
  with pub as (
    select v.venue_id, d
    from public.user_list_venues v
    join public.user_lists l on l.id = v.list_id and l.is_public and l.hidden_at is null
    cross join lateral unnest(v.descriptors) d
  ), here as (
    select d, count(*)::int n from pub where venue_id = p_venue_id group by d
  ), everywhere as (
    select d, count(*)::int n from pub where d not in (select d from here) group by d
  )
  select d, n, true from here
  union all
  select d, n, false from (select * from everywhere order by n desc, d limit 20) e
  order by 3 desc, 2 desc, 1
$$;

-- Per-venue notes for the search backend's judge.
-- save_count counts distinct people across ALL lists (private included) and is
-- null below 5, so no one person's private list can be worked out.
create or replace function public.venue_list_notes()
returns table (venue_id text, name text, list_count int, lists jsonb,
               descriptors jsonb, comments jsonb, save_count int)
language sql stable security definer set search_path = public, pg_catalog as $$
  with pub as (
    select v.*, l.name as list_name, nullif(l.mood, '') as list_mood
    from public.user_list_venues v
    join public.user_lists l on l.id = v.list_id and l.is_public and l.hidden_at is null
    where cardinality(v.descriptors) > 0
  ), saves as (
    select venue_id, count(distinct user_id)::int n
    from public.user_list_venues group by venue_id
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
  -- Places on no public list but saved by 5+ people: popularity only, no text.
  select s.venue_id, null, 0, '[]', null, '[]', s.n
  from saves s
  where s.n >= 5 and not exists (select 1 from pub where pub.venue_id = s.venue_id)
$$;

revoke all on function public.venue_public_lists(text) from public, anon;
revoke all on function public.venue_descriptor_suggestions(text) from public, anon;
revoke all on function public.venue_list_notes() from public, anon;
revoke all on function public.flag_user_list(uuid, uuid, text) from public, anon;
grant execute on function public.venue_public_lists(text) to anon, authenticated;
grant execute on function public.venue_descriptor_suggestions(text) to authenticated;
grant execute on function public.venue_list_notes() to anon, authenticated, service_role;
grant execute on function public.flag_user_list(uuid, uuid, text) to authenticated;
-- The CHECK constraint runs as the writer, so writers need EXECUTE on it.
revoke all on function public.list_descriptors_ok(text[]) from public, anon;
grant execute on function public.list_descriptors_ok(text[]) to authenticated, service_role;
