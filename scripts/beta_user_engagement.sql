-- Rank beta people by engagement. Run on Supabase MAIN (gzzvhmmywaaxljpmoacm).
-- Reads v_beta_events (internal and simulator installs already removed).
-- person_id = account id if the install ever signed in, else the install id.
-- Profile lookup uses to_jsonb so a missing column returns null, not an error.
-- Note: Sep 23-25 events are not in Postgres (mirror was down), so people who
-- were active only then are under-counted.
with ev as (
  select person_id::text as pid,
    count(distinct (occurred_at at time zone 'America/New_York')::date)
      filter (where event = 'app_opened')                                       as active_days,
    count(distinct session_id)                                                  as sessions,
    count(distinct props->>'bin') filter (where event = 'building_viewed')       as buildings,
    count(*) filter (where event = 'map_pin_tapped')                            as pin_taps,
    count(*) filter (where event = 'search_performed')                          as searches,
    count(*) filter (where event in ('narrative_tier','lore_viewed','lore_pick_tapped')) as lore,
    count(*) filter (where event = 'scan_confirmed')                            as scans,
    count(*) filter (where event in ('walk_started','discovery_route_walk_started','wheel_route_built')) as routes,
    count(*) filter (where event in ('building_liked','post_liked'))            as likes,
    count(*) filter (where event in ('contribute_opened','wishlist_added'))     as contribs,
    bool_or(event = 'signup_completed')                                         as signed_up,
    min(occurred_at)                                                            as first_seen,
    max(occurred_at)                                                            as last_seen
  from v_beta_events
  group by 1
),
posts as (
  select user_id::text as pid, count(*) as n from community_posts group by 1
)
select
  coalesce(to_jsonb(p)->>'username', to_jsonb(p)->>'display_name', '(no username)') as username,
  u.email                                               as email,
  (p.id is not null)                                       as has_account,
  (ev.active_days * 10 + ev.sessions + least(ev.buildings, 20) + ev.searches + ev.lore
    + ev.scans * 8 + ev.routes * 6 + ev.likes * 2 + ev.contribs * 3
    + coalesce(posts.n, 0) * 10)                        as score,
  ev.active_days, ev.sessions, ev.buildings, ev.pin_taps, ev.searches, ev.lore,
  ev.scans, ev.routes, ev.likes, ev.contribs, coalesce(posts.n, 0) as posts,
  ev.signed_up,
  (ev.first_seen at time zone 'America/New_York')::date as first_seen,
  (ev.last_seen  at time zone 'America/New_York')::date as last_seen,
  (now() at time zone 'America/New_York')::date
    - (ev.last_seen at time zone 'America/New_York')::date as days_since_seen
from ev
left join profiles p on p.id::text = ev.pid
left join auth.users u on u.id::text = ev.pid
left join posts on posts.pid = ev.pid
order by score desc, ev.last_seen desc;
