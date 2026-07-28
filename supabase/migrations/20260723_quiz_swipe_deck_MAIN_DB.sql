-- ============================================================
-- Quiz → Swipe Deck migration  (MAIN project gzzvhmmywaaxljpmoacm)
-- Run by hand in the Supabase SQL editor.
--
-- Covers:
--   1. Ten card score fixes (crossed Q2 pair, Seagram, 7 ghost redirects)
--   2. quiz_responses.swipe direction column (+ backfill legacy rows)
--   3. calculate_aesthetic_profile RPC rewrite: right ×1, left ×-0.5, skip 0
--   4. Q16 cut (deactivate) + Q17/Q18 choice-card rewrites (text only)
--   5. Container question + 4 new swipe cards (image URLs stubbed)
--   6. Image replacements for option #2 (Dubai) and #55 (worn stool)
--
-- Ghost note: the live RPC already folds naturalist→vernacularist and
-- infrastructuralist→industrialist, so these points don't vanish today —
-- they land in a consistent-but-wrong bucket. The fixes below redirect
-- them to the *intended* archetype (e.g. Central Park → romantic).
-- ============================================================

BEGIN;

-- ------------------------------------------------------------
-- 1. Card score fixes  (from the card-audit artifact)
-- ------------------------------------------------------------
-- Q2: bike lane and Italian alley scores are crossed
UPDATE question_options SET aesthetic_scores = '{"austerist":5,"modernist":2}'      WHERE id = 6;
UPDATE question_options SET aesthetic_scores = '{"romantic":5,"vernacularist":2}'   WHERE id = 7;
-- Q3b Central Park: ghost 'naturalist' → romantic (Olmsted picturesque)
UPDATE question_options SET aesthetic_scores = '{"romantic":5,"vernacularist":2}'   WHERE id = 10;
-- Q4d Seagram: the canonical Modernist building, not value-engineering
UPDATE question_options SET aesthetic_scores = '{"modernist":5,"austerist":2}'      WHERE id = 16;
-- Q5d Lloyd's of London: ghost 'infrastructuralist' → industrialist
UPDATE question_options SET aesthetic_scores = '{"industrialist":5,"visionary":2}'  WHERE id = 20;
-- Q7b generic JFK terminal: ghost → austerist (the deadpan card)
UPDATE question_options SET aesthetic_scores = '{"austerist":5,"modernist":2}'      WHERE id = 26;
-- Q7d Oculus: ghost → visionary
UPDATE question_options SET aesthetic_scores = '{"visionary":5,"modernist":2}'      WHERE id = 28;
-- Q8c Moesgaard grass roof: ghost → vernacularist
UPDATE question_options SET aesthetic_scores = '{"vernacularist":5,"modernist":2}'  WHERE id = 31;
-- Q9a Taliesin West: ghost → vernacularist
UPDATE question_options SET aesthetic_scores = '{"vernacularist":5,"romantic":2}'   WHERE id = 33;
-- Q15d rough-sawn timber: ghost → vernacularist
UPDATE question_options SET aesthetic_scores = '{"vernacularist":5,"romantic":2}'   WHERE id = 60;

-- ------------------------------------------------------------
-- 2. Swipe direction on quiz_responses
--    Legacy rows meant "this option was selected" == a right swipe.
-- ------------------------------------------------------------
ALTER TABLE public.quiz_responses
  ADD COLUMN IF NOT EXISTS swipe text NOT NULL DEFAULT 'right'
  CHECK (swipe IN ('right','left','skip'));

-- Joke-card flag so the deck builder can guarantee one in the first five,
-- kept in the DB rather than a hardcoded id list in the app.
ALTER TABLE public.question_options
  ADD COLUMN IF NOT EXISTS is_joke boolean NOT NULL DEFAULT false;
-- Existing joke cards: JFK terminal (#26), 1990s cubicle (#38), IKEA chair (#56).
UPDATE public.question_options SET is_joke = true WHERE id IN (26, 38, 56);

-- ------------------------------------------------------------
-- 3. RPC rewrite — weight the quiz aggregate by swipe direction.
--    right ×1, left ×-0.5, skip ×0. Ghost-fold + event blend unchanged.
--    Per-archetype blended raw is floored at 0 so a strong recoil can't
--    produce a negative normalized %.
-- ------------------------------------------------------------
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
    -- raw_scores intentionally NOT updated here — event RPC owns raw_scores
END;
$$;

COMMENT ON FUNCTION public.calculate_aesthetic_profile(UUID) IS
  'Blends quiz swipes into normalized_scores (right +1, left -0.5, skip 0) without overwriting event raw_scores. Quiz contributes ~30% of event signal weight so scans dominate over time.';

-- ------------------------------------------------------------
-- 4. Q16 cut + Q17/Q18 choice-card rewrites (text only; vectors unchanged)
--    NOTE: verify the id values below against your quiz_questions table.
--    They are keyed by question_order (16/17/18) to stay robust to id drift.
-- ------------------------------------------------------------

-- 4a. Cut Q16 (four abstract theory props — covered by image cards).
--     Prefer a soft deactivate if the column exists; otherwise the app
--     filters it out by question_order. Uncomment whichever applies:
-- UPDATE quiz_questions SET is_active = false WHERE question_order = 16;
-- (App-side: the deck builder skips question_order = 16 regardless.)

-- 4b. Q17 rewrite — concrete hotel-lobby scenario. Same four vectors.
UPDATE quiz_questions
   SET question_text = 'You walk into a hotel lobby and actually say "wow." What did it?'
 WHERE question_order = 17;

UPDATE question_options SET option_text = 'The marble, the symmetry, the proportions'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 17)
   AND aesthetic_scores ? 'classicist';
