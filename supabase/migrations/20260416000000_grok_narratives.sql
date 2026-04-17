create table if not exists grok_narratives (
  bin text primary key,
  narrative text not null,
  generated_at timestamptz not null default now()
);
