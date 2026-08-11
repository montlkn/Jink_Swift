-- Ranking-input leak cleanup, item 3. Target: MAIN (gzzvhmmywaaxljpmoacm).
--
-- ===== PHASE 1 of 2 — THE EXPAND. RUN THIS ONE FIRST, AND ON ITS OWN. =====
--
-- Phase 2 is 20260803_aesthetic_weights_PHASE2_MAIN_DB.sql (the column REVOKEs
-- and the null-out of the historic values). Do NOT merge the two files, and do
-- NOT run phase 2 until a client build that omits the weights has actually
-- shipped and the old builds are drained. Full checklist:
-- docs/aesthetic_weights_rollout.md.
--
-- MAIN-SIDE. NOT APPLIED — Claude has no SQL access to MAIN. Run this by hand
-- in the Supabase SQL editor. Safe to run at any time, including right now,
-- with every current client still in the field; see "ORDERING" below.
--
-- WHAT WAS WRONG
-- The iOS client authored `base_weight` and `final_weight` on every insert into
-- user_aesthetic_events (AestheticService.insertScanEvent). Those are the
-- coefficients of the taste model, not facts about the tap:
--   * forgeable — the anon/authenticated role can POST a row with
--     final_weight = 10000 and pin its own profile to any archetype, or a
--     negative weight to erase it. Nothing validated the value or its sign;
--   * leaked — the tuning (scan 1.0, save 0.2, like 0.15, share/dwell 0.1,
--     dislike -0.25) shipped as string constants in the binary, and the columns
--     were readable back through PostgREST;
--   * unmaintainable — retuning meant an App Store release plus a backfill
--     migration for rows already stamped with the old numbers, which is exactly
--     what 20260720_aesthetic_fractional_weights_MAIN_DB.sql had to do.
--
-- WHAT PHASE 1 DOES
--   1. `aesthetic_event_weights`: one row per event_type, server-owned. This is
--      now the only place the numbers that MATTER exist.
--   2. `process_aesthetic_events_for_user` reads the weight from that table by
--      event_type and IGNORES the stored base_weight/final_weight entirely. So
--      a forged weight already sitting in the table stops mattering the moment
--      this runs, and retuning is one UPDATE + a reprocess.
--
-- WHAT PHASE 1 DELIBERATELY DOES NOT DO
--   * It does not revoke the client's column grants. Doing so here would make
--     every insert from a shipped build fail with "permission denied for column
--     base_weight" — i.e. it would stop taste collection dead for everyone who
--     has not updated. That is phase 2.
--   * It does not null the historic weight values. Nothing reads them after
--     step 2, so there is no hurry, and leaving them until phase 2 means the
--     before/after is still inspectable if the reprocess looks wrong. Also
--     phase 2.
-- After phase 1, the columns still exist and old clients still write to them.
-- The values are simply inert.
--
-- ORDERING — WHY THIS IS THE EXPAND AND IT COMES FIRST
-- Expand, then contract. The server must be able to score events WITHOUT the
-- client's weights before the client stops sending them, never the other way
-- round. The reverse order — which is what an earlier version of this change
-- actually did — leaves a window where events insert with NULL weight and the
-- OLD processor's `COALESCE(final_weight, base_weight, 1.0)` scores every like,
-- save, share and dwell at 1.0, i.e. a tap counts as much as a physical scan.
-- That silently corrupts the training data for the length of the window, and
-- the corrupted rows are indistinguishable from honest weight-1.0 scans
-- afterwards.
--
-- The client half was therefore REVERTED: AestheticService still sends
-- base_weight/final_weight today, and this migration is written to be run
-- while it does. That is the safe state — the server ignores what the client
-- sends, so the two agree on the outcome even though they disagree about who
-- owns the number.
--
-- WHAT THIS DOES *NOT* FIX — `aesthetic_vector` IS STILL CLIENT-SUPPLIED.
-- The client still posts the building's 9-dim profile with the event, and the
-- processor scores from it. That is the remaining forgeable input on this path:
-- a crafted vector is a direct write to the profile. It is left in place on
-- purpose, because the fix is not local to MAIN — building vectors live in
-- BUILDINGS (buildings_full_merge_scanning.normalized_profile) and MAIN cannot
-- join across projects, so dropping the column here would make every event
-- unscored and freeze all profiles. The real fix, when someone picks it up, is
-- one of:
--   (a) mirror BIN -> normalized_profile into a small MAIN-side table kept in
--       sync from BUILDINGS, then have the processor resolve
--       `building_bbl` (which now holds a BIN) against it and ignore any
--       client-sent vector; or
--   (b) move event recording behind an edge function that holds both keys,
--       resolves the vector server-side, and inserts.
-- (a) is the cheaper one: ~35k rows, refreshed on the same cadence as the
-- aesthetic pipeline. Until then, treat profile scores as user-influenceable.

begin;

