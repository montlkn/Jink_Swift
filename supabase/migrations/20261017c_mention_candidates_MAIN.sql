-- MAIN. People to offer after "@" while writing a caption or comment.
-- search_profiles needs 2-20 characters, so a bare "@" could list nobody.
-- This takes 0-20: people you follow first, then everyone, never yourself or
-- anyone blocked either way. Signed-in only. Same columns as search_profiles.
-- Plain LANGUAGE sql (no plpgsql): the dashboard editor handles it cleanly.
create or replace function public.mention_candidates(p_query text default '')
returns table(user_id uuid, username text, primary_archetype text, is_private boolean)
language sql stable security definer set search_path to 'public', 'pg_catalog' as $fn$
  with q as (select lower(btrim(coalesce(p_query, ''))) as s)
  select p.id, p.username, a.primary_archetype, p.is_private
  from public.profiles p
  left join public.user_aesthetic_profiles a on a.user_id = p.id
  cross join q
  where auth.uid() is not null
    and char_length(q.s) <= 20
    and coalesce(p.username, '') <> ''
    and (q.s = '' or strpos(lower(p.username), q.s) > 0)
    and p.id is distinct from auth.uid()
    and not public.is_blocked_with_viewer(p.id)
  order by exists (select 1 from public.follows f where f.follower_id = auth.uid() and f.followee_id = p.id and f.status = 'accepted') desc,
           (q.s <> '' and left(lower(p.username), char_length(q.s)) = q.s) desc,
           char_length(p.username), p.username
  limit 20
$fn$;
revoke execute on function public.mention_candidates(text) from public, anon;
grant execute on function public.mention_candidates(text) to authenticated;
