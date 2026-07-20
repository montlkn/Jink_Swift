-- MAIN DB (gzzvhmmywaaxljpmoacm) — run by hand; Claude has no MAIN access.
--
-- Mixed lists are now first-class: a saved plaque or wiki/Atlas entry must be
-- reopenable, not just refetched lore events. StoredLore now carries the source
-- link + hero image so those sheets can be reconstructed on tap; persist them.

ALTER TABLE user_list_lore ADD COLUMN IF NOT EXISTS source_url text;
ALTER TABLE user_list_lore ADD COLUMN IF NOT EXISTS image_url  text;
