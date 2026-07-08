-- ============================================================================
-- Lore contributions — staging table + lore_events attribution columns
--
-- PROJECT: MAIN (gzzvhmmywaaxljpmoacm). Claude has NO SQL access to MAIN, so
-- this must be run by hand in the Supabase SQL editor for the MAIN project.
-- lore_events and profiles both live on MAIN; lore_submissions is new here too.
--
-- Backs the "Add this to the map" flow: a user's AI-ask conversation is
-- researched/corroborated/formatted client-side (LoreContributionService) and
-- staged into lore_submissions. Trusted users (TrustTier) also get a row
-- published into lore_events immediately, tagged via contributed_by.
-- ============================================================================

-- 1. Staging table for every contribution (vetted client-side, never written
--    straight to lore_events).
CREATE TABLE IF NOT EXISTS lore_submissions (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    bin                 TEXT,
    bbl                 TEXT,
    lat                 DOUBLE PRECISION NOT NULL,   -- raw pin truth, always set
    lng                 DOUBLE PRECISION NOT NULL,
    raw_lead            TEXT NOT NULL,               -- user question + Kit answer (the seed)
    formatted_narrative TEXT NOT NULL,               -- house-voice prose
    sources             JSONB NOT NULL DEFAULT '[]'::jsonb,  -- [{label,url}]
    category            TEXT,
    quality_score       INT,
    quality_reason      TEXT,
    moderation_status   TEXT NOT NULL DEFAULT 'pending'
                          CHECK (moderation_status IN ('pending','verified','published','rejected')),
    published_event_id  UUID,                        -- set once published into lore_events
    -- Independent source-grounded fact-check verdict (second model). Persisted
    -- so the review queue can triage pending rows: a `false` verifier_supported
    -- with listed unsupported claims is the signal to reject or fix.
    verifier_supported   BOOLEAN,
    verifier_confidence  INT,
    verifier_note        TEXT,
    verifier_unsupported JSONB DEFAULT '[]'::jsonb,
    created_at          TIMESTAMPTZ DEFAULT NOW()
);

-- Idempotent guard: if lore_submissions was created by an earlier run of this
-- file (before the verifier columns existed), add them now.
ALTER TABLE lore_submissions ADD COLUMN IF NOT EXISTS verifier_supported   BOOLEAN;
ALTER TABLE lore_submissions ADD COLUMN IF NOT EXISTS verifier_confidence  INT;
ALTER TABLE lore_submissions ADD COLUMN IF NOT EXISTS verifier_note        TEXT;
ALTER TABLE lore_submissions ADD COLUMN IF NOT EXISTS verifier_unsupported JSONB DEFAULT '[]'::jsonb;

CREATE INDEX IF NOT EXISTS idx_lore_submissions_status ON lore_submissions (moderation_status);
CREATE INDEX IF NOT EXISTS idx_lore_submissions_user   ON lore_submissions (user_id, created_at DESC);

ALTER TABLE lore_submissions ENABLE ROW LEVEL SECURITY;

-- Users may read their own submissions; published ones are world-readable.
CREATE POLICY lore_submissions_select_own_or_published ON lore_submissions
    FOR SELECT USING (auth.uid() = user_id OR moderation_status = 'published');

-- Users may insert their own submissions.
CREATE POLICY lore_submissions_insert_own ON lore_submissions
    FOR INSERT WITH CHECK (auth.uid() = user_id);

-- Users may update their own submissions (e.g. the client writing back
-- published_event_id after a trusted publish).
CREATE POLICY lore_submissions_update_own ON lore_submissions
    FOR UPDATE USING (auth.uid() = user_id);

-- 2. Attribution columns on lore_events so user contributions are
--    distinguishable from curated/Grok rows. NULL on every existing curated row.
ALTER TABLE lore_events ADD COLUMN IF NOT EXISTS contributed_by UUID REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE lore_events ADD COLUMN IF NOT EXISTS submission_id  UUID;

CREATE INDEX IF NOT EXISTS idx_lore_events_contributed_by ON lore_events (contributed_by);

