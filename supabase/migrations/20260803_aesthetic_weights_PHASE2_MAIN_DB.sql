-- Ranking-input leak cleanup, item 3. Target: MAIN (gzzvhmmywaaxljpmoacm).
--
-- ===== PHASE 2 of 2 — THE CONTRACT. DO NOT RUN THIS YET. =====
--
-- TWO PRECONDITIONS. BOTH. Running this file with either one unmet breaks
-- aesthetic event collection for every user on an old build — their inserts
-- fail with `permission denied for column base_weight`, the taps are lost, and
-- nothing in the app surfaces the failure beyond a print in the console.
--
--   (1) 20260803_aesthetic_server_side_weights_MAIN_DB.sql (PHASE 1) has been
--       applied, so process_aesthetic_events_for_user sources weights from
--       aesthetic_event_weights. Verify:
--         SELECT prosrc LIKE '%aesthetic_event_weights%' AS ok
--         FROM pg_proc WHERE proname = 'process_aesthetic_events_for_user';
--       Expect: t
--
--   (2) A client build that does NOT send base_weight/final_weight has SHIPPED
--       and the old builds have drained. As of this file's authoring that
--       build does not exist — the client change was reverted precisely so
--       phase 1 could go first, and AestheticService.insertScanEvent still
--       populates both columns today. Someone has to make that change, ship it,
--       and wait, before this file is safe. Verify against real traffic:
--         SELECT COUNT(*) AS still_sending
--         FROM public.user_aesthetic_events
--         WHERE created_at > NOW() - INTERVAL '7 days'
--           AND (base_weight IS NOT NULL OR final_weight IS NOT NULL);
--       Expect: 0. Any non-zero means old builds are still writing and this
--       file will break them. Wait.
--
-- Full ordered checklist: docs/aesthetic_weights_rollout.md.
--
-- MAIN-SIDE. NOT APPLIED — Claude has no SQL access to MAIN. Run by hand in the
-- Supabase SQL editor once both preconditions hold.
--
-- WHY THIS PHASE EXISTS AT ALL
-- After phase 1 the forged weights are inert: the processor ignores them. So
-- this phase is not what closes the scoring hole — phase 1 already did that.
-- What it closes is the standing invitation. A writable, readable column named
-- `final_weight` sitting on the events table will eventually be trusted by some
-- future query, backfill or analytics job that does not know the history, and
-- at that point every forged value becomes live again. Removing the grant and
-- nulling the data makes that mistake impossible rather than unlikely.

begin;

-- ---------------------------------------------------------
-- STEP 1: take the columns away from the client.
-- RLS decides which ROWS; grants decide which COLUMNS. The client needs to
-- insert the interaction and to read back event_uuid plus the columns it
-- filters on (user_id, building_bbl, event_type) for the idempotency guard and
-- the like/unlike opposing delete. It never needs the weights, in either
-- direction.
--
-- CHECK FIRST: this assumes the iOS app is the only non-definer writer. If an
-- edge function or a script inserts with the anon/authenticated role and sets
-- other columns, add them to the grant list below or it will start failing with
-- "permission denied for column". Enumerate what is actually being written:
--   SELECT column_name FROM information_schema.columns
--   WHERE table_name = 'user_aesthetic_events' ORDER BY ordinal_position;
-- ---------------------------------------------------------
REVOKE INSERT, UPDATE, SELECT ON TABLE public.user_aesthetic_events FROM anon, authenticated;

-- entity_type / entity_id ARE REQUIRED. Item 6b (2026-08-10) added them and the
-- shipped client writes both on every insert, and reads them back for its
-- duplicate guard. This list predated 6b; without them the REVOKE above would
-- take away grants 6b had added and every insert would fail with
-- "permission denied for column entity_type" -- silently, because
-- AestheticService only prints the error. Exactly the trap described above,
-- which is how it nearly happened.
GRANT INSERT (
  user_id, event_type, event_subtype, building_bbl,
  entity_type, entity_id,
  payload, aesthetic_vector, event_timestamp
) ON TABLE public.user_aesthetic_events TO authenticated;

