-- MAIN (gzzvhmmywaaxljpmoacm). Run in the SQL editor, after
-- 20261017_post_mentions_MAIN.sql (which added the 'mention' type).
--
-- @mentions in a comment notify the people mentioned, by the same rules as
-- caption mentions (notify_mention): only someone who can read the post the
-- comment is on (not flagged, not blocked with the commenter or the post's
-- owner, the owner's private account followed, the post's visibility), at
-- most 10 names, once per comment. The post's owner is skipped: the comment
-- already notifies them ('comment' from notify_engagement).
--
-- Columns checked live on 2026-10-17: community_post_comments(id, post_id,
-- user_id, body, created_at, is_flagged); notifications.comment_id exists
-- (FK to community_post_comments, ON DELETE CASCADE).

CREATE OR REPLACE FUNCTION public.notify_comment_mention()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
declare
  v_post record;
  v_private boolean;
  v_name text;
  v_target uuid;
  v_follows boolean;
  v_id uuid;
begin
  if coalesce(new.is_flagged, false) or new.body is null or position('@' in new.body) = 0 then
    return new;
  end if;
  select id, user_id, visibility, is_flagged into v_post
    from public.community_posts where id = new.post_id;
  if v_post.id is null or v_post.is_flagged or coalesce(v_post.visibility, 'public') = 'private' then
    return new;
  end if;
  select is_private into v_private from public.profiles where id = v_post.user_id;

  for v_name in
    select distinct lower(m[1])
      from regexp_matches(new.body, '@([A-Za-z0-9_]{3,20})', 'g') as m
     limit 10
  loop
    select id into v_target from public.profiles where lower(username) = v_name;
    continue when v_target is null or v_target = new.user_id or v_target = v_post.user_id;
    continue when public._is_blocked_between(new.user_id, v_target)
               or public._is_blocked_between(v_post.user_id, v_target);

    select exists (select 1 from public.follows
                    where follower_id = v_target and followee_id = v_post.user_id
                      and status = 'accepted') into v_follows;
    continue when coalesce(v_post.visibility, 'public') = 'friends' and not v_follows;
    continue when coalesce(v_private, false) and not v_follows;

    insert into public.notifications (user_id, actor_id, type, post_id, comment_id)
    values (v_target, new.user_id, 'mention', new.post_id, new.id)
    returning id into v_id;
    perform public._push_notification(v_id);
  end loop;

  return new;
end;
$function$;

-- Only the trigger calls it. Revoke from BOTH PUBLIC and anon (CLAUDE.md).
REVOKE EXECUTE ON FUNCTION public.notify_comment_mention() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS community_post_comments_notify_mention ON public.community_post_comments;
CREATE TRIGGER community_post_comments_notify_mention
    AFTER INSERT ON public.community_post_comments
    FOR EACH ROW EXECUTE FUNCTION public.notify_comment_mention();
