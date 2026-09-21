-- Community events — run by hand on MAIN (gzzvhmmywaaxljpmoacm).
--
-- An event is a community_posts row that carries a start date. There is no
-- separate kind column on purpose: two columns that both claim to say whether
-- a row is an event can disagree, and one of them will eventually be wrong.
-- `starts_at IS NOT NULL` IS the answer.
--
-- Every column is nullable, so existing posts and the shipped client keep
-- working untouched.

ALTER TABLE public.community_posts
  ADD COLUMN IF NOT EXISTS starts_at timestamptz,
  -- Whether starts_at carries a real clock time or only a day. Without this a
  -- flyer that named a date but no time would claim the party starts at 00:00.
  ADD COLUMN IF NOT EXISTS starts_at_has_time boolean NOT NULL DEFAULT false,
  -- text[], one artist per element. A comma-joined string is unsearchable and
  -- unlinkable, and the UI enters them a row at a time anyway.
  ADD COLUMN IF NOT EXISTS lineup text[];

-- The map asks for unexpired events inside a viewport, and the XP reconcile
-- asks for one user's past events. Partial, because the overwhelming majority
-- of rows are ordinary posts with a NULL starts_at and have no business in an
-- index about events.
CREATE INDEX IF NOT EXISTS community_posts_starts_at_idx
  ON public.community_posts (starts_at)
  WHERE starts_at IS NOT NULL;

CREATE INDEX IF NOT EXISTS community_posts_user_starts_at_idx
  ON public.community_posts (user_id, starts_at)
  WHERE starts_at IS NOT NULL;

-- Guard rails. An event in the past is either a misread flyer date or an
-- ordinary post, and both are better filed as a post.
ALTER TABLE public.community_posts
  DROP CONSTRAINT IF EXISTS community_posts_lineup_len_chk;
ALTER TABLE public.community_posts
  ADD CONSTRAINT community_posts_lineup_len_chk
  -- No subqueries: Postgres forbids them in CHECK. cardinality() rather than
  -- array_length(), which returns NULL for an empty array and would let one
  -- through. '' = ANY(...) catches a blank row without needing unnest.
  CHECK (
    lineup IS NULL
    OR (cardinality(lineup) BETWEEN 1 AND 40
        AND NOT ('' = ANY(lineup))
        AND char_length(array_to_string(lineup, ',')) <= 500)
  );

-- An event must say what it is. The client requires a caption already; this
-- makes it true for anything that reaches the table by another route.
ALTER TABLE public.community_posts
  DROP CONSTRAINT IF EXISTS community_posts_event_needs_caption_chk;
ALTER TABLE public.community_posts
  ADD CONSTRAINT community_posts_event_needs_caption_chk
  CHECK (starts_at IS NULL OR char_length(btrim(coalesce(caption, ''))) > 0);

-- starts_at_has_time is meaningless without a start.
ALTER TABLE public.community_posts
  DROP CONSTRAINT IF EXISTS community_posts_has_time_needs_start_chk;
ALTER TABLE public.community_posts
  ADD CONSTRAINT community_posts_has_time_needs_start_chk
  CHECK (starts_at IS NOT NULL OR starts_at_has_time = false);


-- ── Verify ──────────────────────────────────────────────────────────────
-- Expect three rows: starts_at, starts_at_has_time, lineup.
SELECT column_name, data_type, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'community_posts'
  AND column_name IN ('starts_at', 'starts_at_has_time', 'lineup')
ORDER BY column_name;
