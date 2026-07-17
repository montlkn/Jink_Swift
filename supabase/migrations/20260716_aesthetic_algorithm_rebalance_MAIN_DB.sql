-- =========================================================
-- AESTHETIC ALGORITHM REBALANCE — run on MAIN project
-- (gzzvhmmywaaxljpmoacm). Claude has no MCP access to MAIN;
-- run this by hand in the Supabase SQL editor.
--
-- Fixes, in order:
--   1. Remove time decay entirely (event RPC).
--   2. Remove dead entropy/diversity/session-bonus schema
--      that was never read by the live RPC.
--   3. Lower Bayesian prior 2.0 -> 1.0 per archetype (18 -> 9 total)
--      so profiles move off the flat baseline faster.
--   4. Harden unmapped archetype keys with RAISE WARNING instead
--      of a silent zero-contribution drop.
--   5. Backfill existing event base_weight/final_weight to the
--      new action-weight scheme (retroactive rebalance) — run
--      AFTER the Swift client ships new weights, matching values.
--   6. Smooth the quiz-blend confidence discontinuity.
--   7. Reprocess all profiles (run last, after everything above).
-- =========================================================

-- ---------------------------------------------------------
-- STEP 1-4: rewrite process_aesthetic_events_for_user
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION process_aesthetic_events_for_user(
  p_user_id UUID,
  p_batch_size INT DEFAULT 100
) RETURNS JSONB AS $$
DECLARE
  v_events RECORD;
  v_profile RECORD;
  v_raw_scores JSONB;
  v_action_counts JSONB;
  v_total_weight DOUBLE PRECISION := 0;
  v_normalized_scores JSONB;
  v_confidence DOUBLE PRECISION;
  v_archetype TEXT;
  v_score DOUBLE PRECISION;
  v_events_processed INT := 0;
  v_event_uuids UUID[] := ARRAY[]::UUID[];
  v_core_archetypes TEXT[] := ARRAY['classicist', 'romantic', 'stylist', 'modernist', 'industrialist', 'visionary', 'pop_culturalist', 'vernacularist', 'austerist'];
  v_building_profile JSONB;
  v_style_archetype TEXT;
  v_style_score DOUBLE PRECISION;
  v_prior_strength DOUBLE PRECISION := 1.0;  -- lowered from 2.0: profile moves off baseline sooner
  v_prior_total DOUBLE PRECISION;
  v_scored_events INT := 0;
  v_event_weight DOUBLE PRECISION;
  v_unmapped_keys TEXT[];
  v_key TEXT;
