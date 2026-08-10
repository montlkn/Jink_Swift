-- Item 6b — entity generalization. Target: MAIN (gzzvhmmywaaxljpmoacm).
--
-- ===== APPLIED to MAIN on 2026-08-10, then replayed. Verified no-op. =====
-- Applied via MCP as migration `aesthetic_entity_generalization_6b`, plus two
-- follow-ups folded back into this file:
--   `aesthetic_entity_fill_insert_only_guard`
--   `aesthetic_6b_subspace_scoped_normalizer_and_confidence_floor`
-- This file is the merged, authoritative version. Re-running it is safe.
--
-- ===== ORDERING. THIS IS THE EXPAND. RUN IT BEFORE THE CLIENT BUILD. =====
-- The matching client change writes `entity_type` / `entity_id` on insert. If
-- that build ships first, every insert fails with "column does not exist" and
-- the tap is lost with nothing but a console print to show for it. Same shape
-- of mistake as the weights rollout, which had to be reverted once for exactly
-- this. Server first, always.
--
-- Safe to run right now with every current build in the field: shipped clients
-- send only `building_bbl`, and the trigger in STEP 2 fills the new columns for
-- them.
--
-- ---------------------------------------------------------------------------
-- WHAT THIS IS FOR
--
-- You cannot rank a lore stop against a building on merit. A lore event has no
-- architectural merit and no block to be anomalous against, so the cross-type
-- coefficient — how much a lore stop is worth relative to a landmark — has to
-- come from somewhere. Today the only available somewhere is a hand-picked
-- number, which is the same hand-tuned-parameter problem that makes a ranking
-- model copyable: structure is copyable, fitted parameters are not.
--
-- This migration is what makes it fittable. Once events carry an entity type,
-- there is per-user signal on whether someone engages with lore versus
-- buildings versus places, and the coefficient is learned from behaviour rather
-- than asserted. Same argument as the run-length thresholds in item 5.
--
-- It deliberately does NOT introduce a cross-type ranking. Nothing here scores
-- a lore event against a building. It builds the measurement that a later
-- change fits against, and it ships a per-user affinity the UI can use to
-- decide how much to SURFACE each type — an ordering question, not a scoring
-- one.
--
-- ---------------------------------------------------------------------------
-- ENTITIES VS EVENTS — the distinction the whole schema rests on
--
--   Entities are things in the world:  building, place, lore_event, plaque,
--                                      block, lore_theme.
--   Events are signals about them:     a scan, a save, a like, a lore read,
--                                      a plaque stop, a wishlist add.
--
-- A community post is an EVENT, not an entity. Making it an entity fragments
-- the profile — two posts about the same bar look like two different things.
-- Post-level likes are a REPUTATION signal about the author, not an aesthetic
-- one about a place; they belong in a separate table and must not be blended
-- in here.
--
-- ---------------------------------------------------------------------------
-- WHAT IT DOES NOT DO
--
-- It does not blend lore taste into the 9-archetype vector. Architectural taste
-- and lore taste may well be different axes — someone can love brutalism and
-- hate crime lore — and that is an empirical question to test once multi-entity
-- events actually flow, not an assumption to bake into the schema now. So lore
-- lives in its own subspace (`user_lore_category_affinity`) and only events
-- carrying an aesthetic vector move the archetype scores, exactly as today.
--
-- `aesthetic_vector` is still client-supplied and therefore still forgeable.
-- Unchanged by this migration; see the header of the phase-1 weights migration
-- for the two fixes available.
--
-- ---------------------------------------------------------------------------
-- NO-OP PROPERTY (the safety net — and it caught two real bugs)
--
-- Buildings are the only source feeding the archetype subspace, so the
-- per-source normalizer computes to exactly 1.0 there and the archetype half of
-- the processor produces bit-identical output to phase 1. This migration must
-- change nobody's profile. STEP 9 has the check.
--
-- The first run of that check FAILED, on two counts, and both were worth having:
--
--   1. Six users' confidence fell 30 -> 10. The 6b processor was written on the
--      phase-1 body, which predates the quiz confidence floor added earlier the
--      same day, so the rewrite silently reverted it. Restored in STEP 5.
--
--   2. One user's SCORES moved (romantic 21.82 -> 20.67). Backfilling three
--      lore_theme_pick events gave them a second source, so every one of their
--      277 building events was damped by sqrt(140/277) = 0.71 — and because the
--      prior is a fixed 1.0, scaling raw scores drags the whole profile toward
--      uniform. Three taps in a settings menu should not rescale someone's
--      architectural taste.
--
--      The fix is that the normalizer is scoped WITHIN SUBSPACE: only sources
--      competing for the same budget are commensurable. See STEP 5.
--
-- Both would have shipped invisibly without the before/after snapshot. Take it.
-- ---------------------------------------------------------------------------

begin;

