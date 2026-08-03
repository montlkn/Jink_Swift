-- STEP 2 — REVOKE DIRECT TABLE READS. BUILDINGS DB.
--
-- DO NOT RUN THIS UNTIL:
--   1. 20260803_bounded_building_rpcs_BUILDINGS_DB.sql is applied, AND
--   2. a client build using those RPCs is live for every user you care about.
--
-- Older installs still doing `.from("buildings_full_merge_scanning")` break the
-- moment this runs. There is no App Store rollback. Gate on adoption, not on
-- "I updated my simulator."
--
-- After this, the only paths into the dataset are the bounded RPCs, each with a
-- server-enforced LIMIT. Bulk pagination via PostgREST stops working.

BEGIN;

REVOKE SELECT ON public.buildings_full_merge_scanning FROM anon, authenticated;

-- SECURITY DEFINER functions run as owner, so the RPCs keep working.

-- Optional hardening: RLS as belt-and-braces in case a future GRANT is added
-- by accident. With no permissive policy, direct selects return zero rows even
-- if SELECT is somehow re-granted.
ALTER TABLE public.buildings_full_merge_scanning ENABLE ROW LEVEL SECURITY;

COMMIT;

-- VERIFY — expect zero rows:
--   SELECT * FROM information_schema.role_table_grants
--    WHERE table_name = 'buildings_full_merge_scanning'
--      AND grantee IN ('anon','authenticated') AND privilege_type = 'SELECT';
--
-- SMOKE TEST after applying:
--   Explore map pins - search autocomplete - building detail - similar
--   buildings - filtered/facet list - passport landmarks - walk route.
