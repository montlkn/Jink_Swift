-- Comments on community posts. Mirrors community_posts' RLS shape
-- (20260325_community_posts.sql): read-all, insert/delete own row only.
-- Lives on MAIN — hand-run this in the Supabase SQL editor.

CREATE TABLE IF NOT EXISTS community_post_comments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    post_id UUID NOT NULL REFERENCES community_posts(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    body TEXT NOT NULL CHECK (char_length(body) BETWEEN 1 AND 500),
    created_at TIMESTAMPTZ DEFAULT NOW(),
    is_flagged BOOLEAN DEFAULT FALSE
);

CREATE INDEX idx_community_post_comments_post
    ON community_post_comments (post_id, created_at ASC);

ALTER TABLE community_post_comments ENABLE ROW LEVEL SECURITY;

CREATE POLICY "community_post_comments_read" ON community_post_comments
    FOR SELECT USING (NOT is_flagged);

CREATE POLICY "community_post_comments_insert" ON community_post_comments
    FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY "community_post_comments_delete" ON community_post_comments
    FOR DELETE USING (auth.uid() = user_id);
