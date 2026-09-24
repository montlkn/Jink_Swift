-- APPLIED on MAIN 2026-09-24 via MCP (migration beta_write_lockdown_0924).
-- Verified: posts table UPDATE false, like_count UPDATE false, caption UPDATE
-- true, lore_events.hidden_at UPDATE false, lore_submissions.verifier_supported
-- UPDATE false, flag RPC authenticated-only, trusted authors 2 before and after.
-- Log of intent only: read live bodies with pg_get_functiondef before editing.

revoke insert, update, delete on public.lore_events from anon;
revoke update on public.lore_events from authenticated;
grant update (summary) on public.lore_events to authenticated;

drop policy if exists lore_events_insert_contribution on public.lore_events;
create policy lore_events_insert_contribution on public.lore_events
  for insert to authenticated
  with check (
    auth.uid() = contributed_by
    and public.is_trusted_lore_author(auth.uid())
    and exists (select 1 from public.lore_submissions s
                where s.id = lore_events.submission_id
                  and s.user_id = auth.uid()
                  and s.verifier_supported is true)
    and (select count(*) from public.lore_events e
         where e.contributed_by = auth.uid()
           and e.created_at > now() - interval '1 day') < 3
  );

revoke update on public.lore_submissions from anon, authenticated;
grant update (formatted_narrative, published_event_id) on public.lore_submissions to authenticated;

revoke insert, update, delete on public.community_posts from anon;
revoke update on public.community_posts from authenticated;
grant update (caption, place_name, link_url, updated_at, starts_at, starts_at_has_time, lineup, ends_at)
  on public.community_posts to authenticated;

create or replace function public.flag_community_post(p_post_id uuid, p_reason text default null)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  update public.community_posts
     set is_flagged = true,
         flag_reason = coalesce(left(p_reason, 200), flag_reason, 'user_flag')
   where id = p_post_id;
end;
$function$;
revoke execute on function public.flag_community_post(uuid, text) from public, anon;
grant execute on function public.flag_community_post(uuid, text) to authenticated;

create or replace function public.is_trusted_lore_author(p_user_id uuid)
returns boolean language sql stable security definer set search_path to 'public', 'pg_temp'
as $function$
  select exists (
    select 1 from public.profiles p join auth.users u on u.id = p.id
    where p.id = p_user_id
      and coalesce(p.total_xp, 0) >= 500
      and u.created_at < now() - interval '7 days'
      and coalesce(u.is_anonymous, false) = false
      and (select count(distinct date_trunc('day', t.created_at))
             from public.xp_transactions t
            where t.user_id = p.id and t.amount > 0) >= 3
  );
$function$;
