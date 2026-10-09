-- Run on MAIN (gzzvhmmywaaxljpmoacm). Run this BEFORE installing the new app
-- build: the new build reads `narratives` and calls `cache_narrative`.
--
-- grok_narratives -> narratives (Kit no longer runs on Grok), plus
-- voice_version so the voice rewrite is resumable.
--
-- Old names keep working so a tester on an older build is not broken:
--   * view `grok_narratives` (security_invoker, read-only) over the table
--   * function `cache_grok_narrative` kept, now writing to `narratives`
-- Drop both once nobody is on a build older than this one.
--
-- Live definitions read with pg_get_functiondef / pg_policy on 2026-10-09
-- (per CLAUDE.md: never rebuild from a migration file).
begin;

alter table public.grok_narratives rename to narratives;

-- Policies, constraints and the primary key follow the table; rename them.
alter policy grok_narratives_public_read on public.narratives rename to narratives_public_read;
alter table public.narratives rename constraint grok_narratives_pkey to narratives_pkey;
alter table public.narratives rename constraint grok_narratives_bin_valid to narratives_bin_valid;

-- 0 = written before Kit had a voice. The rewrite job sets the current version.
alter table public.narratives add column if not exists voice_version int not null default 0;

-- Compatibility for older builds. security_invoker keeps RLS in force.
create view public.grok_narratives with (security_invoker = true) as
  select bin, narrative, generated_at, bbl from public.narratives;
grant select on public.grok_narratives to anon, authenticated;

-- New name. Body is the live cache_grok_narrative with the table renamed.
create or replace function public.cache_narrative(p_bin text, p_narrative text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
begin
  if coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then return; end if;
  if p_bin is null or p_bin !~ '^[0-9]+$' or p_bin ~ '^0+$' then return; end if;
  if p_narrative is null or length(btrim(p_narrative)) < 90 then return; end if;
  -- New stories are written in Kit's voice, so they start at the current version.
  insert into public.narratives (bin, narrative, voice_version) values (p_bin, p_narrative, 1)
  on conflict (bin) do nothing;
end;
$function$;

-- Old name, same behaviour, for older builds.
create or replace function public.cache_grok_narrative(p_bin text, p_narrative text)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
begin
  if coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then return; end if;
  if p_bin is null or p_bin !~ '^[0-9]+$' or p_bin ~ '^0+$' then return; end if;
  if p_narrative is null or length(btrim(p_narrative)) < 90 then return; end if;
  insert into public.narratives (bin, narrative) values (p_bin, p_narrative)
  on conflict (bin) do nothing;
end;
$function$;

-- Same grants as the original: authenticated only. Revoke from BOTH PUBLIC
-- and anon (CLAUDE.md: either one alone grants access).
revoke all on function public.cache_narrative(text, text) from public, anon;
grant execute on function public.cache_narrative(text, text) to authenticated, service_role;

commit;
notify pgrst, 'reload schema';

-- Checks:
-- select count(*) from public.narratives;                      -- 419 or more
-- select count(*) from public.grok_narratives;                 -- same
-- select has_function_privilege('anon', 'public.cache_narrative(text,text)', 'execute'); -- false
