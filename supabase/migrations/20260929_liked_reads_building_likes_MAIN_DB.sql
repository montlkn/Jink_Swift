-- MAIN (gzzvhmmywaaxljpmoacm): split Liked from Wishlist.
--
-- Liked = the building LIKE (thumbs up), stored in user_building_likes.
-- Wishlist = WANT, stored in user_wishlist. Until now the Passport "Liked"
-- tile and the profile Liked tab both read user_wishlist.
--
-- 1. user_building_likes gets building_bin. The app looks buildings up by
--    BIN; likes were keyed only by BBL (or by BIN when a building had no
--    BBL). New likes write both. Old rows whose key is 7 digits already
--    ARE a BIN and are filled here; 10-digit BBL rows are filled by the app
--    the next time their owner opens that building.
-- 2. profile_liked reads user_building_likes. Return type gains
--    building_bin and building_bbl, so it is dropped and recreated;
--    ref_id stays first-class (bin when known, else bbl) for older builds.
-- 3. profile_summary.liked_count counts building likes. Rebuilt from the
--    LIVE body (pg_get_functiondef 2026-09-29); only that one subquery
--    changes.
--
-- Security: both functions keep SECURITY DEFINER + the
-- can_view_user_content(p_owner) gate, so private accounts and blocks hide
-- likes exactly as they hid saves. RLS on user_building_likes is unchanged
-- ("Users manage own likes": auth.uid() = user_id for ALL, plus the
-- restrictive no_anon_* policies). Grants re-stated because the event
-- trigger revokes PUBLIC/anon on create.

begin;

-- 1. BIN on likes ---------------------------------------------------------------
alter table public.user_building_likes
  add column if not exists building_bin text;

alter table public.user_building_likes
  drop constraint if exists user_building_likes_bin_format;
alter table public.user_building_likes
  add constraint user_building_likes_bin_format
  check (building_bin is null or length(building_bin) between 1 and 32);

update public.user_building_likes
set building_bin = building_bbl
where building_bin is null and building_bbl ~ '^[0-9]{7}$';

-- 2. profile_liked ----------------------------------------------------------------
drop function if exists public.profile_liked(uuid);

create function public.profile_liked(p_owner uuid)
 returns table(kind text, ref_id text, title text, address text, lat double precision, lng double precision,
               created_at timestamp with time zone, building_bin text, building_bbl text)
 language sql
 stable security definer
 set search_path to 'public', 'pg_catalog'
as $function$
  select 'building'::text,
         coalesce(l.building_bin, l.building_bbl),
         null::text, null::text, null::double precision, null::double precision,
         l.liked_at,
         l.building_bin,
         l.building_bbl
  from public.user_building_likes l
  where l.user_id = p_owner and public.can_view_user_content(p_owner)
  order by l.liked_at desc
  limit 500
$function$;

revoke execute on function public.profile_liked(uuid) from public;
grant execute on function public.profile_liked(uuid) to anon, authenticated;

-- 3. profile_summary: liked_count from building likes -------------------------------
CREATE OR REPLACE FUNCTION public.profile_summary(p_owner uuid)
 RETURNS TABLE(user_id uuid, username text, total_xp integer, level integer, level_title text, level_tier text, streak integer, is_private boolean, follower_count integer, following_count integer, relationship text, follows_you boolean, you_blocked boolean, can_view boolean, post_count integer, stamp_count integer, liked_count integer, list_count integer, contribution_count integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
#variable_conflict use_column
declare v_viewer uuid := auth.uid(); v_can boolean; v_you_blocked boolean := false;
begin
  if v_viewer is not null and v_viewer <> p_owner then
    if exists (select 1 from public.blocks b where b.blocker_id = p_owner and b.blocked_id = v_viewer) then return; end if;
    v_you_blocked := exists (select 1 from public.blocks b where b.blocker_id = v_viewer and b.blocked_id = p_owner);
  end if;
  v_can := public.can_view_user_content(p_owner);
  return query select p.id, p.username, coalesce(p.total_xp, 0), coalesce(p.level, 1), p.level_title, p.level_tier, coalesce(p.daily_streak_count, 0), p.is_private,
    (select count(*)::int from public.follows f where f.followee_id = p.id and f.status = 'accepted'),
    (select count(*)::int from public.follows f where f.follower_id = p.id and f.status = 'accepted'),
    case when v_viewer = p.id then 'self' else coalesce((select case f.status when 'pending' then 'requested' else 'following' end from public.follows f where f.follower_id = v_viewer and f.followee_id = p.id), 'none') end,
    coalesce(v_viewer is not null and exists (select 1 from public.follows f where f.follower_id = p.id and f.followee_id = v_viewer and f.status = 'accepted'), false),
    v_you_blocked, v_can,
    case when v_can then (select count(*)::int from public.community_posts c where c.user_id = p.id and not c.is_flagged) end,
    case when v_can then (select count(*)::int from public.user_stamps s where s.user_id = p.id) end,
    case when v_can then (select count(*)::int from public.user_building_likes l where l.user_id = p.id) end,
    case when v_can then (select count(*)::int from public.user_lists l where l.user_id = p.id and l.is_public and l.hidden_at is null) end,
    case when v_can then ((select count(*) from public.community_contributions cc where cc.user_id = p.id and cc.hidden_at is null) + (select count(*) from public.lore_submissions ls where ls.user_id = p.id and ls.moderation_status = 'published'))::int end
  from public.profiles p where p.id = p_owner;
end; $function$;

commit;
