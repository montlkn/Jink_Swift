-- v1.1 tester gate (redesign/v1). Run on MAIN (gzzvhmmywaaxljpmoacm).
-- Accounts listed here see v1.1 surfaces (Spots tags/visibility, Tonight,
-- "Walk these"). The app reads only its own row; adding testers is done here
-- by the owner, never from the client.

create table if not exists public.beta_testers (
  user_id   uuid primary key references auth.users (id) on delete cascade,
  added_at  timestamptz not null default now(),
  note      text
);

alter table public.beta_testers enable row level security;

drop policy if exists "read own tester row" on public.beta_testers;
create policy "read own tester row"
  on public.beta_testers for select
  to authenticated
  using (auth.uid() = user_id);

-- No insert/update/delete policies: only the owner (SQL editor) changes it.
revoke insert, update, delete on public.beta_testers from anon, authenticated;

-- Add testers (one row per account):
-- insert into public.beta_testers (user_id, note) values ('<uuid>', 'test group');

-- Separate from testers: your second account was still counted as an outside
-- user in the beta survey. Exclude it from metrics.
insert into public.beta_internal_users (user_id)
values ('23911578-efa1-4323-864b-f141df7c5033')
on conflict do nothing;
