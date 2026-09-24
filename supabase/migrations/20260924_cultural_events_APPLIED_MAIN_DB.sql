-- Cultural events: music, art openings, museum exhibitions, film screenings.
-- APPLIED on MAIN (gzzvhmmywaaxljpmoacm) 2026-09-24 via MCP. Additive only:
-- three new tables, no existing object touched.
--
-- Written by the `jink-events-ingest` Worker (service role, cron). Read by the
-- app's Events & Music map layer. The client never writes here.
--
--   event_venues     one row per place something happens (theater, museum,
--                    gallery, club). Coordinates + BIN live here once, so a
--                    screening inherits them instead of every source
--                    geocoding its own copy.
--   event_sources    what the Worker fetches. Adding a feed is a row, not a
--                    deploy. `enabled = false` parks a source (e.g. waiting on
--                    permission) without deleting its config.
--   cultural_events  normalized rows. (source_id, source_uid) is the upsert key.

CREATE TABLE IF NOT EXISTS public.event_venues (
  slug             text PRIMARY KEY CHECK (slug ~ '^[a-z0-9-]+$'),
  name             text NOT NULL CHECK (char_length(btrim(name)) > 0),
  category         text NOT NULL CHECK (category IN ('cinema','museum','gallery','music_venue','park','other')),
  address          text,
  lat              double precision CHECK (lat BETWEEN 40.4 AND 41.0),
  lng              double precision CHECK (lng BETWEEN -74.3 AND -73.6),
  -- Clean 7-digit BIN, never a float string, never a placeholder x000000.
  bin              text CHECK (bin ~ '^[1-5][0-9]{6}$' AND substr(bin, 2) <> '000000'),
  website          text,
  -- Screen Slate's /venues/<slug>. Unique so one of their venues can't map to
  -- two of ours.
  screenslate_slug text UNIQUE,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.event_sources (
  id           text PRIMARY KEY CHECK (id ~ '^[a-z0-9-]+$'),
  adapter      text NOT NULL CHECK (adapter IN ('jsonld','ics','nyc_parks_events','nyc_temporary_art','screenslate')),
  -- Default kind for rows this source yields. Adapters that classify per row
  -- (parks categories, Screen Slate venue category) may leave it NULL.
  kind         text CHECK (kind IN ('music','art_opening','exhibition','film')),
  url          text NOT NULL,
  venue_slug   text REFERENCES public.event_venues(slug) ON UPDATE CASCADE,
  config       jsonb NOT NULL DEFAULT '{}'::jsonb,
  enabled      boolean NOT NULL DEFAULT true,
  -- Why we are allowed to fetch this. Required so nobody adds a feed without
  -- having looked.
  legal_note   text NOT NULL,
  last_run_at  timestamptz,
  last_status  text,
  last_count   integer
);

CREATE TABLE IF NOT EXISTS public.cultural_events (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source_id          text NOT NULL REFERENCES public.event_sources(id) ON DELETE CASCADE,
  source_uid         text NOT NULL,
  kind               text NOT NULL CHECK (kind IN ('music','art_opening','exhibition','film')),
  title              text NOT NULL CHECK (char_length(btrim(title)) > 0),
  -- Artist / director / lineup, one line.
  subtitle           text,
  description        text,
  venue_slug         text REFERENCES public.event_venues(slug) ON UPDATE CASCADE ON DELETE SET NULL,
  venue_name         text,
  starts_at          timestamptz NOT NULL,
  -- False when the source gave a day but no clock time. Without it a
  -- date-only opening would claim to start at midnight.
  starts_at_has_time boolean NOT NULL DEFAULT false,
  -- Always set. The Worker infers one when the source has none (screening +
  -- runtime, concert + 4h), so the client's "still on?" test is one column.
  ends_at            timestamptz NOT NULL,
  url                text,
  image_url          text,
  lat                double precision NOT NULL CHECK (lat BETWEEN 40.4 AND 41.0),
  lng                double precision NOT NULL CHECK (lng BETWEEN -74.3 AND -73.6),
  bin                text CHECK (bin ~ '^[1-5][0-9]{6}$' AND substr(bin, 2) <> '000000'),
  fetched_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT cultural_events_source_uid_key UNIQUE (source_id, source_uid),
  CONSTRAINT cultural_events_end_after_start CHECK (ends_at >= starts_at)
);

-- The map asks "what is on between now and next week": ends_at >= now AND
-- starts_at <= now + 7d.
CREATE INDEX IF NOT EXISTS cultural_events_ends_at_idx   ON public.cultural_events (ends_at);
CREATE INDEX IF NOT EXISTS cultural_events_starts_at_idx ON public.cultural_events (starts_at);
CREATE INDEX IF NOT EXISTS cultural_events_venue_idx     ON public.cultural_events (venue_slug);

-- ── Access ───────────────────────────────────────────────────────────────
-- Start from nothing. Supabase default grants hand anon/authenticated every
-- privilege including TRUNCATE, which RLS does not filter.
REVOKE ALL ON public.event_venues, public.event_sources, public.cultural_events FROM PUBLIC, anon, authenticated;

ALTER TABLE public.event_venues    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_sources   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cultural_events ENABLE ROW LEVEL SECURITY;

-- Public listings: readable by guests and users alike.
GRANT SELECT ON public.event_venues, public.cultural_events TO anon, authenticated;
DROP POLICY IF EXISTS event_venues_public_read ON public.event_venues;
CREATE POLICY event_venues_public_read ON public.event_venues
  FOR SELECT TO anon, authenticated USING (true);
DROP POLICY IF EXISTS cultural_events_public_read ON public.cultural_events;
CREATE POLICY cultural_events_public_read ON public.cultural_events
  FOR SELECT TO anon, authenticated USING (true);

-- event_sources: no grant, no policy. Service role (the Worker) only.
