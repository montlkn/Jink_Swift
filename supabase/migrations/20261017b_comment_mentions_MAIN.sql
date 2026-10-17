-- MAIN. Run after 20261017_post_mentions_MAIN.sql. @mentions in comments
-- notify people who can read the post (same rules as caption mentions); the
-- post owner is skipped (the comment already notifies them). Kept to one
-- query with no SELECT ... INTO and no blank lines: the Supabase editor
-- mangled longer versions (injected RLS lines, truncated the body).
create or replace function public.notify_comment_mention() returns trigger language plpgsql security definer set search_path to 'public', 'pg_catalog' as $fn$
declare v_id uuid;
begin
  if coalesce(new.is_flagged, false) or position('@' in coalesce(new.body, '')) = 0 then return new; end if;
  for v_id in
    insert into public.notifications (user_id, actor_id, type, post_id, comment_id)
    select distinct pr.id, new.user_id, 'mention', new.post_id, new.id
    from public.community_posts cp
    join lateral (select lower(m[1]) as name from regexp_matches(new.body, '@([A-Za-z0-9_]{3,20})', 'g') m limit 10) n on true
    join public.profiles pr on lower(pr.username) = n.name
    left join public.profiles own on own.id = cp.user_id
    where cp.id = new.post_id and not cp.is_flagged and coalesce(cp.visibility, 'public') <> 'private'
      and pr.id <> new.user_id and pr.id <> cp.user_id
      and not public._is_blocked_between(new.user_id, pr.id)
      and not public._is_blocked_between(cp.user_id, pr.id)
      and ((coalesce(cp.visibility, 'public') = 'public' and not coalesce(own.is_private, false))
           or exists (select 1 from public.follows f where f.follower_id = pr.id and f.followee_id = cp.user_id and f.status = 'accepted'))
    returning id
  loop
    perform public._push_notification(v_id);
  end loop;
  return new;
end $fn$;
revoke execute on function public.notify_comment_mention() from public, anon, authenticated;
drop trigger if exists community_post_comments_notify_mention on public.community_post_comments;
create trigger community_post_comments_notify_mention after insert on public.community_post_comments for each row execute function public.notify_comment_mention();
