-- MAIN DB (gzzvhmmywaaxljpmoacm). Hand-run — Claude has no MAIN SQL access.
--
-- Bug: opening the Activity/Notifications screen calls
-- NotificationsService.markAllRead(), which fires an
--   UPDATE notifications SET read_at = now() WHERE read_at IS NULL
-- but the row stays unread and the badge count comes back on the next
-- refresh. The client can already SELECT its own rows (the badge count and
-- the list both load fine), so RLS lets the read through; the UPDATE is
-- what's silently returning 0 rows affected. Same failure shape as the
-- already-documented "anon writes no-op under RLS" trap in this app
-- (returns 200/204, changes nothing) — most likely the recent MAIN
-- read-only lockdown pass (2026-09-25, "anon users now read-only on MAIN,
-- 83 tables + 4 fns") revoked UPDATE on notifications for `authenticated`
-- too, or there never was an UPDATE policy scoped to the recipient.
--
-- Fix: grant UPDATE on just the read_at column to authenticated, and add an
-- RLS policy that only lets a user update their OWN notification rows.
--
-- ADJUST `user_id` below if the recipient column on this table is actually
-- named something else (e.g. recipient_id) — Claude could not read the live
-- schema (no MAIN SQL access) so this assumes the same `user_id` convention
-- used on posts/comments elsewhere in this app. Verify with:
--   select column_name from information_schema.columns
--   where table_schema = 'public' and table_name = 'notifications';

drop policy if exists "notifications_update_own" on public.notifications;

create policy "notifications_update_own"
  on public.notifications
  for update
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- CLAUDE.md gotcha: a half-revoke (only PUBLIC or only anon) is
-- indistinguishable from none — revoke from both explicitly.
revoke update on public.notifications from public, anon;
grant update (read_at) on public.notifications to authenticated;
