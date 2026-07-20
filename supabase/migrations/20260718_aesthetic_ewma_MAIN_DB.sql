-- =========================================================
-- AESTHETIC ALGORITHM — EWMA REDESIGN  (run on MAIN project
-- gzzvhmmywaaxljpmoacm, by hand in the Supabase SQL editor —
-- Claude has no MCP access to MAIN).
--
-- Supersedes the cumulative-sum model. See
--   docs/implementation/aesthetic_algorithm_audit_2026-07-18.md
--
-- WHAT CHANGED & WHY
--   Old model: raw_scores was an unbounded cumulative sum with no
--   forgetting. That is volatile when young (few events → tiny
--   denominator → a single save moved 2-4%) and frozen when old
--   (huge denominator → the profile can never move again). Both
--   failures come from the same missing mechanism: bounded memory.
--
--   New model:
--     1. QUIZ SEED. The quiz is written INTO raw_scores as
--        pseudo-observations (mass P_SEED), so every user starts
--        against a populated denominator. Fixes the old bug where
--        the quiz lived only in normalized_scores and was wiped by
--        the first event. Also kills early volatility: the first
--        real action now moves ~0.7%, not ~3%.
--     2. EWMA FORGETTING over events (raw ← raw·λ + b·w, per event).
--        Bounds memory to a window ~1/(1-λ) events, so per-event
--        impact is roughly CONSTANT for life — the veteran keeps
--        evolving at the same gentle rate as everyone else. Idle
--        profiles never erode (forgetting is event-driven, NOT the
--        calendar decay we removed 2026-07-16).
--     3. CONFIDENCE-ADAPTIVE λ, in the STABILISING direction only:
--        λ grows 0.985→0.995 as confidence rises. A larger window
--        early would re-create the 2-4% lurch the user complained
--        about, so we do the opposite of the naive reading — the
--        quiz seed (not a short window) is what gives new users a
--        meaningful profile fast.
--     4. raw ≥ 0 CLAMP so dislikes (negative weight) subtract and
--        floor instead of creating negative mass that distorts Σ.
--
--   Tuning constants (P_SEED, λ range) are meant to be tuned in the
--   field; the values below target ~0.5-0.7% per-event impact across
--   the whole user lifetime. All are single-line edits.
-- =========================================================

-- ---------------------------------------------------------
-- STEP 1: event processor — EWMA + adaptive λ + clamp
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
  v_core_archetypes TEXT[] := ARRAY['classicist','romantic','stylist','modernist','industrialist','visionary','pop_culturalist','vernacularist','austerist'];
  v_building_profile JSONB;
  v_style_score DOUBLE PRECISION;
  v_prior_strength DOUBLE PRECISION := 1.0;   -- smoothing only; seed carries the cold-start
  v_prior_total DOUBLE PRECISION;
  v_scored_events INT := 0;
  v_event_weight DOUBLE PRECISION;
  v_lambda DOUBLE PRECISION;                   -- per-event EWMA forget factor
  v_unmapped_keys TEXT[];
BEGIN
  SELECT * INTO v_profile FROM user_aesthetic_profiles WHERE user_id = p_user_id;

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

  v_raw_scores    := v_profile.raw_scores;
  v_action_counts := v_profile.action_counts;
  v_confidence    := v_profile.confidence;

  -- Confidence-adaptive forget factor, stabilising direction:
  -- new users (conf≈30) → λ≈0.988 (window ~83), veterans (conf≈95) → λ≈0.995 (window ~200).
  v_lambda := 0.985 + 0.010 * LEAST(1.0, GREATEST(0.0, v_confidence / 95.0));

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

      SELECT array_agg(k) INTO v_unmapped_keys
      FROM jsonb_object_keys(v_building_profile) AS k
      WHERE k NOT IN ('classicist','romantic','stylist','modernist','industrialist',
                      'visionary','pop_culturalist','vernacularist','austerist',
                      'infrastructuralist','naturalist','pop culturalist');
      IF v_unmapped_keys IS NOT NULL AND array_length(v_unmapped_keys, 1) > 0 THEN
        RAISE WARNING 'process_aesthetic_events_for_user: unmapped archetype keys % on event % (user %)',
          v_unmapped_keys, v_events.event_uuid, p_user_id;
      END IF;

      v_event_weight := COALESCE(v_events.final_weight, v_events.base_weight, 1.0);

      -- EWMA: decay the ENTIRE vector once per scored event, then add this
      -- event's contribution. Bounds memory; makes per-event impact ~constant.
      FOR v_archetype IN SELECT unnest(v_core_archetypes) LOOP
        v_score := COALESCE((v_raw_scores->>v_archetype)::DOUBLE PRECISION, 0) * v_lambda;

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
          v_score := v_score + (v_style_score * v_event_weight);
        END IF;

        -- Clamp ≥ 0: dislikes (negative weight) subtract then floor, never go negative.
        v_raw_scores := jsonb_set(v_raw_scores, ARRAY[v_archetype], to_jsonb(GREATEST(v_score, 0)));
      END LOOP;
    END IF;

    v_action_counts := jsonb_set(
      v_action_counts,
      ARRAY[v_events.event_type],
      to_jsonb(COALESCE((v_action_counts->>v_events.event_type)::INT, 0) + 1)
    );
  END LOOP;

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
  SET raw_scores = v_raw_scores,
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
    'total_weight', v_total_weight,
    'lambda', v_lambda
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

