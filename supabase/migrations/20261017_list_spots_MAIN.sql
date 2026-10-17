-- MAIN (gzzvhmmywaaxljpmoacm). Run in the SQL editor.
--
-- Spots on lists. The app stores a spot as a user_list_venues row whose
-- venue_id is 'spot:<community_posts.id>' (StoredVenue(spot:) in Swift), so no
-- new table is needed. What does need changing is profile_list_items, which
-- serves other people's public lists: it is SECURITY DEFINER, so it bypasses
-- the community_posts_read policy, and without this a friends-only or
-- only-me spot on a public list would show its photo and place to anyone.
--
-- Now a spot row shows only if the viewer could read the post itself, by the
-- same rules as community_posts_read, checked at read time. A spot made
-- private or deleted after it was listed drops off. It is returned as
-- item_type 'spot' with the post id, and the post's current photo and place.
--
-- Built from the LIVE body (pg_get_functiondef, 2026-10-17), per CLAUDE.md.
-- Only the venue branch changed. CREATE OR REPLACE keeps existing grants.

CREATE OR REPLACE FUNCTION public.profile_list_items(p_list_id uuid)
 RETURNS TABLE(item_type text, ref_id text, title text, subtitle text, summary text, lat double precision, lng double precision, image_url text, descriptors text[], comment text, item_position integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
  with visible as (select l.id from public.user_lists l where l.id = p_list_id and l.is_public and l.hidden_at is null and public.can_view_user_content(l.user_id))
  select 'building', b.bin, b.name, b.address, null::text, b.latitude, b.longitude, null::text, null::text[], null::text, b.position from public.user_list_buildings b join visible on visible.id = b.list_id
  union all
  select 'lore', r.lore_event_id, r.title, r.address, r.summary, r.lat, r.lng, r.image_url, null::text[], null::text, r.position from public.user_list_lore r join visible on visible.id = r.list_id
  union all
  select case when v.venue_id like 'spot:%' then 'spot' else 'venue' end,
         case when v.venue_id like 'spot:%' then substr(v.venue_id, 6) else v.venue_id end,
         v.name, v.category, null::text,
         coalesce(cp.latitude, v.lat), coalesce(cp.longitude, v.lng), coalesce(cp.image_url, v.photo_url),
         v.descriptors, v.comment, v.position
    from public.user_list_venues v
    join visible on visible.id = v.list_id
    left join public.community_posts cp
      on v.venue_id like 'spot:%' and cp.id::text = substr(v.venue_id, 6)
   where v.venue_id not like 'spot:%'
      or (cp.id is not null
          and not cp.is_flagged
          and public.can_view_user_content(cp.user_id)
          and (coalesce(cp.visibility, 'public') = 'public'
               or cp.user_id = auth.uid()
               or (cp.visibility = 'friends' and exists (
                     select 1 from public.follows f
                      where f.follower_id = auth.uid() and f.followee_id = cp.user_id
                        and f.status = 'accepted'))))
  order by 11
$function$;
