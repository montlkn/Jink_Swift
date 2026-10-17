-- MAIN (gzzvhmmywaaxljpmoacm). Run in the SQL editor.
--
-- @mentions in a spot's caption notify the people mentioned.
--
-- Written against the LIVE definitions (pg_get_functiondef, 2026-10-17) of
-- notify_engagement, _push_notification, _is_blocked_between and the
-- community_posts_read policy, per CLAUDE.md. Nothing here rebuilds them.
--
-- A mention only notifies someone who can actually read the post, by the same
-- rules as community_posts_read: not flagged, not blocked either way, the
-- owner's private account followed, and the post's visibility ('private'
-- notifies nobody, 'friends' only accepted followers). Otherwise a mention
-- would leak a post to someone it was hidden from.
--
-- Fires on insert and when the caption or visibility changes; a person is
-- notified once per post, so editing a caption only notifies new names.

-- 1. The new type.
ALTER TABLE public.notifications DROP CONSTRAINT IF EXISTS notifications_type_check;
ALTER TABLE public.notifications ADD CONSTRAINT notifications_type_check
    CHECK (type = ANY (ARRAY['like', 'comment', 'follow', 'follow_request', 'follow_accepted', 'mention']));

-- 2. The trigger function. SECURITY DEFINER because it writes other users'
--    notification rows; it takes no caller-supplied user id (it reads NEW),
--    so assert_self does not apply.
CREATE OR REPLACE FUNCTION public.notify_mention()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
declare
  v_name text;
  v_target uuid;
  v_private boolean;
  v_follows boolean;
  v_id uuid;
begin
  if new.is_flagged or coalesce(new.visibility, 'public') = 'private' or new.caption is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.caption is not distinct from old.caption
     and new.visibility is not distinct from old.visibility then
    return new;
  end if;

  select is_private into v_private from public.profiles where id = new.user_id;

  -- Usernames are ^[a-zA-Z0-9_]{3,20}$ and unique case-insensitively
  -- (profiles_username_lower_uidx). At most 10 names per caption.
  for v_name in
    select distinct lower(m[1])
      from regexp_matches(new.caption, '@([A-Za-z0-9_]{3,20})', 'g') as m
     limit 10
  loop
    select id into v_target from public.profiles where lower(username) = v_name;
    continue when v_target is null or v_target = new.user_id;
    continue when public._is_blocked_between(new.user_id, v_target);

    select exists (select 1 from public.follows
                    where follower_id = v_target and followee_id = new.user_id
                      and status = 'accepted') into v_follows;
    continue when coalesce(new.visibility, 'public') = 'friends' and not v_follows;
    continue when coalesce(v_private, false) and not v_follows;

    continue when exists (select 1 from public.notifications
                           where user_id = v_target and post_id = new.id and type = 'mention');

    insert into public.notifications (user_id, actor_id, type, post_id)
    values (v_target, new.user_id, 'mention', new.id)
    returning id into v_id;
    perform public._push_notification(v_id);
  end loop;

  return new;
end;
$function$;

-- Only the trigger calls it. Revoke from BOTH PUBLIC and anon (CLAUDE.md).
REVOKE EXECUTE ON FUNCTION public.notify_mention() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS community_posts_notify_mention ON public.community_posts;
CREATE TRIGGER community_posts_notify_mention
    AFTER INSERT OR UPDATE OF caption, visibility ON public.community_posts
    FOR EACH ROW EXECUTE FUNCTION public.notify_mention();
