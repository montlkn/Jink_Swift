-- RUN BY HAND ON MAIN (gzzvhmmywaaxljpmoacm).
-- Closes the 8 RLS-disabled tables flagged 2026-09-21. Two distinct cases.

-- 1. Snapshots of real user data from the 2026-09-20 aesthetic rework, plus the
--    two throwaway diff tables. No Swift reader, no SQL function reader.
--    RLS on with NO policy = denied for anon and authenticated, while the
--    postgres role (SQL editor, MCP, SECURITY DEFINER functions) still reads
--    them. Kept rather than dropped: they are the only before-image of the
--    profile rework, and a backup is worth more than the disk it costs.
alter table public.user_aesthetic_events_bak_20260920       enable row level security;
alter table public.user_aesthetic_profiles_bak_20260920     enable row level security;
alter table public.user_entity_affinity_bak_20260920        enable row level security;
alter table public.user_lore_category_affinity_bak_20260920 enable row level security;
alter table public._profile_diff_20260920                   enable row level security;
alter table public._algo_before_20260920                    enable row level security;

-- 2. The two config tables are a different case and MUST keep a read policy.
--    `trg_sync_raw_affinity` on user_aesthetic_profiles calls
--    blend_and_normalize_aesthetic, which is SECURITY INVOKER and reads both.
--    A trigger runs as the CALLER, so RLS with no policy would make every
--    authenticated profile write fail inside the trigger — that breaks the
--    aesthetic pipeline rather than closing a leak.
--    These hold tuning constants and corpus base rates: server-owned, not user
--    data, and safe to read. Read-only is the actual fix — before this, anon
--    could WRITE them and retune everyone's taste scoring.
alter table public.archetype_base_rates  enable row level security;
alter table public.aesthetic_algo_config enable row level security;

drop policy if exists archetype_base_rates_read on public.archetype_base_rates;
create policy archetype_base_rates_read on public.archetype_base_rates
  for select to anon, authenticated using (true);

drop policy if exists aesthetic_algo_config_read on public.aesthetic_algo_config;
create policy aesthetic_algo_config_read on public.aesthetic_algo_config
  for select to anon, authenticated using (true);

-- Writes stay with the postgres role only: no INSERT/UPDATE/DELETE policy
-- exists on either table, and RLS denies by default.

-- VERIFY: expect 8 rows, all rls=true; the two config tables with 1 policy each.
select c.relname, c.relrowsecurity as rls, count(p.polname) as policies
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
left join pg_policy p on p.polrelid = c.oid
where n.nspname = 'public' and c.relname in (
  'user_aesthetic_events_bak_20260920','user_aesthetic_profiles_bak_20260920',
  'user_entity_affinity_bak_20260920','user_lore_category_affinity_bak_20260920',
  '_profile_diff_20260920','_algo_before_20260920',
  'archetype_base_rates','aesthetic_algo_config')
group by c.relname, c.relrowsecurity order by c.relname;