-- ---------------------------------------------------------
-- STEP 0: remove a BROKEN TRIGGER that has been rejecting every insert.
--
-- `set_final_weight()` is a BEFORE INSERT trigger on user_aesthetic_events
-- that computes:
--
--     NEW.final_weight := COALESCE(NEW.base_weight, 1.0)
--                       * COALESCE(NEW.contextual_weight, 1.0)
--
-- `contextual_weight` no longer exists. It is dropped by
-- 20260716_aesthetic_algorithm_rebalance_MAIN_DB.sql:197 — a file dated July
-- but, like every MAIN migration since 2026-06-16, hand-run in the SQL editor
-- rather than through the CLI, so `supabase_migrations.schema_migrations` does
-- not record when. The events themselves date it: the last successful insert
-- is 2026-08-09 06:32 UTC, so the drop landed during the item-6 prerequisite
-- session on 2026-08-09/10.
--
-- plpgsql resolves NEW.<field> at RUNTIME, so the trigger did not break when
-- the column went. It broke on the next insert, and on every insert since:
--
--     ERROR 42703: record "new" has no field "contextual_weight"
--
-- Nothing surfaced it. The client's insert path prints "✗ Insert failed" and
-- the call sites discard the error, so the app looks identical whether or not
-- taste is being recorded. Found on 2026-08-10 only because this migration's
-- STEP 7 backfill is the first server-side INSERT since the drop.
--
-- ~36 hours of lost taps, not the three weeks first assumed from the file's
-- date. All 354 historic events are intact. The lesson is the silence, not the
-- duration: an insert path whose only failure signal is a console print can be
-- dead for any length of time without anything looking wrong.
--
-- The trigger is safe to remove rather than repair: it exists to compute
-- final_weight, and since the phase-1 weights migration the processor sources
-- weights from a server-owned table and ignores base_weight/final_weight
-- entirely. Its output has no consumer. Phase 2 nulls both columns outright.
--
-- Dropped by lookup rather than by name — it is in no migration file, so it was
-- created by hand on MAIN. (It is `tr_set_final_weight`, BEFORE INSERT.)
-- ---------------------------------------------------------
DO $$
DECLARE t RECORD;
BEGIN
  FOR t IN
    SELECT tg.tgname
    FROM pg_trigger tg
    JOIN pg_class c ON c.oid = tg.tgrelid
    JOIN pg_proc  p ON p.oid = tg.tgfoid
    WHERE c.relname = 'user_aesthetic_events'
      AND p.proname = 'set_final_weight'
      AND NOT tg.tgisinternal
  LOOP
    EXECUTE format('DROP TRIGGER %I ON public.user_aesthetic_events', t.tgname);
    RAISE NOTICE 'STEP 0: dropped broken trigger % (set_final_weight)', t.tgname;
  END LOOP;
END $$;

DROP FUNCTION IF EXISTS public.set_final_weight();

-- ---------------------------------------------------------
-- STEP 1: the columns, and the backfill.
--
-- `building_bbl` is misnamed and has been since the item-5 key rewrite — the
-- VALUE in it is a BIN. It is kept, populated, and granted so that shipped
-- builds keep working; `entity_id` is the name that is actually true. The old
-- column is retired in the contract phase, once builds have drained.
-- ---------------------------------------------------------
ALTER TABLE public.user_aesthetic_events
  ADD COLUMN IF NOT EXISTS entity_type TEXT,
  ADD COLUMN IF NOT EXISTS entity_id   TEXT;

UPDATE public.user_aesthetic_events
SET entity_type = 'building',
    entity_id   = building_bbl
WHERE entity_id IS NULL
  AND building_bbl IS NOT NULL;

-- A non-building event has no BBL. If the column is NOT NULL today, every lore
-- or place event would fail the constraint. No-op when already nullable.
ALTER TABLE public.user_aesthetic_events
  ALTER COLUMN building_bbl DROP NOT NULL;

-- The idempotency guard and the opposing-delete both look up
-- (user_id, entity_type, entity_id, event_type). Without this they seq-scan.
CREATE INDEX IF NOT EXISTS idx_uae_user_entity
  ON public.user_aesthetic_events (user_id, entity_type, entity_id, event_type);

-- Per-source base rates are grouped by (user_id, entity_type) on every
-- process call.
CREATE INDEX IF NOT EXISTS idx_uae_user_entity_type
  ON public.user_aesthetic_events (user_id, entity_type);

COMMENT ON COLUMN public.user_aesthetic_events.entity_type IS
  'What kind of thing this event is about: building | place | lore_event | plaque | block | lore_theme. Joins aesthetic_signal_map with event_type. Filled by trigger for old clients that only send building_bbl.';
COMMENT ON COLUMN public.user_aesthetic_events.entity_id IS
  'Identifier of the entity within its type. For entity_type=building this is a BIN (7 digits), NOT a BBL.';
COMMENT ON COLUMN public.user_aesthetic_events.building_bbl IS
  'LEGACY NAME, still live. Holds a BIN, not a BBL (renaming it was the point of 6b). Mirrored to/from entity_id by the trigger so shipped builds keep inserting. Drop once old builds have drained.';

