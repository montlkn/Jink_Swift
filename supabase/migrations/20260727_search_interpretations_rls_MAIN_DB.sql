-- ============================================================
-- 20260727 — search_interpretations RLS  (MAIN DB, run by hand)
--
-- Finding M4 from docs/security_audit_2026-07-27.md.
--
-- search_interpretations was the ONE table on MAIN with RLS disabled
-- (60 of 61 others were already enabled). With RLS off, the anon key --
-- which ships in every copy of the app -- can INSERT, UPDATE and DELETE
-- as well as read.
--
-- Read exposure is mild: columns are (query, interpretation, created_at)
-- with no user_id, so nothing ties a query back to a person, and the app
-- already serves this content to every user for autocomplete.
--
-- The WRITE side is the real problem. Rows land in the search
-- autocomplete of every user's Explore tab (ExploreViewModel.swift:724,
-- loadQueryCompletions), so anon write access is a content-injection and
-- defacement path.
--
-- Fix: reads stay open, client writes go away. No INSERT/UPDATE/DELETE
-- policy is defined on purpose -- the Railway ingest writer uses a
-- service_role key, which bypasses RLS and keeps working.
--
-- >>> BEFORE RUNNING: confirm the Railway writer uses the service_role
-- >>> key, not the anon key. If it uses anon, this silently breaks
-- >>> ingestion -- writes return 204 with 0 rows affected and no error,
-- >>> the same failure mode this project hit before.
-- ============================================================

alter table public.search_interpretations enable row level security;

drop policy if exists "anyone can read query completions"
  on public.search_interpretations;

create policy "anyone can read query completions"
  on public.search_interpretations
  for select
  to anon, authenticated
  using (true);

-- ------------------------------------------------------------
-- Verify: autocomplete still reads, clients can no longer write.
-- ------------------------------------------------------------
-- Expect rls_enabled = t, policies = 1
--
-- select c.relname, c.relrowsecurity as rls_enabled, count(p.polname) as policies
-- from pg_class c
-- join pg_namespace n on n.oid = c.relnamespace
-- left join pg_policy p on p.polrelid = c.oid
-- where n.nspname = 'public' and c.relname = 'search_interpretations'
-- group by 1, 2;
--
-- Then in the app: Explore -> tap search -> past queries still suggest.
