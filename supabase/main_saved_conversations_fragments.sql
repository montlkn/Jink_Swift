-- Phase 4.1 — Fragment Cards. Two cached columns on saved_conversations:
--   pull_quote   — single evocative line extracted from the assistant answer
--                  at save time (one Grok call). NULL on legacy rows; the
--                  iOS backfill task fills them on next launch.
--   neighborhood — reverse-geocoded at save time from the building's lat/lng.
--                  NULL for non-building chats (lore, pin, aesthetic_profile).
-- Idempotent. Run on the MAIN Supabase project.

ALTER TABLE saved_conversations
  ADD COLUMN IF NOT EXISTS pull_quote text,
  ADD COLUMN IF NOT EXISTS neighborhood text;
