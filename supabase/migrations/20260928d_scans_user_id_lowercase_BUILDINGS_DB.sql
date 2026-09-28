-- BUILDINGS (cglsuoymdcchrxyzofjb): one spelling for scans.user_id.
--
-- scans.user_id (varchar) was written two ways: the app sent Swift's
-- UUID.uuidString (UPPERCASE) until record-scan took over, and record-scan
-- writes the auth id (lowercase). Every reader compared exactly, so each
-- screen saw one half of a person's scans, and anonymize_scans_for_users
-- (account deletion) missed the other half.
--
-- Live state read 2026-09-28 (pg_get_functiondef, run by the owner):
--   157 rows mixed/UPPERCASE, 20 lowercase, 143 null (already anonymized),
--   21 users once lowercased. Unique index scans_user_bin_unique on
--   (user_id, confirmed_bin).
--
-- What this does:
--   0. Backs up every row it touches into _scans_bak_20260928_casing.
--   1. Where one person has the same building under both spellings (a
--      re-scan after record-scan shipped), keeps the EARLIEST row, which is
--      what record-scan already does for a same-spelling re-scan, copies
--      over a photo/address the keeper lacks, and unlinks the later rows
--      (user_id = null, like a deleted account's scans). Nothing is deleted.
--   2. Lowercases every remaining user_id.
--   3. A trigger lowercases user_id on every future insert/update.
--   4. Rebuilds the 5 per-user read RPCs and anonymize_scans_for_users from
--      their LIVE bodies, changing only the id comparison to lower(...).
--      Guards, limits and grants are unchanged (grants re-stated explicitly).
--
-- HOW TO RUN (SQL editor, BUILDINGS project):
--   Dry run: run the whole file as is. The last block reports what happened
--   as an ERROR, which rolls everything back. Send Claude that error text.
--   Real run: delete the DRY RUN GUARD block at the bottom, run again.

begin;

-- 0. Backup -------------------------------------------------------------------
create table if not exists public._scans_bak_20260928_casing as
select s.*
from public.scans s
where s.user_id is not null
  and (
    s.user_id <> lower(s.user_id)
    or exists (
      select 1 from public.scans d
      where d.id <> s.id
        and d.user_id is not null
        and d.confirmed_bin = s.confirmed_bin
        and lower(d.user_id) = lower(s.user_id)
    )
  );
alter table public._scans_bak_20260928_casing enable row level security;
revoke all on public._scans_bak_20260928_casing from anon, authenticated;

-- 1. Same person + same building under both spellings -------------------------
create temp table _dup on commit drop as
select id,
       lower(user_id) as uid,
       confirmed_bin,
       created_at,
       user_photo_url,
       user_contributed_address,
       row_number() over (
         partition by lower(user_id), confirmed_bin
         order by created_at asc nulls last, id
       ) as rn
from public.scans
where user_id is not null and confirmed_bin is not null;

delete from _dup
where (uid, confirmed_bin) in (
  select uid, confirmed_bin from _dup group by uid, confirmed_bin having count(*) = 1
);

-- Keeper takes the newest non-empty photo/address from its duplicates if it
-- has none of its own.
update public.scans k
set user_photo_url = coalesce(
      nullif(k.user_photo_url, ''),
      (select d.user_photo_url from _dup d
        where d.uid = lower(k.user_id) and d.confirmed_bin = k.confirmed_bin
          and d.rn > 1 and coalesce(d.user_photo_url, '') <> ''
        order by d.created_at desc nulls last limit 1),
      k.user_photo_url),
    user_contributed_address = coalesce(
      nullif(k.user_contributed_address, ''),
      (select d.user_contributed_address from _dup d
        where d.uid = lower(k.user_id) and d.confirmed_bin = k.confirmed_bin
          and d.rn > 1 and coalesce(d.user_contributed_address, '') <> ''
        order by d.created_at desc nulls last limit 1),
      k.user_contributed_address)
where k.id in (select id from _dup where rn = 1);

-- Unlink, don't delete: the scan stays as anonymous data.
update public.scans
set user_id = null
where id in (select id from _dup where rn > 1);

-- 2. Lowercase ------------------------------------------------------------------
update public.scans
set user_id = lower(user_id)
where user_id is not null and user_id <> lower(user_id);

-- 3. Keep it that way -----------------------------------------------------------
create or replace function public.scans_lowercase_user_id()
returns trigger
language plpgsql
set search_path to 'public', 'pg_temp'
as $function$
begin
  if new.user_id is not null then
    new.user_id := lower(new.user_id);
  end if;
  return new;
end;
$function$;
revoke execute on function public.scans_lowercase_user_id() from public, anon, authenticated;

drop trigger if exists trg_scans_lowercase_user_id on public.scans;
create trigger trg_scans_lowercase_user_id
  before insert or update of user_id on public.scans
  for each row execute function public.scans_lowercase_user_id();

-- 4. Readers: live bodies, comparison changed to lower(p_user_id) ---------------
CREATE OR REPLACE FUNCTION public.scan_bins_for_user(p_user_id text, p_from timestamp without time zone DEFAULT NULL::timestamp without time zone, p_to timestamp without time zone DEFAULT NULL::timestamp without time zone)
 RETURNS TABLE(confirmed_bin text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select distinct replace(s.confirmed_bin::text, '.0', '')
  from public.scans s
  where p_user_id is not null and length(trim(p_user_id)) > 0
    and s.user_id = lower(p_user_id)
    and s.confirmed_bin is not null and s.confirmed_bin <> '' and s.confirmed_bin <> '0'
    and (p_from is null or s.created_at >= p_from)
    and (p_to is null or s.created_at <= p_to);
$function$;

CREATE OR REPLACE FUNCTION public.scan_history_for_user(p_user_id text, p_limit integer DEFAULT 500)
 RETURNS TABLE(confirmed_bin text, user_photo_url text, user_contributed_address text, created_at timestamp without time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select replace(s.confirmed_bin::text, '.0', ''), s.user_photo_url, s.user_contributed_address, s.created_at
  from public.scans s
  where p_user_id is not null and length(trim(p_user_id)) > 0
    and s.user_id = lower(p_user_id)
    and s.confirmed_bin is not null and s.confirmed_bin <> '' and s.confirmed_bin <> '0'
  order by s.created_at desc
  limit greatest(1, least(coalesce(p_limit, 500), 2000));
$function$;

CREATE OR REPLACE FUNCTION public.scan_photos_for_bins(p_user_id text, p_bins text[])
 RETURNS TABLE(confirmed_bin text, user_photo_url text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select distinct on (replace(s.confirmed_bin::text, '.0', ''))
         replace(s.confirmed_bin::text, '.0', ''), s.user_photo_url
  from public.scans s
  where p_user_id is not null and length(trim(p_user_id)) > 0
    and p_bins is not null and array_length(p_bins, 1) between 1 and 200
    and s.user_id = lower(p_user_id)
    and replace(s.confirmed_bin::text, '.0', '') = any(p_bins)
    and s.user_photo_url is not null and s.user_photo_url <> ''
  order by replace(s.confirmed_bin::text, '.0', ''), s.created_at desc;
$function$;

CREATE OR REPLACE FUNCTION public.scan_count_for_bin(p_user_id text, p_bin text, p_since timestamp without time zone DEFAULT NULL::timestamp without time zone)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce(count(*), 0)::integer
  from public.scans s
  where p_user_id is not null and length(trim(p_user_id)) > 0
    and p_bin is not null
    and s.user_id = lower(p_user_id)
    and replace(s.confirmed_bin::text, '.0', '') = replace(p_bin, '.0', '')
    and (p_since is null or s.created_at >= p_since);
$function$;

CREATE OR REPLACE FUNCTION public.scan_photos_for_bin(p_user_id text, p_bin text, p_limit integer DEFAULT 5)
 RETURNS TABLE(user_photo_url text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select s.user_photo_url
  from public.scans s
  where p_user_id is not null and length(trim(p_user_id)) > 0
    and p_bin is not null
    and s.user_id = lower(p_user_id)
    and replace(s.confirmed_bin::text, '.0', '') = replace(p_bin, '.0', '')
    and s.user_photo_url is not null and s.user_photo_url <> ''
  order by s.created_at desc
  limit greatest(1, least(coalesce(p_limit, 5), 20));
$function$;

-- Account deletion: match any spelling the caller passes.
CREATE OR REPLACE FUNCTION public.anonymize_scans_for_users(p_user_ids text[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_count integer;
begin
  if p_user_ids is null or cardinality(p_user_ids) = 0 then
    return 0;
  end if;

  update public.scans
     set user_id = null
   where user_id = any(select lower(u) from unnest(p_user_ids) as u)
     and user_id is not null;

  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;

-- Grants exactly as they were: readers callable by anon + authenticated, not
-- PUBLIC; anonymize callable by nobody but the service role.
revoke execute on function public.scan_bins_for_user(text, timestamp, timestamp)      from public;
revoke execute on function public.scan_history_for_user(text, integer)               from public;
revoke execute on function public.scan_photos_for_bins(text, text[])                 from public;
revoke execute on function public.scan_count_for_bin(text, text, timestamp)          from public;
revoke execute on function public.scan_photos_for_bin(text, text, integer)           from public;
grant  execute on function public.scan_bins_for_user(text, timestamp, timestamp)      to anon, authenticated;
grant  execute on function public.scan_history_for_user(text, integer)               to anon, authenticated;
grant  execute on function public.scan_photos_for_bins(text, text[])                 to anon, authenticated;
grant  execute on function public.scan_count_for_bin(text, text, timestamp)          to anon, authenticated;
grant  execute on function public.scan_photos_for_bin(text, text, integer)           to anon, authenticated;
revoke execute on function public.anonymize_scans_for_users(text[])                  from public, anon, authenticated;

-- ── DRY RUN GUARD ────────────────────────────────────────────────────────────
-- Reports the result as an error, which rolls back everything above.
-- DELETE THIS BLOCK for the real run.
do $$
declare
  v_report jsonb;
begin
  select jsonb_build_object(
    'backed_up_rows', (select count(*) from public._scans_bak_20260928_casing),
    'duplicate_rows_unlinked', (select count(*) from _dup where rn > 1),
    'uppercase_rows_left', (select count(*) from public.scans where user_id <> lower(user_id)),
    'linked_rows_now', (select count(*) from public.scans where user_id is not null),
    'users_now', (select count(distinct user_id) from public.scans where user_id is not null),
    'upper_and_lower_queries_agree', (
      select bool_and(
        (select count(*) from public.scan_bins_for_user(upper(u))) =
        (select count(*) from public.scan_bins_for_user(u)))
      from (select distinct user_id as u from public.scans where user_id is not null) x),
    'tables_with_fk_to_scans', (
      select coalesce(jsonb_agg(conrelid::regclass::text), '[]'::jsonb)
      from pg_constraint where confrelid = 'public.scans'::regclass),
    'user_ids', (select jsonb_agg(distinct user_id) from public.scans where user_id is not null)
  ) into v_report;
  raise exception 'DRY RUN, nothing was saved: %', v_report;
end $$;

commit;
