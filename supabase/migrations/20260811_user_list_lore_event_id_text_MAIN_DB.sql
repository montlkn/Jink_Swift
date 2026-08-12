-- user_list_lore.lore_event_id: uuid -> text. Target: MAIN (gzzvhmmywaaxljpmoacm).
--
-- ===== APPLIED to MAIN on 2026-08-11 via MCP. =====
--
-- WHAT WAS WRONG
-- Saving a Wikipedia-sourced lore item failed with:
--
--   ERROR 22P02: invalid input syntax for type uuid: "wikipedia-1808763"
--
-- `lore_event_id` was typed `uuid`, but it does not hold a foreign key into
-- `lore_events` -- it holds the id of whatever the user saved, and that id space
-- is heterogeneous by design. Four call sites populate it:
--
--   LoreEventSheet   -> event.id     (a real lore_events uuid)
--   LoreDetailSheet  -> item.id      ("wikipedia-1808763")
--   PlaqueSheet      -> plaque.id
--   PlacePin         -> place id
--
-- Only the first is a uuid. The column type encoded an assumption that was
-- never true, and three of the four save paths have been failing since the
-- unified save layer shipped.
--
-- It was invisible because ListStorageService.pushLore catches and prints:
--   } catch { print("[ListStorageService] pushLore failed: \(error)") }
-- The item still lands in the on-device list and the UI shows it saved, so the
-- only symptom is that it silently fails to sync and is lost on reinstall or on
-- another device. Found 2026-08-11 by reading a console log during unrelated
-- testing -- the fourth silent-write failure found on this project in two days.
--
-- WHY TEXT AND NOT A FK
-- There is no FK here and there should not be: a saved item can be a curated
-- lore event, a Wikipedia article, a plaque or a place, and only one of those
-- lives in a table we own. `text` is the honest type for a cross-source id.
-- The client already agrees -- both CloudLoreInsert and CloudLore declare
-- `lore_event_id: String` -- so nothing on the app side changes.
--
-- SAFETY
-- No foreign key references this column (verified: the table's only constraint
-- is its primary key on `id`). All 16 existing rows hold valid uuids, which
-- cast to text losslessly, so the change is widening-only and no data moves.
-- `id` stays `uuid`: it is generated client-side as UUID().uuidString and is
-- genuinely a uuid.

begin;

ALTER TABLE public.user_list_lore
  ALTER COLUMN lore_event_id TYPE text USING lore_event_id::text;

COMMENT ON COLUMN public.user_list_lore.lore_event_id IS
  'Id of the saved item in ITS OWN source''s id space -- a lore_events uuid, a "wikipedia-<pageid>", a plaque id, or a place id. Deliberately text and deliberately not a foreign key: only one of those sources is a table we own. Was uuid until 2026-08-11, which silently broke every non-curated save.';

commit;

-- ---------------------------------------------------------
-- VERIFY
--
-- 1. Type changed, existing rows intact — expect `text` and 16:
--      SELECT data_type FROM information_schema.columns
--       WHERE table_name = 'user_list_lore' AND column_name = 'lore_event_id';
--      SELECT COUNT(*) FROM public.user_list_lore;
--
-- 2. A non-uuid id now inserts. Rolled back, writes nothing:
--      BEGIN;
--      INSERT INTO public.user_list_lore (id, list_id, user_id, lore_event_id, title)
--      SELECT gen_random_uuid(), list_id, user_id, 'wikipedia-1808763', 'type test'
--      FROM public.user_list_lore LIMIT 1;
--      SELECT lore_event_id FROM public.user_list_lore WHERE title = 'type test';
--      ROLLBACK;
--
-- 3. In the app: open a Wikipedia lore card, save it, and confirm the console
--    no longer prints `pushLore failed`. Then sign in on a second device (or
--    reinstall) and check the item is still in the list — syncing is the thing
--    that was actually broken; the local save always worked, which is why this
--    hid for so long.
-- ---------------------------------------------------------
