-- Building photos should surface the best available shot of a BUILDING, not
-- just the current user's own shot of it. The three photo RPCs added in
-- 20260803_scans_enumeration_fix_BUILDINGS_DB.sql (scan_photos_for_bin,
-- scan_photos_for_bins, and by extension the scalar photo() wrapper) are
-- scoped to p_user_id, so with 19 users a building only shows a photo if the
-- CURRENT viewer personally scanned it. That's the wrong default for a
-- crowd surface: 70 buildings already have photos from other users that are
-- invisible today.
--
-- This adds "_public" siblings that drop the user_id argument entirely and
-- return across ALL users, newest first. They intentionally return ONLY
-- confirmed_bin/user_photo_url — no user_id, no address, no timestamp — so
-- they cannot be used to re-derive the enumeration leak that
-- 20260803_scans_enumeration_fix closed. A photo URL alone identifies a
-- building, not a person.
--
-- Personal-history RPCs (scan_bins_for_user, scan_history_for_user,
-- scan_count_for_bin) are UNCHANGED and stay user-scoped — those back
-- Stamps/Passport/Walk, which are about what *I* scanned, not the building.

begin;

create or replace function public.scan_photos_for_bin_public(
  p_bin   text,
  p_limit integer default 5
)
returns table (user_photo_url text)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select s.user_photo_url
  from public.scans s
  where p_bin is not null
    and replace(s.confirmed_bin::text, '.0', '') = replace(p_bin, '.0', '')
    and s.user_photo_url is not null
    and s.user_photo_url <> ''
  order by s.created_at desc
  limit greatest(1, least(coalesce(p_limit, 5), 20));
$$;

create or replace function public.scan_photos_for_bins_public(
  p_bins text[]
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
  where p_bins is not null
    and array_length(p_bins, 1) between 1 and 200
    and replace(s.confirmed_bin::text, '.0', '') = any(p_bins)
    and s.user_photo_url is not null
    and s.user_photo_url <> ''
  order by replace(s.confirmed_bin::text, '.0', ''), s.created_at desc;
$$;

revoke all on function public.scan_photos_for_bin_public(text, integer)  from public;
revoke all on function public.scan_photos_for_bins_public(text[])        from public;
grant execute on function public.scan_photos_for_bin_public(text, integer)  to anon, authenticated;
grant execute on function public.scan_photos_for_bins_public(text[])        to anon, authenticated;

commit;