UPDATE question_options SET option_text = 'The bones showing — beams, brick, rivets'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 17)
   AND aesthetic_scores ? 'industrialist';
UPDATE question_options SET option_text = 'Checked in within 40 seconds. Ruthless efficiency'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 17)
   AND aesthetic_scores ? 'austerist';
UPDATE question_options SET option_text = 'The chandelier. The gloss. The drama'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 17)
   AND aesthetic_scores ? 'stylist';

-- 4c. Q18 rewrite — aging-building scenario. Same four vectors.
UPDATE quiz_questions
   SET question_text = 'The building on your corner turns 100 and it shows. What should happen?'
 WHERE question_order = 18;

UPDATE question_options SET option_text = 'Restore it exactly as it was built'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 18)
   AND aesthetic_scores ? 'classicist';
UPDATE question_options SET option_text = 'Nothing — it''s earned every crack'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 18)
   AND aesthetic_scores ? 'industrialist';
UPDATE question_options SET option_text = 'Gut it. Standards exist for a reason'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 18)
   AND aesthetic_scores ? 'austerist';
UPDATE question_options SET option_text = 'Landmark it — it remembers the neighborhood'
 WHERE question_id = (SELECT id FROM quiz_questions WHERE question_order = 18)
   AND aesthetic_scores ? 'vernacularist';

-- ------------------------------------------------------------
-- 5. New swipe cards
--    Four standalone image cards to rebalance the deck (Stylist starved,
--    second joke card). Scoring/deck-building key off the option row, not
--    the question — so all four hang off one hidden container question.
--
--    >>> FILL IN <image_url> after uploading each file to the bucket. <<<
-- ------------------------------------------------------------
-- image_url is NOT NULL on quiz_questions; the container itself never shows an
-- image so '' is fine. Its question_text IS shown — it's the round prompt for
-- the four standalone cards, which share no natural theme, so use a universal one.
INSERT INTO quiz_questions (question_text, image_url, question_order)
VALUES ('Does this catch your eye?', '', 999)
ON CONFLICT DO NOTHING;
-- If you already ran the old INSERT with the placeholder text, fix it:
UPDATE quiz_questions SET question_text = 'Does this catch your eye?' WHERE question_order = 999;

WITH q AS (SELECT id FROM quiz_questions WHERE question_order = 999 LIMIT 1)
INSERT INTO question_options (question_id, option_text, image_url, aesthetic_scores, is_joke)
SELECT q.id, v.option_text, v.image_url, v.aesthetic_scores::jsonb, v.is_joke
-- NOTE: IMG_0771 vs IMG_4144 → TWA vs elevator is a best guess (both stylist);
-- confirm once the extras/ files are reachable.
FROM q, (VALUES
  ('TWA Flight Center interior',        'https://gzzvhmmywaaxljpmoacm.supabase.co/storage/v1/object/public/quiz_images/extras/IMG_0771.jpeg',                                     '{"stylist":5,"pop_culturalist":2}',   false),
  ('Art Deco elevator bank',            'https://gzzvhmmywaaxljpmoacm.supabase.co/storage/v1/object/public/quiz_images/extras/IMG_4144.jpeg',                                     '{"stylist":5,"classicist":2}',        false),
  ('Chrome diner at night',             'https://gzzvhmmywaaxljpmoacm.supabase.co/storage/v1/object/public/quiz_images/extras/Ellens-Stardust-Diner-in-NYC.jpg',                  '{"pop_culturalist":5,"stylist":2}',   false),
  ('Fluorescent chain-drugstore aisle', 'https://gzzvhmmywaaxljpmoacm.supabase.co/storage/v1/object/public/quiz_images/extras/590632048_25577248795299574_1989822874398448427_n.jpg', '{"austerist":5,"pop_culturalist":2}', true)
) AS v(option_text, image_url, aesthetic_scores, is_joke);

-- ------------------------------------------------------------
-- 6. Image replacements (vectors unchanged — swap the photo only)
-- ------------------------------------------------------------
-- #2  purple parametric render → Dubai Marina aerial
UPDATE question_options SET image_url = 'https://gzzvhmmywaaxljpmoacm.supabase.co/storage/v1/object/public/quiz_images/q1/q1_b.jpg' WHERE id = 2;
-- #18 Glass House bare November → Glass House (Philip Johnson)
UPDATE question_options SET image_url = 'https://gzzvhmmywaaxljpmoacm.supabase.co/storage/v1/object/public/quiz_images/q5/q1_b.jpg' WHERE id = 18;
-- #55 white-bg museum stool → worn stool in workshop  (PENDING url — upload then fill)
-- UPDATE question_options SET image_url = '<image_url_stool>' WHERE id = 55;

-- Still TODO (not yet sourced): #14 Groninger → Heydar Aliyev Center.

COMMIT;
