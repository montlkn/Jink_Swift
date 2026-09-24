-- MAIN DB (gzzvhmmywaaxljpmoacm). NOT YET APPLIED (2026-09-24, awaiting approval).
set local lock_timeout = '3s';

-- Server-side copy of TrustTier.autoPublishes. The client decided this alone,
-- and lore_events accepted any signed-in insert, so anyone could publish to
-- the live map straight through the API.
create or replace function public.is_trusted_lore_author(p_user_id uuid)
returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select exists (
    select 1 from public.profiles p join auth.users u on u.id = p.id
    where p.id = p_user_id
      and ( (coalesce(p.total_xp, 0) >= 500 and u.created_at < now() - interval '7 days')
            or coalesce(p.level, 0) >= 5 )
  );
$$;
revoke execute on function public.is_trusted_lore_author(uuid) from public, anon;
grant execute on function public.is_trusted_lore_author(uuid) to authenticated;

drop policy if exists lore_events_insert_contribution on public.lore_events;
create policy lore_events_insert_contribution on public.lore_events
  for insert to authenticated
  with check (
    auth.uid() = contributed_by
    and public.is_trusted_lore_author(auth.uid())
    and exists (select 1 from public.lore_submissions s
                where s.id = submission_id and s.user_id = auth.uid()
                  and s.verifier_supported is true)
  );

-- XP: bound a single award and a day's total, so a modified client cannot
-- mint arbitrary XP. Busiest real user-day so far is 1,100; the largest
-- legitimate single award is an achievement (5,000).
create or replace function public.award_xp(p_user_id uuid, p_amount integer, p_reason text default 'scan')
returns void language plpgsql security definer set search_path = public, pg_temp as $function$
declare
  v_today integer;
begin
  perform public.assert_self(p_user_id);
  if p_amount is null or p_amount = 0 then return; end if;
  if p_amount > 0 then
    if p_amount > (case when p_reason = 'achievement_unlock' then 5000 else 500 end) then
      return;
    end if;
    select coalesce(sum(amount), 0) into v_today from public.xp_transactions
     where user_id = p_user_id and amount > 0 and created_at >= date_trunc('day', now());
    if v_today + p_amount > 6000 then return; end if;
  elsif p_amount < -5000 then
    return;
  end if;

  insert into xp_transactions (user_id, amount, reason, source_type, event_uuid)
  values (p_user_id, p_amount, p_reason, p_reason, gen_random_uuid());
  update profiles set total_xp = coalesce(total_xp, 0) + p_amount where id = p_user_id;
end;
$function$;
revoke execute on function public.award_xp(uuid,integer,text) from public, anon;
grant execute on function public.award_xp(uuid,integer,text) to authenticated;
