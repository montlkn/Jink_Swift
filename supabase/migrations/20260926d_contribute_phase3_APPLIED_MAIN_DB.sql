-- Phase 3 (contribute plan): server-owned submit, tiers, rate limits, XP.
-- After this, the client can no longer insert into community_posts,
-- lore_submissions or lore_events, or choose its own XP for a contribution.

create extension if not exists pg_trgm;

-- Not granted to anyone. Every XP award for a contribution goes through
-- here so a single 150/day cap applies across posts, lore, and likes —
-- award_xp's per-call cap doesn't stop a client from calling it 12 times.
create or replace function public._award_contribution_xp(p_user uuid, p_amount int, p_reason text, p_source_id text default null)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_today numeric;
begin
  if p_amount = 0 then return; end if;
  select coalesce(sum(amount), 0) into v_today from xp_transactions
    where user_id = p_user and reason like 'contribution_%' and amount > 0
      and created_at >= date_trunc('day', now());
  if p_amount > 0 and v_today + p_amount > 150 then return; end if;
  insert into xp_transactions (user_id, amount, reason, source_type, source_id, event_uuid)
  values (p_user, p_amount, p_reason, p_reason, p_source_id, gen_random_uuid());
  update profiles set total_xp = coalesce(total_xp, 0) + p_amount where id = p_user;
end;
$function$;
revoke execute on function public._award_contribution_xp(uuid,int,text,text) from public, anon, authenticated;

-- Not exposed to clients (revoked from authenticated too) — only called from
-- inside other SECURITY DEFINER functions here, which run as this function's
-- owner regardless of the caller's own grants.
create or replace function public.contributor_tier(p_user uuid)
returns int
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $function$
declare
  v_created timestamptz;
  v_anon boolean;
  v_buildings int;
  v_days int;
  v_hidden_recent boolean;
  v_published_lore int;
  v_hidden_lore boolean;
begin
  select u.created_at, coalesce(u.is_anonymous, false)
    into v_created, v_anon
    from auth.users u where u.id = p_user;

  if v_created is null or v_created > now() - interval '7 days' or v_anon then
    return 0;
  end if;

  select exists (
    select 1 from community_posts where user_id = p_user and is_flagged
      and created_at > now() - interval '7 days'
    union all
    select 1 from lore_submissions where user_id = p_user and moderation_status = 'rejected'
      and created_at > now() - interval '7 days'
  ) into v_hidden_recent;
  if v_hidden_recent then return 0; end if;

  select count(distinct building_bbl), count(distinct date_trunc('day', created_at))
    into v_buildings, v_days
    from user_aesthetic_events where user_id = p_user and event_type = 'building_scan';

  select count(*) into v_published_lore from lore_submissions
    where user_id = p_user and moderation_status = 'published';
  select exists (
    select 1 from lore_submissions where user_id = p_user and moderation_status = 'rejected'
  ) into v_hidden_lore;

  if (coalesce(v_buildings, 0) >= 30) or (v_published_lore >= 5 and not v_hidden_lore) then
    return 2;
  end if;
  if coalesce(v_buildings, 0) >= 3 and coalesce(v_days, 0) >= 3 then
    return 1;
  end if;
  return 0;
end;
$function$;
revoke execute on function public.contributor_tier(uuid) from public, anon, authenticated;

-- Interim signal replaced by verified_scans in Phase 4. No longer reads XP
-- (Phase 0) — now just contributor_tier(...) >= 2.
create or replace function public.is_trusted_lore_author(p_user_id uuid)
returns boolean
language sql
stable security definer
set search_path = public, pg_temp
as $function$
  select public.contributor_tier(p_user_id) >= 2;
$function$;
revoke execute on function public.is_trusted_lore_author(uuid) from public, anon;
grant execute on function public.is_trusted_lore_author(uuid) to authenticated;

