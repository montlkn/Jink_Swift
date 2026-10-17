-- MAIN. Someone comments on a spot you also commented on: you get a
-- 'comment_thread' notification and push, as on Instagram ("also commented").
-- Written against the live notify_engagement / notify_comment_mention
-- (pg_get_functiondef, 2026-10-17); neither is changed.
-- Who gets it: earlier commenters (unflagged comments), except the new
-- commenter, the post owner (notify_engagement already sends 'comment') and
-- anyone this comment @mentions (notify_comment_mention fires first, by
-- trigger name order, and its row is skipped here via comment_id). They must
-- still be able to read the post, by the same rules as mentions.
-- One unread 'comment_thread' per person per post: a busy thread pushes once
-- until they open their notifications, not on every comment.
-- Editor-safe form (no SELECT ... INTO, no blank lines), as in 20261017b.
alter table public.notifications drop constraint if exists notifications_type_check;
alter table public.notifications add constraint notifications_type_check check (type = any (array['like', 'comment', 'follow', 'follow_request', 'follow_accepted', 'mention', 'comment_thread']));
create or replace function public.notify_comment_thread() returns trigger language plpgsql security definer set search_path to 'public', 'pg_catalog' as $fn$
declare v_id uuid;
begin
  if coalesce(new.is_flagged, false) then return new; end if;
  for v_id in
    insert into public.notifications (user_id, actor_id, type, post_id, comment_id)
    select distinct c.user_id, new.user_id, 'comment_thread', new.post_id, new.id
    from public.community_post_comments c
    join public.community_posts cp on cp.id = c.post_id
    left join public.profiles own on own.id = cp.user_id
    where c.post_id = new.post_id and c.id <> new.id and not coalesce(c.is_flagged, false)
      and c.user_id <> new.user_id and c.user_id <> cp.user_id
      and not cp.is_flagged and coalesce(cp.visibility, 'public') <> 'private'
      and not public._is_blocked_between(new.user_id, c.user_id)
      and not public._is_blocked_between(cp.user_id, c.user_id)
      and ((coalesce(cp.visibility, 'public') = 'public' and not coalesce(own.is_private, false))
           or exists (select 1 from public.follows f where f.follower_id = c.user_id and f.followee_id = cp.user_id and f.status = 'accepted'))
      and not exists (select 1 from public.notifications n where n.user_id = c.user_id and n.comment_id = new.id)
      and not exists (select 1 from public.notifications n where n.user_id = c.user_id and n.post_id = new.post_id and n.type = 'comment_thread' and n.read_at is null)
    returning id
  loop
    perform public._push_notification(v_id);
  end loop;
  return new;
end $fn$;
revoke execute on function public.notify_comment_thread() from public, anon, authenticated;
drop trigger if exists trg_notify_thread_comment on public.community_post_comments;
create trigger trg_notify_thread_comment after insert on public.community_post_comments for each row execute function public.notify_comment_thread();
