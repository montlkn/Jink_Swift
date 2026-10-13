-- Run on MAIN (gzzvhmmywaaxljpmoacm).
-- Spots: allow a custom category typed by the poster, alongside the eight
-- fixed tags. The app stores custom tags lowercase, 2 to 24 characters.
begin;

alter table public.community_posts
  drop constraint if exists community_posts_tag_check,
  add constraint community_posts_tag_check check (
    tag is null or char_length(tag) between 2 and 24
  );

commit;

-- If posting with a custom tag still fails, the create-post function may
-- check the tag list itself. Read its live body and remove that check:
--   select pg_get_functiondef(p.oid)
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--   where n.nspname = 'public' and pg_get_functiondef(p.oid) ilike '%p_tag%';
