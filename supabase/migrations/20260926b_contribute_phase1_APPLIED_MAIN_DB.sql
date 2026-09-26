-- Phase 1 (contribute plan): posts carry building_bin (BIN is the building key, not BBL).
alter table public.community_posts add column building_bin text;
create index community_posts_building_bin_idx on public.community_posts (building_bin) where building_bin is not null;
grant insert (building_bin) on public.community_posts to authenticated;
