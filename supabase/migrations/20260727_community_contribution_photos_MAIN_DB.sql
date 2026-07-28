-- Photos attached to a community contribution — one row per uploaded image,
-- many-to-one against community_contributions. Runs on the MAIN project
-- (gzzvhmmywaaxljpmoacm): Claude cannot reach MAIN ([[db_access]]) —
-- RUN THIS BY HAND in the Supabase SQL editor.
--
-- Storage: images upload to the `community-contribution-photos` bucket (create
-- it in the Supabase dashboard, public read) at path
-- "<contribution_id>/<uuid>.jpg", mirroring CommunityPost's `community-posts`
-- bucket convention. `image_url` stores the public URL.

create table if not exists public.community_contribution_photos (
    id              uuid primary key default gen_random_uuid(),
    contribution_id uuid not null references public.community_contributions(id) on delete cascade,
    image_url       text not null,
    position        int not null default 0,
    user_id         uuid not null references auth.users(id) on delete cascade,
    created_at      timestamptz not null default now()
);

-- Primary read path: every photo for one contribution, in upload order.
create index if not exists community_contribution_photos_contribution_idx
    on public.community_contribution_photos (contribution_id, position);
create index if not exists community_contribution_photos_user_idx
    on public.community_contribution_photos (user_id, created_at desc);

alter table public.community_contribution_photos enable row level security;

-- Read: everyone sees photos on a live (non-hidden) contribution.
drop policy if exists community_contribution_photos_read on public.community_contribution_photos;
create policy community_contribution_photos_read on public.community_contribution_photos
    for select using (
        exists (
            select 1 from public.community_contributions c
            where c.id = contribution_id and (c.hidden_at is null or c.user_id = auth.uid())
        )
    );

-- Write: only as yourself, and only onto your own contribution.
drop policy if exists community_contribution_photos_insert on public.community_contribution_photos;
create policy community_contribution_photos_insert on public.community_contribution_photos
    for insert with check (
        auth.uid() = user_id
        and exists (
            select 1 from public.community_contributions c
            where c.id = contribution_id and c.user_id = auth.uid()
        )
    );

drop policy if exists community_contribution_photos_delete on public.community_contribution_photos;
create policy community_contribution_photos_delete on public.community_contribution_photos
    for delete using (auth.uid() = user_id);