-- 3. RLS for the contributed lore_events insert path. If lore_events does not
--    already have an INSERT policy for authenticated users, this lets a trusted
--    user publish their own row. (If lore_events RLS is currently disabled and
--    the table is curated-only, review before enabling — adjust to your setup.)
-- ALTER TABLE lore_events ENABLE ROW LEVEL SECURITY;  -- only if not already on
DROP POLICY IF EXISTS lore_events_insert_contribution ON lore_events;
CREATE POLICY lore_events_insert_contribution ON lore_events
    FOR INSERT WITH CHECK (auth.uid() = contributed_by);

-- ============================================================================
-- 4. Flag / correction loop — makes auto-publish reversible.
--
-- Any user can flag a CONTRIBUTED lore event as inaccurate. Flags are deduped
-- per user. Once `p_threshold` distinct users flag one, the event is hidden
-- from the map (hidden_at set) and its originating submission bounces back to
-- 'pending' for review. Nothing is deleted — a wrongly-flagged entry can be
-- un-hidden by clearing hidden_at.
-- ============================================================================

-- Soft-hide marker. NULL = visible (all curated rows stay visible). The app
-- filters `.is("hidden_at", nil)`.
ALTER TABLE lore_events ADD COLUMN IF NOT EXISTS hidden_at TIMESTAMPTZ;

CREATE TABLE IF NOT EXISTS lore_event_flags (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id    UUID NOT NULL REFERENCES lore_events(id) ON DELETE CASCADE,
    user_id     UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    reason      TEXT,
    created_at  TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (event_id, user_id)          -- one flag per user per event
);

CREATE INDEX IF NOT EXISTS idx_lore_event_flags_event ON lore_event_flags (event_id);

ALTER TABLE lore_event_flags ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS lore_event_flags_insert_own ON lore_event_flags;
CREATE POLICY lore_event_flags_insert_own ON lore_event_flags
    FOR INSERT WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS lore_event_flags_select_own ON lore_event_flags;
CREATE POLICY lore_event_flags_select_own ON lore_event_flags
    FOR SELECT USING (auth.uid() = user_id);

-- SECURITY DEFINER so the function can update lore_events / lore_submissions
-- (which the flagging user has no direct write access to) after counting flags.
CREATE OR REPLACE FUNCTION flag_lore_event(
    p_event_id  UUID,
    p_user_id   UUID,
    p_reason    TEXT,
    p_threshold INT
) RETURNS TABLE (status TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_inserted  BOOLEAN := FALSE;
    v_count     INT;
    v_sub_id    UUID;
BEGIN
    -- Record the flag (idempotent per user).
    INSERT INTO lore_event_flags (event_id, user_id, reason)
    VALUES (p_event_id, p_user_id, p_reason)
    ON CONFLICT (event_id, user_id) DO NOTHING;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    v_inserted := (v_count > 0);

    IF NOT v_inserted THEN
        status := 'already_flagged';
        RETURN NEXT;
        RETURN;
    END IF;

    -- Distinct-user flag count for this event.
    SELECT COUNT(*) INTO v_count FROM lore_event_flags WHERE event_id = p_event_id;

    IF v_count >= p_threshold THEN
        -- Pull it from the map and bounce its submission back to review.
        UPDATE lore_events
           SET hidden_at = NOW()
         WHERE id = p_event_id AND hidden_at IS NULL;

        SELECT id INTO v_sub_id FROM lore_submissions
         WHERE published_event_id = p_event_id LIMIT 1;
        IF v_sub_id IS NOT NULL THEN
            UPDATE lore_submissions
               SET moderation_status = 'pending'
             WHERE id = v_sub_id;
        END IF;

        status := 'unpublished';
        RETURN NEXT;
        RETURN;
    END IF;

    status := 'recorded';
    RETURN NEXT;
END;
$$;

GRANT EXECUTE ON FUNCTION flag_lore_event(UUID, UUID, TEXT, INT) TO authenticated;