-- Direct client inserts end here. Anonymous is rejected explicitly even
-- though the table-level revoke below would already stop it — the plan's
-- rule is every write RPC checks this itself, not just relies on grants.
create or replace function public.submit_post(
  p_image_url text, p_caption text, p_lat float8, p_lng float8,
  p_building_bin text, p_place_name text, p_link_url text,
  p_starts_at timestamptz, p_starts_at_has_time bool, p_ends_at timestamptz, p_lineup text[]
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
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

  -- Bot-loop guard only — no daily wall. Posting a lot in one walk is the
  -- point; a script posting faster than a human can physically tap isn't.
  select count(*) into v_count from community_posts
    where user_id = v_uid and created_at > now() - interval '10 seconds';
  if v_count >= 5 then raise exception 'rate_limited'; end if;

  insert into community_posts (
    user_id, image_url, caption, latitude, longitude, building_bin,
    place_name, link_url, starts_at, starts_at_has_time, ends_at, lineup
  ) values (
    v_uid, p_image_url, p_caption, p_lat, p_lng, p_building_bin,
    p_place_name, p_link_url, p_starts_at, p_starts_at_has_time, p_ends_at, p_lineup
  ) returning id into v_id;

  perform public._award_contribution_xp(v_uid, 10, 'contribution_post', v_id::text);
  return v_id;
end;
$function$;
revoke execute on function public.submit_post(text,text,float8,float8,text,text,text,timestamptz,bool,timestamptz,text[]) from public, anon;
grant execute on function public.submit_post(text,text,float8,float8,text,text,text,timestamptz,bool,timestamptz,text[]) to authenticated;

-- p_title/p_year: not in the original plan signature, added so the dedupe
-- check has something to compare against. Both optional — a submission
-- without them just skips dedupe rather than failing.
create or replace function public.submit_lore(
  p_bin text, p_lat float8, p_lng float8, p_raw_lead text, p_formatted text,
  p_sources jsonb, p_category text, p_quality_score int, p_verifier jsonb,
  p_title text default null, p_year int default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_uid uuid := auth.uid();
  v_count int;
  v_tier int;
  v_match_id uuid;
  v_submission_id uuid;
  v_event_id uuid;
  v_status text;
  v_supported boolean;
begin
  if v_uid is null or coalesce((auth.jwt()->>'is_anonymous')::boolean, false) then
    raise exception 'not_authenticated';
  end if;

  if p_sources is null
     or (jsonb_array_length(p_sources) < 1 and not (p_sources @> '[{"kind":"firsthand"}]'::jsonb)) then
    raise exception 'sources_required';
  end if;

  -- Bot-loop guard only — no daily wall.
  select count(*) into v_count from lore_submissions
    where user_id = v_uid and created_at > now() - interval '10 seconds';
  if v_count >= 5 then raise exception 'rate_limited'; end if;

  v_tier := public.contributor_tier(v_uid);

  if p_title is not null then
    -- Planar approximation, not great-circle — fine at NYC's latitude and
    -- avoids depending on PostGIS/earthdistance for a 75m dedupe radius.
    select id into v_match_id from lore_events
      where similarity(title, p_title) > 0.5
        and sqrt(power((lat - p_lat) * 111320, 2) + power((lng - p_lng) * 85000, 2)) < 75
        and (p_year is null or year is null or abs(year - p_year) <= 3)
      limit 1;
  end if;

  if v_match_id is not null then
    return jsonb_build_object('status', 'duplicate', 'match_id', v_match_id);
  end if;

  v_supported := (p_verifier->>'supported')::boolean;

  insert into lore_submissions (
    user_id, bin, lat, lng, raw_lead, formatted_narrative, sources, category,
    quality_score, moderation_status, verifier_supported, verifier_confidence,
    verifier_note, verifier_unsupported
  ) values (
    v_uid, p_bin, p_lat, p_lng, p_raw_lead, p_formatted, p_sources, p_category,
    p_quality_score, 'pending', v_supported,
    (p_verifier->>'confidence')::int, p_verifier->>'note', p_verifier->'unsupported'
  ) returning id into v_submission_id;

  -- The verifier result is advisory only: it can promote a tier-2 user
  -- straight to published, but it can never promote a tier-0/1 user — that
  -- gate is v_tier, not p_verifier.
  if v_tier >= 2 and v_supported is true then
    insert into lore_events (title, summary, category, lat, lng, year, source, status, contributed_by, submission_id)
    values (coalesce(p_title, left(p_formatted, 80)), p_formatted, p_category, p_lat, p_lng, p_year, 'community', 'extant', v_uid, v_submission_id)
    returning id into v_event_id;

    update lore_submissions set moderation_status = 'published', published_event_id = v_event_id
      where id = v_submission_id;
    perform public._award_contribution_xp(v_uid, 50, 'contribution_lore', v_submission_id::text);
    v_status := 'published';
  else
    v_status := 'pending';
  end if;

  return jsonb_build_object('status', v_status, 'submission_id', v_submission_id, 'event_id', v_event_id);
end;
$function$;
revoke execute on function public.submit_lore(text,float8,float8,text,text,jsonb,text,int,jsonb,text,int) from public, anon;
grant execute on function public.submit_lore(text,float8,float8,text,text,jsonb,text,int,jsonb,text,int) to authenticated;

-- Likes: +2 XP to the post's author per like (never for liking your own
-- post). No per-post cap — the shared 150/day contribution pool is the only
-- ceiling. Unlike reverses it unconditionally.
create or replace function public.toggle_post_like(p_post_id uuid, p_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  already_liked boolean;
  v_author uuid;
begin
  perform public.assert_self(p_user_id);
  select user_id into v_author from community_posts where id = p_post_id;
  select exists (select 1 from community_post_likes where post_id = p_post_id and user_id = p_user_id) into already_liked;

  if already_liked then
    delete from community_post_likes where post_id = p_post_id and user_id = p_user_id;
    update community_posts set like_count = greatest(like_count - 1, 0) where id = p_post_id;
    if v_author is not null and v_author <> p_user_id then
      perform public._award_contribution_xp(v_author, -2, 'contribution_like', p_post_id::text);
    end if;
    return false;
  else
    insert into community_post_likes (post_id, user_id) values (p_post_id, p_user_id);
    update community_posts set like_count = like_count + 1 where id = p_post_id;
    if v_author is not null and v_author <> p_user_id then
      perform public._award_contribution_xp(v_author, 2, 'contribution_like', p_post_id::text);
    end if;
    return true;
  end if;
end;
$function$;

-- Direct writes end here.
revoke insert on public.community_posts from authenticated;
revoke insert on public.lore_submissions from authenticated;
revoke insert on public.lore_events from authenticated;
drop policy if exists lore_events_insert_contribution on public.lore_events;
