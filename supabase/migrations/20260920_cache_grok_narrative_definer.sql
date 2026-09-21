-- MAIN (gzzvhmmywaaxljpmoacm). Run by hand.
--
-- Guests now reach Kit through a Supabase anonymous session, which carries the
-- `authenticated` role. The existing blanket policy
--   grok_narratives_authenticated_write  ALL  {authenticated}  using(true) with check(true)
-- would therefore let anyone holding the publishable key UPDATE or DELETE any
-- cached narrative in the app. Writes move behind a definer RPC that can only
-- add a missing row.

create or replace function public.cache_grok_narrative(p_bin text, p_narrative text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  -- Mirrors grok_narratives_bin_valid, and fails quietly: a bad key is a
  -- caching miss, never a user-visible error on a read-through path.
  if p_bin is null or p_bin !~ '^[0-9]+$' or p_bin ~ '^0+$' then
    return;
  end if;
  -- 90 chars is the client's own `isUsable` floor. Anything shorter is a
  -- refusal stub or a truncated stream, not a narrative worth keeping.
  if p_narrative is null or length(btrim(p_narrative)) < 90 then
    return;
  end if;
  -- First good write wins. Replacing a cached narrative stays an admin act
  -- (delete the row, let it regenerate); otherwise any anonymous user could
  -- overwrite the lore of any building.
  insert into public.grok_narratives (bin, narrative)
  values (p_bin, p_narrative)
  on conflict (bin) do nothing;
end;
$$;

-- A half-revoke is indistinguishable from none: has_function_privilege reports
-- true through either PUBLIC or anon, so both must go.
revoke execute on function public.cache_grok_narrative(text, text) from public;
revoke execute on function public.cache_grok_narrative(text, text) from anon;
grant  execute on function public.cache_grok_narrative(text, text) to authenticated;

drop policy if exists grok_narratives_authenticated_write on public.grok_narratives;

-- Poisoned by the placeholder-BIN collision: this row is the 665 Fifth Avenue
-- (Rolex) narrative served under BIN 1000000, which Colonel Charles Young
-- Triangle also carries. Delete it; both rows get correct keys on BUILDINGS.
delete from public.grok_narratives where bin in ('1000000','2000000','3000000','4000000','5000000');

-- Pairs with 20260920_buildings_bin_keying.sql on BUILDINGS, which rekeys 42
-- unkeyable rows. One saved building points at an old key: someone added The
-- Bryant Tower (SYN-BRY-006, row id 37246) to a list on 2026-06-12. Without
-- this the list entry survives but points at nothing. Run it in the same
-- sitting as the BUILDINGS rekey, and only then -- 900037246 does not exist
-- until that migration has run.
update public.user_list_buildings set bin = '900037246' where bin = 'SYN-BRY-006';
