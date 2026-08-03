-- Close the live scans enumeration leak. Target: BUILDINGS (cglsuoymdcchrxyzofjb).
-- Run AFTER the matching Swift call-site changes ship, not before.
--
-- THE LEAK
-- Policy "Anon can read scans by user_id" is cmd=SELECT, roles={public},
-- qual=true. It does not filter by user despite the name. With anon's column
-- grants (id, user_id, confirmed_bin, created_at, user_contributed_address,
-- user_photo_url) an unfiltered GET /rest/v1/scans returns every row for every
-- user: the complete scan-photo index plus a per-person building+timestamp
-- trace. The anon key ships in the app binary, so this is public today.
--
-- WHY RLS CANNOT FIX IT
-- buildingsClient authenticates as anon only. MAIN and BUILDINGS are separate
-- projects with separate JWT secrets, so the user's session token is not a
-- valid identity here and auth.uid() is always NULL. No policy can distinguish
-- "my scans" from "everyone's scans".
--
-- WHAT THIS DOES INSTEAD
-- Every one of the 11 client reads is already shaped .eq("user_id", userId).
-- So: move them behind SECURITY DEFINER RPCs that REQUIRE a user_id argument,
-- then revoke table SELECT from anon entirely.
--
-- This does not authenticate the caller, and it is not pretending to. What it
-- removes is BULK EXTRACTION, which is the actual exposure:
--   * Before: one unfiltered GET returns every user_id and every photo URL.
--   * After:  the caller must already know a specific user_id (a v4 UUID) and
--             gets only that user's rows. There is no way to enumerate the
--             user_id list from this project, so there is nothing to iterate.
-- Guessing a v4 UUID is not a practical attack. Harvesting the UUID list was,
-- and that is what closes.
--
-- The correct long-term fix is still to proxy these reads through Railway with
-- the service key and a server-verified MAIN JWT (see the REMAINING section in
-- 20260803_security_hardening_BUILDINGS_DB.sql). These RPCs are the same shape
-- the proxy will call, so that work is a transport swap, not a rewrite.

begin;

-- All four are STABLE + SECURITY DEFINER with a pinned search_path, and all
-- reject a null/blank user_id so a missing argument can never widen the scan.

-- 1. Distinct confirmed BINs, optionally windowed by created_at.
--    Callers: WalkViewModel (visited-set + walk verification),
--             StampsViewModel, ProgressService.checkAndAwardAchievements.
create or replace function public.scan_bins_for_user(
  p_user_id text,
  p_from     timestamp default null,
  p_to       timestamp default null
)
returns table (confirmed_bin text)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select distinct replace(s.confirmed_bin::text, '.0', '')
  from public.scans s
  where p_user_id is not null
    and length(trim(p_user_id)) > 0
    and s.user_id = p_user_id
    and s.confirmed_bin is not null
    and s.confirmed_bin <> ''
    and s.confirmed_bin <> '0'
    and (p_from is null or s.created_at >= p_from)
    and (p_to   is null or s.created_at <= p_to);
$$;

