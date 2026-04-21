-- ============================================================
-- Quiz: calculate_aesthetic_profile RPC
-- Reads quiz_responses + question_options.aesthetic_scores,
-- aggregates by archetype, normalizes to 0-100, writes
-- to user_aesthetic_profiles.normalized_scores.
--
-- BLENDING: quiz scores are added as a weighted component
-- on top of existing event raw_scores — never overwrites them.
-- Quiz weight is fixed at 0.3x relative to event raw_scores
-- so it nudges the profile without dominating it.
-- ============================================================

DROP FUNCTION IF EXISTS public.calculate_aesthetic_profile(UUID);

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
  v_prior_strength DOUBLE PRECISION := 2.0;
  v_prior_total   DOUBLE PRECISION;
  v_quiz_weight   DOUBLE PRECISION := 0.3;  -- quiz nudges, events dominate
  v_event_total   DOUBLE PRECISION := 0;
  v_new_confidence DOUBLE PRECISION;
  v_existing      RECORD;
  v_core_archetypes TEXT[] := ARRAY['classicist','romantic','stylist','modernist','industrialist','visionary','pop_culturalist','vernacularist','austerist'];
BEGIN
  -- Load existing profile (event-derived raw_scores)
  SELECT * INTO v_existing FROM public.user_aesthetic_profiles WHERE user_id = p_user_id;

  -- Aggregate quiz scores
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
    RETURN; -- no quiz responses, nothing to do
  END IF;

  -- Get event raw_scores (may be empty for new users)
  v_event_raw := COALESCE(v_existing.raw_scores, '{}'::jsonb);

  -- Compute total event weight to scale quiz contribution proportionally
  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_event_total := v_event_total + COALESCE((v_event_raw->>v_arch)::DOUBLE PRECISION, 0);
  END LOOP;

  -- Blend: quiz_weight is relative to event total, floored so new users still get quiz signal
  -- For new users (no events): quiz scores used directly
  -- For experienced users: quiz adds v_quiz_weight * event_total worth of signal
  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_quiz_score  := COALESCE((v_quiz_raw->>v_arch)::DOUBLE PRECISION, 0);
    v_event_score := COALESCE((v_event_raw->>v_arch)::DOUBLE PRECISION, 0);

    IF v_event_total > 0 THEN
      -- Normalize quiz scores to same scale as events, then apply weight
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

  -- Normalize to 0-100 with Bayesian prior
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

  -- Confidence: quiz alone = 30, blends upward if events exist
  v_new_confidence := CASE
    WHEN v_event_total = 0 THEN 30  -- quiz only baseline
    ELSE LEAST(95, 10 + 40.0 * LN(1.0 + COALESCE(v_existing.total_events_processed, 0)::DOUBLE PRECISION / 10.0))
  END;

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
  'Blends quiz responses into normalized_scores without overwriting event raw_scores. Quiz contributes ~30% of event signal weight so scans dominate over time.';
