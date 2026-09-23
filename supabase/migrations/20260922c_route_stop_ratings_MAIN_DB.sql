-- MAIN DB (gzzvhmmywaaxljpmoacm). Applied 2026-09-22 via MCP.
--
-- Ratings for wheel (JinkWheelView) route stops: "how accurate was this rec
-- to what it said and what you were looking for", 1-5.
--
-- One row per (user, wheel spin, stop). Re-rating the same stop upserts.
-- `route_session_id` is a client UUID minted per wheel spin; `route_id` is the
-- stop-chain id (DiscoveryRoute.id) the user actually saw, which changes on a
-- reroll while the session does not.
--
-- Guests: an anonymous Supabase session carries the `authenticated` role, so
-- guests CAN write here, only ever under their own auth.uid(). Rows are
-- tagged `is_anonymous` (from the JWT) and carry `install_id` so they join to
-- app_events cohorts and survive the guest->account uid change.
--
-- No functions, so no assert_self / EXECUTE revoke needed. Table access:
-- nothing for anon, select/insert/update (no delete, no truncate) for
-- authenticated, and RLS scopes every row to auth.uid().

create table if not exists public.route_stop_ratings (
    id               uuid primary key default gen_random_uuid(),
    user_id          uuid not null default auth.uid()
                     references auth.users(id) on delete cascade,
    install_id       text,
    is_anonymous     boolean not null
                     default coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false),
    route_session_id uuid not null,
    route_id         text not null,
    stop_index       smallint not null check (stop_index >= 0),
    stop_id          text not null,
    stop_kind        text not null check (stop_kind in ('building', 'lore', 'wiki', 'venue')),
    stop_entity_id   text,
    stop_name        text not null,
    pitch_text       text,
    writeup_text     text,
    intent           text not null,
    wheel_context    jsonb not null default '{}'::jsonb,
    rating           smallint not null check (rating between 1 and 5),
    note             text check (note is null or char_length(note) <= 500),
    context          text not null check (context in ('in_route', 'post_route', 'abandoned')),
    created_at       timestamptz not null default now(),
    updated_at       timestamptz not null default now(),
    constraint route_stop_ratings_user_session_stop_key
        unique (user_id, route_session_id, stop_id)
);

create index if not exists route_stop_ratings_intent_idx
    on public.route_stop_ratings (intent, stop_kind);
create index if not exists route_stop_ratings_stop_idx
    on public.route_stop_ratings (stop_id);

alter table public.route_stop_ratings enable row level security;

drop policy if exists route_stop_ratings_select_own on public.route_stop_ratings;
create policy route_stop_ratings_select_own on public.route_stop_ratings
    for select to authenticated
    using (user_id = (select auth.uid()));

drop policy if exists route_stop_ratings_insert_own on public.route_stop_ratings;
create policy route_stop_ratings_insert_own on public.route_stop_ratings
    for insert to authenticated
    with check (user_id = (select auth.uid()));

drop policy if exists route_stop_ratings_update_own on public.route_stop_ratings;
create policy route_stop_ratings_update_own on public.route_stop_ratings
    for update to authenticated
    using (user_id = (select auth.uid()))
    with check (user_id = (select auth.uid()));

revoke all on table public.route_stop_ratings from public, anon, authenticated;
grant select, insert, update on table public.route_stop_ratings to authenticated;
grant all on table public.route_stop_ratings to service_role;

-- Analysis view: per intent x stop kind. Not exposed to clients.
create or replace view public.v_route_stop_rating_summary
with (security_invoker = true) as
select intent,
       stop_kind,
       context,
       count(*)                          as n,
       round(avg(rating)::numeric, 2)    as avg_rating,
       count(*) filter (where rating <= 2) as n_low,
       count(distinct route_session_id)  as n_routes
from public.route_stop_ratings
group by intent, stop_kind, context;

revoke all on table public.v_route_stop_rating_summary from public, anon, authenticated;
