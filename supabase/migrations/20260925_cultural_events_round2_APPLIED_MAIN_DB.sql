-- Events round 2. APPLIED on MAIN 2026-09-24 via MCP.
--
-- 1. Remove the parked third-party listings source: its two event_sources
--    rows (never enabled, produced no rows) and the venue-mapping column
--    only it used.
-- 2. Widen event_sources.adapter for the new adapters: squarespace, tribe
--    (WordPress The Events Calendar), alamo, and html (config-driven page
--    extraction; every site-specific pattern lives in event_sources.config).
-- 3. Index venues by BIN: the ingest matches new listings to existing
--    venues by building.
--
-- Venue and source ROWS are not in this file. They live in the repo at
-- jink/events-ingest/seed/{venues,sources}.json and are upserted by the daily
-- GitHub Actions run (`--seed`): venues insert-if-missing, sources take the
-- repo's adapter/url/config while `enabled` stays whatever the table says.

DELETE FROM public.cultural_events WHERE source_id IN ('screenslate-screenings','screenslate-exhibitions');
DELETE FROM public.event_sources WHERE id IN ('screenslate-screenings','screenslate-exhibitions');
ALTER TABLE public.event_venues DROP COLUMN IF EXISTS screenslate_slug;

ALTER TABLE public.event_sources DROP CONSTRAINT IF EXISTS event_sources_adapter_check;
ALTER TABLE public.event_sources ADD CONSTRAINT event_sources_adapter_check
  CHECK (adapter IN ('jsonld','ics','squarespace','tribe','alamo','html','nyc_parks_events','nyc_temporary_art'));

CREATE INDEX IF NOT EXISTS event_venues_bin_idx ON public.event_venues (bin);
