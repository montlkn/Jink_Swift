-- Community contributions — cross-app, field-level corrections/additions.
-- Runs on the MAIN project (gzzvhmmywaaxljpmoacm): RLS is tied to auth.uid(),
-- and this sits alongside lore_submissions / profiles. Claude cannot reach MAIN
-- ([[db_access]]) — RUN THIS BY HAND in the Supabase SQL editor.
--
-- Design (see CommunityContributionService.swift):
--   * A generic overlay, never mutating the canonical building/lore/place record.
--   * entity_type mirrors SavedRef.Kind ('building'|'lore'|'plaque'|'place'|'wiki'…).
--   * entity_id is the clean BIN (buildings) or the lore_event / place UUID.
--   * field_key is a registry key ('address','year_built','architect',…) or 'note'
--     for a freeform fact.
--   * No verification gate: canonical value is shown as-is, community values are
--     shown alongside and clearly marked. Latest wins for display; alternates
--     expand under a superscript count.
--   * Guardrails: signed-in to write; owner edits/deletes own; flag-to-hide.

-- 1. Contributions ---------------------------------------------------------
create table if not exists public.community_contributions (
    id           uuid primary key default gen_random_uuid(),
    entity_type  text not null,
    entity_id    text not null,
    field_key    text not null,
    value        text not null,
    user_id      uuid not null references auth.users(id) on delete cascade,
    -- Denormalised at write time so the display never needs a cross-project
    -- join back to profiles (contributions live on MAIN, buildings on the
    -- BUILDINGS project). Degrades to 'explorer' when the user has no username.
    author_name  text not null default 'explorer',
    created_at   timestamptz not null default now(),
    updated_at   timestamptz not null default now(),
    -- Set by the flag RPC once flag_threshold distinct users flag it. Nothing is
    -- deleted, so un-hiding is just clearing this back to null.
    hidden_at    timestamptz
);

-- Primary read path: every contribution for one entity, freshest first.
create index if not exists community_contributions_entity_idx
    on public.community_contributions (entity_type, entity_id, created_at desc)
    where hidden_at is null;
create index if not exists community_contributions_user_idx
    on public.community_contributions (user_id);

alter table public.community_contributions enable row level security;

-- Read: everyone sees live contributions; an owner still sees their own hidden ones.
drop policy if exists community_contributions_read on public.community_contributions;
create policy community_contributions_read on public.community_contributions
    for select using (hidden_at is null or user_id = auth.uid());

-- Write: only as yourself.
drop policy if exists community_contributions_insert on public.community_contributions;
create policy community_contributions_insert on public.community_contributions
    for insert with check (auth.uid() = user_id);

drop policy if exists community_contributions_update on public.community_contributions;
create policy community_contributions_update on public.community_contributions
    for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists community_contributions_delete on public.community_contributions;
create policy community_contributions_delete on public.community_contributions
    for delete using (auth.uid() = user_id);

-- 2. Flags -----------------------------------------------------------------
create table if not exists public.community_contribution_flags (
    contribution_id uuid not null references public.community_contributions(id) on delete cascade,
    user_id         uuid not null references auth.users(id) on delete cascade,
    reason          text,
    created_at      timestamptz not null default now(),
    primary key (contribution_id, user_id)
);

alter table public.community_contribution_flags enable row level security;

drop policy if exists community_contribution_flags_insert on public.community_contribution_flags;
create policy community_contribution_flags_insert on public.community_contribution_flags
    for insert with check (auth.uid() = user_id);

-- 3. Flag RPC (SECURITY DEFINER) ------------------------------------------
-- Mirrors flag_lore_event: one flag per user (idempotent via PK), and once
-- p_threshold distinct users have flagged it the contribution is hidden.
-- Returns a status string the client maps to FlagResult.
create or replace function public.flag_community_contribution(
    p_contribution_id uuid,
    p_user_id         uuid,
    p_reason          text,
    p_threshold       int
) returns table(status text)
language plpgsql
security definer
set search_path = public
as $$
declare
    v_inserted boolean;
    v_count    int;
begin
    insert into public.community_contribution_flags (contribution_id, user_id, reason)
    values (p_contribution_id, p_user_id, p_reason)
    on conflict (contribution_id, user_id) do nothing;
    get diagnostics v_count = row_count;
    v_inserted := v_count > 0;

    if not v_inserted then
        return query select 'already_flagged'::text;
        return;
    end if;

    select count(*) into v_count
    from public.community_contribution_flags
    where contribution_id = p_contribution_id;

    if v_count >= p_threshold then
        update public.community_contributions
        set hidden_at = now()
        where id = p_contribution_id and hidden_at is null;
        return query select 'unpublished'::text;
    else
        return query select 'recorded'::text;
    end if;
end;
$$;

grant execute on function public.flag_community_contribution(uuid, uuid, text, int) to authenticated;
