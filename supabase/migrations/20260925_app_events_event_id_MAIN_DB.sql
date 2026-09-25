-- RUN BY HAND ON MAIN. Fixes a permanently poisoned analytics buffer.
--
-- app_events_dedupe was UNIQUE (install_id, session_id, event, occurred_at).
-- It existed so a retry after a lost response could not double-count. What it
-- actually did was stop the client writing anything at all, for three days.
--
-- occurred_at has millisecond precision, and real events fire faster than that:
-- app_opened repeats as little as 40ms apart, and IntegrationHealth.report()
-- emits three `integration_health` rows in a synchronous loop — same install,
-- same session, same event name, same millisecond. That is a duplicate key.
-- A multi-row INSERT fails ATOMICALLY, so one colliding pair killed the whole
-- batch; the client put the rows back at the head of its buffer and retried the
-- same doomed batch forever. Silent, because the only signal was a print.
--
-- The dedupe key should never have been derived from the event's content. A
-- client-generated id is stable across retries and unique across distinct
-- events, which is exactly the property the index was reaching for.

alter table public.app_events
  add column if not exists event_id uuid;

-- Existing rows predate the column and are already distinct by construction.
update public.app_events set event_id = gen_random_uuid() where event_id is null;

alter table public.app_events alter column event_id set not null;
alter table public.app_events alter column event_id set default gen_random_uuid();

-- Replace the content-derived key with the identity key.
drop index if exists app_events_dedupe;
create unique index if not exists app_events_event_id_key
  on public.app_events (event_id);

-- VERIFY: expect one row, unique index on event_id, and no rows with a null id.
select indexname from pg_indexes
where schemaname = 'public' and tablename = 'app_events'
  and indexname in ('app_events_dedupe', 'app_events_event_id_key');

select count(*) as rows_missing_event_id from public.app_events where event_id is null;
