-- post_likers: who liked a post (MAIN, gzzvhmmywaaxljpmoacm).
--
-- Returns nothing for a post the caller can't see (flagged, or a private
-- account they don't follow, or blocked either way), and never lists anyone
-- blocked with the caller. Read-only, no caller-supplied "me" id.
--
-- APPLIED 2026-09-28 as migration `post_likers`. Dry-run first: a guest saw all 3 likers
-- of a public post and 0 once the author's account was made private.

create or replace function public.post_likers(p_post_id uuid)
returns table (user_id uuid, username text, primary_archetype text, is_private boolean, liked_at timestamptz)
language sql
stable
security definer
set search_path = public, pg_catalog
as $$
  select l.user_id, p.username, a.primary_archetype, p.is_private, l.created_at
  from public.community_post_likes l
  join public.community_posts c on c.id = l.post_id
  join public.profiles p on p.id = l.user_id
  left join public.user_aesthetic_profiles a on a.user_id = l.user_id
  where l.post_id = p_post_id
    and not c.is_flagged
    and public.can_view_user_content(c.user_id)
    and not public.is_blocked_with_viewer(l.user_id)
  order by l.created_at desc
  limit 500
$$;

revoke execute on function public.post_likers(uuid) from public, anon;
grant execute on function public.post_likers(uuid) to anon, authenticated;
