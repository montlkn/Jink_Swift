-- Routine pings: Kit learns a user's weekday/weekend shape and sends at most
-- one well-timed push a day. MAIN only.
--
-- Three tables:
--   user_routines       one row per user, neighborhoods + time windows (never addresses)
--   routine_candidates  per-user building pool the PHONE fills (buildings live on
--                       BUILDINGS, which MAIN cannot query), keyed by day slot
--   routine_pings       what was planned/sent/opened; drives dedupe, caps and backoff
--
-- Two cron jobs:
--   routine-plan  hourly  plan_routine_pings()      picks today's one ping per user
--   routine-send  5 min   send_due_routine_pings()  hands due pings to push-notify
--
-- Log of intent only: read live bodies with pg_get_functiondef before editing.

create extension if not exists pg_cron;

-- ── Tables ────────────────────────────────────────────────────────────────

create table if not exists public.user_routines (
  user_id        uuid primary key references auth.users(id) on delete cascade,
  weekday_text   text,
  weekend_text   text,
  home_area      text,
  home_lat       double precision,
  home_lng       double precision,
  work_area      text,
  work_lat       double precision,
  work_lng       double precision,
  commute_mode   text check (commute_mode in ('walk','train','bike','bus','car','none')),
  station_name   text,
  station_lat    double precision,
  station_lng    double precision,
  works_weekdays boolean not null default true,
  leave_home     time,
  lunch_at       time,
  leave_work     time,
  straight_home  boolean not null default true,
  nights_out     smallint not null default 0 check (nights_out between 0 and 7),
  weekend_out_at time,
  weekend_area   text,
  weekend_lat    double precision,
  weekend_lng    double precision,
  pings_enabled  boolean not null default true,
  tz             text not null default 'America/New_York',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table if not exists public.routine_candidates (
  user_id      uuid not null references auth.users(id) on delete cascade,
  slot         text not null check (slot in ('commute','lunch','evening','weekend')),
  bin          text not null,
  name         text not null,
  hook         text,
  lat          double precision,
  lng          double precision,
  score        real not null default 0,
  refreshed_at timestamptz not null default now(),
  primary key (user_id, slot, bin)
);

create table if not exists public.routine_pings (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  local_date date not null,
  slot       text not null,
  kind       text not null check (kind in ('building','event')),
  bin        text,
  event_id   bigint,
  title      text not null,
  body       text not null,
  send_at    timestamptz not null,
  status     text not null default 'planned' check (status in ('planned','sent','skipped','opened')),
  sent_at    timestamptz,
  opened_at  timestamptz,
  created_at timestamptz not null default now(),
  unique (user_id, local_date)
);
create index if not exists routine_pings_due on public.routine_pings (send_at) where status = 'planned';
create index if not exists routine_pings_user on public.routine_pings (user_id, send_at desc);

-- ── RLS ───────────────────────────────────────────────────────────────────

alter table public.user_routines enable row level security;
alter table public.routine_candidates enable row level security;
alter table public.routine_pings enable row level security;

revoke all on public.user_routines, public.routine_candidates, public.routine_pings from anon;
revoke insert, update, delete on public.routine_pings from authenticated;

create policy user_routines_own on public.user_routines
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy user_routines_no_anon on public.user_routines as restrictive
  for all to authenticated
  using (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false)
  with check (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false);

create policy routine_candidates_own on public.routine_candidates
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy routine_candidates_no_anon on public.routine_candidates as restrictive
  for all to authenticated
  using (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false)
  with check (coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false);

create policy routine_pings_read_own on public.routine_pings
  for select to authenticated using (user_id = auth.uid());

-- ── Client RPCs ───────────────────────────────────────────────────────────

-- Swap one slot's pool atomically. INVOKER: RLS does the ownership check.
create or replace function public.replace_routine_candidates(p_slot text, p_rows jsonb)
returns integer language plpgsql security invoker set search_path to 'public', 'pg_temp'
as $function$
declare v_n integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  delete from public.routine_candidates where user_id = auth.uid() and slot = p_slot;
  insert into public.routine_candidates (user_id, slot, bin, name, hook, lat, lng, score)
  select auth.uid(), p_slot, r->>'bin', r->>'name', nullif(r->>'hook',''),
         (r->>'lat')::float8, (r->>'lng')::float8, coalesce((r->>'score')::real, 0)
    from jsonb_array_elements(p_rows) r
   where coalesce(r->>'bin','') <> '' and coalesce(r->>'name','') <> ''
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end;
$function$;
revoke execute on function public.replace_routine_candidates(text, jsonb) from public, anon;
grant execute on function public.replace_routine_candidates(text, jsonb) to authenticated;

-- A tap on a ping. DEFINER because routine_pings has no client UPDATE; it
-- takes no user id, so it can only ever touch the caller's own row.
create or replace function public.mark_routine_ping_opened(p_id uuid)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  update public.routine_pings
     set status = 'opened', opened_at = coalesce(opened_at, now())
   where id = p_id and user_id = auth.uid();
end;
$function$;
revoke execute on function public.mark_routine_ping_opened(uuid) from public, anon;
grant execute on function public.mark_routine_ping_opened(uuid) to authenticated;

-- ── Planner ───────────────────────────────────────────────────────────────

-- Metres between two points; equirectangular is exact enough across a city.
create or replace function public.routine_dist_m(a_lat float8, a_lng float8, b_lat float8, b_lng float8)
returns float8 language sql immutable
as $$ select 111320 * sqrt(power(b_lat - a_lat, 2) + power((b_lng - a_lng) * cos(radians(a_lat)), 2)) $$;

-- One ping per user per local day, at most. Runs hourly, so a routine saved
-- at 2pm still gets tonight's slot. Only plans a slot whose send time is at
-- least 5 minutes out, never backfills a missed one.
--
-- Backoff: the gap since the last SENT ping must be at least
--   1 day  normally
--   2 days after one ignored ping
--   4 days after two in a row ignored
-- and never more than 5 sent in any 7 days. Opening any ping resets it.
create or replace function public.plan_routine_pings()
returns integer language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  r record;
  v_now_local timestamp;
  v_date date;
  v_weekend boolean;
  v_slots text[];
  v_times time[];
  v_start int;
  i int;
  v_slot text;
  v_time time;
  v_send timestamptz;
  v_ignored int;
  v_recent text[];
  v_last_sent timestamptz;
  v_gap interval;
  v_week int;
  c record;
  e record;
  v_title text;
  v_body text;
  v_planned int := 0;
  v_dest text;
begin
  for r in select * from public.user_routines where pings_enabled loop
    v_now_local := now() at time zone r.tz;
    v_date := v_now_local::date;

    continue when exists (select 1 from public.routine_pings p
                          where p.user_id = r.user_id and p.local_date = v_date);
    continue when not exists (select 1 from public.device_push_tokens t where t.user_id = r.user_id);

    -- Backoff: how many of the last two sent pings, newest first, were
    -- ignored before the most recent open.
    select array_agg(status order by sent_at desc), max(sent_at)
      into v_recent, v_last_sent
      from (select status, sent_at from public.routine_pings
             where user_id = r.user_id and sent_at is not null
             order by sent_at desc limit 2) last2;
    v_ignored := case
      when v_recent is null or v_recent[1] = 'opened' then 0
      when coalesce(v_recent[2], 'opened') = 'opened' then 1
      else 2 end;
    v_gap := case when v_ignored >= 2 then interval '4 days'
                  when v_ignored = 1 then interval '2 days'
                  else interval '20 hours' end;
    continue when v_last_sent is not null and now() - v_last_sent < v_gap;

    select count(*) into v_week from public.routine_pings
     where user_id = r.user_id and sent_at > now() - interval '7 days';
    continue when v_week >= 5;

    v_weekend := extract(isodow from v_date) in (6, 7);
    if v_weekend or not r.works_weekdays then
      v_slots := array['weekend'];
      v_times := array[coalesce(r.weekend_out_at, time '11:00') - interval '15 minutes'];
    else
      v_slots := array[]::text[];
      v_times := array[]::time[];
      if r.leave_home is not null and r.commute_mode in ('walk','train','bike','bus') then
        v_slots := v_slots || 'commute'::text;
        v_times := v_times || (r.leave_home - interval '5 minutes')::time;
      end if;
      if r.lunch_at is not null then
        v_slots := v_slots || 'lunch'::text;
        v_times := v_times || (r.lunch_at - interval '10 minutes')::time;
      end if;
      if r.leave_work is not null then
        v_slots := v_slots || 'evening'::text;
        v_times := v_times || (r.leave_work - interval '10 minutes')::time;
      end if;
    end if;
    continue when coalesce(array_length(v_slots, 1), 0) = 0;

    -- Rotate the starting slot by day so the same window doesn't get every ping.
    v_start := (v_date - date '2026-01-01') % array_length(v_slots, 1);

    for i in 0 .. array_length(v_slots, 1) - 1 loop
      v_slot := v_slots[1 + (v_start + i) % array_length(v_slots, 1)];
      v_time := v_times[1 + (v_start + i) % array_length(v_slots, 1)];
      v_send := (v_date + v_time) at time zone r.tz;
      continue when v_send < now() + interval '5 minutes';

      v_title := null;

      -- Evening: an event tonight near work or home beats a building.
      if v_slot = 'evening' and r.nights_out > 0 then
        select ce.id, ce.title, ce.venue_name, ce.starts_at into e
          from public.cultural_events ce
         where ce.starts_at_has_time
           and (ce.starts_at at time zone r.tz)::date = v_date
           and (ce.starts_at at time zone r.tz)::time >= coalesce(r.leave_work, time '17:00') - interval '30 minutes'
           and ce.lat is not null
           and least(
                 case when r.work_lat is not null then public.routine_dist_m(r.work_lat, r.work_lng, ce.lat, ce.lng) end,
                 case when r.home_lat is not null then public.routine_dist_m(r.home_lat, r.home_lng, ce.lat, ce.lng) end
               ) < 1500
           and not exists (select 1 from public.routine_pings p
                            where p.user_id = r.user_id and p.event_id = ce.id)
         order by ce.starts_at
         limit 1;
        if found then
          v_title := 'Tonight, near you';
          v_body := e.title
                    || coalesce(' at ' || nullif(e.venue_name, ''), '')
                    || ', ' || ltrim(to_char(e.starts_at at time zone r.tz, 'HH12:MIam'), '0') || '.';
          insert into public.routine_pings (user_id, local_date, slot, kind, event_id, title, body, send_at)
          values (r.user_id, v_date, v_slot, 'event', e.id, v_title, left(v_body, 178), v_send);
          v_planned := v_planned + 1;
          exit;
        end if;
      end if;

      select rc.* into c
        from public.routine_candidates rc
       where rc.user_id = r.user_id and rc.slot = v_slot
         and not exists (select 1 from public.routine_pings p
                          where p.user_id = r.user_id and p.bin = rc.bin)
       order by rc.score desc
       limit 1;
      continue when not found;

      v_dest := coalesce(nullif(r.station_name, ''), nullif(r.work_area, ''), 'work');
      v_title := case v_slot
        when 'commute' then 'On your way to ' || v_dest
        when 'lunch'   then 'Lunch break?'
        when 'evening' then case when r.straight_home then 'On your way home' else 'After work' end
        else 'For the weekend' end;
      v_body := c.name || coalesce('. ' || nullif(c.hook, ''), '') ;
      if right(v_body, 1) not in ('.', '!', '?') then v_body := v_body || '.'; end if;

      insert into public.routine_pings (user_id, local_date, slot, kind, bin, title, body, send_at)
      values (r.user_id, v_date, v_slot, 'building', c.bin, v_title, left(v_body, 178), v_send);
      v_planned := v_planned + 1;
      exit;
    end loop;
  end loop;
  return v_planned;
end;
$function$;
revoke execute on function public.plan_routine_pings() from public, anon, authenticated;

-- ── Sender ────────────────────────────────────────────────────────────────

-- Hands due pings to push-notify. A ping more than 20 minutes late is
-- skipped, not sent: "on your way to work" at 11am is worse than nothing.
create or replace function public.send_due_routine_pings()
returns integer language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  v_url text;
  v_secret text;
  p record;
  v_n int := 0;
begin
  update public.routine_pings set status = 'skipped'
   where status = 'planned' and send_at < now() - interval '20 minutes';

  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'push_notify_edge_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'push_notify_shared_secret';
  if v_url is null then return 0; end if;

  for p in select id from public.routine_pings
            where status = 'planned' and send_at <= now()
            for update skip locked loop
    perform net.http_post(
      url := v_url,
      headers := jsonb_build_object('Content-Type','application/json','x-webhook-secret', coalesce(v_secret,'')),
      body := jsonb_build_object('routine_ping_id', p.id)
    );
    update public.routine_pings set status = 'sent', sent_at = now() where id = p.id;
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$function$;
revoke execute on function public.send_due_routine_pings() from public, anon, authenticated;

-- ── Schedules ─────────────────────────────────────────────────────────────

select cron.schedule('routine-plan', '5 * * * *', $$select public.plan_routine_pings()$$);
select cron.schedule('routine-send', '*/5 * * * *', $$select public.send_due_routine_pings()$$);
