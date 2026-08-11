-- Make the like/unlike opposing-delete actually work. Target: MAIN (gzzvhmmywaaxljpmoacm).
--
-- THE BUG
-- AestheticService.swift:181-190 deletes the opposing event client-side:
--
--   _ = try? await SupabaseService.shared.client
--       .from("user_aesthetic_events")
--       .delete()
--       .eq("user_id", value: userId)
--       .eq("building_bbl", value: cleanedBin)
--       .eq("event_type", value: opposingType)
--       .execute()
--
-- user_aesthetic_events has exactly two RLS policies — INSERT and SELECT. There
-- is no DELETE policy, so under RLS this matches zero rows. PostgREST returns
-- success with 0 rows affected rather than an error, and the call is wrapped in
-- `try?`, so it fails completely silently. It has never worked.
--
-- EVIDENCE (2026-08-10)
-- The step-2 backfill cleaned every historic opposing violation to 0. Four days
-- later the live table was back to opposing_violations = 1 — a fresh like/unlike
-- pair the app failed to reconcile.
--
-- WHY NOT JUST ADD A DELETE POLICY
-- A blanket DELETE policy would work, but it lets any client delete any of its
-- own rows — including scan events, which are the one genuinely non-replicable
-- asset in this system. A narrow SECURITY DEFINER RPC deletes only the opposing
-- like/unlike row and nothing else, so the scan corpus stays append-only from
-- the client's point of view. Same pattern as the five scan RPCs.
--
-- IDENTITY
-- Unlike BUILDINGS, MAIN issues the user's JWT, so auth.uid() is a real identity
-- here. The user_id is taken from auth.uid() and is NOT a parameter — a caller
-- cannot pass someone else's id and delete their events.

begin;

CREATE OR REPLACE FUNCTION public.delete_opposing_aesthetic_event(
  p_bin           text,
  p_opposing_type text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_deleted integer := 0;
BEGIN
  -- Unauthenticated callers get a no-op, not an error: guests log events too.
  IF v_uid IS NULL THEN
    RETURN 0;
  END IF;

  -- Whitelist. Without this the function is a generic delete-any-event-type
  -- primitive, which is exactly what we are refusing to grant.
  IF p_opposing_type NOT IN ('building_like', 'building_unlike') THEN
    RAISE EXCEPTION 'delete_opposing_aesthetic_event: unsupported event_type %', p_opposing_type;
  END IF;

  IF p_bin IS NULL OR p_bin !~ '^[0-9]{7}$' THEN
    RETURN 0;
  END IF;

  DELETE FROM public.user_aesthetic_events
   WHERE user_id      = v_uid
     AND building_bbl = p_bin
     AND event_type   = p_opposing_type;

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  RETURN v_deleted;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_opposing_aesthetic_event(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_opposing_aesthetic_event(text, text) TO authenticated;

COMMENT ON FUNCTION public.delete_opposing_aesthetic_event IS
  'Deletes the caller''s opposing like/unlike row for one building. user_id comes from auth.uid(), never a parameter. Event type is whitelisted to like/unlike so this cannot be used to delete scan events. Replaces a client-side DELETE that RLS silently denied.';

commit;

-- ── Verify ───────────────────────────────────────────────────────────────────
-- Should be 0 both before and after the client change ships:
--   select count(*) from (
--     select 1 from public.user_aesthetic_events
--      where event_type in ('building_like','building_unlike')
--        and building_bbl is not null
--      group by user_id, building_bbl having count(*) > 1) x;
--
-- Clear the one violation that accumulated since the backfill:
--   delete from public.user_aesthetic_events e
--    using (
--      select event_uuid,
--             row_number() over (
--               partition by user_id, building_bbl
--               order by coalesce(event_timestamp, created_at) desc, event_uuid desc
--             ) as rn
--        from public.user_aesthetic_events
--       where event_type in ('building_like','building_unlike')
--         and building_bbl is not null
--    ) d
--    where e.event_uuid = d.event_uuid and d.rn > 1;
