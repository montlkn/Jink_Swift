CREATE TABLE saved_conversations (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    context_title TEXT NOT NULL,
    context_subtitle TEXT NOT NULL,
    context_type TEXT NOT NULL,
    messages JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

ALTER TABLE saved_conversations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can insert their own saved conversations"
    ON saved_conversations FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can view their own saved conversations"
    ON saved_conversations FOR SELECT USING (auth.uid() = user_id);

CREATE POLICY "Users can delete their own saved conversations"
    ON saved_conversations FOR DELETE USING (auth.uid() = user_id);
