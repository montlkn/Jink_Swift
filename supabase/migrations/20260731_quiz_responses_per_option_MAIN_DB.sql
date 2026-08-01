-- ============================================================
-- 20260731 — quiz_responses: one row per OPTION, not per question
-- RUN ON MAIN DB (gzzvhmmywaaxljpmoacm)
--
-- Why: the swipe deck shows a themed ROUND of 3-5 images that all share one
-- question_id, and each image is swiped independently. The legacy schema
-- allowed only one response row per (user_id, question_id), so submitting a
-- round either violated that constraint or collapsed 5 swipes into 1.
-- The client upsert (ON CONFLICT user_id,question_id) failed outright with
-- "ON CONFLICT DO UPDATE command cannot affect row a second time", which left
-- the quiz unable to complete.
--
-- Fix: uniqueness moves to (user_id, selected_option_id).
-- ============================================================

BEGIN;

-- 1. Collapse any pre-existing duplicate option rows (keeps the newest).
DELETE FROM public.quiz_responses a
USING public.quiz_responses b
WHERE a.user_id = b.user_id
  AND a.selected_option_id = b.selected_option_id
  AND a.ctid < b.ctid;

-- 2. Drop every legacy unique constraint/index keyed on (user_id, question_id).
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT c.conname
    FROM pg_constraint c
    JOIN pg_class t ON t.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    WHERE n.nspname = 'public'
      AND t.relname = 'quiz_responses'
      AND c.contype IN ('u','p')
      AND (
        SELECT array_agg(att.attname::text ORDER BY att.attname)
        FROM unnest(c.conkey) k
        JOIN pg_attribute att ON att.attrelid = c.conrelid AND att.attnum = k
      ) = ARRAY['question_id','user_id']
  LOOP
    EXECUTE format('ALTER TABLE public.quiz_responses DROP CONSTRAINT %I', r.conname);
  END LOOP;
END $$;

DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT indexname FROM pg_indexes
    WHERE schemaname = 'public'
      AND tablename = 'quiz_responses'
      AND indexdef ILIKE '%UNIQUE%'
      AND indexdef ILIKE '%question_id%'
      AND indexdef ILIKE '%user_id%'
      AND indexdef NOT ILIKE '%selected_option_id%'
  LOOP
    EXECUTE format('DROP INDEX IF EXISTS public.%I', r.indexname);
  END LOOP;
END $$;

-- 3. New uniqueness: one row per user per option.
CREATE UNIQUE INDEX IF NOT EXISTS quiz_responses_user_option_uidx
  ON public.quiz_responses (user_id, selected_option_id);

-- 4. Lookup index for the profile RPC.
CREATE INDEX IF NOT EXISTS quiz_responses_user_idx
  ON public.quiz_responses (user_id);

COMMIT;

-- Verify:
-- SELECT indexname, indexdef FROM pg_indexes
--  WHERE schemaname='public' AND tablename='quiz_responses';