-- ---------------------------------------------------------
-- STEP 2: keep the old and new keys in sync, in both directions.
--
-- Old build  -> sends building_bbl only    -> gets ('building', <bbl value>).
-- New build  -> sends entity_type/entity_id -> building_bbl mirrored for
--               building events so anything still reading the old column keeps
--               working; left NULL for lore/place, which have no BBL.
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public.aesthetic_event_fill_entity()
RETURNS TRIGGER AS $$
BEGIN
  NEW.entity_type := COALESCE(NEW.entity_type, 'building');

  IF NEW.entity_id IS NULL THEN
    NEW.entity_id := NEW.building_bbl;
  ELSIF NEW.entity_type = 'building' AND NEW.building_bbl IS NULL THEN
    NEW.building_bbl := NEW.entity_id;
  END IF;

  -- INSERT only. A new event with no key is a client bug and must fail loudly.
  -- On UPDATE it must NOT raise: five dwell events from Dec 2025 predate the key
  -- discipline and carry no building_bbl at all, and
  -- rebuild_aesthetic_profiles_preserving_quiz() opens with a table-wide
  -- `UPDATE user_aesthetic_events SET processed = FALSE`, so an UPDATE-time
  -- raise aborts every future replay. Those rows carry no aesthetic_vector, so
  -- they score nothing either way.
  IF TG_OP = 'INSERT' AND NEW.entity_id IS NULL THEN
    RAISE EXCEPTION 'user_aesthetic_events: event with no entity_id and no building_bbl (user %, type %)',
      NEW.user_id, NEW.event_type;
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_aesthetic_event_fill_entity ON public.user_aesthetic_events;
CREATE TRIGGER trg_aesthetic_event_fill_entity
  BEFORE INSERT OR UPDATE ON public.user_aesthetic_events
  FOR EACH ROW EXECUTE FUNCTION public.aesthetic_event_fill_entity();

-- The client must be able to write the new columns (and read them back for its
-- duplicate guard). Column grants, not a table grant — the weight columns stay
-- exactly as restricted as the phase-2 revoke will leave them.
GRANT INSERT (entity_type, entity_id) ON public.user_aesthetic_events TO authenticated;
GRANT SELECT (entity_type, entity_id) ON public.user_aesthetic_events TO authenticated;

-- ---------------------------------------------------------
-- STEP 3: the signal map. Rows, not a CASE in a function body.
--
-- `(entity_type, event_type) -> contribution` as data, so revising the model is
-- an UPDATE plus a replay rather than a function rebuild. Precedent:
-- aesthetic_event_weights and kit_mood_weights are both already server-owned
-- weight tables; this supersedes the former, which is keyed on event_type alone
-- and therefore cannot express "a save means something different for a lore
-- event than for a building".
--
-- `subspace` is what stops a lore read from being silently treated as an
-- architectural preference:
--   archetype     -> moves the 9-dim archetype vector (needs an aesthetic
--                    vector on the event; without one it moves nothing)
--   lore_category -> moves the lore subspace only
--   affinity_only -> counts toward how much the user engages with this source,
--                    and nothing else
-- ---------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.aesthetic_signal_map (
  entity_type TEXT NOT NULL,
  event_type  TEXT NOT NULL,
  weight      DOUBLE PRECISION NOT NULL,
  subspace    TEXT NOT NULL DEFAULT 'archetype'
              CHECK (subspace IN ('archetype', 'lore_category', 'affinity_only')),
  note        TEXT,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (entity_type, event_type)
);

-- Building rows are copied FROM the existing table rather than retyped, so the
-- two cannot disagree at seed time. These numbers are tuned against the EWMA
-- processor's ~0.5-0.7% per-event budget at weight 1.0; do not retype them.
INSERT INTO public.aesthetic_signal_map (entity_type, event_type, weight, subspace, note)
SELECT 'building', w.event_type, w.weight, 'archetype', w.note
FROM public.aesthetic_event_weights w
ON CONFLICT (entity_type, event_type) DO NOTHING;

-- Non-building rows. These are STARTING VALUES, not fitted ones, and they are
-- deliberately confined to subspaces where they cannot contaminate the
-- archetype vector. The cross-type coefficient is NOT one of these numbers —
-- it is derived per user in STEP 5 from observed engagement.
INSERT INTO public.aesthetic_signal_map (entity_type, event_type, weight, subspace, note) VALUES
  ('lore_event', 'lore_open',       0.05, 'lore_category', 'Opened a lore card. Weakest positive; opening is close to free.'),
  ('lore_event', 'lore_dwell_15s',  0.10, 'lore_category', 'Read it rather than bounced.'),
  ('lore_event', 'lore_save',       0.20, 'lore_category', 'Deliberate, revisitable intent. Mirrors building_save.'),
  ('lore_event', 'lore_share',      0.10, 'lore_category', 'Positive but partly social.'),
  ('lore_theme', 'lore_theme_pick', 0.50, 'lore_category', 'Explicit stated preference from TuneKitSheet. Strong, but below a physical visit: saying is cheaper than going.'),
  ('lore_theme', 'lore_theme_drop', -0.50, 'lore_category', 'Explicit de-selection. Symmetric with the pick.'),
  ('place',      'place_open',      0.00, 'affinity_only', 'Counts as engagement with places. Scores nothing: a place has no archetype vector and no lore category.'),
  ('place',      'place_save',      0.00, 'affinity_only', 'As above.'),
  ('plaque',     'plaque_stop',     0.00, 'affinity_only', 'Physically stopping at a plaque. Zero-scored for now; a real signal once plaques carry a vector.')
ON CONFLICT (entity_type, event_type) DO UPDATE
  SET weight = EXCLUDED.weight,
      subspace = EXCLUDED.subspace,
      note = EXCLUDED.note,
      updated_at = NOW();

