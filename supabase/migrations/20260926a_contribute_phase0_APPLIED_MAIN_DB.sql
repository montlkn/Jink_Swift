-- Phase 0 (contribute plan): close forgeable-trust holes on MAIN.
-- Applied by hand via mcp__supabase-main__execute_sql, saved here per repo convention.

-- 1. Posts INSERT grant: was every column (incl. like_count, is_flagged, flag_reason,
--    created_at). Narrow to only what the client should set. Defaults for like_count (0)
--    and is_flagged (false) already exist, so a client insert omitting them still works.
revoke insert on public.community_posts from authenticated;
grant insert (
  id, user_id, image_url, caption, latitude, longitude, building_bbl,
  place_name, link_url, starts_at, starts_at_has_time, ends_at, lineup
) on public.community_posts to authenticated;

-- 2. is_trusted_lore_author: was total_xp >= 500 (forgeable via award_xp in 3 days).
--    New rule: real account age + real scanning breadth, not a client-writable counter.
--    Interim signal — Phase 4 replaces user_aesthetic_events with server-verified scans.
create or replace function public.is_trusted_lore_author(p_user_id uuid)
returns boolean
language sql
stable security definer
set search_path = public, pg_temp
as $function$
  select exists (
    select 1
    from public.profiles p
    join auth.users u on u.id = p.id
    where p.id = p_user_id
      and u.created_at < now() - interval '7 days'
      and coalesce(u.is_anonymous, false) = false
      and (
        select count(distinct building_bbl)
        from public.user_aesthetic_events e
        where e.user_id = p.id and e.event_type = 'building_scan'
      ) >= 5
      and (
        select count(distinct date_trunc('day', e.created_at))
        from public.user_aesthetic_events e
        where e.user_id = p.id and e.event_type = 'building_scan'
      ) >= 3
      and not exists (
        select 1 from public.community_posts cp
        where cp.user_id = p.id and cp.is_flagged and cp.created_at > now() - interval '30 days'
      )
      and not exists (
        select 1 from public.lore_submissions ls
        where ls.user_id = p.id and ls.moderation_status = 'rejected'
          and ls.created_at > now() - interval '30 days'
      )
  );
$function$;

revoke execute on function public.is_trusted_lore_author(uuid) from public, anon;
grant execute on function public.is_trusted_lore_author(uuid) to authenticated;
