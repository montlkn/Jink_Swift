-- Snapshot query for the Jink beta dashboard.
-- Run against Supabase MAIN (project gzzvhmmywaaxljpmoacm). Returns one JSON
-- column shaped exactly like the artifact's snapshot document.
-- Used by the "Jink beta dashboard refresh" cloud routine every 8 hours.
select json_build_object(
 'summary', (select json_build_object(
     'installs',(select count(*) from v_beta_installs),
     'activated',(select count(*) from v_beta_activation where activated),
     'total_events',(select count(*) from app_events),
     'sessions',(select count(distinct session_id) from app_events),
     'first_event',(select min(occurred_at) from app_events),
     'last_event',(select max(occurred_at) from app_events),
     'days_live',(select count(distinct (occurred_at at time zone 'America/New_York')::date) from app_events))),
 'events', (select coalesce(json_agg(t),'[]'::json) from (
     select event, count(*) n, count(distinct install_id) installs,
            count(*) filter (where user_id is not null) attributed
     from app_events group by event order by count(*) desc) t),
 'cohorts', (select coalesce(json_agg(t),'[]'::json) from (select * from v_beta_retention_w1) t),
 'curve', (select coalesce(json_agg(t),'[]'::json) from (select * from v_beta_retention_curve) t),
 'abandon', (select coalesce(json_agg(t),'[]'::json) from (
     select props->>'stage' stage, props->>'trust' trust, count(*) n,
            round(avg((props->>'duration_ms')::numeric))::int avg_ms,
            round(avg((props->>'num_candidates')::numeric),1) avg_candidates
     from app_events where event='scan_abandoned' group by 1,2 order by 3 desc) t),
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
