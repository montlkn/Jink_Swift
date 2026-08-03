-- Choice-set event log. Target: BUILDINGS (cglsuoymdcchrxyzofjb).
--
-- WHY THIS EXISTS
-- A like is ~1 bit: "this thing, yes". A choice from a known set of 20 is
-- ~4.3 bits AND it is counterfactual — it records the 19 things that were on
-- screen and were not chosen. Almost nobody logs what was shown and rejected,
-- which is exactly why it is worth logging.
--
-- `scans` already does this for the scan path (num_candidates / was_correct).
-- This table extends the same pattern to the two other surfaces where the app
-- shows a ranked set and the user picks from it: the map and search.
--
-- WHY POSTGRES AND NOT JUST POSTHOG
-- PostHog is for reading dashboards. Postgres is for the model. Training data
-- must not live only in a third-party analytics tool with its own retention
-- policy, export limits, and sampling. Events are written to both; this is the
-- copy that matters.
--
-- WHY BUILDINGS AND NOT MAIN
-- `scans` — the existing choice-set log these rows join against — is here, so
-- both live in one project and the join is local. `user_aesthetic_events` is
-- also here (despite what CLAUDE.md implies), so the eventual model-side join
-- is local too.
--
-- KEY TYPE NOTE
-- user_id is uuid, matching `user_aesthetic_events.user_id`. `scans.user_id` is
-- character varying, so a join to scans needs an explicit cast. That mismatch
-- is roadmap item 2's problem, not this table's — do not copy the varchar.

begin;

create table if not exists public.choice_events (
  id              bigint generated always as identity primary key,

  -- Null for guests. Guest rows are still worth keeping: the choice is real
  -- even when the chooser is anonymous, and session_id groups them.
  user_id         uuid,
  session_id      text,

  -- 'map'     — pins rendered in the viewport, then one tapped
  -- 'search'  — results returned for a query, then one tapped
  -- 'similar' — the similar-buildings list for a source building, then one
  --             opened. This one is the most directly useful of the three:
  --             the list IS the ranking output, so an open is a label on the
  --             similarity model itself rather than on a UI surface.
  surface         text not null check (surface in ('map', 'search', 'similar')),

  -- Search only. Null on map/similar rows.
  query           text,

  -- Similar only: the building the list was generated FROM. Without it a
  -- similar-surface row is uninterpretable — "rank 3 was opened" means nothing
  -- unless you know rank 3 of what.
  source_id       text,

  -- The ORDERED candidate set as shown: [{"id": "...", "rank": 0}, ...].
  -- Rank is position on screen, 0-based. This is the whole point of the table:
  -- without it a tap is just a like.
  candidates      jsonb not null,
  candidate_count integer not null check (candidate_count >= 0),

  -- Null when the set was shown and nothing was chosen. A null here is signal,
  -- not a missing value — it is an impression with no conversion.
  chosen_id       text,
  chosen_rank     integer check (chosen_rank is null or chosen_rank >= 0),

  -- Map viewport centre, for reconstructing what was geographically on offer.
  center_lat      double precision,
  center_lng      double precision,

  -- Client clock (skewable) vs server clock (authoritative). Keep both; the
  -- gap between them is itself a useful signal for offline replay.
  occurred_at     timestamptz,
  created_at      timestamptz not null default now(),

  -- Chosen sets are logged every time. Unchosen impressions are SAMPLED,
  -- because the map re-syncs its pin set on every pan and logging all of them
  -- would be mostly redundant volume. The model must reweight by 1/sample_rate
  -- or it will badly overestimate the click-through rate — hence storing the
  -- rate on the row instead of hardcoding it in whatever reads the table later.
  sample_rate     double precision not null default 1.0
                  check (sample_rate > 0 and sample_rate <= 1),

  -- The candidate array must be an array, and bounded. anon can INSERT here
  -- (same exposure the `scans` INSERT policy already carries), so the shape is
  -- constrained in the schema rather than trusted from the client.
  constraint choice_events_candidates_is_array
    check (jsonb_typeof(candidates) = 'array'),
  constraint choice_events_candidates_bounded
    check (jsonb_array_length(candidates) <= 200),
  constraint choice_events_query_only_on_search
    check (surface = 'search' or query is null),
  constraint choice_events_source_only_on_similar
    check (surface = 'similar' or source_id is null)
);

-- Read patterns: "this user's choices over time" and "all choices on a surface
-- in a window" (the training pull).
create index if not exists choice_events_user_time_idx
  on public.choice_events (user_id, occurred_at desc);
create index if not exists choice_events_surface_time_idx
  on public.choice_events (surface, created_at desc);

alter table public.choice_events enable row level security;

-- Write-only for the client, matching the posture set in
-- 20260803_scans_enumeration_fix_BUILDINGS_DB.sql: the app appends, and reads
-- happen server-side with the service key. No SELECT for anon means this log
-- can never become another enumeration surface.
drop policy if exists "Anon can append choice events" on public.choice_events;
create policy "Anon can append choice events"
  on public.choice_events
  for insert
  to anon, authenticated
  with check (true);

revoke all on public.choice_events from anon, authenticated;
grant insert on public.choice_events to anon, authenticated;

commit;
