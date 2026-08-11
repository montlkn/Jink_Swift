-- Make the quiz seed actually reach the model. Target: MAIN (gzzvhmmywaaxljpmoacm).
-- Paste this whole file into the SQL editor and run it once.
--
-- THE BUG
-- calculate_aesthetic_profile ended with an upsert whose conflict branch does
-- not touch raw_scores:
--
--   ON CONFLICT (user_id) DO UPDATE SET
--     normalized_scores = EXCLUDED.normalized_scores,
--     confidence        = EXCLUDED.confidence,
--     last_updated      = NOW();
--     -- raw_scores intentionally NOT updated here
--
-- raw_scores therefore lands ONLY on first INSERT. Every user who already has a
-- profile row — which is everyone, the app creates one on first event — got
-- confidence and normalized_scores from the quiz and NOTHING in raw_scores.
-- Under the EWMA model (20260718) raw_scores is where the seed has to live, so
-- the quiz never entered the model, and the next processed event recomputed
-- normalized_scores from an empty raw_scores and erased it. This is the
-- "quiz wiped by the first event" bug the EWMA migration fixed, reintroduced
-- through the conflict clause.
--
-- EVIDENCE (2026-08-10, live)
-- 7 users hold quiz_responses rows; 5 had raw_scores summing to 0, including two
-- who answered all 18 questions. User 7443f2ea sat at confidence = 30 with
-- raw_sum = 0 — and 30 is exactly this function's `WHEN v_event_total = 0
-- THEN 30` quiz-alone branch. The quiz ran, set confidence, could not write the
-- scores.
--
-- THE FIX, AND WHY IT IS NARROW
-- The original comment is correct that the event RPC owns raw_scores: re-running
-- the quiz must not clobber accumulated event mass. So seed raw_scores ONLY when
-- there is no event mass to protect. v_event_total already holds exactly that
-- number, so the guard costs no extra query. Everything else is byte-identical
-- to the deployed function.
--
-- ALSO CHANGED: added `SET search_path TO 'public', 'pg_temp'`. The deployed
-- version is SECURITY DEFINER with an unpinned search_path, which is the
-- standard Supabase advisor warning. Every table reference in the body is
-- already public.-qualified, so pinning changes no behavior.
--
-- KNOWN LIMITATION, DELIBERATELY NOT FIXED HERE
-- A user who already has events and then re-takes the quiz still gets only a
-- temporary blend in normalized_scores, which the next processed event
-- overwrites from raw_scores. Fixing that means deciding how a late quiz should
-- re-weight an established profile — a model question, not a bug. The cold-start
-- path (quiz before any events) is what this migration repairs, and that is the
-- path every new user takes.

CREATE OR REPLACE FUNCTION public.calculate_aesthetic_profile(p_user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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

  -- Aggregate quiz scores, weighted by swipe direction.
  -- w = right:+1, left:-0.5, skip:0  (skip rows may not be stored at all)
  WITH weighted AS (
    SELECT
      qo.aesthetic_scores AS scores,
      CASE qr.swipe WHEN 'left' THEN -0.5 WHEN 'skip' THEN 0 ELSE 1 END AS w
    FROM public.quiz_responses qr
    JOIN public.question_options qo ON qr.selected_option_id::text = qo.id::text
    WHERE qr.user_id = p_user_id
  )
  SELECT
    jsonb_build_object(
      'classicist',      COALESCE(SUM((scores->>'classicist')::DOUBLE PRECISION       * w), 0),
      'romantic',        COALESCE(SUM((scores->>'romantic')::DOUBLE PRECISION         * w), 0),
      'stylist',         COALESCE(SUM((scores->>'stylist')::DOUBLE PRECISION          * w), 0),
      'modernist',       COALESCE(SUM((scores->>'modernist')::DOUBLE PRECISION        * w), 0),
      'industrialist',   COALESCE(SUM((scores->>'industrialist')::DOUBLE PRECISION    * w), 0)
                       + COALESCE(SUM((scores->>'infrastructuralist')::DOUBLE PRECISION * w), 0),
      'visionary',       COALESCE(SUM((scores->>'visionary')::DOUBLE PRECISION        * w), 0),
      'pop_culturalist', COALESCE(SUM((scores->>'pop_culturalist')::DOUBLE PRECISION  * w), 0),
      'vernacularist',   COALESCE(SUM((scores->>'vernacularist')::DOUBLE PRECISION    * w), 0)
                       + COALESCE(SUM((scores->>'naturalist')::DOUBLE PRECISION       * w), 0),
      'austerist',       COALESCE(SUM((scores->>'austerist')::DOUBLE PRECISION        * w), 0)
    )
  INTO v_quiz_raw
  FROM weighted;

  IF v_quiz_raw IS NULL THEN
    RETURN; -- no quiz responses, nothing to do
  END IF;

  -- Get event raw_scores (may be empty for new users)
  v_event_raw := COALESCE(v_existing.raw_scores, '{}'::jsonb);

  -- Compute total event weight to scale quiz contribution proportionally
  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_event_total := v_event_total + COALESCE((v_event_raw->>v_arch)::DOUBLE PRECISION, 0);
  END LOOP;

  -- Blend: quiz_weight relative to event total; new users use quiz scores directly.
  -- The quiz-scale denominator sums only POSITIVE quiz mass so a few left swipes
  -- don't blow up the ratio.
  FOR v_arch IN SELECT unnest(v_core_archetypes) LOOP
    v_quiz_score  := COALESCE((v_quiz_raw->>v_arch)::DOUBLE PRECISION, 0);
    v_event_score := COALESCE((v_event_raw->>v_arch)::DOUBLE PRECISION, 0);

    IF v_event_total > 0 THEN
      v_blended_score := v_event_score + (v_quiz_score / GREATEST(
        (SELECT SUM(GREATEST((v_quiz_raw->>a)::DOUBLE PRECISION, 0)) FROM unnest(v_core_archetypes) a),
        1.0
      )) * v_event_total * v_quiz_weight;
    ELSE
      v_blended_score := v_quiz_score;
    END IF;

    -- Floor at 0: recoil lowers an archetype relative to others but never below zero.
    v_blended_score := GREATEST(v_blended_score, 0);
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
    WHEN v_event_total = 0 THEN 30
    ELSE LEAST(95, 10 + 40.0 * LN(1.0 + COALESCE(v_existing.total_events_processed, 0)::DOUBLE PRECISION / 10.0))
  END;

  INSERT INTO public.user_aesthetic_profiles (user_id, raw_scores, normalized_scores, confidence, last_updated)
  VALUES (p_user_id, v_blended_raw, v_normalized, v_new_confidence, NOW())
  ON CONFLICT (user_id) DO UPDATE SET
    normalized_scores = EXCLUDED.normalized_scores,
    confidence        = EXCLUDED.confidence,
    last_updated      = NOW();
    -- raw_scores intentionally NOT updated by the upsert — the event RPC owns it
    -- once there is event mass. See the guarded seed immediately below.

  -- ── THE FIX ────────────────────────────────────────────────────────────────
  -- With no event mass there is nothing for the event RPC to own, and the
  -- conflict branch above would otherwise drop the quiz entirely for any user
  -- who already has a profile row. Seed raw_scores in exactly that case.
  IF v_event_total = 0 THEN
    UPDATE public.user_aesthetic_profiles
       SET raw_scores = v_blended_raw
     WHERE user_id = p_user_id;
  END IF;
END;
$function$;

-- ── Then re-run the rebuild to seed the existing users ───────────────────────
--   select * from public.rebuild_aesthetic_profiles_preserving_quiz();
--
-- Expect out_quiz_seeded = TRUE for the 7 users holding quiz_responses rows:
--   d1c049e6 (18 answers), 2d89725a (18), 23911578 (18),
--   b09e345c (6), d639f1ee (6), 3cbe2a47 (6), 7443f2ea (6)
--
-- Then confirm no event mass was lost:
--   select b.user_id,
--          (select sum(value::numeric) from jsonb_each_text(b.raw_scores)) as before_raw,
--          (select sum(value::numeric) from jsonb_each_text(p.raw_scores)) as after_raw
--     from public.user_aesthetic_profiles_backup_20260803 b
--     join public.user_aesthetic_profiles p using (user_id)
--    order by before_raw desc nulls last;
--
-- 62f185bf, 2d89725a and 3cbe2a47 must not go DOWN.
