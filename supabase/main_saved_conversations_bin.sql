-- Phase 4.3 — Orb memory.
--
-- saved_conversations did not carry a BIN, so there was no reliable way for
-- Kit to recognise "the user has chatted about THIS building before". This
-- migration adds a nullable `bin` column and a BIN-only index for the
-- per-building lookup that GrokContext.priorConversations issues.
--
-- Backfill: existing rows stay with bin=NULL. The Swift layer falls back to
-- "ignore prior memory" when bin is null, so legacy rows are inert until
-- the user saves a new chat on the same building (which will carry bin).
--
-- Install on the MAIN Supabase project (the one holding saved_conversations).

ALTER TABLE saved_conversations
  ADD COLUMN IF NOT EXISTS bin text;

CREATE INDEX IF NOT EXISTS idx_saved_conversations_user_bin
  ON saved_conversations(user_id, bin)
  WHERE bin IS NOT NULL;
