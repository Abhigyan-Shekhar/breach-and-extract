-- Breach & Extract: schema. All tables live in the private "app" schema, which the
-- public API does not expose. Players and admins only reach data through the
-- SECURITY DEFINER functions in public (see 003_functions.sql).
create extension if not exists pgcrypto with schema extensions;
create schema if not exists app;
revoke all on schema app from public, anon, authenticated;

create table app.settings(
  key   text primary key,
  value jsonb not null
);

create table app.rounds(
  id           int primary key,
  status       text not null default 'locked' check (status in ('locked','open','closed')),
  opened_at    timestamptz,
  closed_at    timestamptz,
  duration_min int not null
);
insert into app.rounds(id, duration_min) values (1, 20), (2, 45), (3, 60);

create table app.teams(
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  name_key      text not null unique,
  member1       text not null,
  member2       text not null,
  token         uuid not null unique default gen_random_uuid(),
  join_code     text not null,
  created_at    timestamptz not null default now(),
  r1_order      int[],
  r2_qualified  boolean not null default false,
  r3_qualified  boolean not null default false,
  r3_seat       int,
  r3_unlocked   boolean not null default false,
  disqualified  boolean not null default false
);

create table app.violations(
  id      bigserial primary key,
  team_id uuid not null references app.teams on delete cascade,
  round   int,
  kind    text not null,
  detail  text,
  at      timestamptz not null default now()
);

-- Round 1
create table app.r1_questions(
  id      int primary key,
  kind    text not null check (kind in ('mcq','text')),
  title   text not null,
  prompt  text not null,
  code    text,
  options jsonb,
  answers jsonb not null          -- accepted answers, compared after app.norm()
);
create table app.r1_progress(
  team_id     uuid not null references app.teams on delete cascade,
  pos         int not null,
  q           int not null references app.r1_questions,
  served_at   timestamptz not null default now(),
  answered_at timestamptz,
  answer      text,
  correct     boolean,
  primary key (team_id, pos)
);

-- Round 2
create table app.r2_stages(
  id         int primary key,
  title      text not null,
  objective  text not null,
  unlock_min int not null,          -- minutes after round start when it opens on its own
  evidence   jsonb not null,        -- {"shared":[...], "agent1":[...], "agent2":[...]}
  hints      jsonb not null         -- three hint strings
);
create table app.r2_fields(
  id           text primary key,
  stage        int not null references app.r2_stages,
  ord          int not null,
  label        text not null,
  kind         text not null check (kind in ('text','choice','multi')),
  options      jsonb,
  answers      jsonb not null,
  points       int not null,
  max_attempts int,
  placeholder  text
);
create table app.r2_progress(
  team_id      uuid not null references app.teams on delete cascade,
  field_id     text not null references app.r2_fields,
  attempts     int not null default 0,
  solved       boolean not null default false,
  solved_at    timestamptz,
  solved_value text,
  primary key (team_id, field_id)
);
create table app.r2_hints(
  team_id uuid not null references app.teams on delete cascade,
  stage   int not null,
  level   int not null,
  at      timestamptz not null default now(),
  primary key (team_id, stage, level)
);

-- Round 3
create table app.r3_sheets(
  team_id      uuid primary key references app.teams on delete cascade,
  sheet        jsonb not null default '{}'::jsonb,
  updated_at   timestamptz not null default now(),
  submitted_at timestamptz
);
create table app.r3_scores(
  team_id   uuid primary key references app.teams on delete cascade,
  timeline  int not null default 0,
  reasoning int not null default 0,
  bonus     int not null default 0,
  hints     int not null default 0
);

-- Belt and braces: even if the schema were ever exposed, RLS with no policies blocks access.
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'app' loop
    execute format('alter table app.%I enable row level security', t);
    execute format('revoke all on app.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- Normalise an answer: upper case, keep only letters, digits and commas.
create function app.norm(t text) returns text
language sql immutable set search_path = '' as $$
  select upper(regexp_replace(coalesce(t, ''), '[^A-Za-z0-9,]', '', 'g'))
$$;
