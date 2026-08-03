-- SECURITY DIAGNOSTIC — READ ONLY. Run this FIRST, on BUILDINGS.
--
-- Changes nothing. Reports the current RLS/grant posture so the lockdown
-- migrations can be written against reality instead of assumption.
--
-- Run each section and keep the output. Section 2 is the one that decides
-- whether this is a pre-launch cleanup or an active data-exposure problem.

-- ---------------------------------------------------------------------------
-- 1. Which tables have RLS enabled at all?
--    rowsecurity = false on a table granted to anon means the anon key reads
--    every row in it. No policy needed, no auth needed.
-- ---------------------------------------------------------------------------
SELECT
  c.relname            AS table_name,
  c.relrowsecurity     AS rls_enabled,
  c.relforcerowsecurity AS rls_forced,
  (SELECT count(*) FROM pg_policies p
     WHERE p.schemaname = 'public' AND p.tablename = c.relname) AS policy_count
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
ORDER BY c.relrowsecurity ASC, c.relname;

-- ---------------------------------------------------------------------------
-- 2. What can the anon role actually do? THE CRITICAL ONE.
--    Any row here for `scans` with privilege_type = 'SELECT' means anyone
--    holding the shipped anon key can read every user's GPS scan history.
-- ---------------------------------------------------------------------------
SELECT
  table_name,
  grantee,
  string_agg(privilege_type, ', ' ORDER BY privilege_type) AS privileges
FROM information_schema.role_table_grants
WHERE table_schema = 'public'
  AND grantee IN ('anon', 'authenticated')
GROUP BY table_name, grantee
ORDER BY
  CASE WHEN table_name IN ('scans', 'scan_metadata') THEN 0 ELSE 1 END,
  table_name,
  grantee;

-- ---------------------------------------------------------------------------
-- 3. Existing policies, in full. Check whether the USING clauses actually
--    scope to auth.uid() or are permissive `true`.
-- ---------------------------------------------------------------------------
SELECT tablename, policyname, cmd, roles, qual AS using_clause, with_check
FROM pg_policies
WHERE schemaname = 'public'
ORDER BY tablename, cmd;

-- ---------------------------------------------------------------------------
-- 4. Which RPCs are callable by anon, and are any SECURITY DEFINER?
--    A SECURITY DEFINER function granted to anon bypasses RLS by design —
--    each one is an intentional hole and needs to be a deliberate choice.
-- ---------------------------------------------------------------------------
SELECT
  p.proname          AS function_name,
  p.prosecdef        AS security_definer,
  pg_get_function_identity_arguments(p.oid) AS args,
  has_function_privilege('anon', p.oid, 'EXECUTE')          AS anon_can_execute,
  has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_can_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND (has_function_privilege('anon', p.oid, 'EXECUTE')
    OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))
ORDER BY p.prosecdef DESC, p.proname;

-- ---------------------------------------------------------------------------
-- 5. Scale of what is exposed.
-- ---------------------------------------------------------------------------
SELECT
  (SELECT count(*) FROM buildings_full_merge_scanning) AS buildings_rows,
  (SELECT count(*) FROM scans)                          AS scan_rows,
  (SELECT count(DISTINCT user_id) FROM scans WHERE user_id IS NOT NULL) AS distinct_users,
  (SELECT count(*) FROM scans WHERE user_photo_url <> '') AS scans_with_photo;
