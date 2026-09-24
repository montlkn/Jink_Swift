-- APPLIED 2026-09-22 via MCP.
-- MAIN (gzzvhmmywaaxljpmoacm):
drop policy if exists "Allow authenticated users to delete from photos_import" on public.photos_import;
drop policy if exists "Allow authenticated users to insert into photos_import" on public.photos_import;
drop policy if exists "Allow authenticated users to update photos_import" on public.photos_import;
drop policy if exists "Allow authenticated users to select from photos_import" on public.photos_import;
revoke insert, update, delete, truncate on public.photos_import from anon, authenticated;
revoke update on public.profiles from anon, authenticated;
grant update (lore_taste, username, avatar_url) on public.profiles to authenticated;
revoke execute on function public.add_achievement(uuid,text) from public, anon, authenticated;
revoke execute on function public.add_stamp(uuid,text) from public, anon, authenticated;
revoke execute on function public.award_xp(uuid,integer) from public, anon, authenticated;

-- BUILDINGS (cglsuoymdcchrxyzofjb): spatial_ref_sys grants come from
-- supabase_admin and cannot be revoked by postgres, so a trigger refuses
-- client-role writes instead (verified: anon UPDATE -> 42501).
create or replace function public.block_client_writes_spatial_ref_sys()
returns trigger language plpgsql set search_path = pg_catalog as $$
begin
  if current_user in ('anon', 'authenticated') then
    raise exception 'spatial_ref_sys is read-only' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
create trigger block_client_writes_row before insert or update or delete on public.spatial_ref_sys
  for each row execute function public.block_client_writes_spatial_ref_sys();
create trigger block_client_writes_truncate before truncate on public.spatial_ref_sys
  for each statement execute function public.block_client_writes_spatial_ref_sys();