BEGIN
  -- Get or create profile
  SELECT * INTO v_profile
  FROM user_aesthetic_profiles
  WHERE user_id = p_user_id;

  IF v_profile IS NULL THEN
    INSERT INTO user_aesthetic_profiles (user_id, raw_scores, action_counts, confidence)
    VALUES (
      p_user_id,
      '{"classicist":0,"romantic":0,"stylist":0,"modernist":0,"industrialist":0,"visionary":0,"pop_culturalist":0,"vernacularist":0,"austerist":0}'::jsonb,
      '{}'::jsonb,
      10
    )
    RETURNING * INTO v_profile;
  END IF;

  v_raw_scores := v_profile.raw_scores;
  v_action_counts := v_profile.action_counts;
  v_confidence := v_profile.confidence;

  -- Decay removed: raw_scores now accumulate indefinitely, no time-based erosion.

  -- Process unprocessed events
  FOR v_events IN
    SELECT * FROM user_aesthetic_events
    WHERE user_id = p_user_id AND processed = FALSE
    ORDER BY event_timestamp ASC
    LIMIT p_batch_size
  LOOP
    v_events_processed := v_events_processed + 1;
    v_event_uuids := array_append(v_event_uuids, v_events.event_uuid);

    v_building_profile := COALESCE(v_events.building_aesthetic_profile, v_events.aesthetic_vector);

    IF v_building_profile IS NOT NULL THEN
      v_scored_events := v_scored_events + 1;

      -- Flag unmapped keys instead of silently dropping them
      SELECT array_agg(k) INTO v_unmapped_keys
      FROM jsonb_object_keys(v_building_profile) AS k
      WHERE k NOT IN ('classicist','romantic','stylist','modernist','industrialist',
                       'visionary','pop_culturalist','vernacularist','austerist',
                       'infrastructuralist','naturalist','pop culturalist');
      IF v_unmapped_keys IS NOT NULL AND array_length(v_unmapped_keys, 1) > 0 THEN
        RAISE WARNING 'process_aesthetic_events_for_user: unmapped archetype keys % on event % (user %)',
          v_unmapped_keys, v_events.event_uuid, p_user_id;
      END IF;

      -- Effective per-event weight: final_weight if set, else base_weight.
      -- contextual_weight fallback removed — client never sets it (always 1.0),
      -- and the column is being dropped in step 2 below.
      v_event_weight := COALESCE(v_events.final_weight, v_events.base_weight, 1.0);

      FOR v_archetype IN SELECT unnest(v_core_archetypes) LOOP
        v_style_archetype := v_archetype;

        IF v_building_profile ? 'infrastructuralist' AND v_archetype = 'industrialist' THEN
          v_style_score := COALESCE((v_building_profile->>'infrastructuralist')::DOUBLE PRECISION, 0);
        ELSIF v_building_profile ? 'naturalist' AND v_archetype = 'vernacularist' THEN
          v_style_score := COALESCE((v_building_profile->>'naturalist')::DOUBLE PRECISION, 0);
        ELSIF v_archetype = 'pop_culturalist' AND v_building_profile ? 'pop culturalist' THEN
          v_style_score := COALESCE((v_building_profile->>'pop culturalist')::DOUBLE PRECISION, 0);
        ELSE
          v_style_score := COALESCE((v_building_profile->>v_archetype)::DOUBLE PRECISION, 0);
        END IF;

        IF v_style_score > 0 THEN
          v_score := COALESCE((v_raw_scores->>v_archetype)::DOUBLE PRECISION, 0);
          v_score := v_score + (v_style_score * v_event_weight);
          v_raw_scores := jsonb_set(v_raw_scores, ARRAY[v_archetype], to_jsonb(v_score));
        END IF;
      END LOOP;
    END IF;

    v_action_counts := jsonb_set(
      v_action_counts,
      ARRAY[v_events.event_type],
      to_jsonb(COALESCE((v_action_counts->>v_events.event_type)::INT, 0) + 1)
    );
  END LOOP;

  -- Calculate total weight for normalization
  FOR v_archetype IN SELECT unnest(v_core_archetypes) LOOP
    v_total_weight := v_total_weight + COALESCE((v_raw_scores->>v_archetype)::DOUBLE PRECISION, 0);
  END LOOP;

  v_prior_total := array_length(v_core_archetypes, 1) * v_prior_strength;

  v_normalized_scores := '{}'::jsonb;
  IF v_total_weight > 0 THEN
    FOR v_archetype IN SELECT unnest(v_core_archetypes) LOOP
      v_score := COALESCE((v_raw_scores->>v_archetype)::DOUBLE PRECISION, 0) + v_prior_strength;
      v_normalized_scores := jsonb_set(
        v_normalized_scores,
        ARRAY[v_archetype],
        to_jsonb(ROUND(((v_score / (v_total_weight + v_prior_total)) * 100)::numeric, 2))
      );
    END LOOP;
  ELSE
    FOR v_archetype IN SELECT unnest(v_core_archetypes) LOOP
      v_normalized_scores := jsonb_set(v_normalized_scores, ARRAY[v_archetype], to_jsonb(11.11));
    END LOOP;
  END IF;

  v_confidence := LEAST(95, 10 + 45.0 * LN(1.0 + (COALESCE(v_profile.total_events_processed, 0) + v_scored_events)::DOUBLE PRECISION / 35.0));

  UPDATE user_aesthetic_profiles
  SET
    raw_scores = v_raw_scores,
    normalized_scores = v_normalized_scores,
    action_counts = v_action_counts,
    confidence = v_confidence,
    total_events_processed = COALESCE(total_events_processed, 0) + v_events_processed,
    last_updated = NOW()
  WHERE user_id = p_user_id;

  IF array_length(v_event_uuids, 1) > 0 THEN
    UPDATE user_aesthetic_events
    SET processed = TRUE, processed_at = NOW()
    WHERE event_uuid = ANY(v_event_uuids);
  END IF;

  RETURN jsonb_build_object(
    'events_processed', v_events_processed,
    'normalized_scores', v_normalized_scores,
    'confidence', v_confidence,
    'total_weight', v_total_weight
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

COMMENT ON FUNCTION process_aesthetic_events_for_user IS 'Process unprocessed aesthetic events with normalization + subtype mapping. No decay (removed 2026-07-16). Prior strength 1.0/archetype.';

-- ---------------------------------------------------------
-- STEP 2: drop dead schema (never read/written by the live RPC)
-- ---------------------------------------------------------
DROP TABLE IF EXISTS user_session_tracking;

ALTER TABLE user_aesthetic_profiles
  DROP COLUMN IF EXISTS action_diversity,
  DROP COLUMN IF EXISTS entropy,
  DROP COLUMN IF EXISTS confidence_components,
  DROP COLUMN IF EXISTS last_decay_days,
  DROP COLUMN IF EXISTS last_decay_timestamp;

ALTER TABLE user_aesthetic_events
  DROP COLUMN IF EXISTS contextual_weight,
  DROP COLUMN IF EXISTS sequence_bonus;

-- Note: buildings_full_merge_scanning.significance_score lives on the
-- BUILDINGS project, not MAIN — Claude drops that one separately.

-- ---------------------------------------------------------
-- STEP 5: retroactive weight backfill
-- Run this AFTER the Swift client (AestheticService.swift) has shipped
-- with the new weight table, using the SAME values here:
--   like -> 2.0, save -> 2.5, share -> 1.5, dwell -> 0.5,
--   scan -> 1.0, dislike -> -1.5
-- ---------------------------------------------------------
UPDATE user_aesthetic_events SET base_weight = 2.0,  final_weight = 2.0  WHERE event_type = 'building_like';
UPDATE user_aesthetic_events SET base_weight = 2.5,  final_weight = 2.5  WHERE event_type = 'building_save';
UPDATE user_aesthetic_events SET base_weight = 1.5,  final_weight = 1.5  WHERE event_type = 'building_share';
UPDATE user_aesthetic_events SET base_weight = 0.5,  final_weight = 0.5  WHERE event_type = 'dwell_time_15s';
UPDATE user_aesthetic_events SET base_weight = 1.0,  final_weight = 1.0  WHERE event_type = 'building_scan';
UPDATE user_aesthetic_events SET base_weight = -1.5, final_weight = -1.5 WHERE event_type = 'building_unlike';

-- ---------------------------------------------------------
-- STEP 6: smooth the quiz-blend confidence discontinuity
-- The score blend already scales continuously with v_event_total;
-- only confidence jumped (flat 30 -> log-growth formula the instant
-- event_total > 0). Replace the CASE with a single continuous formula.
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public.calculate_aesthetic_profile(p_user_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_quiz_raw      JSONB;
  v_event_raw     JSONB;
  v_blended_raw   JSONB := '{}'::jsonb;
  v_normalized    JSONB := '{}'::jsonb;
  v_total         DOUBLE PRECISION := 0;
  v_arch          TEXT;
  v_quiz_score    DOUBLE PRECISION;
  v_event_score   DOUBLE PRECISION;
  v_blended_score DOUBLE PRECISION;
  v_prior_strength DOUBLE PRECISION := 1.0;
  v_prior_total   DOUBLE PRECISION;
  v_quiz_weight   DOUBLE PRECISION := 0.3;
  v_event_total   DOUBLE PRECISION := 0;
  v_new_confidence DOUBLE PRECISION;
  v_existing      RECORD;
  v_core_archetypes TEXT[] := ARRAY['classicist','romantic','stylist','modernist','industrialist','visionary','pop_culturalist','vernacularist','austerist'];
BEGIN
  SELECT * INTO v_existing FROM public.user_aesthetic_profiles WHERE user_id = p_user_id;

  SELECT
    jsonb_build_object(
      'classicist',      COALESCE(SUM((qo.aesthetic_scores->>'classicist')::DOUBLE PRECISION), 0),
      'romantic',        COALESCE(SUM((qo.aesthetic_scores->>'romantic')::DOUBLE PRECISION), 0),
      'stylist',         COALESCE(SUM((qo.aesthetic_scores->>'stylist')::DOUBLE PRECISION), 0),
      'modernist',       COALESCE(SUM((qo.aesthetic_scores->>'modernist')::DOUBLE PRECISION), 0),
      'industrialist',   COALESCE(SUM((qo.aesthetic_scores->>'industrialist')::DOUBLE PRECISION), 0)
                       + COALESCE(SUM((qo.aesthetic_scores->>'infrastructuralist')::DOUBLE PRECISION), 0),
      'visionary',       COALESCE(SUM((qo.aesthetic_scores->>'visionary')::DOUBLE PRECISION), 0),
      'pop_culturalist', COALESCE(SUM((qo.aesthetic_scores->>'pop_culturalist')::DOUBLE PRECISION), 0),
      'vernacularist',   COALESCE(SUM((qo.aesthetic_scores->>'vernacularist')::DOUBLE PRECISION), 0)
                       + COALESCE(SUM((qo.aesthetic_scores->>'naturalist')::DOUBLE PRECISION), 0),
      'austerist',       COALESCE(SUM((qo.aesthetic_scores->>'austerist')::DOUBLE PRECISION), 0)
    )
  INTO v_quiz_raw
  FROM public.quiz_responses qr
  JOIN public.question_options qo ON qr.selected_option_id::text = qo.id::text
  WHERE qr.user_id = p_user_id;

  IF v_quiz_raw IS NULL THEN
    RETURN;
  END IF;

  v_event_raw := COALESCE(v_existing.raw_scores, '{}'::jsonb);

  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_event_total := v_event_total + COALESCE((v_event_raw->>v_arch)::DOUBLE PRECISION, 0);
  END LOOP;

  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_quiz_score  := COALESCE((v_quiz_raw->>v_arch)::DOUBLE PRECISION, 0);
    v_event_score := COALESCE((v_event_raw->>v_arch)::DOUBLE PRECISION, 0);

    IF v_event_total > 0 THEN
      v_blended_score := v_event_score + (v_quiz_score / GREATEST(
        (SELECT SUM((v_quiz_raw->>a)::DOUBLE PRECISION) FROM unnest(v_core_archetypes) a),
        1.0
      )) * v_event_total * v_quiz_weight;
    ELSE
      v_blended_score := v_quiz_score;
    END IF;

    v_blended_raw := jsonb_set(v_blended_raw, ARRAY[v_arch], to_jsonb(v_blended_score));
    v_total := v_total + v_blended_score;
  END LOOP;

  v_prior_total := array_length(v_core_archetypes, 1) * v_prior_strength;

  IF v_total > 0 THEN
    FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
      v_blended_score := COALESCE((v_blended_raw->>v_arch)::DOUBLE PRECISION, 0) + v_prior_strength;
      v_normalized := jsonb_set(
        v_normalized,
        ARRAY[v_arch],
        to_jsonb(ROUND(((v_blended_score / (v_total + v_prior_total)) * 100.0)::numeric, 2))
      );
    END LOOP;
  ELSE
    FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
      v_normalized := jsonb_set(v_normalized, ARRAY[v_arch], to_jsonb(11.11));
    END LOOP;
  END IF;

  -- Continuous confidence: quiz-only floor of 30, scales up smoothly with
  -- event_total via the same log-growth curve the event RPC uses (in event
  -- units, not raw count, so there's no cliff the instant the first event lands).
  v_new_confidence := LEAST(95, 30 + 45.0 * LN(1.0 + v_event_total / 20.0));

  INSERT INTO public.user_aesthetic_profiles (user_id, raw_scores, normalized_scores, confidence, last_updated)
  VALUES (p_user_id, v_blended_raw, v_normalized, v_new_confidence, NOW())
  ON CONFLICT (user_id) DO UPDATE SET
    normalized_scores = EXCLUDED.normalized_scores,
    confidence        = EXCLUDED.confidence,
    last_updated      = NOW();
    -- raw_scores intentionally NOT updated here — event RPC owns raw_scores
END;
$$;

COMMENT ON FUNCTION public.calculate_aesthetic_profile(UUID) IS
  'Blends quiz responses into normalized_scores without overwriting event raw_scores. Confidence now scales continuously from a 30 floor — no jump at first event.';

-- ---------------------------------------------------------
-- STEP 7: reprocess everyone — RUN LAST, after all of the above
-- has landed (including the Swift client redeploy if you want the
-- new weights reflected — reprocess re-reads base_weight/final_weight
-- off each event row, so step 5's backfill must run first).
-- ---------------------------------------------------------
-- SELECT * FROM reprocess_all_aesthetic_profiles();
