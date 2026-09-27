-- Snapshot query for the Jink beta dashboard.
-- Run against Supabase MAIN (project gzzvhmmywaaxljpmoacm). Returns one JSON
-- column shaped exactly like the artifact's snapshot document.
-- Used by the "Jink beta dashboard refresh" cloud routine every 8 hours.
-- Reads v_beta_events: app_events minus internal installs (beta_internal_users + simulator).
-- Unit is a person: the account if the install ever signed in, else the install (reinstalls reset install_id).
select json_build_object(
 'summary', (select json_build_object(
     'installs',(select count(*) from v_beta_installs),
     'raw_installs',(select count(distinct install_id) from v_beta_events),
     'activated',(select count(*) from v_beta_activation where activated),
     'internal_installs',(select count(*) from v_beta_internal_installs),
     'total_events',(select count(*) from v_beta_events),
     'sessions',(select count(distinct session_id) from v_beta_events),
     'first_event',(select min(occurred_at) from v_beta_events),
     'last_event',(select max(occurred_at) from v_beta_events),
     'days_live',(select count(distinct (occurred_at at time zone 'America/New_York')::date) from v_beta_events))),
 'events', (select coalesce(json_agg(t),'[]'::json) from (
     select event, count(*) n, count(distinct person_id) installs,
            count(*) filter (where user_id is not null) attributed
     from v_beta_events group by event order by count(*) desc) t),
 'cohorts', (select coalesce(json_agg(t),'[]'::json) from (select * from v_beta_retention_w1) t),
 'curve', (select coalesce(json_agg(t),'[]'::json) from (select * from v_beta_retention_curve) t),
 'abandon', (select coalesce(json_agg(t),'[]'::json) from (
     select props->>'stage' stage, props->>'trust' trust, count(*) n,
            round(avg((props->>'duration_ms')::numeric))::int avg_ms,
            round(avg((props->>'num_candidates')::numeric),1) avg_candidates
     from v_beta_events where event='scan_abandoned' group by 1,2 order by 3 desc) t),
 'activity', (select coalesce(json_agg(t order by t.day),'[]'::json) from (
     with d as (select (occurred_at at time zone 'America/New_York')::date as dd, person_id
                from v_beta_events where event='app_opened' group by 1,2),
          days as (select generate_series((select min(dd) from d),
                   (now() at time zone 'America/New_York')::date,'1 day')::date as dd)
     select days.dd as day,
            (select count(distinct person_id) from d where d.dd=days.dd) dau,
            (select count(distinct person_id) from d where d.dd between days.dd-6 and days.dd) wau
     from days) t),
 'first_session', (
     with f as (select person_id, cohort_day d0 from v_beta_installs),
     s as (select e.person_id, e.event, e.occurred_at from v_beta_events e join f using (person_id)
           where (e.occurred_at at time zone 'America/New_York')::date = f.d0),
     per as (select person_id,
              count(*) filter (where event not in ('app_opened','integration_health')) acts,
              bool_or(event='building_viewed') viewed,
              max(occurred_at)-min(occurred_at) span
             from s group by 1)
     select json_build_object(
       'installs',(select count(*) from f),
       'saw_map',(select count(distinct person_id) from s where event='map_pins_rendered'),
       'opened_building',(select count(distinct person_id) from s where event='building_viewed'),
       'read_lore',(select count(distinct person_id) from s where event in ('narrative_tier','lore_viewed','lore_pick_tapped')),
       'tried_scan',(select count(distinct person_id) from s where event in ('scan_abandoned','scan_confirmed')),
       'scanned',(select count(distinct person_id) from s where event='scan_confirmed'),
       'signed_up',(select count(distinct person_id) from s where event='signup_completed'),
       'did_nothing',(select count(*) from per where acts=0),
       'bounced',(select count(*) from per where acts>0 and not viewed and span < interval '5 minutes'),
       'engaged',(select count(*) from per where acts>0 and (viewed or span >= interval '5 minutes')))),
 'social', (select json_build_object(
     'posts',(select count(*) from community_posts
              where user_id not in (select user_id from beta_internal_users)),
     'post_likes',(select count(*) from community_post_likes
              where user_id not in (select user_id from beta_internal_users)),
     'building_likes',(select count(*) from user_building_likes
              where user_id not in (select user_id from beta_internal_users)))),
 'baseline', (select json_build_object(
     'accounts',(select count(*) from auth.users),
     'profiles',(select count(*) from profiles),
     'walks',(select count(*) from walks),
     'aesthetic_events',(select count(*) from user_aesthetic_events),
     'quiz_responses',(select count(*) from quiz_responses),
     'community_posts',(select count(*) from community_posts),
     'stamps',(select count(*) from user_stamps),
     'saved_conversations',(select count(*) from saved_conversations)))
) as payload;