GRANT SELECT (
  event_uuid, user_id, event_type, event_subtype, building_bbl,
  entity_type, entity_id,
  payload, aesthetic_vector, building_aesthetic_profile,
  processed, processed_at, created_at, event_timestamp
) ON TABLE public.user_aesthetic_events TO authenticated;

-- DELETE is row-level only (no column list) and stays as the RLS policy has it.
GRANT DELETE ON TABLE public.user_aesthetic_events TO authenticated;

-- ---------------------------------------------------------
-- STEP 2: neutralise the stored weights.
-- Nothing has read them since phase 1, but leaving forged values behind invites
-- a future query to trust them. Null them out so their absence is explicit.
--
-- This is destructive and not reversible. If you want the historic values kept
-- for forensics, snapshot first — un-comment:
--   CREATE TABLE public.user_aesthetic_events_weight_archive AS
--   SELECT event_uuid, base_weight, final_weight
--   FROM public.user_aesthetic_events
--   WHERE base_weight IS NOT NULL
--      OR final_weight IS NOT NULL;
--   REVOKE ALL ON TABLE public.user_aesthetic_events_weight_archive
--     FROM anon, authenticated, PUBLIC;
-- ---------------------------------------------------------
-- contextual_weight is deliberately absent from this statement. The column was
-- DROPPED on 2026-07-16 (20260716_aesthetic_algorithm_rebalance_MAIN_DB.sql:197)
-- and naming it here aborts the whole phase-2 transaction with ERROR 42703 --
-- the same trap that had to be removed from the phase-1 migration's COMMENT
-- block, and the same one that broke set_final_weight() for three weeks.
UPDATE public.user_aesthetic_events
SET base_weight = NULL, final_weight = NULL
WHERE base_weight IS NOT NULL
   OR final_weight IS NOT NULL;

COMMENT ON COLUMN public.user_aesthetic_events.base_weight IS
  'DEAD. Never written, never read, not granted to any client role. Weights live in aesthetic_event_weights. Column retained only because dropping it would rewrite the table; do not repurpose it.';
COMMENT ON COLUMN public.user_aesthetic_events.final_weight IS
  'DEAD. See base_weight.';
-- No comment on contextual_weight: the column does not exist (dropped 2026-07-16).

commit;

-- ---------------------------------------------------------
-- AFTER RUNNING PHASE 2
--
-- 1. VERIFY the client cannot set a weight (expect: ERROR, permission denied
--    for column base_weight):
--      SET ROLE authenticated;
--      INSERT INTO public.user_aesthetic_events (user_id, event_type, final_weight)
--      VALUES ('00000000-0000-0000-0000-000000000000', 'building_like', 9999);
--      RESET ROLE;
--
-- 2. VERIFY the client cannot read a weight (expect: false for both):
--      SELECT has_column_privilege('authenticated', 'public.user_aesthetic_events', 'base_weight', 'SELECT'),
--             has_column_privilege('authenticated', 'public.user_aesthetic_events', 'final_weight', 'SELECT');
--
-- 3. VERIFY the client can still do its normal job (expect: true for all):
--      SELECT has_column_privilege('authenticated', 'public.user_aesthetic_events', 'event_type', 'INSERT'),
--             has_column_privilege('authenticated', 'public.user_aesthetic_events', 'aesthetic_vector', 'INSERT'),
--             has_column_privilege('authenticated', 'public.user_aesthetic_events', 'event_uuid', 'SELECT');
--
-- 4. VERIFY no stored weights remain (expect: 0):
--      SELECT COUNT(*) FROM public.user_aesthetic_events
--      WHERE base_weight IS NOT NULL
--         OR final_weight IS NOT NULL;
--
-- 5. SMOKE-TEST THE REAL APP. The grant list above is a guess about which
--    columns the client touches, and a wrong guess shows up as a silent insert
--    failure, not an error the user sees. Like a building in the app, then:
--      SELECT event_type, entity_type, entity_id, event_timestamp
--      FROM public.user_aesthetic_events
--      ORDER BY event_timestamp DESC LIMIT 5;
--    The new event must be there. If it is not, check the Postgres logs for
--    "permission denied for column" and add that column to the GRANT INSERT
--    list. ROLLBACK path if you need it in a hurry:
--      GRANT INSERT, SELECT ON TABLE public.user_aesthetic_events TO authenticated;
-- ---------------------------------------------------------
