-- MAIN (gzzvhmmywaaxljpmoacm). Run in the SQL editor.
--
-- Places people found through Apple Maps because our search had nothing for
-- them ("moonstruck diner", "chess forum"). The app writes a row when someone
-- TAPS an Apple result; the nightly index cron (NYC_Scanning
-- scripts/ingest_requested_venues.py) adds each one to the search DB's
-- `venues`, joined to the building it is in, and marks it processed.
--
-- Write-only from the app: a user can insert their own rows and read nothing.
-- The cron reads and updates as the owner login (MAIN_DB_URL), which bypasses
-- RLS.

CREATE TABLE IF NOT EXISTS public.venue_requests (
    id            bigserial PRIMARY KEY,
    user_id       uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
    name          text NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
    category      text CHECK (category IS NULL OR length(category) <= 100),
    address       text CHECK (address IS NULL OR length(address) <= 300),
    lat           double precision NOT NULL CHECK (lat BETWEEN 40.4 AND 41.0),
    lng           double precision NOT NULL CHECK (lng BETWEEN -74.3 AND -73.6),
    query         text CHECK (query IS NULL OR length(query) <= 200),
    created_at    timestamptz NOT NULL DEFAULT now(),
    processed_at  timestamptz,
    -- 'added' | 'exists' | 'no_building' | 'error: ...'
    result        text
);

CREATE INDEX IF NOT EXISTS venue_requests_unprocessed
    ON public.venue_requests (created_at) WHERE processed_at IS NULL;

ALTER TABLE public.venue_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS venue_requests_insert_own ON public.venue_requests;
CREATE POLICY venue_requests_insert_own ON public.venue_requests
    FOR INSERT TO authenticated
    WITH CHECK (user_id = auth.uid());

-- No SELECT / UPDATE / DELETE policies: the app never reads these back.
REVOKE ALL ON public.venue_requests FROM anon;
GRANT INSERT ON public.venue_requests TO authenticated;
GRANT USAGE ON SEQUENCE public.venue_requests_id_seq TO authenticated;