-- Legacy event types, carried over from the `valid_event_type` CHECK that STEP
-- 3b replaces. Weight 0 / affinity_only: they remain legal to insert and count
-- as engagement, but score nothing. None of them has ever been written (the
-- table holds exactly four types), so this is about not breaking an insert path
-- we cannot see from the repo, not about scoring them.
INSERT INTO public.aesthetic_signal_map (entity_type, event_type, weight, subspace, note) VALUES
  ('building', 'quiz_answer',     0.0, 'affinity_only', 'LEGACY. The quiz seeds raw_scores directly; it does not flow through events.'),
  ('building', 'building_dwell',  0.0, 'affinity_only', 'LEGACY. Superseded by dwell_time_15s.'),
  ('building', 'add_note',        0.0, 'affinity_only', 'LEGACY. Never written.'),
  ('building', 'route_complete',  0.0, 'affinity_only', 'LEGACY. Never written.'),
  ('building', 'detail_view',     0.0, 'affinity_only', 'LEGACY. Never written.'),
  ('building', 'quick_dismiss',   0.0, 'affinity_only', 'LEGACY. Never written.'),
  ('building', 'dwell_time_30s',  0.0, 'affinity_only', 'LEGACY. Never written.'),
  ('building', 'dwell_time_60s+', 0.0, 'affinity_only', 'LEGACY. Never written.'),
  ('building', 'like',            0.0, 'affinity_only', 'LEGACY unprefixed form. Never written.'),
  ('building', 'unlike',          0.0, 'affinity_only', 'LEGACY unprefixed form. Never written.'),
  ('building', 'dislike',         0.0, 'affinity_only', 'LEGACY unprefixed form. Never written.'),
  ('building', 'dwell_15',        0.0, 'affinity_only', 'LEGACY unprefixed form. Never written.'),
  ('building', 'dwell_30',        0.0, 'affinity_only', 'LEGACY unprefixed form. Never written.'),
  ('building', 'dwell_60',        0.0, 'affinity_only', 'LEGACY unprefixed form. Never written.')
ON CONFLICT (entity_type, event_type) DO NOTHING;

ALTER TABLE public.aesthetic_signal_map ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.aesthetic_signal_map FROM anon, authenticated, PUBLIC;

-- ---------------------------------------------------------
-- STEP 3b: the signal map becomes the ONLY definition of a legal event.
--
-- `valid_event_type` was a hardcoded CHECK whitelist of 19 event_type strings.
-- It had drifted from the client in both directions, and both failures were
-- silent:
--
--   * `building_share` is emitted by BuildingInfoView and is NOT in the
--     whitelist, so every share event ever sent was rejected. Zero rows.
--   * `building_scan` IS in the whitelist and has zero rows for a different
--     reason: every call site passes a subtype, so the `default:` branch that
--     produces it is dead code. The weight-1.0 "dominant signal" that all the
--     other weights are expressed relative to has never been recorded once.
--
-- A whitelist in a CHECK cannot be joined against, so nothing could ever notice
-- the drift. Replacing it with a foreign key onto aesthetic_signal_map makes
-- the map the single source of truth and converts the failure from silent to
-- loud: an event type with no map row now fails AT INSERT with an FK violation,
-- instead of inserting happily and scoring 0 inside the processor where only a
-- RAISE WARNING in the Postgres log would mark it.
--
-- This is a deliberate trade. A new event type in Swift without a matching map
-- row is now a hard insert failure rather than a silent zero. That is the
-- correct direction: this table has now produced three separate silent-drop
-- bugs (the trigger, the share whitelist, the dead scan branch), and every one
-- of them survived because nothing ever failed loudly.
-- ---------------------------------------------------------
ALTER TABLE public.user_aesthetic_events
  DROP CONSTRAINT IF EXISTS valid_event_type;

ALTER TABLE public.user_aesthetic_events
  DROP CONSTRAINT IF EXISTS user_aesthetic_events_signal_fk;

ALTER TABLE public.user_aesthetic_events
  ADD CONSTRAINT user_aesthetic_events_signal_fk
  FOREIGN KEY (entity_type, event_type)
  REFERENCES public.aesthetic_signal_map (entity_type, event_type);

COMMENT ON TABLE public.aesthetic_signal_map IS
  'Server-owned (entity_type, event_type) -> contribution. Supersedes aesthetic_event_weights, which is keyed on event_type alone. Retune here, then run rebuild_aesthetic_profiles_preserving_quiz(). A missing row scores 0 and warns.';

COMMENT ON TABLE public.aesthetic_event_weights IS
  'SUPERSEDED by aesthetic_signal_map (2026-08-10, item 6b), which adds entity_type and subspace. Kept only as the source the building rows were seeded from. Editing it no longer affects scoring.';

-- ---------------------------------------------------------
-- STEP 4: the fitted cross-type signal.
--
-- `share` is the user's own engagement mass in that source as a fraction of
-- their total. This is the number a later cross-type ranking fits against, and
-- the number the UI can already use to decide how much of each type to surface.
--
-- Recomputed from full history on every process call rather than accumulated
-- incrementally — that makes it replay-safe and drift-free, and a user has
-- tens-to-hundreds of events, not millions.
-- ---------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.user_entity_affinity (
  user_id       UUID NOT NULL,
  entity_type   TEXT NOT NULL,
  event_count   INT NOT NULL DEFAULT 0,
  weighted_mass DOUBLE PRECISION NOT NULL DEFAULT 0,
  share         DOUBLE PRECISION NOT NULL DEFAULT 0,
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, entity_type)
);

CREATE TABLE IF NOT EXISTS public.user_lore_category_affinity (
  user_id       UUID NOT NULL,
  category      TEXT NOT NULL,
  weighted_mass DOUBLE PRECISION NOT NULL DEFAULT 0,
  share         DOUBLE PRECISION NOT NULL DEFAULT 0,
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, category)
);

