-- Run on MAIN (gzzvhmmywaaxljpmoacm). One short, voiced hook per building,
-- written by the backend voice-layer job (docs/VOICE_LAYER_AND_COMPUTE.md).
-- The app reads it before any other headline source. Read-only to clients;
-- only the job (service role) writes.
begin;

create table if not exists public.building_hooks (
  bin           text primary key,
  hook          text not null check (char_length(hook) between 20 and 140),
  -- Where the fact behind the hook came from: 'lpc', 'nrhp', 'narrative',
  -- 'spots', 'anomaly'. Shown nowhere yet; kept for audits.
  source        text not null,
  -- Bump when the voice prompt changes so old hooks can be regenerated.
  voice_version int  not null default 1,
  created_at    timestamptz not null default now()
);

alter table public.building_hooks enable row level security;

drop policy if exists building_hooks_read on public.building_hooks;
create policy building_hooks_read on public.building_hooks
  for select to anon, authenticated using (true);

revoke insert, update, delete on public.building_hooks from anon, authenticated;

commit;
notify pgrst, 'reload schema';
