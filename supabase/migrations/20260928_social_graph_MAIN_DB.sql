-- Social graph v1: follows, blocks, profile privacy, and post visibility.
-- Target: MAIN (gzzvhmmywaaxljpmoacm). RUN BY HAND IN THE SQL EDITOR --
-- Claude has no execute access to MAIN, only to BUILDINGS.
--
-- DESIGN, NOT YET APPLIED. Written by Claude for founder review; nothing in
-- this file has been run.
--
-- ---------------------------------------------------------------------------
-- PRODUCT ASSUMPTION THIS FILE MAKES EXPLICIT (confirm before shipping):
--
-- A PUBLIC account's posts stay visible to everyone, including guests with no
-- session at all -- identical to today's `community_posts_read` policy
-- (`USING (NOT is_flagged)`, no auth requirement). Only a PRIVATE account's
-- posts gain follower-gating: visible to the owner and their accepted
-- followers only. This preserves "global feed of public accounts" rather than
-- replacing it with a follows-only feed.
--
-- If the intent is instead a full "friends feed" -- nothing visible to anyone
-- who doesn't follow you, public or not -- change every `not v_private` branch
-- in `can_view_user_content` below to fall through to the accepted-follow
-- check instead of returning true. That is a one-function change; everything
-- downstream (community_posts/likes/comments policies) reads through it.
--
-- SECOND ASSUMPTION: existing community_posts rows are NOT retroactively
-- hidden. `is_private` defaults to false, so every current account reads as
-- public until a user opts in, and every existing post stays exactly as
-- visible as it is today. Only newly-private accounts change anything.
-- ---------------------------------------------------------------------------
--
-- Conventions followed (see CLAUDE.md + 20260810_definer_function_lockdown,
-- 20260926e_curator_lists, 20260926d_contribute_phase3):
--   * every SECURITY DEFINER function taking a caller-supplied user id calls
--     `perform public.assert_self(p_..._id)` as its first statement;
--   * `revoke execute ... from public, anon` is written explicitly on every
--     new function, even though `trg_revoke_public_execute` also catches it
--     at CREATE FUNCTION time -- belt and suspenders, and it makes the intent
--     readable in this file without querying pg_proc;
--   * lowercase SQL keywords, `set search_path = public, pg_catalog`.

begin;

-- ============================================================================
-- 1. Profile privacy columns
-- ============================================================================
-- No avatar_url: the app has no photo-upload avatar. ArchetypeOrb (built
-- from user_aesthetic_profiles) is the only identity visual — see
-- UserProfileView.swift.
alter table public.profiles
  add column if not exists bio text,
  add column if not exists is_private boolean not null default false;

alter table public.profiles
  drop constraint if exists profiles_bio_len;
alter table public.profiles
  add constraint profiles_bio_len check (bio is null or char_length(bio) <= 280);

-- ============================================================================
-- 2. follows
-- ============================================================================
create table if not exists public.follows (
  follower_id  uuid not null references auth.users(id) on delete cascade,
  followee_id  uuid not null references auth.users(id) on delete cascade,
  -- 'accepted' immediately for a public followee, 'pending' for a private one
  -- until the followee approves it.
  status       text not null default 'accepted' check (status in ('pending', 'accepted')),
  created_at   timestamptz not null default now(),
  responded_at timestamptz,
  primary key (follower_id, followee_id),
  constraint follows_no_self check (follower_id <> followee_id)
);
create index if not exists follows_followee_idx on public.follows (followee_id, status);
create index if not exists follows_follower_idx on public.follows (follower_id, status);

alter table public.follows enable row level security;

-- A row is visible to either side of it: the follower needs it to render
-- "Following"/"Requested", the followee needs it to render pending requests
-- and their follower list. No one else can see who follows whom.
drop policy if exists "follows_read_own" on public.follows;
create policy "follows_read_own" on public.follows
  for select using (auth.uid() = follower_id or auth.uid() = followee_id);

