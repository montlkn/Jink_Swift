-- community_posts.lineup: text -> text[] (MAIN, gzzvhmmywaaxljpmoacm).
--
-- The column was plain text while submit_post takes p_lineup text[] and the
-- app decodes lineup as [String]. An inserted array was stored as its text
-- form ('{"Daft Punk","Justice, live"}'), which PostgREST returns as a JSON
-- string, so the first post with a lineup would fail CommunityPost decoding
-- and take down every read that returns it (map pins, Posts feed, Passport).
-- No row had a lineup when this was written (0 of 25).
--
-- submit_post is unchanged: its parameter is already text[], so the insert
-- now matches the column. Read live with pg_get_functiondef on 2026-09-28.
--
-- Existing values convert with the array input parser (lineup::text[]), not
-- a comma split, so a name containing a comma survives.
--
-- APPLIED 2026-09-28 as migration `community_posts_lineup_array`.
-- Dry-run first in a rolled-back transaction: a two-artist lineup
-- inserted through submit_post came back as a JSON array, following_feed
-- returned it, and an oversized lineup was rejected by the new check.

alter table public.community_posts drop constraint community_posts_lineup_len_chk;

alter table public.community_posts
  alter column lineup type text[] using lineup::text[];

-- Same 500-character budget as before, plus a cap on entries.
alter table public.community_posts add constraint community_posts_lineup_len_chk
  check (lineup is null or (cardinality(lineup) <= 40 and char_length(array_to_string(lineup, ',')) <= 500));