-- ---------------------------------------------------------
-- STEP 1: the weight table. Server-owned, one row per event_type.
-- Values carried over verbatim from the Swift constants they replace, which
-- were tuned against the EWMA processor's ~0.5-0.7% per-event budget at
-- weight 1.0 (20260718_aesthetic_ewma_MAIN_DB.sql header):
--   ~60 mixed like/save/share/dwell actions ≈ 5% cumulative profile shift.
-- Relative ordering that tuning depends on: scan >> save >= like > share ≈
-- dwell, with dislike a slightly larger corrective negative than the passive
-- positives.
-- ---------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.aesthetic_event_weights (
  event_type  TEXT PRIMARY KEY,
  weight      DOUBLE PRECISION NOT NULL,
  note        TEXT,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO public.aesthetic_event_weights (event_type, weight, note) VALUES
  ('building_scan',   1.0,   'Physically visiting and identifying a building. The dominant signal; the unit the others are expressed in.'),
  ('building_save',   0.2,   'Deliberate, revisitable intent.'),
  ('building_like',   0.15,  'Explicit positive tap.'),
  ('building_share',  0.1,   'Positive but partly social, not purely taste.'),
  ('dwell_time_15s',  0.1,   'Passive attention. Weakest positive.'),
  ('building_unlike', -0.25, 'Explicit anti-signal. Larger in magnitude than a passive positive; the raw>=0 clamp floors it.')
ON CONFLICT (event_type) DO UPDATE
  SET weight = EXCLUDED.weight, note = EXCLUDED.note, updated_at = NOW();

-- Readable by nobody but the definer functions. The tuning is the model.
ALTER TABLE public.aesthetic_event_weights ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.aesthetic_event_weights FROM anon, authenticated, PUBLIC;

COMMENT ON TABLE public.aesthetic_event_weights IS
  'Server-owned per-event-type weights for the aesthetic EWMA. Sole source of truth: process_aesthetic_events_for_user reads weights from here and ignores the row''s base_weight/final_weight, which shipped clients may still be writing until the phase-2 revoke. Retune here, then run rebuild_aesthetic_profiles_preserving_quiz().';

-- ---------------------------------------------------------
-- STEP 2: processor sources the weight server-side.
-- Body is 20260718_aesthetic_ewma_MAIN_DB.sql STEP 1 verbatim except for the
-- v_event_weight assignment (marked CHANGED). Keep them in sync if the EWMA
-- model itself is edited again.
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

      -- CHANGED: weight comes from the server-owned table, keyed on event_type.
      -- The row's own base_weight/final_weight are deliberately NOT consulted —
      -- they are client-authored and forgeable. This is what makes phase 1 safe
      -- to run against clients that are still writing those columns: whatever
      -- they send, populated or NULL, honest or forged, is inert from here on.
      -- An unknown event_type scores 0 (recorded in action_counts, but moves
      -- nothing) rather than defaulting to a full scan.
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
  'EWMA aesthetic processor. Weights come from aesthetic_event_weights (server-owned), NOT from the row''s client-authored base_weight/final_weight. Per-event forgetting (confidence-adaptive lambda 0.985-0.995), raw>=0 clamp, prior 1.0.';

-- ---------------------------------------------------------
-- STEP 3: mark the columns as dead weight, without taking them away yet.
-- The grant change that actually removes the client's ability to write them is
-- phase 2. Comments are free and break nothing, so they land here — a reader of
-- the schema between the two phases should not conclude that a populated
-- base_weight means anything.
-- ---------------------------------------------------------
COMMENT ON COLUMN public.user_aesthetic_events.base_weight IS
  'LEGACY / INERT. Client-authored and forgeable; no longer read by process_aesthetic_events_for_user (see aesthetic_event_weights). Shipped clients may still be writing it until the phase-2 revoke — treat any value here as noise.';
COMMENT ON COLUMN public.user_aesthetic_events.final_weight IS
  'LEGACY / INERT. See base_weight.';
-- contextual_weight is NOT commented here: it was dropped on 2026-07-16 by
-- 20260716_aesthetic_algorithm_rebalance_MAIN_DB.sql:197. Commenting a column
-- that no longer exists aborts the whole phase-1 transaction with
-- ERROR 42703. Removed 2026-08-10.

commit;

-- ---------------------------------------------------------
-- AFTER RUNNING PHASE 1
--
-- 1. VERIFY the processor no longer reads the row's weight columns. The
--    definition must contain the table lookup and must NOT contain the old
--    COALESCE. Expect (true, false):
--      SELECT
--        prosrc LIKE '%aesthetic_event_weights%'              AS reads_table,
--        prosrc LIKE '%COALESCE(v_events.final_weight%'       AS reads_row
--      FROM pg_proc
--      WHERE proname = 'process_aesthetic_events_for_user';
--
-- 2. VERIFY every event_type the client can emit has a weight. A missing row
--    scores 0, which is silent. Expect ZERO rows returned:
--      SELECT DISTINCT e.event_type
--      FROM public.user_aesthetic_events e
--      LEFT JOIN public.aesthetic_event_weights w USING (event_type)
--      WHERE w.event_type IS NULL;
--
-- 3. VERIFY the weight table is not client-readable. Expect all false:
--      SELECT has_table_privilege('anon', 'public.aesthetic_event_weights', 'SELECT'),
--             has_table_privilege('authenticated', 'public.aesthetic_event_weights', 'SELECT');
--
-- 4. REPLAY, so any forged weights and any rows written while the old processor
--    trusted them are re-scored under the table. Uses the quiz-preserving
--    rebuild from 20260803_aesthetic_profile_rebuild — NOT
--    reprocess_all_aesthetic_profiles(), which destroys the quiz seed.
--      SELECT * FROM rebuild_aesthetic_profiles_preserving_quiz();
--
-- DO NOT run the phase-2 revoke yet. Between now and then the client is still
-- inserting base_weight/final_weight and is still permitted to; the values just
-- do not do anything. Revoking now returns "permission denied for column" to
-- every shipped build and stops taste collection.
-- Next steps: docs/aesthetic_weights_rollout.md.
-- ---------------------------------------------------------
