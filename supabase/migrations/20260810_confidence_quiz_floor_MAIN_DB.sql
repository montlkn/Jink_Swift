-- Stop the event processor erasing the quiz's confidence. Target: MAIN.
-- Paste whole and run once. Run AFTER 20260810_quiz_seed_lands_in_raw_scores.
--
-- THE BUG
-- process_aesthetic_events_for_user ends with an unconditional
--
--   v_confidence := LEAST(95, 10 + 45.0 * LN(1.0 + (total_events + scored)/35.0));
--   UPDATE user_aesthetic_profiles SET ... confidence = v_confidence ...
--
-- The formula has no quiz term, and it runs even when zero events were drained.
-- calculate_aesthetic_profile sets confidence = 30 for a quiz-only user; the very
-- next call to the processor overwrites it with 10.
--
-- Worse than the rebuild case: a quiz-completer who logs their FIRST event gets
-- 10 + 45*ln(1+1/35) = 11.3, so confidence DROPS from 30 to 11 on their first
-- scan.
--
-- WHY IT MATTERS
-- Confidence drives the EWMA forget factor: lambda = 0.985 + 0.010*(conf/95).
-- At conf 10 the profile has the shortest memory, so a quiz-completer's first few
-- scans move it at nearly maximum speed — which is exactly the seed being washed
-- out again, one layer down from the bug the seed migration just fixed.
--
-- EVIDENCE (2026-08-10, after the seed fix)
-- All seven seeded users returned out_confidence = 10, including two who
-- answered all 18 questions.
--
-- THE FIX
-- Floor confidence at 30 when the user has quiz responses, and take the greater
-- of that and the events formula so it still climbs with events and never steps
-- backwards. 30 is not a new number — it is what calculate_aesthetic_profile
-- already assigns for the quiz-alone case.
--
-- Everything else is byte-identical to the deployed function, including the
-- server-owned weight lookup from phase 1. Also pins search_path, which the
-- deployed SECURITY DEFINER version lacks.

CREATE OR REPLACE FUNCTION public.process_aesthetic_events_for_user(p_user_id uuid, p_batch_size integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  v_confidence_floor DOUBLE PRECISION := 10;   -- NEW: quiz raises the floor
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

  -- NEW: a user who answered the quiz is not a blank slate. 30 matches the
  -- quiz-alone branch of calculate_aesthetic_profile.
  IF EXISTS (SELECT 1 FROM public.quiz_responses WHERE user_id = p_user_id) THEN
    v_confidence_floor := 30;
  END IF;

  v_raw_scores    := v_profile.raw_scores;
  v_action_counts := v_profile.action_counts;
  v_confidence    := v_profile.confidence;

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

      -- Weight comes from the server-owned table, keyed on event_type. The row's
      -- own base_weight/final_weight are deliberately NOT consulted — they are
      -- client-authored and forgeable.
      SELECT w.weight INTO v_event_weight
      FROM public.aesthetic_event_weights w
      WHERE w.event_type = v_events.event_type;

      IF v_event_weight IS NULL THEN
        RAISE WARNING 'process_aesthetic_events_for_user: no weight configured for event_type % (event %) — scored 0',
          v_events.event_type, v_events.event_uuid;
        v_event_weight := 0;
      END IF;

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

  -- CHANGED: never fall below the quiz floor, and never step backwards.
  v_confidence := GREATEST(
    v_confidence_floor,
    LEAST(95, 10 + 45.0 * LN(1.0 + (COALESCE(v_profile.total_events_processed, 0) + v_scored_events)::DOUBLE PRECISION / 35.0))
  );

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
$function$;

-- ── Then re-run the rebuild so existing users pick up the floor ──────────────
--   select * from public.rebuild_aesthetic_profiles_preserving_quiz();
--
-- Expect out_confidence >= 30 for the seven users with quiz_responses rows, and
-- unchanged (58.57 / 95 / 18.20) for the event-driven users whose formula value
-- already exceeds the floor.
