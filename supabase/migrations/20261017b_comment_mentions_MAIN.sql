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
-- No `SELECT ... INTO` anywhere, on purpose: the Supabase SQL editor reads it
-- as a table being created, injects "ALTER TABLE <var> ENABLE ROW LEVEL
-- SECURITY" lines into the function body, and the run fails with
-- "unterminated dollar-quoted string". Values are assigned with := instead.
--
-- Columns checked live on 2026-10-17: community_post_comments(id, post_id,
-- user_id, body, created_at, is_flagged); notifications.comment_id exists.

CREATE OR REPLACE FUNCTION public.notify_comment_mention()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
declare
  v_owner uuid;
  v_visibility text;
  v_flagged boolean;
  v_private boolean;
  v_name text;
  v_target uuid;
  v_follows boolean;
  v_id uuid;
begin
  if coalesce(new.is_flagged, false) or new.body is null or position('@' in new.body) = 0 then
    return new;
  end if;

  v_owner      := (select cp.user_id from public.community_posts cp where cp.id = new.post_id);
  v_visibility := (select coalesce(cp.visibility, 'public') from public.community_posts cp where cp.id = new.post_id);
  v_flagged    := (select cp.is_flagged from public.community_posts cp where cp.id = new.post_id);
  if v_owner is null or coalesce(v_flagged, false) or v_visibility = 'private' then
    return new;
  end if;
  v_private := coalesce((select pr.is_private from public.profiles pr where pr.id = v_owner), false);

  for v_name in
    select distinct lower(m[1])
      from regexp_matches(new.body, '@([A-Za-z0-9_]{3,20})', 'g') as m
     limit 10
  loop
    v_target := (select pr.id from public.profiles pr where lower(pr.username) = v_name);
    continue when v_target is null or v_target = new.user_id or v_target = v_owner;
    continue when public._is_blocked_between(new.user_id, v_target)
               or public._is_blocked_between(v_owner, v_target);

    v_follows := exists (select 1 from public.follows f
                          where f.follower_id = v_target and f.followee_id = v_owner
                            and f.status = 'accepted');
    continue when v_visibility = 'friends' and not v_follows;
    continue when v_private and not v_follows;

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