-- All writes go through the RPCs below (mirrors community_posts: direct
-- inserts were closed off in 20260926d_contribute_phase3 in favour of
-- server-owned submit). No insert/update/delete policy exists, so RLS denies
-- direct table writes for authenticated by default; this is defence in depth
-- alongside the table-level revoke.
revoke insert, update, delete on public.follows from authenticated;
grant select on public.follows to authenticated;
revoke all on public.follows from anon;

-- ============================================================================
-- 3. blocks
-- ============================================================================
create table if not exists public.blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint blocks_no_self check (blocker_id <> blocked_id)
);
create index if not exists blocks_blocked_idx on public.blocks (blocked_id);

alter table public.blocks enable row level security;

-- Only the blocker can see their own block list -- a blocked user is never
-- told they were blocked (matches how blocks read everywhere else: silent).
drop policy if exists "blocks_read_own" on public.blocks;
create policy "blocks_read_own" on public.blocks
  for select using (auth.uid() = blocker_id);

revoke insert, update, delete on public.blocks from authenticated;
grant select on public.blocks to authenticated;
revoke all on public.blocks from anon;

-- ============================================================================
-- 4. Helpers used by RLS policies and RPCs
-- ============================================================================
create or replace function public.is_blocked_either_way(p_a uuid, p_b uuid)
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
revoke execute on function public.is_blocked_either_way(uuid, uuid) from public, anon;
grant execute on function public.is_blocked_either_way(uuid, uuid) to authenticated, service_role;

