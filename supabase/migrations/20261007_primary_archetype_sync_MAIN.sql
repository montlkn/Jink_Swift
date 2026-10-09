-- Run on MAIN (gzzvhmmywaaxljpmoacm).
-- `user_aesthetic_profiles.primary_archetype` stopped being written: nothing
-- on MAIN updates it, so every profile list (followers, following, search,
-- likers, requests) showed a stale archetype. On 2026-10-07 all 28 rows
-- disagreed with the orb, which reads `normalized_scores`.
-- Fix: derive it from normalized_scores on every write, and backfill once.
begin;

create or replace function public.sync_primary_archetype()
returns trigger
language plpgsql
set search_path = public, pg_catalog
as $$
begin
  if new.normalized_scores is not null then
    new.primary_archetype := (
      select e.key
      from jsonb_each_text(new.normalized_scores) as e(key, value)
      where e.value ~ '^-?[0-9.]+$'
      order by e.value::numeric desc, e.key
      limit 1
    );
    -- No signal yet (every score identical): show no archetype, not a
    -- tie-break winner. 11 accounts were in this state on 2026-10-09.
    if (select max(e.value::numeric) = min(e.value::numeric)
          from jsonb_each_text(new.normalized_scores) as e(key, value)
         where e.value ~ '^-?[0-9.]+$') then
      new.primary_archetype := null;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_sync_primary_archetype on public.user_aesthetic_profiles;
create trigger trg_sync_primary_archetype
  before insert or update of normalized_scores on public.user_aesthetic_profiles
  for each row execute function public.sync_primary_archetype();

-- Backfill: touch normalized_scores so the trigger recomputes every row.
update public.user_aesthetic_profiles
set normalized_scores = normalized_scores
where normalized_scores is not null;

commit;

-- Check: should return 0 (flat profiles are skipped; ties break by key).
-- select count(*) from public.user_aesthetic_profiles
-- where normalized_scores is not null
--   and (select max(v::numeric) <> min(v::numeric) from jsonb_each_text(normalized_scores) e(k, v))
--   and primary_archetype is distinct from
--       (select k from jsonb_each_text(normalized_scores) e(k, v) order by v::numeric desc, k limit 1);