COMMENT ON FUNCTION process_aesthetic_events_for_user IS
  'EWMA aesthetic processor. Per-event forgetting (confidence-adaptive λ 0.985-0.995), raw>=0 clamp, prior 1.0. Bounded memory => constant per-event impact for life. Quiz seed carries cold-start.';

-- ---------------------------------------------------------
-- STEP 2: quiz path — SEED raw_scores (fixes the wiped-quiz bug)
-- Writes the quiz vector into raw_scores as pseudo-observations of
-- total mass P_SEED, but only when the user has no accumulated
-- behaviour yet (Σraw ≈ 0). Once behaviour exists, the event RPC
-- owns raw_scores and the quiz has already been folded in / faded.
-- No permanent floor: EWMA lets the seed decay as real events land.
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public.calculate_aesthetic_profile(p_user_id UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_quiz_raw       JSONB;
  v_quiz_sum       DOUBLE PRECISION := 0;
  v_seeded_raw     JSONB := '{}'::jsonb;
  v_normalized     JSONB := '{}'::jsonb;
  v_existing_sum   DOUBLE PRECISION := 0;
  v_total          DOUBLE PRECISION := 0;
  v_arch           TEXT;
  v_quiz_score     DOUBLE PRECISION;
  v_seed_score     DOUBLE PRECISION;
  v_prior_strength DOUBLE PRECISION := 1.0;
  v_prior_total    DOUBLE PRECISION;
  v_p_seed         DOUBLE PRECISION := 70.0;   -- quiz pseudo-observation mass (tunable)
  v_new_confidence DOUBLE PRECISION;
  v_existing       RECORD;
  v_core_archetypes TEXT[] := ARRAY['classicist','romantic','stylist','modernist','industrialist','visionary','pop_culturalist','vernacularist','austerist'];
BEGIN
  SELECT * INTO v_existing FROM public.user_aesthetic_profiles WHERE user_id = p_user_id;

  SELECT jsonb_build_object(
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

  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_quiz_sum := v_quiz_sum + COALESCE((v_quiz_raw->>v_arch)::DOUBLE PRECISION, 0);
    v_existing_sum := v_existing_sum + COALESCE((v_existing.raw_scores->>v_arch)::DOUBLE PRECISION, 0);
  END LOOP;

  IF v_quiz_sum <= 0 THEN
    RETURN;
  END IF;

  -- If the user already has accumulated behaviour, the event RPC owns
  -- raw_scores — just refresh normalized from it and leave raw alone.
  IF v_existing_sum > 0.0001 THEN
    v_prior_total := array_length(v_core_archetypes, 1) * v_prior_strength;
    FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
      v_seed_score := COALESCE((v_existing.raw_scores->>v_arch)::DOUBLE PRECISION, 0) + v_prior_strength;
      v_normalized := jsonb_set(v_normalized, ARRAY[v_arch],
        to_jsonb(ROUND(((v_seed_score / (v_existing_sum + v_prior_total)) * 100.0)::numeric, 2)));
    END LOOP;
    UPDATE public.user_aesthetic_profiles
    SET normalized_scores = v_normalized, last_updated = NOW()
    WHERE user_id = p_user_id;
    RETURN;
  END IF;

  -- Cold start: SEED raw_scores = normalized_quiz_vector * P_SEED.
  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_quiz_score := COALESCE((v_quiz_raw->>v_arch)::DOUBLE PRECISION, 0);
    v_seed_score := (v_quiz_score / v_quiz_sum) * v_p_seed;
    v_seeded_raw := jsonb_set(v_seeded_raw, ARRAY[v_arch], to_jsonb(v_seed_score));
    v_total := v_total + v_seed_score;
  END LOOP;

  v_prior_total := array_length(v_core_archetypes, 1) * v_prior_strength;
  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_seed_score := COALESCE((v_seeded_raw->>v_arch)::DOUBLE PRECISION, 0) + v_prior_strength;
    v_normalized := jsonb_set(v_normalized, ARRAY[v_arch],
      to_jsonb(ROUND(((v_seed_score / (v_total + v_prior_total)) * 100.0)::numeric, 2)));
  END LOOP;

  v_new_confidence := 30;  -- quiz-only floor; the event RPC grows it from here

  INSERT INTO public.user_aesthetic_profiles (user_id, raw_scores, normalized_scores, confidence, last_updated)
  VALUES (p_user_id, v_seeded_raw, v_normalized, v_new_confidence, NOW())
  ON CONFLICT (user_id) DO UPDATE SET
    raw_scores        = EXCLUDED.raw_scores,
    normalized_scores = EXCLUDED.normalized_scores,
    confidence        = EXCLUDED.confidence,
    last_updated      = NOW();
END;
$$;

COMMENT ON FUNCTION public.calculate_aesthetic_profile(UUID) IS
  'Seeds the quiz vector INTO raw_scores as pseudo-observations (mass 70) at cold start, so the quiz survives the first event and early actions move ~0.7%%. Once behaviour exists, only refreshes normalized.';

-- ---------------------------------------------------------
-- STEP 3: full rebuild under the new model — RUN LAST.
-- Existing users carry an old no-decay cumulative sum in raw_scores
-- with no quiz seed. Rebuild each from their event history + quiz:
--   (a) reset raw_scores to the quiz seed (or zeros if no quiz),
--   (b) mark all their events unprocessed,
--   (c) replay through the EWMA processor.
-- Idempotent: safe to re-run.
-- ---------------------------------------------------------
-- An older version of this function returns a different type; Postgres
-- refuses to CREATE OR REPLACE across return-type changes, so drop first.
DROP FUNCTION IF EXISTS reprocess_all_aesthetic_profiles();

CREATE OR REPLACE FUNCTION reprocess_all_aesthetic_profiles()
RETURNS TABLE(user_id UUID, events_replayed INT) AS $$
DECLARE
  v_uid UUID;
  v_n INT;
BEGIN
  FOR v_uid IN SELECT p.user_id FROM user_aesthetic_profiles p LOOP
    -- Reset raw_scores + counters, then re-seed from quiz if present.
    UPDATE user_aesthetic_profiles
    SET raw_scores = '{"classicist":0,"romantic":0,"stylist":0,"modernist":0,"industrialist":0,"visionary":0,"pop_culturalist":0,"vernacularist":0,"austerist":0}'::jsonb,
        action_counts = '{}'::jsonb,
        total_events_processed = 0,
        confidence = 10
    WHERE user_aesthetic_profiles.user_id = v_uid;

    PERFORM calculate_aesthetic_profile(v_uid);   -- seeds quiz into raw_scores if any

    UPDATE user_aesthetic_events
    SET processed = FALSE, processed_at = NULL
    WHERE user_aesthetic_events.user_id = v_uid;

    -- Drain the full history (batches of 500) through the EWMA processor.
    LOOP
      SELECT (process_aesthetic_events_for_user(v_uid, 500)->>'events_processed')::INT INTO v_n;
      EXIT WHEN COALESCE(v_n, 0) = 0;
    END LOOP;

    SELECT COUNT(*) INTO v_n FROM user_aesthetic_events e WHERE e.user_id = v_uid;
    user_id := v_uid; events_replayed := v_n; RETURN NEXT;
  END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Run the rebuild (uncomment when ready — this rewrites every profile):
-- SELECT * FROM reprocess_all_aesthetic_profiles();
