-- Events need an end, not just a start.
--
-- Before this, the map dropped an event the moment `starts_at` passed, so a
-- 9pm party disappeared at 9:01pm — exactly when it was worth seeing. An
-- optional `ends_at` lets the poster say when it's over, and a party that
-- starts on the 10th at 9pm and ends at 4am carries an `ends_at` on the 11th.
-- The start date is untouched, so nothing downstream has to guess which day
-- the event "is" on.
--
-- Events without an end fall back in the client (see CommunityPost.expiresAt):
-- start + 24h when a start time was given, or 6am the morning after for a
-- date-only event. Ordinary posts never expire.
ALTER TABLE public.community_posts
    ADD COLUMN IF NOT EXISTS ends_at timestamptz;

-- An end before its start is always a bug, never a real event.
ALTER TABLE public.community_posts
    DROP CONSTRAINT IF EXISTS community_posts_ends_after_starts;
ALTER TABLE public.community_posts
    ADD CONSTRAINT community_posts_ends_after_starts
    CHECK (ends_at IS NULL OR starts_at IS NULL OR ends_at > starts_at);

COMMENT ON COLUMN public.community_posts.ends_at IS
    'Optional event end. May fall on the day after starts_at (a 9pm-4am party).';