-- The single gate every posts/likes/comments SELECT policy below reads
-- through. See the assumption block at the top of this file for what
-- "not v_private" means here.
create or replace function public.can_view_user_content(p_owner uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_catalog
as $$
declare
  v_viewer  uuid := auth.uid();
  v_private boolean;
begin
  select is_private into v_private from public.profiles where id = p_owner;
  v_private := coalesce(v_private, false);

  if v_viewer is null then
    -- No session at all (logged-out map browse). Public accounts only --
    -- see the assumption block at the top of this file.
    return not v_private;
  end if;

  if v_viewer = p_owner then
    return true;
  end if;

  if public.is_blocked_either_way(v_viewer, p_owner) then
    return false;
  end if;

  if not v_private then
    return true;
  end if;

  return exists (
    select 1 from public.follows f
    where f.follower_id = v_viewer and f.followee_id = p_owner and f.status = 'accepted'
  );
end;
$$;
revoke execute on function public.can_view_user_content(uuid) from public, anon;
grant execute on function public.can_view_user_content(uuid) to authenticated, anon;
-- anon keeps EXECUTE here (unusual for this codebase, called out deliberately):
-- the function's own body returns false for anyone but a public owner when
-- auth.uid() is null, so it does the same job an anon-readable policy would
-- have done directly. Needed because the map/global-feed reads happen before
-- a guest ever holds an authenticated JWT.

-- ============================================================================
-- 5. Rebuilt SELECT policies: community_posts, likes, comments
-- ============================================================================

-- community_posts (was: `FOR SELECT USING (NOT is_flagged)`, fully public).
drop policy if exists "community_posts_read" on public.community_posts;
create policy "community_posts_read" on public.community_posts
  for select using (not is_flagged and public.can_view_user_content(user_id));

-- community_post_likes: no RLS migration on file for this table (created out
-- of band -- see CLAUDE.md's warning that migrations/ is a log of intent, not
-- deployed state). This ALTER/CREATE POLICY is written defensively either way.
alter table if exists public.community_post_likes enable row level security;
drop policy if exists "community_post_likes_read" on public.community_post_likes;
create policy "community_post_likes_read" on public.community_post_likes
  for select using (
    exists (
      select 1 from public.community_posts p
      where p.id = community_post_likes.post_id
        and not p.is_flagged
        and public.can_view_user_content(p.user_id)
    )
  );

-- community_post_comments (20260921_community_post_comments_MAIN_DB.sql).
drop policy if exists "community_post_comments_read" on public.community_post_comments;
create policy "community_post_comments_read" on public.community_post_comments
  for select using (
    not is_flagged
    and exists (
      select 1 from public.community_posts p
      where p.id = community_post_comments.post_id
        and not p.is_flagged
        and public.can_view_user_content(p.user_id)
    )
  );

-- NOTE on cost: can_view_user_content() runs once per row under RLS, and the
-- likes/comments policies each do an extra correlated lookup into
-- community_posts on top of that. Fine at today's row counts. If the global
-- feed query plan gets expensive once accounts start going private, the fix
-- is a materialized "visible post ids for viewer X" set computed once per
-- request rather than a per-row function -- not needed yet, flagging it here
-- so it isn't a surprise.

-- ============================================================================
-- 6. RPCs -- follow / unfollow / accept / reject / remove-follower / block
-- ============================================================================

create or replace function public.follow_user(p_follower_id uuid, p_followee_id uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
declare
  v_private boolean;
  v_status  text;
begin
  perform public.assert_self(p_follower_id);

  if p_follower_id = p_followee_id then
    raise exception 'cannot_follow_self';
  end if;

  if public.is_blocked_either_way(p_follower_id, p_followee_id) then
    raise exception 'blocked';
  end if;

  select is_private into v_private from public.profiles where id = p_followee_id;
  if not found then
    raise exception 'followee_not_found';
  end if;

  v_status := case when coalesce(v_private, false) then 'pending' else 'accepted' end;

  insert into public.follows (follower_id, followee_id, status)
  values (p_follower_id, p_followee_id, v_status)
  on conflict (follower_id, followee_id) do nothing;

  select status into v_status
    from public.follows
    where follower_id = p_follower_id and followee_id = p_followee_id;

  return v_status; -- 'pending' or 'accepted', for the client to render the right button state
end;
$$;
revoke execute on function public.follow_user(uuid, uuid) from public, anon;
grant execute on function public.follow_user(uuid, uuid) to authenticated;

create or replace function public.unfollow_user(p_follower_id uuid, p_followee_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
begin
  perform public.assert_self(p_follower_id);
  delete from public.follows
    where follower_id = p_follower_id and followee_id = p_followee_id;
end;
$$;
revoke execute on function public.unfollow_user(uuid, uuid) from public, anon;
grant execute on function public.unfollow_user(uuid, uuid) to authenticated;

-- The followee approves a pending request. Acting party is the followee, so
-- assert_self guards p_followee_id, not p_follower_id.
create or replace function public.accept_follow_request(p_followee_id uuid, p_follower_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
begin
  perform public.assert_self(p_followee_id);
  update public.follows
    set status = 'accepted', responded_at = now()
    where follower_id = p_follower_id and followee_id = p_followee_id and status = 'pending';
end;
$$;
revoke execute on function public.accept_follow_request(uuid, uuid) from public, anon;
grant execute on function public.accept_follow_request(uuid, uuid) to authenticated;

create or replace function public.reject_follow_request(p_followee_id uuid, p_follower_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
begin
  perform public.assert_self(p_followee_id);
  delete from public.follows
    where follower_id = p_follower_id and followee_id = p_followee_id and status = 'pending';
end;
$$;
revoke execute on function public.reject_follow_request(uuid, uuid) from public, anon;
grant execute on function public.reject_follow_request(uuid, uuid) to authenticated;

-- The followee removes an existing (accepted) follower -- same shape as
-- reject, just not restricted to status = 'pending'.
create or replace function public.remove_follower(p_followee_id uuid, p_follower_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
begin
  perform public.assert_self(p_followee_id);
  delete from public.follows
    where follower_id = p_follower_id and followee_id = p_followee_id;
end;
$$;
revoke execute on function public.remove_follower(uuid, uuid) from public, anon;
grant execute on function public.remove_follower(uuid, uuid) to authenticated;

create or replace function public.block_user(p_blocker_id uuid, p_blocked_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
begin
  perform public.assert_self(p_blocker_id);

  if p_blocker_id = p_blocked_id then
    raise exception 'cannot_block_self';
  end if;

  insert into public.blocks (blocker_id, blocked_id)
  values (p_blocker_id, p_blocked_id)
  on conflict do nothing;

  -- A block severs any existing follow relationship in either direction.
  delete from public.follows
    where (follower_id = p_blocker_id and followee_id = p_blocked_id)
       or (follower_id = p_blocked_id and followee_id = p_blocker_id);
end;
$$;
revoke execute on function public.block_user(uuid, uuid) from public, anon;
grant execute on function public.block_user(uuid, uuid) to authenticated;

create or replace function public.unblock_user(p_blocker_id uuid, p_blocked_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_catalog
as $$
begin
  perform public.assert_self(p_blocker_id);
  delete from public.blocks
    where blocker_id = p_blocker_id and blocked_id = p_blocked_id;
end;
$$;
revoke execute on function public.unblock_user(uuid, uuid) from public, anon;
grant execute on function public.unblock_user(uuid, uuid) to authenticated;

-- Read-only: follower/following counts for a profile header. Counts stay
-- visible even on a private account before the viewer is an accepted
-- follower (same as Instagram) -- only the member lists and posts are gated.
create or replace function public.profile_follow_counts(p_user_id uuid)
returns table (follower_count int, following_count int)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select
    (select count(*)::int from public.follows where followee_id = p_user_id and status = 'accepted'),
    (select count(*)::int from public.follows where follower_id = p_user_id and status = 'accepted')
$$;
revoke execute on function public.profile_follow_counts(uuid) from public, anon;
grant execute on function public.profile_follow_counts(uuid) to authenticated, anon;
-- anon kept for the same reason as can_view_user_content: a logged-out map
-- browse still renders a tapped-into public profile's header.

commit;

-- ---------------------------------------------------------------------------
-- VERIFY
--
-- 1. Every new function keeps PUBLIC/anon off except the two intentionally
--    anon-readable ones. Expect exactly can_view_user_content and
--    profile_follow_counts in this list:
--      select p.proname
--      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--      where n.nspname = 'public' and p.prosecdef
--        and has_function_privilege('anon', p.oid, 'EXECUTE')
--        and p.proname in ('follow_user','unfollow_user','accept_follow_request',
--          'reject_follow_request','remove_follower','block_user','unblock_user',
--          'is_blocked_either_way','can_view_user_content','profile_follow_counts');
--
-- 2. Every function taking a caller-supplied user id carries the guard:
--      select proname, prosrc like '%assert_self%' as guarded
--      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--      where n.nspname = 'public' and proname in ('follow_user','unfollow_user',
--        'accept_follow_request','reject_follow_request','remove_follower',
--        'block_user','unblock_user');
--      -- expect guarded = true on all 7.
--
-- 3. Impersonation test:
--      begin;
--      set local role authenticated;
--      set local request.jwt.claims = '{"role":"authenticated","sub":"<user A>"}';
--      select public.follow_user('<user B>'::uuid, '<user C>'::uuid); -- expect 42501
--      rollback;
--
-- 4. Private-account gating, as the follower who is NOT yet accepted:
--      set local request.jwt.claims = '{"role":"authenticated","sub":"<viewer>"}';
--      select * from community_posts where user_id = '<private owner>'; -- expect 0 rows
--
-- 5. Public-account guest read still works with no session at all:
--      reset role;
--      select * from community_posts where user_id = '<public owner>'; -- expect rows, since anon has table SELECT via the pre-existing grant and the policy allows it
--
-- 6. Smoke-test the real app: view a public profile logged out, follow a
--    public account (expect immediate 'accepted'), follow a private one
--    (expect 'pending' and no posts visible yet), accept it from the other
--    side, confirm posts appear, then block and confirm the block also drops
--    the follow and hides posts both directions.
-- ---------------------------------------------------------------------------
