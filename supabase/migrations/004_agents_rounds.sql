-- Breach & Extract, event-day revision:
--  * every agent has their own email + password; Agent 1 is the team leader
--  * Round 1: one 20-minute clock per team, free movement between questions, leader only
--  * Round 2: answers are saved silently (no right/wrong feedback), stages open in order, no stage timers
--  * admin: import teams, reset a round, give a team a second chance at Round 1, reset an agent's password
--  * public live leaderboard (scores shown only when the coordinators reveal them)

-- ---------------- schema ----------------
alter table app.teams alter column join_code drop not null;
alter table app.teams add column if not exists r1_started_at   timestamptz;
alter table app.teams add column if not exists r1_submitted_at timestamptz;
alter table app.teams add column if not exists r1_retry        boolean not null default false;
alter table app.teams add column if not exists r2_submitted_at timestamptz;

create table if not exists app.agents(
  id         uuid primary key default gen_random_uuid(),
  team_id    uuid not null references app.teams on delete cascade,
  slot       int  not null check (slot in (1, 2)),
  name       text not null,
  email      text not null,
  email_key  text not null unique,
  pass_hash  text not null,
  token      uuid not null unique default gen_random_uuid(),
  last_login timestamptz,
  unique (team_id, slot)
);
alter table app.agents enable row level security;
revoke all on app.agents from public, anon, authenticated;

alter table app.r2_progress add column if not exists answer text;
alter table app.r2_progress add column if not exists answered_at timestamptz;

insert into app.settings(key, value) values ('board', '{"r1": false, "r2": false}')
on conflict (key) do nothing;

-- old self-registration is gone: teams are imported by the coordinators
drop function if exists public.team_join(text, text, text, text);
drop function if exists public.team_rejoin(text, text);
drop function if exists public.r1_current(uuid);
drop function if exists public.r1_answer(uuid, int, text);
drop function if exists public.r2_state(uuid, int);

-- ---------------- helpers ----------------
create or replace function app.agent_by_token(p_token uuid) returns app.agents
language plpgsql stable security definer set search_path = '' as $$
declare a app.agents;
begin
  select * into a from app.agents where token = p_token;
  if not found then raise exception 'BAD_TOKEN'; end if;
  return a;
end $$;

create or replace function app.team_by_token(p_token uuid) returns app.teams
language plpgsql stable security definer set search_path = '' as $$
declare t app.teams;
begin
  select tm.* into t from app.teams tm join app.agents a on a.team_id = tm.id where a.token = p_token;
  if not found then raise exception 'BAD_TOKEN'; end if;
  return t;
end $$;

-- a strong, readable password: 4-4-4 from an alphabet without look-alikes
create or replace function app.gen_password() returns text
language plpgsql volatile set search_path = '' as $$
declare abc text := 'ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789'; b bytea := extensions.gen_random_bytes(12); s text := ''; i int;
begin
  for i in 0..11 loop
    s := s || substr(abc, 1 + (get_byte(b, i) % length(abc)), 1);
    if i in (3, 7) then s := s || '-'; end if;
  end loop;
  return s;
end $$;

-- Round 1: when a team's own clock ends
create or replace function app.r1_deadline(t app.teams) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select t.r1_started_at + make_interval(mins => (select duration_min from app.rounds where id = 1))
$$;