-- 2. Full history, newest first. Caller: BuildingCacheService (passport).
create or replace function public.scan_history_for_user(
  p_user_id text,
  p_limit   integer default 500
)
returns table (
  confirmed_bin            text,
  user_photo_url           text,
  user_contributed_address text,
  created_at               timestamp
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select replace(s.confirmed_bin::text, '.0', ''),
         s.user_photo_url,
         s.user_contributed_address,
         s.created_at
  from public.scans s
  where p_user_id is not null
    and length(trim(p_user_id)) > 0
    and s.user_id = p_user_id
    and s.confirmed_bin is not null
    and s.confirmed_bin <> ''
    and s.confirmed_bin <> '0'
  order by s.created_at desc
  limit greatest(1, least(coalesce(p_limit, 500), 2000));
$$;

-- 3. Newest photo per BIN for a specific set of BINs.
--    Callers: BuildingInfoViewModel, ListDetailView, ExploreViewModel.
create or replace function public.scan_photos_for_bins(
  p_user_id text,
  p_bins    text[]
)
returns table (confirmed_bin text, user_photo_url text)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select distinct on (replace(s.confirmed_bin::text, '.0', ''))
         replace(s.confirmed_bin::text, '.0', ''),
         s.user_photo_url
  from public.scans s
  where p_user_id is not null
    and length(trim(p_user_id)) > 0
    and p_bins is not null
    and array_length(p_bins, 1) between 1 and 200
    and s.user_id = p_user_id
    and replace(s.confirmed_bin::text, '.0', '') = any(p_bins)
    and s.user_photo_url is not null
    and s.user_photo_url <> ''
  order by replace(s.confirmed_bin::text, '.0', ''), s.created_at desc;
$$;

-- 4. Scan count for one BIN, optionally since a timestamp.
--    Callers: ProgressService.checkIsNewScan (XP dedup),
--             FeaturedLandmarkView (scanned-today check).
create or replace function public.scan_count_for_bin(
  p_user_id text,
  p_bin     text,
  p_since   timestamp default null
)
returns integer
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(count(*), 0)::integer
  from public.scans s
  where p_user_id is not null
    and length(trim(p_user_id)) > 0
    and p_bin is not null
    and s.user_id = p_user_id
    and replace(s.confirmed_bin::text, '.0', '') = replace(p_bin, '.0', '')
    and (p_since is null or s.created_at >= p_since);
$$;

-- 5. Recent photo URLs for ONE bin, newest first. BuildingInfoViewModel probes
--    each candidate with a HEAD request because many pre-AR rows point at R2
--    objects that no longer exist, so it needs more than the single newest.
create or replace function public.scan_photos_for_bin(
  p_user_id text,
  p_bin     text,
  p_limit   integer default 5
)
returns table (user_photo_url text)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select s.user_photo_url
  from public.scans s
  where p_user_id is not null
    and length(trim(p_user_id)) > 0
    and p_bin is not null
    and s.user_id = p_user_id
    and replace(s.confirmed_bin::text, '.0', '') = replace(p_bin, '.0', '')
    and s.user_photo_url is not null
    and s.user_photo_url <> ''
  order by s.created_at desc
  limit greatest(1, least(coalesce(p_limit, 5), 20));
$$;

revoke all on function public.scan_photos_for_bin(text, text, integer)       from public;
grant execute on function public.scan_photos_for_bin(text, text, integer)    to anon, authenticated;

revoke all on function public.scan_bins_for_user(text, timestamp, timestamp)  from public;
revoke all on function public.scan_history_for_user(text, integer)            from public;
revoke all on function public.scan_photos_for_bins(text, text[])              from public;
revoke all on function public.scan_count_for_bin(text, text, timestamp)       from public;

grant execute on function public.scan_bins_for_user(text, timestamp, timestamp) to anon, authenticated;
grant execute on function public.scan_history_for_user(text, integer)           to anon, authenticated;
grant execute on function public.scan_photos_for_bins(text, text[])             to anon, authenticated;
grant execute on function public.scan_count_for_bin(text, text, timestamp)      to anon, authenticated;

commit;

-- ---------------------------------------------------------------------------
-- STEP 2 — APPLIED 2026-08-03, after the Swift call sites moved to
-- ScanQueryService and the app built clean. This is the step that actually
-- closes the leak; everything above just builds the replacement path.
--
-- Safe for inserts: ScanRecordService calls .insert(row).execute() with no
-- `returning:` argument, so supabase-swift sends no Prefer header and
-- PostgREST defaults to return=minimal (204). The INSERT grant is untouched.
-- Verified after applying: anon retains INSERT on all 35 columns, SELECT on 0.

begin;
drop policy if exists "Anon can read scans by user_id" on public.scans;
revoke select on public.scans from anon;
commit;

-- The "Users can view their own scans" policy (authenticated, user_id =
-- auth.uid()) stays and is unaffected.
--
-- VERIFIED as role anon, against live data:
--   anon direct SELECT on scans .... DENIED (insufficient_privilege)
--   scan_bins_for_user ............. 72 bins
--   scan_history_for_user .......... 72 rows
--   scan_photos_for_bins ........... 58 photos
--   scan_photos_for_bin ............ 1 candidate
--   scan_count_for_bin ............. 1
--   null / blank user_id guard ..... 0 rows
--
-- BREAKING for already-installed builds: any build older than this change
-- reads `scans` directly and will now get an empty passport / stamp count.
-- Only dev builds are affected (19 user_ids, no public beta). Reversible with
-- `grant select on public.scans to anon;` if an old build needs to keep
-- working, but that reopens the leak — ship the new build instead.
-- ---------------------------------------------------------------------------
