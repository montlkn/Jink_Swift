-- MAIN. Edit your own comments. Until now no UPDATE policy allowed it (only
-- the restrictive no_anon_update), and the UPDATE grant covered every column.
-- After this: only the author, only the text (not post_id, user_id,
-- is_flagged or created_at), still 1-500 chars (existing check), stamped
-- edited_at, and @names newly added by an edit notify (names already
-- notified for that comment are not notified again).
-- Kept short with no SELECT ... INTO: the dashboard editor mangles those.
drop policy if exists community_post_comments_update_own on public.community_post_comments;
create policy community_post_comments_update_own on public.community_post_comments for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
revoke update on public.community_post_comments from authenticated, anon;
grant update (body) on public.community_post_comments to authenticated;
alter table public.community_post_comments add column if not exists edited_at timestamptz;
create or replace function public.mark_comment_edited() returns trigger language plpgsql set search_path to 'public', 'pg_catalog' as $fn$
begin
  if new.body is distinct from old.body then new.edited_at := now(); end if;
  return new;
end $fn$;
revoke execute on function public.mark_comment_edited() from public, anon, authenticated;
drop trigger if exists community_post_comments_mark_edited on public.community_post_comments;
create trigger community_post_comments_mark_edited before update of body on public.community_post_comments for each row execute function public.mark_comment_edited();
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
      and not exists (select 1 from public.notifications x where x.comment_id = new.id and x.user_id = pr.id and x.type = 'mention')
    returning id
  loop
    perform public._push_notification(v_id);
  end loop;
  return new;
end $fn$;
revoke execute on function public.notify_comment_mention() from public, anon, authenticated;
drop trigger if exists community_post_comments_notify_mention on public.community_post_comments;
create trigger community_post_comments_notify_mention after insert or update of body on public.community_post_comments for each row execute function public.notify_comment_mention();
