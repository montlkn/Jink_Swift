-- Contribution edit/delete: add only the RLS policies MISSING as of 2026-07-12.
-- Existing policies (verified via pg_policies) are left untouched:
--   lore_submissions: insert_own, select_own_or_published, update_own  (has UPDATE, no DELETE)
--   lore_events:      *_service_* (service-role), insert_contribution, public_read (no OWNER update/delete)
--   community_posts:  read, insert, delete  (no UPDATE)
-- Run on the MAIN project (gzzvhmmywaaxljpmoacm). Claude cannot reach MAIN.

-- ── lore_submissions: owner DELETE (UPDATE already exists) ────────────────────
drop policy if exists "lore_submissions_delete_own" on public.lore_submissions;
create policy "lore_submissions_delete_own"
  on public.lore_submissions for delete
  using (auth.uid() = user_id);

-- ── lore_events: owner UPDATE / DELETE of own contributed rows ────────────────
-- Curated rows have contributed_by = NULL, so these never match them.
drop policy if exists "lore_events_update_own" on public.lore_events;
create policy "lore_events_update_own"
  on public.lore_events for update
  using (auth.uid() = contributed_by) with check (auth.uid() = contributed_by);

drop policy if exists "lore_events_delete_own" on public.lore_events;
create policy "lore_events_delete_own"
  on public.lore_events for delete
  using (auth.uid() = contributed_by);

-- ── community_posts: owner UPDATE (DELETE already exists) ─────────────────────
drop policy if exists "community_posts_update_own" on public.community_posts;
create policy "community_posts_update_own"
  on public.community_posts for update
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
