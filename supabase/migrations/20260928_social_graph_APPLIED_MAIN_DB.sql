-- Social graph v1 on MAIN (gzzvhmmywaaxljpmoacm).
-- APPLIED 2026-09-28 as migration `social_graph_v1`, after a rolled-back dry
-- run. Verified live with impersonated users (follow, private, request,
-- accept, block, guest, direct-write attempts). Read live bodies with
-- pg_get_functiondef before editing any function here.
--
-- Product rules (decided 2026-09-28):
--   * Accounts are public by default. A private account's posts, likes and
--     comments on those posts, stamps, liked items, lists and follower lists
--     are visible only to the owner and accepted followers.
--   * Contributions (community_contributions, lore) stay public on building
--     pages. Only the profile hides them, client-side.
--   * Scans live on BUILDINGS, which cannot verify a MAIN login. They are
--     hidden client-side for private accounts until the proxy lands.
--   * Blocking hides each user from the other everywhere this file controls.
--   * Username required to follow.
--
-- Security shape:
--   * Clients never write follows/blocks/user_reports/profiles.is_private
--     directly. Every write is a SECURITY DEFINER function that takes the
--     caller's identity from auth.uid() via _require_member(), which rejects
--     no-session and anonymous-session callers (assert_self). No function
--     here accepts a caller-supplied "me" id, so there is nothing to spoof.
--   * Every function gets an explicit REVOKE from PUBLIC and anon, then an
--     explicit GRANT to exactly the roles that need it. Internal helpers are
--     granted to nobody.
--   * Read functions return nothing (or null counts) when the caller may not
--     see the owner's content, and nothing at all when the owner blocked the
--     caller.

begin;

-- ===========================================================================
-- 1. Schema
-- ===========================================================================

alter table public.profiles
  add column if not exists is_private boolean not null default false;
-- No column UPDATE grant: authenticated only holds column grants on
-- (lore_taste, username, avatar_url). is_private changes only through
-- set_profile_private().

create table if not exists public.follows (
  follower_id  uuid not null references auth.users(id) on delete cascade,
  followee_id  uuid not null references auth.users(id) on delete cascade,
  status       text not null check (status in ('pending', 'accepted')),
  created_at   timestamptz not null default now(),
  responded_at timestamptz,
  primary key (follower_id, followee_id),
  constraint follows_no_self check (follower_id <> followee_id)
);
create index if not exists follows_followee_status_idx on public.follows (followee_id, status);
create index if not exists follows_follower_status_idx on public.follows (follower_id, status);

create table if not exists public.blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint blocks_no_self check (blocker_id <> blocked_id)
);
create index if not exists blocks_blocked_idx on public.blocks (blocked_id);

create table if not exists public.user_reports (
  reporter_id uuid not null references auth.users(id) on delete cascade,
  reported_id uuid not null references auth.users(id) on delete cascade,
  reason      text,
  created_at  timestamptz not null default now(),
  primary key (reporter_id, reported_id),
  constraint user_reports_no_self check (reporter_id <> reported_id),
  constraint user_reports_reason_len check (reason is null or char_length(reason) <= 200)
);

alter table public.follows      enable row level security;
alter table public.blocks       enable row level security;
alter table public.user_reports enable row level security;

-- follows: each side of a row can read it. Nobody else can.
drop policy if exists follows_read_own on public.follows;
create policy follows_read_own on public.follows
  for select to authenticated
  using (auth.uid() = follower_id or auth.uid() = followee_id);

-- blocks: only the blocker sees their own block list.
drop policy if exists blocks_read_own on public.blocks;
create policy blocks_read_own on public.blocks
  for select to authenticated
  using (auth.uid() = blocker_id);

-- user_reports: no client policy at all. Read in the dashboard only.

revoke all on public.follows      from anon, authenticated;
revoke all on public.blocks       from anon, authenticated;
revoke all on public.user_reports from anon, authenticated;
grant select on public.follows to authenticated;
grant select on public.blocks  to authenticated;

-- ===========================================================================
-- 2. Internal helpers (granted to nobody)
-- ===========================================================================

