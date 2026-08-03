-- SCANS RLS LOCKDOWN — BUILDINGS DB.
-- Run 20260803_security_diagnostic_BUILDINGS_DB.sql first.
--
-- WHY THIS IS THE URGENT ONE
-- `scans` holds gps_lat, gps_lng, gps_accuracy, compass_bearing, phone_pitch
-- and confirmed_at per row, keyed to user_id. That is a timestamped record of
-- where a named person physically stood. If anon holds SELECT on this table,
-- the key shipped inside every copy of the app reads every user's movement
-- history. That is a privacy incident and a CCPA/GDPR problem, independent of
-- any competitive concern about the buildings dataset.
--
-- WHY THIS IS SAFE TO APPLY
-- Every read in the app is already scoped: `.from("scans").eq("user_id", …)`.
-- These policies encode the access pattern the client already uses, so no
-- call site changes. Guest scans are unaffected: they are held in
-- UserDefaults by GuestActivityStore and only written after sign-in, because
-- `scans` has no anon INSERT policy today (see GuestActivityStore.swift:7).
--
-- The backend's /api/scan-photo patches user_photo_url with the service_role
-- key, which bypasses RLS by design. Unaffected.

BEGIN;

ALTER TABLE public.scans ENABLE ROW LEVEL SECURITY;

-- Drop-and-recreate so this migration is idempotent and its policies are the
-- only ones on the table. If the diagnostic showed pre-existing policies you
-- want to keep, remove the matching DROP before running.
DROP POLICY IF EXISTS scans_select_own ON public.scans;
DROP POLICY IF EXISTS scans_insert_own ON public.scans;
DROP POLICY IF EXISTS scans_update_own ON public.scans;

-- Read: only your own scans.
CREATE POLICY scans_select_own ON public.scans
  FOR SELECT TO authenticated
  USING (auth.uid()::text = user_id);

-- Write: only as yourself. Blocks forging scans under another user_id to farm
-- XP, stamps, or achievements, which all read this table.
CREATE POLICY scans_insert_own ON public.scans
  FOR INSERT TO authenticated
  WITH CHECK (auth.uid()::text = user_id);

CREATE POLICY scans_update_own ON public.scans
  FOR UPDATE TO authenticated
  USING (auth.uid()::text = user_id)
  WITH CHECK (auth.uid()::text = user_id);

-- No DELETE policy: deletion is denied for everyone under RLS. Account
-- deletion runs server-side with service_role.

-- anon has no business reading scan history. Revoke everything.
REVOKE ALL ON public.scans FROM anon;

-- Same treatment for scan_metadata if it carries per-user rows. Verify against
-- diagnostic section 2 before uncommenting.
-- ALTER TABLE public.scan_metadata ENABLE ROW LEVEL SECURITY;
-- REVOKE ALL ON public.scan_metadata FROM anon;

COMMIT;

-- VERIFY (expect 0 rows for anon, and three policies on scans):
--   SELECT * FROM information_schema.role_table_grants
--     WHERE table_name = 'scans' AND grantee = 'anon';
--   SELECT policyname, cmd FROM pg_policies WHERE tablename = 'scans';
--
-- THEN SMOKE TEST, in this order, before shipping any build:
--   1. Passport loads scan history      (PassportViewModel.swift:428)
--   2. A new scan records               (ScanRecordService.swift:88)
--   3. Stamps counts are correct        (StampsViewModel.swift:198)
--   4. Walk session reads prior scans   (WalkViewModel.swift:823)
--   5. Guest -> sign-in migration works (GuestActivityStore.migrate)
