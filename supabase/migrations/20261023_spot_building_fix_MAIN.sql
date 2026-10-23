-- Spots: fix a wrong building link. Run on MAIN (gzzvhmmywaaxljpmoacm).
--
-- 1. Owners may relink their own spot. The row policy community_posts_update_own
--    already limits updates to the owner; this only adds the two columns to the
--    column grant. Check the live grant first, this file may be stale:
--      select column_name from information_schema.column_privileges
--       where table_name = 'community_posts' and grantee = 'authenticated'
--         and privilege_type = 'UPDATE';
grant update (building_bin, building_bbl) on public.community_posts to authenticated;

-- 2. Anyone signed in may report someone else's link as wrong.
create table if not exists public.spot_building_reports (
  id            uuid primary key default gen_random_uuid(),
  post_id       uuid not null references public.community_posts(id) on delete cascade,
  reporter_id   uuid not null references auth.users(id) on delete cascade,
  linked_bin    text,
  suggested_bin text,
  created_at    timestamptz not null default now(),
  unique (post_id, reporter_id)
);
alter table public.spot_building_reports enable row level security;
-- No policies: written only through the function below, read by the owner login.

create or replace function public.report_spot_building(p_post_id uuid, p_suggested_bin text default null)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  insert into public.spot_building_reports (post_id, reporter_id, linked_bin, suggested_bin)
  select p.id, auth.uid(), p.building_bin, nullif(p_suggested_bin, '')
    from public.community_posts p where p.id = p_post_id
  on conflict (post_id, reporter_id)
  do update set suggested_bin = excluded.suggested_bin, created_at = now();
end;
$function$;

-- Signed-in users only: revoke from BOTH public and anon (see CLAUDE.md).
revoke execute on function public.report_spot_building(uuid, text) from public, anon;
grant execute on function public.report_spot_building(uuid, text) to authenticated;
