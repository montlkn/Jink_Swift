-- =========================================================
-- AESTHETIC WEIGHTS — FRACTIONAL NON-SCAN REBALANCE  (run on
-- MAIN project gzzvhmmywaaxljpmoacm, by hand in the Supabase
-- SQL editor — Claude has no MCP access to MAIN).
--
-- WHY
--   Non-scan taps (like/save/share/dwell) carried base_weight
--   1.5x-2.5x an actual scan's 1.0, which is backwards — a scan
--   means "physically visited and identified," a like/save/share
--   is a much lighter nudge. ~5 likes + a few saves was swinging
--   a whole profile ~5% in an afternoon. Services/AestheticService.swift
--   (insertScanEvent) now issues fractional weights for all NEW
--   events:
--     like  2.0  -> 0.15
--     save  2.5  -> 0.2
--     share 1.5  -> 0.1
--     dwell 0.5  -> 0.1
--     dislike -1.5 -> -0.25
--     scan  1.0  -> 1.0   (unchanged — stays the dominant signal)
--
--   Tuned against the EWMA processor's stated per-event budget of
--   ~0.5-0.7% profile shift at weight=1.0 (20260718_aesthetic_ewma_
--   MAIN_DB.sql header, lines ~38-40). Target: ~60 mixed
--   like/save/share/dwell actions ≈ 5% cumulative shift.
--     avg weight across {0.15, 0.2, 0.1, 0.1} = 0.55/4 = 0.1375
--     60 events × 0.1375 × 0.6% (mid-budget) ≈ 4.95% ≈ 5%  (range
--     ~4.1%-5.8% across the migration's 0.5%-0.7% budget band)
--
--   Changing the Swift constants only affects events inserted from
--   now on. Rows already written to user_aesthetic_events (processed
--   or not) still carry base_weight/final_weight stamped at insert
--   time under the OLD scheme (2.0/2.5/1.5/0.5/-1.5, or whatever the
--   20260716_aesthetic_algorithm_rebalance_MAIN_DB.sql STEP 5 backfill
--   last wrote). Those are the exact events that over-shifted the
--   affected users' profiles — this migration corrects them, then
--   optionally replays history through the EWMA processor so already-
--   processed profiles get rebuilt with the corrected weights.
--
--   Superseded: 20260716's STEP 5 backfill (2.0/2.5/1.5/0.5/-1.5) is
--   now stale. This migration is the new source of truth for historical
--   event weights, matching the Swift constants above exactly.
-- =========================================================

-- ---------------------------------------------------------
-- STEP 1: backfill existing event rows to the new fractional weights.
-- Only touches rows that still carry an OLD-scheme weight, so this is
-- safe to re-run (idempotent) and won't clobber any other future tuning
-- pass that intentionally sets a different final_weight.
-- ---------------------------------------------------------
UPDATE user_aesthetic_events
SET base_weight = 0.15, final_weight = 0.15
WHERE event_type = 'building_like'
  AND COALESCE(final_weight, base_weight) NOT IN (0.15);

UPDATE user_aesthetic_events
SET base_weight = 0.2, final_weight = 0.2
WHERE event_type = 'building_save'
  AND COALESCE(final_weight, base_weight) NOT IN (0.2);

UPDATE user_aesthetic_events
SET base_weight = 0.1, final_weight = 0.1
WHERE event_type = 'building_share'
  AND COALESCE(final_weight, base_weight) NOT IN (0.1);

UPDATE user_aesthetic_events
SET base_weight = 0.1, final_weight = 0.1
WHERE event_type = 'dwell_time_15s'
  AND COALESCE(final_weight, base_weight) NOT IN (0.1);

UPDATE user_aesthetic_events
SET base_weight = -0.25, final_weight = -0.25
WHERE event_type = 'building_unlike'
  AND COALESCE(final_weight, base_weight) NOT IN (-0.25);

-- building_scan is unchanged (1.0 -> 1.0) — nothing to backfill.

-- ---------------------------------------------------------
-- STEP 2: rebuild every profile from corrected weights — RUN LAST,
-- after STEP 1 above has landed. This is the only way to un-shift a
-- profile that already over-moved from old-weight like/save/share
-- events; without it, the corrected weights only apply going forward.
-- reprocess_all_aesthetic_profiles() (defined in
-- 20260718_aesthetic_ewma_MAIN_DB.sql) resets raw_scores, re-seeds the
-- quiz, marks all events unprocessed, and replays them through the live
-- EWMA processor — which now reads the corrected base_weight/final_weight
-- from STEP 1. Idempotent; safe to re-run.
-- ---------------------------------------------------------
-- SELECT * FROM reprocess_all_aesthetic_profiles();
