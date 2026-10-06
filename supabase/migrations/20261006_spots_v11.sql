-- Spots v1.1 (redesign/v1). Run on MAIN (gzzvhmmywaaxljpmoacm) BEFORE testers
-- get a build that sends p_tag / p_visibility. Non-tester builds never send
-- them, so the order only matters for testers.
--
-- submit_post below was rebuilt from the LIVE body (pg_get_functiondef,
-- 2026-10-06), not from an older migration file. It stays SECURITY DEFINER and
-- reads auth.uid() itself, so it takes no caller-supplied user id and needs
-- no assert_self.

begin;

-- 1. Columns. Existing rows become public, which is what they are today.
alter table public.community_posts
  add column if not exists tag text,
  add column if not exists visibility text not null default 'public';

alter table public.community_posts
  drop constraint if exists community_posts_tag_check,
  add constraint community_posts_tag_check check (
    tag is null or tag in ('smoke_spot','rooftop','view','quiet','sunset','date','haunted','event')
  ),
  drop constraint if exists community_posts_visibility_check,
  add constraint community_posts_visibility_check check (
    visibility in ('private','friends','public')
  );

-- 2. Read policy: private is the author only; friends is the author plus
-- accounts that follow them (accepted). Flagging and blocking rules unchanged.
drop policy if exists community_posts_read on public.community_posts;
create policy community_posts_read on public.community_posts
  for select
  using (
    (not is_flagged)
    and can_view_user_content(user_id)
    and (
      visibility = 'public'
      or user_id = auth.uid()
      or (
        visibility = 'friends'
        and exists (
          select 1 from public.follows f
          where f.follower_id = auth.uid()
            and f.followee_id = community_posts.user_id
            and f.status = 'accepted'
        )
      )
    )
  );

-- 3. submit_post with the two new parameters, both defaulted so builds that
-- don't send them keep working. Dropped and recreated (not overloaded) so
-- PostgREST never sees two candidates.
drop function if exists public.submit_post(text, text, double precision, double precision, text, text, text, timestamp with time zone, boolean, timestamp with time zone, text[]);

create function public.submit_post(
  p_image_url text, p_caption text, p_lat double precision, p_lng double precision,
  p_building_bin text, p_place_name text, p_link_url text,
  p_starts_at timestamp with time zone, p_starts_at_has_time boolean,
  p_ends_at timestamp with time zone, p_lineup text[],
  p_tag text default null, p_visibility text default 'public'
)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_uid uuid := auth.uid();
  v_existing uuid;
  v_count int;
  v_id uuid;
begin
  if v_uid is null or coalesce((auth.jwt()->>'is_anonymous')::boolean, false) then
    raise exception 'not_authenticated';
  end if;

  if p_building_bin is not null then
    select id into v_existing from community_posts
      where user_id = v_uid and building_bin = p_building_bin
        and created_at > now() - interval '10 minutes'
      order by created_at desc limit 1;
    if v_existing is not null then return v_existing; end if;
  end if;

  select count(*) into v_count from community_posts
    where user_id = v_uid and created_at > now() - interval '10 seconds';
  if v_count >= 5 then raise exception 'rate_limited'; end if;

  insert into community_posts (
    user_id, image_url, caption, latitude, longitude, building_bin,
    place_name, link_url, starts_at, starts_at_has_time, ends_at, lineup,
    tag, visibility
  ) values (
    v_uid, p_image_url, p_caption, p_lat, p_lng, p_building_bin,
    p_place_name, p_link_url, p_starts_at, p_starts_at_has_time, p_ends_at, p_lineup,
    p_tag, coalesce(p_visibility, 'public')
  ) returning id into v_id;

  perform public._award_contribution_xp(v_uid, 10, 'contribution_post', v_id::text);
  return v_id;
end;
$function$;

-- Same grants as the live function had: authenticated only. Revoke from BOTH
-- PUBLIC and anon (either alone still grants).
revoke execute on function public.submit_post(text, text, double precision, double precision, text, text, text, timestamp with time zone, boolean, timestamp with time zone, text[], text, text) from public, anon;
grant execute on function public.submit_post(text, text, double precision, double precision, text, text, text, timestamp with time zone, boolean, timestamp with time zone, text[], text, text) to authenticated;

commit;

-- Tell PostgREST about the new submit_post signature right away.
notify pgrst, 'reload schema';
