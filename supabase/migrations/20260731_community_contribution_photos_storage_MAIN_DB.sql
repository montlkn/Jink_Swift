-- Storage for community contribution photos. Runs on the MAIN project
-- (gzzvhmmywaaxljpmoacm): Claude cannot reach MAIN ([[db_access]]) —
-- RUN THIS BY HAND in the Supabase SQL editor.
--
-- Why: ContributeSheet's PHOTO type uploads to the `community-contribution-photos`
-- bucket at "<contribution_id>/<uuid>.jpg". If the bucket doesn't exist, or
-- storage.objects has no INSERT policy for authenticated users, every upload
-- 4xx's and the whole photo submit fails. Run 20260727_community_contribution_photos_MAIN_DB.sql
-- first (it creates the photo table), then this.

-- 1. Bucket (public read, matching the `community-posts` convention) ---------
insert into storage.buckets (id, name, public)
values ('community-contribution-photos', 'community-contribution-photos', true)
on conflict (id) do update set public = true;

-- 2. Policies on storage.objects --------------------------------------------
-- Read: public (the bucket is public, but keep an explicit select policy so
-- signed reads work too).
drop policy if exists ccp_read on storage.objects;
create policy ccp_read on storage.objects
    for select using (bucket_id = 'community-contribution-photos');

-- Write: any signed-in user may upload into this bucket.
drop policy if exists ccp_insert on storage.objects;
create policy ccp_insert on storage.objects
    for insert to authenticated
    with check (bucket_id = 'community-contribution-photos');

-- Delete: only your own object.
drop policy if exists ccp_delete on storage.objects;
create policy ccp_delete on storage.objects
    for delete to authenticated
    using (bucket_id = 'community-contribution-photos' and owner = auth.uid());

-- 3. Verify ------------------------------------------------------------------
-- select id, public from storage.buckets where id = 'community-contribution-photos';
-- select policyname from pg_policies where schemaname = 'storage' and tablename = 'objects';
-- select to_regclass('public.community_contribution_photos');
