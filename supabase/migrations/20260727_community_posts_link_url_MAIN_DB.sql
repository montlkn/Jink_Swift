-- Adds an optional link/URL field to community_posts, alongside the existing
-- image + caption. Runs on MAIN (gzzvhmmywaaxljpmoacm) — RUN THIS BY HAND.
alter table public.community_posts
    add column if not exists link_url text;