ALTER TABLE public.user_entity_affinity       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_lore_category_affinity ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.user_entity_affinity        FROM anon, authenticated, PUBLIC;
REVOKE ALL ON TABLE public.user_lore_category_affinity FROM anon, authenticated, PUBLIC;

COMMENT ON TABLE public.user_entity_affinity IS
  'Per-user engagement mass by entity_type, 90-day half-life, recomputed from full history by process_aesthetic_events_for_user. The fitted alternative to a hand-set cross-type coefficient. Read through get_user_taste_affinity(), not directly.';
COMMENT ON TABLE public.user_lore_category_affinity IS
  'Lore taste as its OWN subspace, not blended into the 9-dim archetype vector. Whether the two are actually separate axes is an open empirical question (item 6 decision 5) — keeping them apart is what makes it answerable.';

-- ---------------------------------------------------------
-- STEP 5: the processor.
--
-- Body is the phase-1 version with four changes, each marked CHANGED/NEW:
--   1. weight resolves through aesthetic_signal_map on (entity_type, event_type)
--   2. per-source normalization (item 6 decision 3)
--   3. only subspace='archetype' events touch raw_scores
--   4. affinity tables recomputed from full history at the end
-- The EWMA itself — lambda, the >=0 clamp, prior 1.0, the confidence curve — is
-- untouched. If you edit the model, keep this in sync with
-- 20260718_aesthetic_ewma_MAIN_DB.sql.
--
-- PER-SOURCE NORMALIZATION (decision 3)
-- A bar like and a building scan are not commensurable: base rates differ by
-- orders of magnitude, so 200 lore reads swamp 5 scans on raw count alone even
-- when the per-event weights are right. Each event is therefore scaled against
-- that user's OWN base rate for that source:
--
--     norm(t) = clamp( sqrt( mean_over_sources(n) / n(t) ), 0.25, 4.0 )
--
-- Total mass from a source grows with sqrt(n) instead of n. Concretely: 200
-- lore reads against 5 scans stop counting 40x and start counting ~6x — still
-- more, because the user genuinely did more of it, but no longer drowning. The
-- clamp stops a single event in a brand-new source from arriving as a spike.
--
-- Two properties worth knowing:
--   * With one source it is exactly 1.0, so this changes nothing until
--     multi-entity events actually flow.
--   * The base rate is measured over the user's full history, so it is constant
--     across a replay. An as-of-event base rate would be more principled and is
--     not worth the complexity; it would also make rebuilds non-idempotent.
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
  v_subspace TEXT;
  v_lambda DOUBLE PRECISION;                   -- per-event EWMA forget factor
  v_unmapped_keys TEXT[];
  -- NEW (6b)
  v_confidence_floor DOUBLE PRECISION := 10;
  v_entity_type TEXT;
  v_source_counts JSONB := '{}'::jsonb;
  v_subspace_means JSONB := '{}'::jsonb;
  v_source_n DOUBLE PRECISION;
  v_mean_n DOUBLE PRECISION;
  v_norm DOUBLE PRECISION;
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

  -- A user who answered the quiz is not a blank slate. 30 matches the quiz-alone
  -- branch of calculate_aesthetic_profile. This floor comes from
  -- 20260810_confidence_quiz_floor_MAIN_DB.sql and MUST be carried into any
  -- rewrite of this function -- the first draft of 6b was built on the phase-1
  -- body, which predates it, and silently sent every quiz completer back to 10.
  IF EXISTS (SELECT 1 FROM public.quiz_responses WHERE user_id = p_user_id) THEN
    v_confidence_floor := 30;
  END IF;

  v_raw_scores    := v_profile.raw_scores;
  v_action_counts := v_profile.action_counts;
  v_confidence    := v_profile.confidence;

  v_lambda := 0.985 + 0.010 * LEAST(1.0, GREATEST(0.0, v_confidence / 95.0));

  -- NEW (6b): per-source base rates, over the user's whole history. One
  -- grouped read, then the loop is pure arithmetic.
  WITH c AS (
    SELECT m.subspace AS sub,
           COALESCE(e.entity_type, 'building') AS et,
           COUNT(*)::DOUBLE PRECISION AS n
    FROM user_aesthetic_events e
    JOIN public.aesthetic_signal_map m
      ON m.entity_type = COALESCE(e.entity_type, 'building')
     AND m.event_type  = e.event_type
    WHERE e.user_id = p_user_id
    GROUP BY 1, 2
  )
  SELECT COALESCE(jsonb_object_agg(c.sub || '|' || c.et, c.n), '{}'::jsonb)
    INTO v_source_counts FROM c;

  WITH c AS (
    SELECT m.subspace AS sub,
           COALESCE(e.entity_type, 'building') AS et,
           COUNT(*)::DOUBLE PRECISION AS n
    FROM user_aesthetic_events e
    JOIN public.aesthetic_signal_map m
      ON m.entity_type = COALESCE(e.entity_type, 'building')
     AND m.event_type  = e.event_type
    WHERE e.user_id = p_user_id
    GROUP BY 1, 2
  ), s AS (
    SELECT c.sub, AVG(c.n) AS a FROM c GROUP BY c.sub
  )
  SELECT COALESCE(jsonb_object_agg(s.sub, s.a), '{}'::jsonb)
    INTO v_subspace_means FROM s;

  FOR v_events IN
    SELECT * FROM user_aesthetic_events
    WHERE user_id = p_user_id AND processed = FALSE
    ORDER BY event_timestamp ASC
    LIMIT p_batch_size
  LOOP
    v_events_processed := v_events_processed + 1;
    v_event_uuids := array_append(v_event_uuids, v_events.event_uuid);

    v_entity_type := COALESCE(v_events.entity_type, 'building');

    -- CHANGED (6b): weight and subspace resolve through the signal map on the
    -- (entity_type, event_type) pair. The row's own base_weight/final_weight
    -- remain deliberately unread — they are client-authored and forgeable.
    -- An unmapped pair scores 0 and warns, rather than defaulting to a full
    -- scan.
    SELECT m.weight, m.subspace
      INTO v_event_weight, v_subspace
    FROM public.aesthetic_signal_map m
    WHERE m.entity_type = v_entity_type
      AND m.event_type  = v_events.event_type;

    IF v_event_weight IS NULL THEN
      RAISE WARNING 'process_aesthetic_events_for_user: no signal map row for (%, %) (event %) — scored 0',
        v_entity_type, v_events.event_type, v_events.event_uuid;
      v_event_weight := 0;
      v_subspace := 'affinity_only';
    END IF;

    -- NEW (6b): per-source normalization. Exactly 1.0 while a user has only
    -- one source, which is every user today.
    v_source_n := COALESCE((v_source_counts->>(v_subspace || '|' || v_entity_type))::DOUBLE PRECISION, 1);
    v_mean_n   := COALESCE((v_subspace_means->>v_subspace)::DOUBLE PRECISION, 1);
    v_norm := SQRT(GREATEST(v_mean_n, 1) / GREATEST(v_source_n, 1));
    v_norm := LEAST(4.0, GREATEST(0.25, v_norm));
    v_event_weight := v_event_weight * v_norm;

    v_building_profile := COALESCE(v_events.building_aesthetic_profile, v_events.aesthetic_vector);

    -- CHANGED (6b): the archetype vector only moves for archetype-subspace
    -- events. A lore read has no business nudging "modernist" even if a
    -- client attaches a vector to it.
    IF v_subspace = 'archetype' AND v_building_profile IS NOT NULL THEN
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

  -- NEW (6b): affinity, recomputed from full history rather than accumulated.
  -- Recency-weighted with a 90-day half-life so a taste that moved is allowed
  -- to move. Negative-weight events (unlike, theme drop) are floored at 0 for
  -- the mass — an anti-signal says "not this one", not "I engage with this
  -- source less".
  WITH scored AS (
    SELECT COALESCE(e.entity_type, 'building') AS et,
           e.payload->>'category' AS category,
           m.subspace,
           GREATEST(m.weight, 0)
             * EXP(-LN(2) * EXTRACT(EPOCH FROM (NOW() - e.event_timestamp)) / (90 * 86400))
             AS mass
    FROM user_aesthetic_events e
    JOIN public.aesthetic_signal_map m
      ON m.entity_type = COALESCE(e.entity_type, 'building')
     AND m.event_type  = e.event_type
    WHERE e.user_id = p_user_id
  ),
  by_entity AS (
    SELECT et, COUNT(*)::INT AS n, SUM(mass) AS mass FROM scored GROUP BY et
  ),
  tot AS (
    SELECT NULLIF(SUM(mass), 0) AS total FROM by_entity
  )
  INSERT INTO public.user_entity_affinity (user_id, entity_type, event_count, weighted_mass, share, updated_at)
  SELECT p_user_id, b.et, b.n, b.mass,
         COALESCE(b.mass / t.total, 0), NOW()
  FROM by_entity b CROSS JOIN tot t
  ON CONFLICT (user_id, entity_type) DO UPDATE
    SET event_count   = EXCLUDED.event_count,
        weighted_mass = EXCLUDED.weighted_mass,
        share         = EXCLUDED.share,
        updated_at    = NOW();

  -- Lore categories, same treatment, own subspace. Only events the signal map
  -- marks lore_category and that actually carry a category in their payload.
  WITH scored AS (
    SELECT e.payload->>'category' AS category,
           GREATEST(m.weight, 0)
             * EXP(-LN(2) * EXTRACT(EPOCH FROM (NOW() - e.event_timestamp)) / (90 * 86400))
             AS mass
    FROM user_aesthetic_events e
    JOIN public.aesthetic_signal_map m
      ON m.entity_type = COALESCE(e.entity_type, 'building')
     AND m.event_type  = e.event_type
    WHERE e.user_id = p_user_id
      AND m.subspace = 'lore_category'
      AND COALESCE(e.payload->>'category', '') <> ''
  ),
  by_cat AS (
    SELECT category, SUM(mass) AS mass FROM scored GROUP BY category
  ),
  tot AS (
    SELECT NULLIF(SUM(mass), 0) AS total FROM by_cat
  )
  INSERT INTO public.user_lore_category_affinity (user_id, category, weighted_mass, share, updated_at)
  SELECT p_user_id, c.category, c.mass, COALESCE(c.mass / t.total, 0), NOW()
  FROM by_cat c CROSS JOIN tot t
  ON CONFLICT (user_id, category) DO UPDATE
    SET weighted_mass = EXCLUDED.weighted_mass,
        share         = EXCLUDED.share,
        updated_at    = NOW();

  RETURN jsonb_build_object(
    'events_processed', v_events_processed,
    'normalized_scores', v_normalized_scores,
    'confidence', v_confidence,
    'total_weight', v_total_weight,
    'lambda', v_lambda,
    'source_counts', v_source_counts
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

COMMENT ON FUNCTION process_aesthetic_events_for_user IS
  'EWMA aesthetic processor, entity-aware (item 6b). Weight + subspace come from aesthetic_signal_map on (entity_type, event_type); the row''s client-authored weights are ignored. Per-source normalization sqrt(mean_n/n_source) clamped [0.25,4]. Only subspace=archetype events move the 9-dim vector. Recomputes user_entity_affinity and user_lore_category_affinity from full history on every call.';

-- ---------------------------------------------------------
-- STEP 6: what the client is allowed to know.
--
-- Shares, bands, and an ordering — not the signal map, not the weights, not the
-- mass. Same rule as kit_canon_near and similar_buildings_v2: ship rankings,
-- not the inputs to the ranking.
--
-- `is_fitted` is the honest part. Below the threshold there is not enough
-- behaviour to have learned anything, and the caller is told so rather than
-- handed a confident-looking number derived from four taps. A client that sees
-- is_fitted=false should fall back to its neutral default, NOT to a guess.
-- ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_user_taste_affinity()
RETURNS JSONB AS $$
DECLARE
  v_user UUID := auth.uid();
  v_total INT;
  v_entities JSONB;
  v_lore JSONB;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('is_fitted', false, 'entities', '[]'::jsonb, 'lore_categories', '[]'::jsonb);
  END IF;

  SELECT COALESCE(SUM(event_count), 0) INTO v_total
  FROM public.user_entity_affinity WHERE user_id = v_user;

  SELECT COALESCE(jsonb_agg(x ORDER BY (x->>'share')::DOUBLE PRECISION DESC), '[]'::jsonb)
    INTO v_entities
  FROM (
    SELECT jsonb_build_object(
             'entity_type', entity_type,
             'share', ROUND(share::numeric, 4),
             'band', CASE WHEN share >= 0.50 THEN 'high'
                          WHEN share >= 0.15 THEN 'mid'
                          ELSE 'low' END
           ) AS x
    FROM public.user_entity_affinity
    WHERE user_id = v_user
  ) s;

  SELECT COALESCE(jsonb_agg(x ORDER BY (x->>'share')::DOUBLE PRECISION DESC), '[]'::jsonb)
    INTO v_lore
  FROM (
    SELECT jsonb_build_object(
             'category', category,
             'share', ROUND(share::numeric, 4),
             'band', CASE WHEN share >= 0.30 THEN 'high'
                          WHEN share >= 0.10 THEN 'mid'
                          ELSE 'low' END
           ) AS x
    FROM public.user_lore_category_affinity
    WHERE user_id = v_user
  ) s;

  RETURN jsonb_build_object(
    -- 20 is a floor, not a fitted threshold: below it the shares are dominated
    -- by whichever surface the user happened to open first.
    'is_fitted', v_total >= 20,
    'event_count', v_total,
    'entities', v_entities,
    'lore_categories', v_lore
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER STABLE;

REVOKE ALL ON FUNCTION public.get_user_taste_affinity() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_user_taste_affinity() TO authenticated;

COMMENT ON FUNCTION public.get_user_taste_affinity IS
  'The caller''s own engagement mix, as shares + coarse bands, ordered. Never returns the signal map, the weights, or the raw mass. is_fitted=false means too little behaviour to have learned anything — fall back to a neutral default, do not guess.';

-- ---------------------------------------------------------
-- STEP 7: fold the second taste system into the first.
--
-- `profiles.lore_taste` was a disjoint jsonb column written by a 37-line
-- service that never talked to the aesthetic profile — two taste systems, no
-- shared history, no decay, no way for behaviour to ever contradict the stated
-- preference. Backfilled here as explicit `lore_theme_pick` events so it lives
-- on the same timeline as everything else.
--
-- The column stays populated: it is what TuneKitSheet renders as the user's
-- current selection, and a checkbox should show what you actually checked. It
-- is a UI setting now, not a model input.
-- ---------------------------------------------------------
INSERT INTO public.user_aesthetic_events
  (user_id, event_type, entity_type, entity_id, payload, event_timestamp, processed)
SELECT p.id,
       'lore_theme_pick',
       'lore_theme',
       pick,
       jsonb_build_object('category', pick, 'source', 'lore_taste_backfill'),
       -- NOW(), not the profile's created_at. There is no record of WHEN a
       -- pick was made — `lore_taste` is a bare current-state blob with no
       -- history, which was one of the reasons to stop treating it as the
       -- model. Stamping it with account creation would run it through the
       -- 90-day half-life and decay a preference the user still holds today to
       -- roughly zero on any older account. A currently-checked box is current
       -- evidence.
       NOW(),
       FALSE
FROM public.profiles p
CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(p.lore_taste->'picks', '[]'::jsonb)) AS pick
WHERE NOT EXISTS (
  SELECT 1 FROM public.user_aesthetic_events e
  WHERE e.user_id = p.id
    AND e.event_type = 'lore_theme_pick'
    AND e.entity_type = 'lore_theme'
    AND e.entity_id = pick
);

COMMENT ON COLUMN public.profiles.lore_taste IS
  'UI STATE, not a model input (since 2026-08-10, item 6b). Renders the current selection in TuneKitSheet. The signal itself lives in user_aesthetic_events as lore_theme_pick events and is scored into user_lore_category_affinity.';

commit;

-- ---------------------------------------------------------
-- STEP 8: replay, so the affinity tables get populated for existing users.
-- Run SEPARATELY, after the transaction above commits.
--
-- Quiz-preserving rebuild ONLY. reprocess_all_aesthetic_profiles() zeroes
-- raw_scores, which under EWMA is where the quiz seed lives.
--
--   SELECT * FROM rebuild_aesthetic_profiles_preserving_quiz();
--
-- The 34 events still keyed to an unresolvable BBL (11 ambiguous lots, 23 not
-- found; list at the foot of 20260806_aesthetic_key_backfill_MAIN_DB_BLOCKS.sql)
-- are replayed along with everything else. They are wrong but inert — they
-- carry a vector for a building that is not the one the user looked at. Exclude
-- them from any TRAINING pull; there is no need to exclude them here.
-- ---------------------------------------------------------

-- ---------------------------------------------------------
-- STEP 9: VERIFY.
--
-- 9a. The no-op property. Profiles must be UNCHANGED by this migration, because
--     every event today is a building event and the normalizer is therefore
--     exactly 1.0. Snapshot BEFORE running step 8, compare after. Expect zero
--     rows out of the comparison.
--
--     NOT a TEMP table: the Supabase SQL editor opens a new connection per run,
--     so a temp table is gone before you can compare against it. Ordinary table,
--     dropped in step 10.
--
--       -- run this BEFORE the migration transaction above
--       CREATE TABLE public.before_6b_profiles AS
--       SELECT user_id, normalized_scores, confidence FROM user_aesthetic_profiles;
--
--       -- run this AFTER step 8
--       SELECT b.user_id, b.normalized_scores AS before, a.normalized_scores AS after
--       FROM public.before_6b_profiles b JOIN user_aesthetic_profiles a USING (user_id)
--       WHERE b.normalized_scores IS DISTINCT FROM a.normalized_scores;
--
-- 9b. Every event has an entity. Expect 0:
--       SELECT COUNT(*) FROM user_aesthetic_events
--       WHERE entity_id IS NULL OR entity_type IS NULL;
--
-- 9c. No event falls through the signal map — a missing pair scores 0 silently.
--     Expect ZERO rows:
--       SELECT DISTINCT COALESCE(e.entity_type,'building') AS entity_type, e.event_type
--       FROM user_aesthetic_events e
--       LEFT JOIN aesthetic_signal_map m
--         ON m.entity_type = COALESCE(e.entity_type,'building')
--        AND m.event_type  = e.event_type
--       WHERE m.event_type IS NULL;
--
-- 9d. Old clients still insert. This is the one that matters most — it is what
--     the trigger exists for, and a wrong answer here means shipped builds stop
--     collecting taste with nothing but a console print to show for it.
--
--     `auth.uid()` is NULL in the SQL editor, so borrow a real user_id. The
--     whole thing rolls back, so it writes nothing. Expect one row reading
--     ('building', '1234567', '1234567'):
--
--       BEGIN;
--       INSERT INTO user_aesthetic_events (user_id, event_type, building_bbl, aesthetic_vector, event_timestamp)
--       SELECT user_id, 'building_like', '1234567', '{"modernist":50}'::jsonb, NOW()
--       FROM user_aesthetic_profiles LIMIT 1;
--
--       SELECT entity_type, entity_id, building_bbl
--       FROM user_aesthetic_events
--       WHERE building_bbl = '1234567'
--       ORDER BY event_timestamp DESC LIMIT 1;
--       ROLLBACK;
--
-- 9e. The tuning is not client-readable. Expect all false:
--       SELECT has_table_privilege('authenticated', 'public.aesthetic_signal_map', 'SELECT'),
--              has_table_privilege('authenticated', 'public.user_entity_affinity', 'SELECT'),
--              has_table_privilege('anon',          'public.aesthetic_signal_map', 'SELECT');
--
-- 9f. The affinity RPC answers, and admits when it has nothing. Expect
--     is_fitted=false for a new account, true once past 20 events:
--       SELECT public.get_user_taste_affinity();
--
-- 9g. Lore taste actually moved across. Expect one event per pick per profile:
--       SELECT COUNT(*) FROM user_aesthetic_events WHERE event_type = 'lore_theme_pick';
--       SELECT * FROM user_lore_category_affinity ORDER BY share DESC LIMIT 20;
--
-- ---------------------------------------------------------
-- STEP 10: drop the snapshot, once 9a has passed.
--
--       DROP TABLE IF EXISTS public.before_6b_profiles;
--
-- Keep it until then. It is the only way back to a before-picture if the
-- rebuild produces something that looks wrong.
--
-- ---------------------------------------------------------
-- AFTER THIS: THE CONTRACT PHASE, NOT YET
--
-- Do NOT drop `building_bbl` or make `entity_id` NOT NULL until builds that
-- send only the old column have drained — same wait, and the same reason, as
-- the weights rollout's phase 2. Both contracts can be done in one pass once
-- the drain check in docs/aesthetic_weights_rollout.md step 4 returns 0.
-- ---------------------------------------------------------
