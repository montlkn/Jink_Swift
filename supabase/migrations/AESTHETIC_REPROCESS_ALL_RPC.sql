-- =========================================================
-- ADMIN RPC: Reprocess all users' aesthetic profiles
-- Use after any algorithm change to recalibrate everyone.
-- Usage: SELECT * FROM reprocess_all_aesthetic_profiles();
-- =========================================================

CREATE OR REPLACE FUNCTION reprocess_all_aesthetic_profiles()
RETURNS TABLE(user_id UUID, events_processed INT, dominant_archetype TEXT)
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_user UUID;
  v_result JSONB;
BEGIN
  -- Reset all profiles to zero
  UPDATE user_aesthetic_profiles SET
    raw_scores = '{"classicist":0,"romantic":0,"stylist":0,"modernist":0,"industrialist":0,"visionary":0,"pop_culturalist":0,"vernacularist":0,"austerist":0}'::jsonb,
    total_events_processed = 0,
    last_decay_timestamp = NULL;

  -- Mark all events unprocessed
  UPDATE user_aesthetic_events SET processed = FALSE, processed_at = NULL;

  -- Reprocess each user with a large batch size
  FOR v_user IN SELECT DISTINCT uap.user_id FROM user_aesthetic_profiles uap LOOP
    v_result := process_aesthetic_events_for_user(v_user, 1000);
    RETURN QUERY SELECT
      v_user,
      (v_result->>'events_processed')::INT,
      (SELECT key FROM jsonb_each_text(v_result->'normalized_scores') ORDER BY value::numeric DESC LIMIT 1);
  END LOOP;
END;
$$;

COMMENT ON FUNCTION reprocess_all_aesthetic_profiles IS 'Admin utility: resets and reprocesses all users aesthetic profiles. Run after any algorithm change.';