create or replace function app.r1_time(p_team uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select case when t.r1_started_at is null then null else
    round(extract(epoch from least(coalesce(t.r1_submitted_at, now()), app.r1_deadline(t)) - t.r1_started_at)::numeric, 1) end
  from app.teams t where t.id = p_team
$$;

create or replace function app.r1_score(p_team uuid) returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from app.r1_progress where team_id = p_team and correct
$$;

-- Round 2: a stage is complete once every field has an answer (right or wrong); stages open in order
create or replace function app.r2_stage_complete(p_team uuid, p_stage int) returns boolean
language sql stable security definer set search_path = '' as $$
  select not exists (
    select 1 from app.r2_fields f
    left join app.r2_progress p on p.team_id = p_team and p.field_id = f.id
    where f.stage = p_stage and coalesce(p.answer, '') = '')
$$;

create or replace function app.r2_stage_unlocked(p_team uuid, p_stage int) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare r app.rounds;
begin
  select * into r from app.rounds where id = 2;
  if r.status = 'locked' or r.opened_at is null then return false; end if;
  if p_stage <= 1 then return true; end if;
  return app.r2_stage_unlocked(p_team, p_stage - 1) and app.r2_stage_complete(p_team, p_stage - 1);
end $$;

-- ---------------- login ----------------
create or replace function public.agent_login(p_email text, p_pass text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare a app.agents; t app.teams;
begin
  select * into a from app.agents where email_key = lower(btrim(coalesce(p_email, '')));
  if not found or a.pass_hash <> extensions.crypt(coalesce(p_pass, ''), a.pass_hash) then
    perform pg_sleep(0.7);
    raise exception 'BAD_LOGIN';
  end if;
  update app.agents set last_login = now() where id = a.id;
  select * into t from app.teams where id = a.team_id;
  return jsonb_build_object('token', a.token, 'slot', a.slot, 'name', a.name, 'team', t.name);
end $$;

create or replace function public.team_me(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare a app.agents; t app.teams;
begin
  a := app.agent_by_token(p_token);
  select * into t from app.teams where id = a.team_id;
  return jsonb_build_object(
    'agent', jsonb_build_object('slot', a.slot, 'name', a.name, 'email', a.email),
    'team', jsonb_build_object('name', t.name, 'member1', t.member1, 'member2', t.member2,
      'r2_qualified', t.r2_qualified, 'disqualified', t.disqualified,
      'r1_retry', t.r1_retry, 'r1_started', t.r1_started_at is not null, 'r1_submitted', t.r1_submitted_at is not null),
    'rounds', app.rounds_json(),
    'now', now());
end $$;

-- ---------------- Round 1 ----------------
create or replace function public.r1_state(p_token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare a app.agents; t app.teams; r app.rounds; v_total int; can_play boolean; qs jsonb;
begin
  a := app.agent_by_token(p_token);
  select * into t from app.teams where id = a.team_id;
  if t.disqualified then return jsonb_build_object('state', 'disqualified'); end if;
  if a.slot <> 1 then return jsonb_build_object('state', 'leader_only'); end if;
  select * into r from app.rounds where id = 1;
  select count(*) into v_total from app.r1_questions;
  can_play := r.status = 'open' or t.r1_retry;
  -- the team's clock ran out: seal it
  if t.r1_started_at is not null and t.r1_submitted_at is null and now() > app.r1_deadline(t) + interval '3 seconds' then
    update app.teams set r1_submitted_at = app.r1_deadline(t) where id = t.id returning * into t;
  end if;
  if t.r1_submitted_at is not null or (t.r1_started_at is not null and not can_play) then
    return jsonb_build_object('state', 'done', 'total', v_total,
      'answered', (select count(*) from app.r1_progress where team_id = t.id and coalesce(answer, '') <> ''));
  end if;
  if not can_play then
    return jsonb_build_object('state', case when r.status = 'locked' then 'locked' else 'closed' end);
  end if;
  if t.r1_started_at is null then
    return jsonb_build_object('state', 'ready', 'total', v_total, 'duration_min', r.duration_min, 'retry', t.r1_retry);
  end if;
  select jsonb_agg(jsonb_build_object('pos', p.pos, 'kind', q.kind, 'title', q.title, 'prompt', q.prompt,
           'code', q.code, 'options', q.options, 'answer', p.answer) order by p.pos)
    into qs from app.r1_progress p join app.r1_questions q on q.id = p.q where p.team_id = t.id;
  return jsonb_build_object('state', 'open', 'total', v_total, 'now', now(),
    'deadline', app.r1_deadline(t), 'questions', qs);
end $$;

create or replace function public.r1_start(p_token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare a app.agents; t app.teams;
begin
  a := app.agent_by_token(p_token);
  if a.slot <> 1 then raise exception 'LEADER_ONLY'; end if;
  select * into t from app.teams where id = a.team_id for update;
  if t.disqualified then raise exception 'DISQUALIFIED'; end if;
  if not ((select status from app.rounds where id = 1) = 'open' or t.r1_retry) then raise exception 'ROUND_CLOSED'; end if;
  if t.r1_started_at is null then
    update app.teams set r1_order = (select array_agg(id order by random()) from app.r1_questions),
                         r1_started_at = now(), r1_submitted_at = null
    where id = t.id returning * into t;
    delete from app.r1_progress where team_id = t.id;
    insert into app.r1_progress(team_id, pos, q, served_at)
    select t.id, o.pos, o.q, now() from unnest(t.r1_order) with ordinality as o(q, pos);
  end if;
  return public.r1_state(p_token);
end $$;

create or replace function public.r1_save(p_token uuid, p_pos int, p_answer text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare a app.agents; t app.teams; q app.r1_questions; v text := left(btrim(coalesce(p_answer, '')), 100);
begin
  a := app.agent_by_token(p_token);
  if a.slot <> 1 then raise exception 'LEADER_ONLY'; end if;
  select * into t from app.teams where id = a.team_id;
  if t.disqualified then raise exception 'DISQUALIFIED'; end if;
  if not ((select status from app.rounds where id = 1) = 'open' or t.r1_retry) then raise exception 'ROUND_CLOSED'; end if;
  if t.r1_started_at is null then raise exception 'NOT_STARTED'; end if;
  if t.r1_submitted_at is not null or now() > app.r1_deadline(t) + interval '3 seconds' then raise exception 'TIME_UP'; end if;
  select qq.* into q from app.r1_progress p join app.r1_questions qq on qq.id = p.q where p.team_id = t.id and p.pos = p_pos;
  if not found then raise exception 'BAD_QUESTION'; end if;
  update app.r1_progress set answer = nullif(v, ''), answered_at = case when v = '' then null else now() end,
         correct = case when v = '' then null else app.matches(v, q.answers) end
  where team_id = t.id and pos = p_pos;
  return jsonb_build_object('saved', true, 'pos', p_pos);
end $$;

create or replace function public.r1_submit(p_token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare a app.agents;
begin
  a := app.agent_by_token(p_token);
  if a.slot <> 1 then raise exception 'LEADER_ONLY'; end if;
  update app.teams set r1_submitted_at = least(now(), app.r1_deadline(teams.*))
  where id = a.team_id and r1_started_at is not null and r1_submitted_at is null;
  return public.r1_state(p_token);
end $$;

-- ---------------- Round 2 ----------------
create or replace function public.r2_state(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare a app.agents; t app.teams; r app.rounds; s app.r2_stages; stages jsonb := '[]'; fields jsonb; ev jsonb; hints jsonb;
        unl boolean; agent_key text;
begin
  a := app.agent_by_token(p_token);
  agent_key := case when a.slot = 2 then 'agent2' else 'agent1' end;
  select * into t from app.teams where id = a.team_id;
  if t.disqualified then return jsonb_build_object('state', 'disqualified'); end if;
  select * into r from app.rounds where id = 2;
  if r.status = 'locked' then return jsonb_build_object('state', 'locked'); end if;
  if not t.r2_qualified then return jsonb_build_object('state', 'not_qualified'); end if;
  for s in select * from app.r2_stages order by id loop
    unl := app.r2_stage_unlocked(t.id, s.id);
    fields := null; ev := null; hints := null;
    if unl then
      ev := coalesce(s.evidence->'shared', '[]') || coalesce(s.evidence->agent_key, '[]');
      select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'label', f.label, 'kind', f.kind, 'options', f.options,
               'points', f.points, 'placeholder', f.placeholder, 'answer', p.answer, 'answered_at', p.answered_at) order by f.ord), '[]')
        into fields
        from app.r2_fields f left join app.r2_progress p on p.team_id = t.id and p.field_id = f.id
        where f.stage = s.id;
      select coalesce(jsonb_agg(jsonb_build_object('level', h.level, 'text', s.hints->>(h.level - 1)) order by h.level), '[]')
        into hints from app.r2_hints h where h.team_id = t.id and h.stage = s.id;
    end if;
    stages := stages || jsonb_build_object('id', s.id, 'title', s.title, 'objective', s.objective, 'unlocked', unl,
      'complete', unl and app.r2_stage_complete(t.id, s.id), 'evidence', ev, 'fields', fields, 'hints', hints);
  end loop;
  return jsonb_build_object('state', case when r.status = 'closed' then 'closed' else 'open' end,
    'slot', a.slot, 'opened_at', r.opened_at, 'duration_min', r.duration_min, 'now', now(),
    'submitted_at', t.r2_submitted_at, 'stages', stages);
end $$;

create or replace function public.r2_submit(p_token uuid, p_field text, p_answer text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; f app.r2_fields; ok boolean; norm_multi text; v text := left(btrim(coalesce(p_answer, '')), 80);
begin
  t := app.team_by_token(p_token);
  if t.disqualified then raise exception 'DISQUALIFIED'; end if;
  if (select status from app.rounds where id = 2) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  if not t.r2_qualified then raise exception 'NOT_QUALIFIED'; end if;
  if t.r2_submitted_at is not null then raise exception 'ALREADY_SUBMITTED'; end if;
  select * into f from app.r2_fields where id = p_field;
  if not found then raise exception 'BAD_FIELD'; end if;
  if not app.r2_stage_unlocked(t.id, f.stage) then raise exception 'STAGE_LOCKED'; end if;
  if v = '' then raise exception 'EMPTY_ANSWER'; end if;
  if f.kind = 'multi' then
    select string_agg(x, ',' order by x) into norm_multi
      from (select distinct x from unnest(string_to_array(app.norm(v), ',')) x where x <> '') d;
    ok := coalesce(norm_multi, '') = (f.answers->>0);
  else
    ok := app.matches(v, f.answers);
  end if;
  insert into app.r2_progress(team_id, field_id) values (t.id, f.id) on conflict do nothing;
  update app.r2_progress set attempts = attempts + 1, answer = v, answered_at = now(), solved = ok,
         solved_at = case when ok then now() end, solved_value = case when ok then v end
  where team_id = t.id and field_id = f.id;
  return jsonb_build_object('saved', true);
end $$;

create or replace function public.r2_finish(p_token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; missing int;
begin
  t := app.team_by_token(p_token);
  if (select status from app.rounds where id = 2) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  if not t.r2_qualified then raise exception 'NOT_QUALIFIED'; end if;
  select count(*) into missing from app.r2_fields f left join app.r2_progress p on p.team_id = t.id and p.field_id = f.id
   where coalesce(p.answer, '') = '';
  if missing > 0 then raise exception 'UNANSWERED'; end if;
  update app.teams set r2_submitted_at = coalesce(r2_submitted_at, now()) where id = t.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.r2_hint(p_token uuid, p_stage int) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; lvl int; s app.r2_stages;
begin
  t := app.team_by_token(p_token);
  if (select status from app.rounds where id = 2) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  if not t.r2_qualified then raise exception 'NOT_QUALIFIED'; end if;
  if t.r2_submitted_at is not null then raise exception 'ALREADY_SUBMITTED'; end if;
  if not app.r2_stage_unlocked(t.id, p_stage) then raise exception 'STAGE_LOCKED'; end if;
  select * into s from app.r2_stages where id = p_stage;
  select coalesce(max(level), 0) + 1 into lvl from app.r2_hints where team_id = t.id and stage = p_stage;
  if lvl > 3 then raise exception 'NO_MORE_HINTS'; end if;
  insert into app.r2_hints(team_id, stage, level) values (t.id, p_stage, lvl) on conflict do nothing;
  return jsonb_build_object('level', lvl, 'text', s.hints->>(lvl - 1));
end $$;

-- ---------------- public leaderboard ----------------
create or replace function public.leaderboard() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare b jsonb; r1 jsonb; r2 jsonb; n1 int; n2 int;
begin
  select value into b from app.settings where key = 'board';
  select count(*) into n1 from app.r1_questions;
  select count(*) into n2 from app.r2_fields;
  select coalesce(jsonb_agg(x order by (x->>'score')::numeric desc nulls last, (x->>'answered')::int desc, (x->>'time')::numeric asc nulls last, x->>'team'), '[]') into r1 from (
    select jsonb_build_object('team', t.name,
      'answered', (select count(*) from app.r1_progress p where p.team_id = t.id and coalesce(p.answer, '') <> ''),
      'done', t.r1_submitted_at is not null, 'time', app.r1_time(t.id),
      'score', case when coalesce((b->>'r1')::boolean, false) then app.r1_score(t.id) end) x
    from app.teams t where not t.disqualified) q;
  select coalesce(jsonb_agg(x order by (x->>'score')::numeric desc nulls last, (x->>'answered')::int desc, x->>'done_at' asc nulls last, x->>'team'), '[]') into r2 from (
    select jsonb_build_object('team', t.name,
      'answered', (select count(*) from app.r2_progress p where p.team_id = t.id and coalesce(p.answer, '') <> ''),
      'done_at', t.r2_submitted_at,
      'score', case when coalesce((b->>'r2')::boolean, false) then app.r2_score(t.id) end) x
    from app.teams t where not t.disqualified and t.r2_qualified) q;
  return jsonb_build_object('now', now(), 'rounds', app.rounds_json(), 'reveal', b,
    'r1_total', n1, 'r2_total', n2, 'r1', r1, 'r2', r2);
end $$;

-- ---------------- admin ----------------
create or replace function public.admin_import_teams(p_pass text, p_rows jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare r jsonb; t app.teams; res jsonb := '[]'; p1 text; p2 text; n text; e1 text; e2 text;
begin
  perform app.check_admin(p_pass);
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'BAD_ROWS'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    n := btrim(coalesce(r->>'team', '')); e1 := lower(btrim(coalesce(r->>'email1', ''))); e2 := lower(btrim(coalesce(r->>'email2', '')));
    if length(n) < 2 or length(n) > 40 then raise exception 'BAD_TEAM_NAME: %', n; end if;
    if e1 !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or e2 !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'BAD_EMAIL: %', n; end if;
    if e1 = e2 then raise exception 'SAME_EMAIL: %', n; end if;
    if exists (select 1 from app.teams where name_key = lower(n)) then raise exception 'TEAM_EXISTS: %', n; end if;
    if exists (select 1 from app.agents where email_key in (e1, e2)) then raise exception 'EMAIL_EXISTS: %', n; end if;
    insert into app.teams(name, name_key, member1, member2)
    values (n, lower(n), left(btrim(coalesce(r->>'name1', 'Agent 1')), 60), left(btrim(coalesce(r->>'name2', 'Agent 2')), 60))
    returning * into t;
    p1 := app.gen_password(); p2 := app.gen_password();
    insert into app.agents(team_id, slot, name, email, email_key, pass_hash) values
      (t.id, 1, t.member1, btrim(r->>'email1'), e1, extensions.crypt(p1, extensions.gen_salt('bf', 8))),
      (t.id, 2, t.member2, btrim(r->>'email2'), e2, extensions.crypt(p2, extensions.gen_salt('bf', 8)));
    res := res || jsonb_build_object('team', t.name, 'name1', t.member1, 'email1', btrim(r->>'email1'), 'password1', p1,
                                     'name2', t.member2, 'email2', btrim(r->>'email2'), 'password2', p2);
  end loop;
  return res;
end $$;

create or replace function public.admin_agent_password(p_pass text, p_team uuid, p_slot int) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare p text := app.gen_password(); a app.agents;
begin
  perform app.check_admin(p_pass);
  update app.agents set pass_hash = extensions.crypt(p, extensions.gen_salt('bf', 8)), token = gen_random_uuid()
  where team_id = p_team and slot = p_slot returning * into a;
  if not found then raise exception 'NO_AGENT'; end if;
  return jsonb_build_object('email', a.email, 'name', a.name, 'password', p);
end $$;

create or replace function public.admin_set_round(p_pass text, p_round int, p_action text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if p_action = 'open' then
    update app.rounds set status = 'open', opened_at = coalesce(opened_at, now()), closed_at = null where id = p_round;
  elsif p_action = 'close' then
    update app.rounds set status = 'closed', closed_at = now() where id = p_round;
    if p_round = 1 then update app.teams set r1_retry = false where r1_retry and r1_started_at is null; end if;
  elsif p_action = 'lock' then
    update app.rounds set status = 'locked', opened_at = null, closed_at = null where id = p_round;
  elsif p_action = 'restart_clock' then
    update app.rounds set opened_at = now() where id = p_round;
  elsif p_action = 'reset' then
    -- wipe every team's progress in this round and lock it again
    update app.rounds set status = 'locked', opened_at = null, closed_at = null where id = p_round;
    if p_round = 1 then
      delete from app.r1_progress where true;
      update app.teams set r1_order = null, r1_started_at = null, r1_submitted_at = null, r1_retry = false where true;
    elsif p_round = 2 then
      delete from app.r2_progress where true;
      delete from app.r2_hints where true;
      update app.teams set r2_submitted_at = null where true;
    elsif p_round = 3 then
      delete from app.r3_sheets where true;
      delete from app.r3_scores where true;
      update app.teams set r3_unlocked = false where true;
    end if;
    delete from app.violations where round = p_round;
  else
    raise exception 'BAD_ACTION';
  end if;
  return app.rounds_json();
end $$;

create or replace function public.admin_team(p_pass text, p_team uuid, p_action text, p_value int default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  case p_action
    when 'disqualify'  then update app.teams set disqualified = true where id = p_team;
    when 'reinstate'   then update app.teams set disqualified = false where id = p_team;
    when 'q2_on'       then update app.teams set r2_qualified = true where id = p_team;
    when 'q2_off'      then update app.teams set r2_qualified = false where id = p_team;
    when 'q3_on'       then update app.teams set r3_qualified = true,
                              r3_seat = coalesce(p_value, r3_seat, (select coalesce(max(r3_seat), 0) + 1 from app.teams)) where id = p_team;
    when 'q3_off'      then update app.teams set r3_qualified = false, r3_seat = null where id = p_team;
    when 'seat'        then update app.teams set r3_seat = p_value where id = p_team;
    when 'reset_r1', 'r1_retry' then
      -- second chance: wipe the team's Round 1 and let them play it again, even after the round has closed
      delete from app.r1_progress where team_id = p_team;
      update app.teams set r1_order = null, r1_started_at = null, r1_submitted_at = null, r1_retry = true where id = p_team;
    when 'r1_retry_off' then update app.teams set r1_retry = false where id = p_team;
    when 'reset_r2'    then
      delete from app.r2_progress where team_id = p_team; delete from app.r2_hints where team_id = p_team;
      update app.teams set r2_submitted_at = null where id = p_team;
    when 'reopen_r2'   then update app.teams set r2_submitted_at = null where id = p_team;
    when 'reopen_r3'   then update app.r3_sheets set submitted_at = null where team_id = p_team;
    when 'delete'      then delete from app.teams where id = p_team;
    else raise exception 'BAD_ACTION';
  end case;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_set_setting(p_pass text, p_key text, p_value jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if p_key not in ('event_code', 'r2_exit_codes', 'r3_key', 'r3_suspects', 'board') then raise exception 'BAD_KEY'; end if;
  insert into app.settings(key, value) values (p_key, p_value)
  on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_auto_qualify(p_pass text, p_round int, p_n int) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if p_round = 2 then
    update app.teams set r2_qualified = false where true;
    update app.teams t set r2_qualified = true from (
      select tm.id from app.teams tm where not tm.disqualified and tm.r1_started_at is not null
      order by app.r1_score(tm.id) desc, app.r1_time(tm.id) asc nulls last
      limit p_n) w where t.id = w.id;
  elsif p_round = 3 then
    update app.teams set r3_qualified = false, r3_seat = null where true;
    update app.teams t set r3_qualified = true, r3_seat = w.seat from (
      select tm.id, row_number() over (order by app.r2_score(tm.id) desc, tm.r2_submitted_at asc nulls last) as seat
      from app.teams tm where not tm.disqualified and tm.r2_qualified
      order by seat limit p_n) w where t.id = w.id;
  else
    raise exception 'BAD_ROUND';
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_overview(p_pass text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_key jsonb;
begin
  perform app.check_admin(p_pass);
  select s.value into v_key from app.settings s where s.key = 'r3_key';
  return jsonb_build_object(
    'now', now(),
    'rounds', app.rounds_json(),
    'settings', (select jsonb_object_agg(s.key, s.value) from app.settings s where s.key <> 'admin_hash'),
    'r1_total', (select count(*) from app.r1_questions),
    'r2_fields', (select count(*) from app.r2_fields),
    'teams', (select coalesce(jsonb_agg(x order by x->>'name'), '[]') from (
      select jsonb_build_object(
        'id', t.id, 'name', t.name, 'member1', t.member1, 'member2', t.member2,
        'agents', (select coalesce(jsonb_agg(jsonb_build_object('slot', a.slot, 'name', a.name, 'email', a.email, 'last_login', a.last_login) order by a.slot), '[]')
                   from app.agents a where a.team_id = t.id),
        'created_at', t.created_at, 'disqualified', t.disqualified,
        'r2_qualified', t.r2_qualified, 'r3_qualified', t.r3_qualified, 'r3_seat', t.r3_seat, 'r3_unlocked', t.r3_unlocked,
        'violations', (select count(*) from app.violations v where v.team_id = t.id),
        'r1_score', app.r1_score(t.id),
        'r1_answered', (select count(*) from app.r1_progress p where p.team_id = t.id and coalesce(p.answer, '') <> ''),
        'r1_started_at', t.r1_started_at, 'r1_submitted_at', t.r1_submitted_at, 'r1_retry', t.r1_retry,
        'r1_time', app.r1_time(t.id),
        'r2_score', app.r2_score(t.id),
        'r2_solved', (select count(*) from app.r2_progress p where p.team_id = t.id and p.solved),
        'r2_answered', (select count(*) from app.r2_progress p where p.team_id = t.id and coalesce(p.answer, '') <> ''),
        'r2_hints', (select count(*) from app.r2_hints h where h.team_id = t.id),
        'r2_finished_at', t.r2_submitted_at,
        'r3_sheet', sh.sheet, 'r3_submitted_at', sh.submitted_at,
        'r3_auto', app.r3_auto(coalesce(sh.sheet, '{}'), v_key),
        'r3_manual', jsonb_build_object('timeline', coalesce(sc.timeline, 0), 'reasoning', coalesce(sc.reasoning, 0),
                                        'bonus', coalesce(sc.bonus, 0), 'hints', coalesce(sc.hints, 0)),
        'r3_total', app.r3_auto(coalesce(sh.sheet, '{}'), v_key) + coalesce(sc.timeline, 0) + coalesce(sc.reasoning, 0)
                    + coalesce(sc.bonus, 0) - 2 * coalesce(sc.hints, 0)
      ) x
      from app.teams t
      left join app.r3_sheets sh on sh.team_id = t.id
      left join app.r3_scores sc on sc.team_id = t.id) q),
    'violations', (select coalesce(jsonb_agg(jsonb_build_object('team', t.name, 'round', v.round, 'kind', v.kind,
                     'detail', v.detail, 'at', v.at) order by v.at desc), '[]')
                   from (select * from app.violations order by at desc limit 60) v join app.teams t on t.id = v.team_id)
  );
end $$;

-- ---------------- permissions ----------------
revoke execute on all functions in schema app from public, anon, authenticated;
do $$
declare f text;
begin
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'team\_%' or p.proname like 'r1\_%' or p.proname like 'r2\_%'
                 or p.proname like 'r3\_%' or p.proname like 'admin\_%' or p.proname in ('agent_login', 'leaderboard')) loop
    execute format('revoke execute on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated', f);
  end loop;
end $$;
