-- MAIN DB (gzzvhmmywaaxljpmoacm) — run by hand; Claude has no MAIN access.
--
-- Unified WANT list for every kind of saveable place (building | lore | plaque
-- | wiki | venue | raEvent), replacing the building-only `user_wishlist_buildings`.
-- Keyed on (kind, ref_id): a clean bin, or a lore/plaque/wiki item id.
--
-- Safe/idempotent: creates the new table, backfills existing building rows, and
-- leaves `user_wishlist_buildings` in place. Drop the old table only after the
-- app ships on `user_wishlist` and you've confirmed the backfill.

CREATE TABLE IF NOT EXISTS user_wishlist (
    id          uuid        NOT NULL DEFAULT gen_random_uuid(),
    user_id     uuid        NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    kind        text        NOT NULL,
    ref_id      text        NOT NULL,
    title       text,
    address     text,
    lat         double precision,
    lng         double precision,
    created_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (id),
    UNIQUE (user_id, kind, ref_id)
);

CREATE INDEX IF NOT EXISTS user_wishlist_user_idx ON user_wishlist (user_id);

ALTER TABLE user_wishlist ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own wishlist" ON user_wishlist
    FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "Users can insert own wishlist" ON user_wishlist
    FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "Users can delete own wishlist" ON user_wishlist
    FOR DELETE USING (user_id = auth.uid());

-- Backfill existing building wishlist rows.
INSERT INTO user_wishlist (user_id, kind, ref_id, title, address, lat, lng, created_at)
SELECT user_id, 'building', bin, building_name, address, lat, lng, created_at
FROM user_wishlist_buildings
ON CONFLICT (user_id, kind, ref_id) DO NOTHING;