create or replace function public._require_member()
returns uuid
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  perform public.assert_self(v_me); -- rejects anonymous sessions
  return v_me;
end;
$$;

create or replace function public._is_blocked_between(p_a uuid, p_b uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select exists (
    select 1 from public.blocks
    where (blocker_id = p_a and blocked_id = p_b)
       or (blocker_id = p_b and blocked_id = p_a)
  )
$$;

-- Same push path notify_engagement() uses (vault secret + pg_net), lifted
-- so follow events share it. Failures never break the calling write.
create or replace function public._push_notification(p_notification_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_edge_url text;
  v_edge_secret text;
begin
  select decrypted_secret into v_edge_url from vault.decrypted_secrets where name = 'push_notify_edge_url';
  select decrypted_secret into v_edge_secret from vault.decrypted_secrets where name = 'push_notify_shared_secret';
  if v_edge_url is not null then
    perform net.http_post(
      url := v_edge_url,
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-webhook-secret', coalesce(v_edge_secret, '')),
      body := jsonb_build_object('notification_id', p_notification_id)
    );
  end if;
exception when others then
  null;
end;
$$;

revoke execute on function public._require_member()                 from public, anon, authenticated;
revoke execute on function public._is_blocked_between(uuid, uuid)   from public, anon, authenticated;
revoke execute on function public._push_notification(uuid)          from public, anon, authenticated;

-- ===========================================================================
-- 3. Visibility gates (called from RLS, so the querying role needs EXECUTE)
-- ===========================================================================

-- True when the caller may see p_owner's content. Owner always; blocked in
-- either direction never; public accounts yes; private accounts only for an
-- accepted follower.
create or replace function public.can_view_user_content(p_owner uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_catalog
as $$
declare
  v_viewer uuid := auth.uid();
  v_private boolean;
begin
  if p_owner is null then
    return true;
  end if;
  if v_viewer is not null and v_viewer = p_owner then
    return true;
  end if;
  if v_viewer is not null and public._is_blocked_between(v_viewer, p_owner) then
    return false;
  end if;
  select is_private into v_private from public.profiles where id = p_owner;
  if not coalesce(v_private, false) then
    return true;
  end if;
  if v_viewer is null then
    return false;
  end if;
  return exists (
    select 1 from public.follows
    where follower_id = v_viewer and followee_id = p_owner and status = 'accepted'
  );
end;
$$;

-- True when the caller and p_other have blocked each other in either
-- direction. Deliberately does not say which direction.
create or replace function public.is_blocked_with_viewer(p_other uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select auth.uid() is not null
     and p_other is not null
     and public._is_blocked_between(auth.uid(), p_other)
$$;

revoke execute on function public.can_view_user_content(uuid)  from public, anon;
revoke execute on function public.is_blocked_with_viewer(uuid) from public, anon;
grant  execute on function public.can_view_user_content(uuid)  to anon, authenticated;
grant  execute on function public.is_blocked_with_viewer(uuid) to anon, authenticated;

-- ===========================================================================
-- 4. Rebuilt read policies on posts, likes, comments
-- ===========================================================================

-- was: using (not is_flagged)
drop policy if exists community_posts_read on public.community_posts;
create policy community_posts_read on public.community_posts
  for select
  using (not is_flagged and public.can_view_user_content(user_id));

-- was: using (true). The subquery runs under community_posts' own RLS, so a
-- like is visible exactly when its post is.
drop policy if exists like_select on public.community_post_likes;
create policy like_select on public.community_post_likes
  for select
  using (
    user_id = auth.uid()
    or exists (select 1 from public.community_posts p where p.id = community_post_likes.post_id)
  );

-- was: using (not is_flagged)
drop policy if exists community_post_comments_read on public.community_post_comments;
create policy community_post_comments_read on public.community_post_comments
  for select
  using (
    not is_flagged
    and exists (select 1 from public.community_posts p where p.id = community_post_comments.post_id)
    and not public.is_blocked_with_viewer(user_id)
  );

-- was: with check (auth.uid() = user_id). A blocked or non-follower user can
-- no longer comment on a post they cannot see.
drop policy if exists community_post_comments_insert on public.community_post_comments;
create policy community_post_comments_insert on public.community_post_comments
  for insert
  with check (
    auth.uid() = user_id
    and exists (select 1 from public.community_posts p where p.id = community_post_comments.post_id)
  );

-- toggle_post_like is SECURITY DEFINER, so it bypasses the policies above.
-- Rebuilt from the live body (pg_get_functiondef, 2026-09-28) with one added
-- guard: the caller must be able to see the post's author.
create or replace function public.toggle_post_like(p_post_id uuid, p_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  already_liked boolean;
  v_author uuid;
begin
  perform public.assert_self(p_user_id);
  select user_id into v_author from community_posts where id = p_post_id;
  if v_author is null or not public.can_view_user_content(v_author) then
    raise exception 'post_not_found' using errcode = 'P0002';
  end if;
  select exists (select 1 from community_post_likes where post_id = p_post_id and user_id = p_user_id) into already_liked;

  if already_liked then
    delete from community_post_likes where post_id = p_post_id and user_id = p_user_id;
    update community_posts set like_count = greatest(like_count - 1, 0) where id = p_post_id;
    if v_author is not null and v_author <> p_user_id then
      perform public._award_contribution_xp(v_author, -2, 'contribution_like', p_post_id::text);
    end if;
    return false;
  else
    insert into community_post_likes (post_id, user_id) values (p_post_id, p_user_id);
    update community_posts set like_count = like_count + 1 where id = p_post_id;
    if v_author is not null and v_author <> p_user_id then
      perform public._award_contribution_xp(v_author, 2, 'contribution_like', p_post_id::text);
    end if;
    return true;
  end if;
end;
$function$;
revoke execute on function public.toggle_post_like(uuid, uuid) from public, anon;
grant  execute on function public.toggle_post_like(uuid, uuid) to authenticated;

-- ===========================================================================
-- 5. Notifications for follow events
-- ===========================================================================

alter table public.notifications drop constraint if exists notifications_type_check;
alter table public.notifications add constraint notifications_type_check
  check (type = any (array['like', 'comment', 'follow', 'follow_request', 'follow_accepted']));

-- One live follow notification per pair. Unfollow + refollow replaces the
-- row instead of stacking, and pushes at most once a day per pair.
create or replace function public.notify_follow()
returns trigger
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_id uuid;
  v_recent boolean;
begin
  if tg_op = 'INSERT' then
    select exists (
      select 1 from public.notifications
      where user_id = new.followee_id and actor_id = new.follower_id
        and type in ('follow', 'follow_request')
        and created_at > now() - interval '1 day'
    ) into v_recent;
    delete from public.notifications
      where user_id = new.followee_id and actor_id = new.follower_id
        and type in ('follow', 'follow_request');
    insert into public.notifications (user_id, actor_id, type)
      values (new.followee_id, new.follower_id,
              case when new.status = 'accepted' then 'follow' else 'follow_request' end)
      returning id into v_id;
    if not v_recent then
      perform public._push_notification(v_id);
    end if;

  elsif tg_op = 'UPDATE' and old.status = 'pending' and new.status = 'accepted' then
    -- The request row in the followee's Activity becomes "started following you".
    update public.notifications set type = 'follow'
      where user_id = new.followee_id and actor_id = new.follower_id and type = 'follow_request';
    insert into public.notifications (user_id, actor_id, type)
      values (new.follower_id, new.followee_id, 'follow_accepted')
      returning id into v_id;
    perform public._push_notification(v_id);

  elsif tg_op = 'DELETE' and old.status = 'pending' then
    -- Cancelled or declined request: take it out of the followee's Activity.
    delete from public.notifications
      where user_id = old.followee_id and actor_id = old.follower_id and type = 'follow_request';
  end if;

  return coalesce(new, old);
end;
$$;
revoke execute on function public.notify_follow() from public, anon, authenticated;

drop trigger if exists trg_notify_follow on public.follows;
create trigger trg_notify_follow
  after insert or update or delete on public.follows
  for each row execute function public.notify_follow();

-- ===========================================================================
-- 6. Write RPCs (authenticated, non-anonymous callers only)
-- ===========================================================================

create or replace function public.follow_user(p_target uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
  v_private boolean;
  v_status text;
begin
  if p_target is null or p_target = v_me then
    raise exception 'cannot_follow_self';
  end if;
  if not exists (select 1 from public.profiles where id = v_me and coalesce(username, '') <> '') then
    raise exception 'username_required';
  end if;
  -- Blocked reads as not found, so a block is never revealed.
  if public._is_blocked_between(v_me, p_target) then
    raise exception 'not_found';
  end if;
  select is_private into v_private from public.profiles where id = p_target;
  if not found then
    raise exception 'not_found';
  end if;
  -- Anti-spam: at most 200 new follow rows per rolling hour.
  if (select count(*) from public.follows
      where follower_id = v_me and created_at > now() - interval '1 hour') >= 200 then
    raise exception 'rate_limited';
  end if;

  insert into public.follows (follower_id, followee_id, status)
  values (v_me, p_target, case when coalesce(v_private, false) then 'pending' else 'accepted' end)
  on conflict (follower_id, followee_id) do nothing;

  select status into v_status from public.follows
    where follower_id = v_me and followee_id = p_target;
  return v_status;
end;
$$;

-- Also cancels a pending request.
create or replace function public.unfollow_user(p_target uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  delete from public.follows where follower_id = v_me and followee_id = p_target;
end;
$$;

create or replace function public.respond_follow_request(p_follower uuid, p_accept boolean)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  if p_accept then
    update public.follows
      set status = 'accepted', responded_at = now()
      where follower_id = p_follower and followee_id = v_me and status = 'pending';
  else
    delete from public.follows
      where follower_id = p_follower and followee_id = v_me and status = 'pending';
  end if;
end;
$$;

create or replace function public.remove_follower(p_follower uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  delete from public.follows where follower_id = p_follower and followee_id = v_me;
end;
$$;

-- Severs follows both ways and clears notifications between the two users.
create or replace function public.block_user(p_target uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  if p_target is null or p_target = v_me then
    raise exception 'cannot_block_self';
  end if;
  insert into public.blocks (blocker_id, blocked_id) values (v_me, p_target)
    on conflict do nothing;
  delete from public.follows
    where (follower_id = v_me and followee_id = p_target)
       or (follower_id = p_target and followee_id = v_me);
  delete from public.notifications
    where (user_id = v_me and actor_id = p_target)
       or (user_id = p_target and actor_id = v_me);
end;
$$;

create or replace function public.unblock_user(p_target uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  delete from public.blocks where blocker_id = v_me and blocked_id = p_target;
end;
$$;

-- One report per reporter/reported pair; a repeat refreshes reason and time.
create or replace function public.report_user(p_target uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  if p_target is null or p_target = v_me then
    raise exception 'cannot_report_self';
  end if;
  if not exists (select 1 from public.profiles where id = p_target) then
    raise exception 'not_found';
  end if;
  insert into public.user_reports (reporter_id, reported_id, reason)
    values (v_me, p_target, left(nullif(btrim(p_reason), ''), 200))
  on conflict (reporter_id, reported_id)
    do update set reason = excluded.reason, created_at = now();
end;
$$;

-- Going public accepts every pending request (their requesters get the
-- accepted notification through the trigger).
create or replace function public.set_profile_private(p_private boolean)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_me uuid := public._require_member();
begin
  update public.profiles set is_private = coalesce(p_private, false) where id = v_me;
  if not coalesce(p_private, false) then
    update public.follows
      set status = 'accepted', responded_at = now()
      where followee_id = v_me and status = 'pending';
  end if;
end;
$$;

create or replace function public.my_follow_requests()
returns table (user_id uuid, username text, primary_archetype text, requested_at timestamptz)
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
#variable_conflict use_column
declare
  v_me uuid := public._require_member();
begin
  return query
  select f.follower_id, p.username, a.primary_archetype, f.created_at
  from public.follows f
  join public.profiles p on p.id = f.follower_id
  left join public.user_aesthetic_profiles a on a.user_id = f.follower_id
  where f.followee_id = v_me and f.status = 'pending'
  order by f.created_at desc
  limit 200;
end;
$$;

create or replace function public.my_blocked_users()
returns table (user_id uuid, username text, blocked_at timestamptz)
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
#variable_conflict use_column
declare
  v_me uuid := public._require_member();
begin
  return query
  select b.blocked_id, p.username, b.created_at
  from public.blocks b
  left join public.profiles p on p.id = b.blocked_id
  where b.blocker_id = v_me
  order by b.created_at desc;
end;
$$;

-- ===========================================================================
-- 7. Profile read RPCs (guests may read public profiles)
-- ===========================================================================

-- Header + stat counts in one round trip. No row when the owner blocked the
-- caller. Content counts are null when the caller may not view content.
-- Scan count is not here: scans live on BUILDINGS.
create or replace function public.profile_summary(p_owner uuid)
returns table (
  user_id uuid, username text, total_xp int, level int, level_title text, level_tier text,
  streak int, is_private boolean, follower_count int, following_count int,
  relationship text, follows_you boolean, you_blocked boolean, can_view boolean,
  post_count int, stamp_count int, liked_count int, list_count int, contribution_count int
)
language plpgsql
stable
security definer
set search_path = public, pg_catalog
as $$
#variable_conflict use_column
declare
  v_viewer uuid := auth.uid();
  v_can boolean;
  v_you_blocked boolean := false;
begin
  if v_viewer is not null and v_viewer <> p_owner then
    if exists (select 1 from public.blocks b where b.blocker_id = p_owner and b.blocked_id = v_viewer) then
      return;
    end if;
    v_you_blocked := exists (select 1 from public.blocks b where b.blocker_id = v_viewer and b.blocked_id = p_owner);
  end if;
  v_can := public.can_view_user_content(p_owner);

  return query
  select
    p.id, p.username, coalesce(p.total_xp, 0), coalesce(p.level, 1), p.level_title, p.level_tier,
    coalesce(p.daily_streak_count, 0), p.is_private,
    (select count(*)::int from public.follows f where f.followee_id = p.id and f.status = 'accepted'),
    (select count(*)::int from public.follows f where f.follower_id = p.id and f.status = 'accepted'),
    case
      when v_viewer = p.id then 'self'
      else coalesce((
        select case f.status when 'pending' then 'requested' else 'following' end
        from public.follows f where f.follower_id = v_viewer and f.followee_id = p.id
      ), 'none')
    end,
    coalesce(v_viewer is not null and exists (
      select 1 from public.follows f
      where f.follower_id = p.id and f.followee_id = v_viewer and f.status = 'accepted'
    ), false),
    v_you_blocked,
    v_can,
    case when v_can then (select count(*)::int from public.community_posts c where c.user_id = p.id and not c.is_flagged) end,
    case when v_can then (select count(*)::int from public.user_stamps s where s.user_id = p.id) end,
    case when v_can then (select count(*)::int from public.user_wishlist w where w.user_id = p.id) end,
    case when v_can then (select count(*)::int from public.user_lists l where l.user_id = p.id and l.is_public and l.hidden_at is null) end,
    case when v_can then (
      (select count(*) from public.community_contributions cc where cc.user_id = p.id and cc.hidden_at is null)
      + (select count(*) from public.lore_submissions ls where ls.user_id = p.id and ls.moderation_status = 'published')
    )::int end
  from public.profiles p
  where p.id = p_owner;
end;
$$;

-- The orb is the profile's identity, shown even on a private account (like a
-- profile picture). Null when the owner blocked the caller.
create or replace function public.profile_orb(p_owner uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select a.normalized_scores
  from public.user_aesthetic_profiles a
  where a.user_id = p_owner
    and not (auth.uid() is not null and exists (
      select 1 from public.blocks b where b.blocker_id = p_owner and b.blocked_id = auth.uid()
    ))
$$;

create or replace function public.profile_stamps(p_owner uuid)
returns table (id uuid, stamp_id uuid, issued_at timestamptz, source_type text, metadata jsonb)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select s.id, s.stamp_id, s.issued_at, s.source_type, s.metadata
  from public.user_stamps s
  where s.user_id = p_owner and public.can_view_user_content(p_owner)
  order by s.issued_at desc
$$;

create or replace function public.profile_liked(p_owner uuid)
returns table (kind text, ref_id text, title text, address text, lat double precision, lng double precision, created_at timestamptz)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select w.kind, w.ref_id, w.title, w.address, w.lat, w.lng, w.created_at
  from public.user_wishlist w
  where w.user_id = p_owner and public.can_view_user_content(p_owner)
  order by w.created_at desc
  limit 500
$$;

-- Public lists only. Private lists never leave the owner, even for followers.
create or replace function public.profile_lists(p_owner uuid)
returns table (id uuid, name text, tagline text, mood text, published_at timestamptz,
               building_count int, lore_count int, venue_count int)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select l.id, l.name, l.tagline, l.mood, l.published_at,
    (select count(*)::int from public.user_list_buildings b where b.list_id = l.id),
    (select count(*)::int from public.user_list_lore r where r.list_id = l.id),
    (select count(*)::int from public.user_list_venues v where v.list_id = l.id)
  from public.user_lists l
  where l.user_id = p_owner and l.is_public and l.hidden_at is null
    and public.can_view_user_content(p_owner)
  order by coalesce(l.published_at, l.updated_at, l.created_at) desc
$$;

create or replace function public.profile_list_items(p_list_id uuid)
returns table (item_type text, ref_id text, title text, subtitle text, summary text,
               lat double precision, lng double precision, image_url text,
               descriptors text[], comment text, item_position int)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  with visible as (
    select l.id from public.user_lists l
    where l.id = p_list_id and l.is_public and l.hidden_at is null
      and public.can_view_user_content(l.user_id)
  )
  select 'building', b.bin, b.name, b.address, null::text, b.latitude, b.longitude, null::text,
         null::text[], null::text, b.position
    from public.user_list_buildings b join visible on visible.id = b.list_id
  union all
  select 'lore', r.lore_event_id, r.title, r.address, r.summary, r.lat, r.lng, r.image_url,
         null::text[], null::text, r.position
    from public.user_list_lore r join visible on visible.id = r.list_id
  union all
  select 'venue', v.venue_id, v.name, v.category, null::text, v.lat, v.lng, v.photo_url,
         v.descriptors, v.comment, v.position
    from public.user_list_venues v join visible on visible.id = v.list_id
  order by 11
$$;

-- Follower / following lists: hidden for a private account the caller does
-- not follow, and never list anyone blocked with the caller.
create or replace function public.profile_followers(p_owner uuid)
returns table (user_id uuid, username text, primary_archetype text, is_private boolean, since timestamptz)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select f.follower_id, p.username, a.primary_archetype, p.is_private, f.created_at
  from public.follows f
  join public.profiles p on p.id = f.follower_id
  left join public.user_aesthetic_profiles a on a.user_id = f.follower_id
  where f.followee_id = p_owner and f.status = 'accepted'
    and public.can_view_user_content(p_owner)
    and not public.is_blocked_with_viewer(f.follower_id)
  order by f.created_at desc
  limit 500
$$;

create or replace function public.profile_following(p_owner uuid)
returns table (user_id uuid, username text, primary_archetype text, is_private boolean, since timestamptz)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select f.followee_id, p.username, a.primary_archetype, p.is_private, f.created_at
  from public.follows f
  join public.profiles p on p.id = f.followee_id
  left join public.user_aesthetic_profiles a on a.user_id = f.followee_id
  where f.follower_id = p_owner and f.status = 'accepted'
    and public.can_view_user_content(p_owner)
    and not public.is_blocked_with_viewer(f.followee_id)
  order by f.created_at desc
  limit 500
$$;

-- Username search. Named accounts only, never the caller, never anyone
-- blocked with the caller. Prefix matches rank first.
create or replace function public.search_profiles(p_query text)
returns table (user_id uuid, username text, primary_archetype text, is_private boolean)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  with q as (select lower(btrim(coalesce(p_query, ''))) as s)
  select p.id, p.username, a.primary_archetype, p.is_private
  from public.profiles p
  left join public.user_aesthetic_profiles a on a.user_id = p.id
  cross join q
  where char_length(q.s) between 2 and 20
    and coalesce(p.username, '') <> ''
    and strpos(lower(p.username), q.s) > 0
    and p.id is distinct from auth.uid()
    and not public.is_blocked_with_viewer(p.id)
  order by (left(lower(p.username), char_length(q.s)) = q.s) desc, char_length(p.username), p.username
  limit 20
$$;

-- Following feed: the caller's own posts plus accepted follows'. SECURITY
-- INVOKER on purpose, so community_posts RLS still applies to every row.
create or replace function public.following_feed(p_before timestamptz default null, p_limit int default 30)
returns setof public.community_posts
language sql
stable
security invoker
set search_path = public, pg_catalog
as $$
  select c.*
  from public.community_posts c
  where (
      c.user_id = auth.uid()
      or c.user_id in (
        select f.followee_id from public.follows f
        where f.follower_id = auth.uid() and f.status = 'accepted'
      )
    )
    and (p_before is null or c.created_at < p_before)
  order by c.created_at desc
  limit least(greatest(coalesce(p_limit, 30), 1), 100)
$$;

-- ===========================================================================
-- 8. Grants. Revoke PUBLIC and anon first (CLAUDE.md), then grant exactly.
-- ===========================================================================

revoke execute on function public.follow_user(uuid)                     from public, anon;
revoke execute on function public.unfollow_user(uuid)                   from public, anon;
revoke execute on function public.respond_follow_request(uuid, boolean) from public, anon;
revoke execute on function public.remove_follower(uuid)                 from public, anon;
revoke execute on function public.block_user(uuid)                      from public, anon;
revoke execute on function public.unblock_user(uuid)                    from public, anon;
revoke execute on function public.report_user(uuid, text)               from public, anon;
revoke execute on function public.set_profile_private(boolean)          from public, anon;
revoke execute on function public.my_follow_requests()                  from public, anon;
revoke execute on function public.my_blocked_users()                    from public, anon;
revoke execute on function public.following_feed(timestamptz, int)      from public, anon;
revoke execute on function public.profile_summary(uuid)                 from public, anon;
revoke execute on function public.profile_orb(uuid)                     from public, anon;
revoke execute on function public.profile_stamps(uuid)                  from public, anon;
revoke execute on function public.profile_liked(uuid)                   from public, anon;
revoke execute on function public.profile_lists(uuid)                   from public, anon;
revoke execute on function public.profile_list_items(uuid)              from public, anon;
revoke execute on function public.profile_followers(uuid)               from public, anon;
revoke execute on function public.profile_following(uuid)               from public, anon;
revoke execute on function public.search_profiles(text)                 from public, anon;

grant execute on function public.follow_user(uuid)                      to authenticated;
grant execute on function public.unfollow_user(uuid)                    to authenticated;
grant execute on function public.respond_follow_request(uuid, boolean)  to authenticated;
grant execute on function public.remove_follower(uuid)                  to authenticated;
grant execute on function public.block_user(uuid)                       to authenticated;
grant execute on function public.unblock_user(uuid)                     to authenticated;
grant execute on function public.report_user(uuid, text)                to authenticated;
grant execute on function public.set_profile_private(boolean)           to authenticated;
grant execute on function public.my_follow_requests()                   to authenticated;
grant execute on function public.my_blocked_users()                     to authenticated;
grant execute on function public.following_feed(timestamptz, int)       to authenticated;

-- Profile reads: guests can browse public profiles, like the map.
grant execute on function public.profile_summary(uuid)    to anon, authenticated;
grant execute on function public.profile_orb(uuid)        to anon, authenticated;
grant execute on function public.profile_stamps(uuid)     to anon, authenticated;
grant execute on function public.profile_liked(uuid)      to anon, authenticated;
grant execute on function public.profile_lists(uuid)      to anon, authenticated;
grant execute on function public.profile_list_items(uuid) to anon, authenticated;
grant execute on function public.profile_followers(uuid)  to anon, authenticated;
grant execute on function public.profile_following(uuid)  to anon, authenticated;
grant execute on function public.search_profiles(text)    to anon, authenticated;

commit;
