-- Phase 4 (contribute plan): verified scans on MAIN.
-- Written only by the record-scan edge function (service role, bypasses RLS)
-- after it confirms the scan with BUILDINGS. No client INSERT policy exists
-- because none should — this table's whole point is that the client can't
-- write it, unlike user_aesthetic_events.building_scan.

create table if not exists public.verified_scans (
  scan_id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  bin text not null,
  created_at timestamptz not null default now()
);
create index if not exists verified_scans_user_idx on public.verified_scans (user_id, created_at);

alter table public.verified_scans enable row level security;

create policy verified_scans_owner_select on public.verified_scans
  for select using (auth.uid() = user_id);

-- Schema-level default privileges granted INSERT to authenticated/anon on
-- the new table even with RLS on and no INSERT policy defined for them —
-- RLS alone isn't the fix (same lesson as the anon TRUNCATE grant). Revoke
-- explicitly rather than trust the absence of a policy.
revoke insert, update, delete on public.verified_scans from authenticated, anon, public;

-- contributor_tier now counts real, server-verified scans instead of
-- user_aesthetic_events.building_scan, which the client writes directly and
-- could always inflate.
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

  select count(distinct bin), count(distinct date_trunc('day', created_at))
    into v_buildings, v_days
    from verified_scans where user_id = p_user;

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
