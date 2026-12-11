-- Breach & Extract: the only way in. Every function runs as its owner with an empty
-- search_path; players authenticate with their team token, organisers with the admin password.

-- ---------- internal helpers (app schema, not exposed) ----------
create function app.team_by_token(p_token uuid) returns app.teams
language plpgsql stable security definer set search_path = '' as $$
declare t app.teams;
begin
  select * into t from app.teams where token = p_token;
  if not found then raise exception 'BAD_TOKEN'; end if;
  return t;
end $$;

create function app.check_admin(p_pass text) returns void
language plpgsql stable security definer set search_path = '' as $$
declare h text;
begin
  select value #>> '{}' into h from app.settings where key = 'admin_hash';
  if h is null or p_pass is null or extensions.crypt(p_pass, h) <> h then
    perform pg_sleep(0.6);
    raise exception 'BAD_ADMIN';
  end if;
end $$;

create function app.matches(p_answer text, p_accepted jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select exists (select 1 from jsonb_array_elements_text(p_accepted) a
                 where app.norm(a) = app.norm(p_answer) and app.norm(p_answer) <> '')
$$;

create function app.rounds_json() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'status', status, 'opened_at', opened_at,
         'closed_at', closed_at, 'duration_min', duration_min) order by id), '[]'::jsonb)
  from app.rounds
$$;

-- Round 2: a stage is "complete" when every field is solved or out of attempts.
create function app.r2_stage_complete(p_team uuid, p_stage int) returns boolean
language sql stable security definer set search_path = '' as $$
  select not exists (
    select 1 from app.r2_fields f
    left join app.r2_progress p on p.team_id = p_team and p.field_id = f.id
    where f.stage = p_stage
      and not coalesce(p.solved, false)
      and not (f.max_attempts is not null and coalesce(p.attempts, 0) >= f.max_attempts))
$$;

create function app.r2_stage_unlocked(p_team uuid, p_stage int) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare r app.rounds; s app.r2_stages; el numeric;
begin
  select * into r from app.rounds where id = 2;
  if r.status = 'locked' or r.opened_at is null then return false; end if;
  if p_stage = 1 then return true; end if;
  select * into s from app.r2_stages where id = p_stage;
  if not found then return false; end if;
  el := extract(epoch from now() - r.opened_at) / 60;
  if el >= s.unlock_min then return true; end if;
  return app.r2_stage_unlocked(p_team, p_stage - 1) and app.r2_stage_complete(p_team, p_stage - 1);
end $$;

create function app.r2_score(p_team uuid) returns int
language sql stable security definer set search_path = '' as $$
  select coalesce((select sum(f.points) from app.r2_progress p join app.r2_fields f on f.id = p.field_id
                   where p.team_id = p_team and p.solved), 0)::int
       - 2 * (select count(*) from app.r2_hints where team_id = p_team)::int
$$;

create function app.r3_auto(p_sheet jsonb, p_key jsonb) returns int
language plpgsql immutable set search_path = '' as $$
declare s int := 0; k text; i int;
begin
  if p_key is null or p_key = '{}'::jsonb then return 0; end if;
  if app.norm(p_sheet->>'insider') <> '' and app.norm(p_sheet->>'insider') = app.norm(p_key->>'insider') then s := s + 25; end if;
  if jsonb_typeof(p_key->'matrix') = 'object' then
    for k in select jsonb_object_keys(p_key->'matrix') loop
      for i in 0..2 loop
        if coalesce(p_key->'matrix'->k->>i, '') <> ''
           and p_key->'matrix'->k->>i = p_sheet->'matrix'->k->>i then s := s + 3; end if;
      end loop;
    end loop;
  end if;
  if app.norm(p_sheet->>'exit_code') <> '' and app.norm(p_sheet->>'exit_code') = app.norm(p_key->>'exit_code') then s := s + 10; end if;
  return s;
end $$;

-- ================= TEAM FUNCTIONS =================
create function public.team_join(p_code text, p_name text, p_m1 text, p_m2 text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare code text; t app.teams; n text := btrim(coalesce(p_name, ''));
begin
  select value #>> '{}' into code from app.settings where key = 'event_code';
  if app.norm(p_code) <> app.norm(code) then perform pg_sleep(0.5); raise exception 'BAD_EVENT_CODE'; end if;
  if length(n) < 2 or length(n) > 32 then raise exception 'BAD_NAME'; end if;
  if length(btrim(coalesce(p_m1,''))) < 2 or length(btrim(coalesce(p_m2,''))) < 2
     or length(p_m1) > 40 or length(p_m2) > 40 then raise exception 'BAD_MEMBERS'; end if;
  if exists (select 1 from app.teams where name_key = lower(n)) then raise exception 'TEAM_EXISTS'; end if;
  if (select count(*) from app.teams) >= 80 then raise exception 'EVENT_FULL'; end if;
  insert into app.teams(name, name_key, member1, member2, join_code)
  values (n, lower(n), btrim(p_m1), btrim(p_m2), upper(substr(md5(gen_random_uuid()::text), 1, 6)))
  returning * into t;
  return jsonb_build_object('token', t.token, 'join_code', t.join_code, 'name', t.name);
end $$;

create function public.team_rejoin(p_name text, p_join_code text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams;
begin
  select * into t from app.teams where name_key = lower(btrim(coalesce(p_name,''))) and join_code = upper(btrim(coalesce(p_join_code,'')));
  if not found then perform pg_sleep(0.6); raise exception 'BAD_REJOIN'; end if;
  return jsonb_build_object('token', t.token, 'join_code', t.join_code, 'name', t.name);
end $$;

create function public.team_me(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t app.teams;
begin
  t := app.team_by_token(p_token);
  return jsonb_build_object(
    'team', jsonb_build_object('name', t.name, 'member1', t.member1, 'member2', t.member2, 'join_code', t.join_code,
      'r2_qualified', t.r2_qualified, 'r3_qualified', t.r3_qualified, 'r3_unlocked', t.r3_unlocked,
      'disqualified', t.disqualified),
    'rounds', app.rounds_json(),
    'now', now());
end $$;

create function public.team_violation(p_token uuid, p_round int, p_kind text, p_detail text) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams;
begin
  t := app.team_by_token(p_token);
  if (select count(*) from app.violations where team_id = t.id) > 500 then return; end if;
  insert into app.violations(team_id, round, kind, detail)
  values (t.id, p_round, left(coalesce(p_kind,'event'), 40), left(p_detail, 200));
end $$;

-- ---------- Round 1 ----------
create function public.r1_current(p_token uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; r app.rounds; v_pos int; v_total int; p app.r1_progress; q app.r1_questions;
begin
  t := app.team_by_token(p_token);
  if t.disqualified then return jsonb_build_object('state', 'disqualified'); end if;
  select * into r from app.rounds where id = 1;
  if r.status = 'locked' then return jsonb_build_object('state', 'locked'); end if;
  select count(*) into v_total from app.r1_questions;
  if r.status = 'closed' then
    select count(*) into v_pos from app.r1_progress where team_id = t.id and answered_at is not null;
    return jsonb_build_object('state', 'done', 'answered', v_pos, 'total', v_total);
  end if;
  if t.r1_order is null then
    update app.teams set r1_order = (select array_agg(id order by random()) from app.r1_questions)
    where id = t.id returning * into t;
  end if;
  -- time out an abandoned question (2 minutes + small grace)
  update app.r1_progress set answered_at = served_at + interval '120 seconds', answer = null, correct = false
  where team_id = t.id and answered_at is null and now() > served_at + interval '123 seconds';
  select count(*) into v_pos from app.r1_progress where team_id = t.id and answered_at is not null;
  if v_pos >= v_total then
    return jsonb_build_object('state', 'done', 'answered', v_pos, 'total', v_total);
  end if;
  insert into app.r1_progress(team_id, pos, q) values (t.id, v_pos + 1, t.r1_order[v_pos + 1])
  on conflict (team_id, pos) do nothing;
  select * into p from app.r1_progress where team_id = t.id and pos = v_pos + 1;
  select * into q from app.r1_questions where id = p.q;
  return jsonb_build_object('state', 'question', 'pos', p.pos, 'total', v_total,
    'remaining', greatest(0, 120 - extract(epoch from now() - p.served_at)),
    'question', jsonb_build_object('kind', q.kind, 'title', q.title, 'prompt', q.prompt, 'code', q.code, 'options', q.options));
end $$;

create function public.r1_answer(p_token uuid, p_pos int, p_answer text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; p app.r1_progress; q app.r1_questions;
begin
  t := app.team_by_token(p_token);
  if t.disqualified then raise exception 'DISQUALIFIED'; end if;
  if (select status from app.rounds where id = 1) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  select * into p from app.r1_progress where team_id = t.id and pos = p_pos and answered_at is null for update;
  if found then
    select * into q from app.r1_questions where id = p.q;
    if now() > p.served_at + interval '123 seconds' then
      update app.r1_progress set answered_at = served_at + interval '120 seconds', answer = null, correct = false
      where team_id = t.id and pos = p_pos;
    else
      update app.r1_progress set answered_at = now(), answer = left(p_answer, 100),
             correct = app.matches(p_answer, q.answers)
      where team_id = t.id and pos = p_pos;
    end if;
  end if;
  return public.r1_current(p_token);
end $$;

-- ---------- Round 2 ----------
create function public.r2_state(p_token uuid, p_agent int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t app.teams; r app.rounds; s app.r2_stages; stages jsonb := '[]'; fields jsonb; ev jsonb; hints jsonb;
        unl boolean; v_exit timestamptz; agent_key text := case when p_agent = 2 then 'agent2' else 'agent1' end;
begin
  t := app.team_by_token(p_token);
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
               'points', f.points, 'max_attempts', f.max_attempts, 'placeholder', f.placeholder,
               'attempts', coalesce(p.attempts, 0), 'solved', coalesce(p.solved, false), 'value', p.solved_value,
               'solved_at', p.solved_at) order by f.ord), '[]')
        into fields
        from app.r2_fields f left join app.r2_progress p on p.team_id = t.id and p.field_id = f.id
        where f.stage = s.id;
      select coalesce(jsonb_agg(jsonb_build_object('level', h.level, 'text', s.hints->>(h.level - 1)) order by h.level), '[]')
        into hints from app.r2_hints h where h.team_id = t.id and h.stage = s.id;
    end if;
    stages := stages || jsonb_build_object('id', s.id, 'title', s.title, 'objective', s.objective,
      'unlock_at', r.opened_at + make_interval(mins => s.unlock_min), 'unlocked', unl,
      'complete', unl and app.r2_stage_complete(t.id, s.id),
      'evidence', ev, 'fields', fields, 'hints', hints);
  end loop;
  select solved_at into v_exit from app.r2_progress where team_id = t.id and field_id = 'exit_code' and solved;
  return jsonb_build_object('state', case when r.status = 'closed' then 'closed' else 'open' end,
    'opened_at', r.opened_at, 'duration_min', r.duration_min, 'now', now(),
    'score', app.r2_score(t.id), 'finished_at', v_exit, 'stages', stages);
end $$;

create function public.r2_submit(p_token uuid, p_field text, p_answer text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; f app.r2_fields; p app.r2_progress; ok boolean; norm_multi text;
begin
  t := app.team_by_token(p_token);
  if t.disqualified then raise exception 'DISQUALIFIED'; end if;
  if (select status from app.rounds where id = 2) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  if not t.r2_qualified then raise exception 'NOT_QUALIFIED'; end if;
  select * into f from app.r2_fields where id = p_field;
  if not found then raise exception 'BAD_FIELD'; end if;
  if not app.r2_stage_unlocked(t.id, f.stage) then raise exception 'STAGE_LOCKED'; end if;
  insert into app.r2_progress(team_id, field_id) values (t.id, f.id) on conflict do nothing;
  select * into p from app.r2_progress where team_id = t.id and field_id = f.id for update;
  if p.solved then return jsonb_build_object('correct', true, 'already', true); end if;
  if f.max_attempts is not null and p.attempts >= f.max_attempts then raise exception 'NO_ATTEMPTS_LEFT'; end if;
  if f.kind = 'multi' then
    select string_agg(x, ',' order by x) into norm_multi
      from (select distinct x from unnest(string_to_array(app.norm(p_answer), ',')) x where x <> '') d;
    ok := coalesce(norm_multi, '') = (f.answers->>0);
  else
    ok := app.matches(p_answer, f.answers);
  end if;
  update app.r2_progress set attempts = attempts + 1, solved = ok,
         solved_at = case when ok then now() end,
         solved_value = case when ok then left(btrim(p_answer), 80) end
  where team_id = t.id and field_id = f.id;
  return jsonb_build_object('correct', ok,
    'attempts_left', case when f.max_attempts is null then null else f.max_attempts - p.attempts - 1 end);
end $$;

create function public.r2_hint(p_token uuid, p_stage int) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; lvl int; s app.r2_stages;
begin
  t := app.team_by_token(p_token);
  if (select status from app.rounds where id = 2) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  if not t.r2_qualified then raise exception 'NOT_QUALIFIED'; end if;
  if not app.r2_stage_unlocked(t.id, p_stage) then raise exception 'STAGE_LOCKED'; end if;
  select * into s from app.r2_stages where id = p_stage;
  select coalesce(max(level), 0) + 1 into lvl from app.r2_hints where team_id = t.id and stage = p_stage;
  if lvl > 3 then raise exception 'NO_MORE_HINTS'; end if;
  insert into app.r2_hints(team_id, stage, level) values (t.id, p_stage, lvl) on conflict do nothing;
  return jsonb_build_object('level', lvl, 'text', s.hints->>(lvl - 1));
end $$;

-- ---------- Round 3 ----------
create function public.r3_unlock(p_token uuid, p_code text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams;
begin
  t := app.team_by_token(p_token);
  if (select status from app.rounds where id = 3) = 'locked' then raise exception 'ROUND_LOCKED'; end if;
  if not t.r3_qualified then raise exception 'NOT_FINALIST'; end if;
  if not app.matches(p_code, (select value from app.settings where key = 'r2_exit_codes')) then
    perform pg_sleep(0.6);
    insert into app.violations(team_id, round, kind, detail) values (t.id, 3, 'bad_exit_code', left(p_code, 40));
    raise exception 'BAD_EXIT_CODE';
  end if;
  update app.teams set r3_unlocked = true where id = t.id;
  insert into app.r3_sheets(team_id) values (t.id) on conflict do nothing;
  return jsonb_build_object('ok', true);
end $$;

create function public.r3_state(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t app.teams; r app.rounds; sh app.r3_sheets; finalists int;
begin
  t := app.team_by_token(p_token);
  select * into r from app.rounds where id = 3;
  if r.status = 'locked' then return jsonb_build_object('state', 'locked'); end if;
  if not t.r3_qualified then return jsonb_build_object('state', 'not_qualified'); end if;
  if not t.r3_unlocked then return jsonb_build_object('state', 'gate'); end if;
  select * into sh from app.r3_sheets where team_id = t.id;
  select count(*) into finalists from app.teams where r3_qualified;
  return jsonb_build_object('state', case when r.status = 'closed' then 'closed' else 'open' end,
    'opened_at', r.opened_at, 'duration_min', r.duration_min, 'now', now(),
    'seat', t.r3_seat, 'finalists', finalists,
    'suspects', (select value from app.settings where key = 'r3_suspects'),
    'sheet', sh.sheet, 'submitted_at', sh.submitted_at);
end $$;

create function public.r3_save(p_token uuid, p_sheet jsonb, p_final boolean) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare t app.teams; sh app.r3_sheets;
begin
  t := app.team_by_token(p_token);
  if not t.r3_unlocked then raise exception 'LOCKED'; end if;
  if (select status from app.rounds where id = 3) <> 'open' then raise exception 'ROUND_CLOSED'; end if;
  if length(p_sheet::text) > 20000 then raise exception 'TOO_LARGE'; end if;
  select * into sh from app.r3_sheets where team_id = t.id for update;
  if sh.submitted_at is not null then raise exception 'ALREADY_SUBMITTED'; end if;
  update app.r3_sheets set sheet = p_sheet, updated_at = now(),
         submitted_at = case when p_final then now() end
  where team_id = t.id;
  return jsonb_build_object('ok', true, 'submitted', p_final);
end $$;

-- ================= ADMIN FUNCTIONS =================
create function public.admin_overview(p_pass text) returns jsonb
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
    'teams', (select coalesce(jsonb_agg(x order by x->>'created_at'), '[]') from (
      select jsonb_build_object(
        'id', t.id, 'name', t.name, 'member1', t.member1, 'member2', t.member2, 'join_code', t.join_code,
        'created_at', t.created_at, 'disqualified', t.disqualified,
        'r2_qualified', t.r2_qualified, 'r3_qualified', t.r3_qualified, 'r3_seat', t.r3_seat, 'r3_unlocked', t.r3_unlocked,
        'violations', (select count(*) from app.violations v where v.team_id = t.id),
        'r1_score', (select count(*) from app.r1_progress p where p.team_id = t.id and p.correct),
        'r1_answered', (select count(*) from app.r1_progress p where p.team_id = t.id and p.answered_at is not null),
        'r1_time', (select coalesce(round(sum(extract(epoch from p.answered_at - p.served_at))::numeric, 1), 0)
                    from app.r1_progress p where p.team_id = t.id and p.answered_at is not null),
        'r2_score', app.r2_score(t.id),
        'r2_solved', (select count(*) from app.r2_progress p where p.team_id = t.id and p.solved),
        'r2_hints', (select count(*) from app.r2_hints h where h.team_id = t.id),
        'r2_finished_at', (select p.solved_at from app.r2_progress p where p.team_id = t.id and p.field_id = 'exit_code' and p.solved),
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

create function public.admin_set_round(p_pass text, p_round int, p_action text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if p_action = 'open' then
    update app.rounds set status = 'open', opened_at = coalesce(opened_at, now()), closed_at = null where id = p_round;
  elsif p_action = 'close' then
    update app.rounds set status = 'closed', closed_at = now() where id = p_round;
  elsif p_action = 'lock' then
    update app.rounds set status = 'locked', opened_at = null, closed_at = null where id = p_round;
  elsif p_action = 'restart_clock' then
    update app.rounds set opened_at = now() where id = p_round;
  else
    raise exception 'BAD_ACTION';
  end if;
  return app.rounds_json();
end $$;

create function public.admin_auto_qualify(p_pass text, p_round int, p_n int) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if p_round = 2 then
    update app.teams set r2_qualified = false where true;
    update app.teams t set r2_qualified = true from (
      select tm.id from app.teams tm where not tm.disqualified
      order by (select count(*) from app.r1_progress p where p.team_id = tm.id and p.correct) desc,
               (select coalesce(sum(extract(epoch from p.answered_at - p.served_at)), 99999) from app.r1_progress p
                 where p.team_id = tm.id and p.answered_at is not null) asc
      limit p_n) w where t.id = w.id;
  elsif p_round = 3 then
    update app.teams set r3_qualified = false, r3_seat = null where true;
    update app.teams t set r3_qualified = true, r3_seat = w.seat from (
      select tm.id, row_number() over (order by app.r2_score(tm.id) desc,
               (select p.solved_at from app.r2_progress p where p.team_id = tm.id and p.field_id = 'exit_code' and p.solved) asc nulls last) as seat
      from app.teams tm where not tm.disqualified and tm.r2_qualified
      order by seat limit p_n) w where t.id = w.id;
  else
    raise exception 'BAD_ROUND';
  end if;
  return jsonb_build_object('ok', true);
end $$;

create function public.admin_team(p_pass text, p_team uuid, p_action text, p_value int default null) returns jsonb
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
    when 'reset_r1'    then delete from app.r1_progress where team_id = p_team; update app.teams set r1_order = null where id = p_team;
    when 'reopen_r3'   then update app.r3_sheets set submitted_at = null where team_id = p_team;
    when 'delete'      then delete from app.teams where id = p_team;
    else raise exception 'BAD_ACTION';
  end case;
  return jsonb_build_object('ok', true);
end $$;

create function public.admin_set_setting(p_pass text, p_key text, p_value jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if p_key not in ('event_code', 'r2_exit_codes', 'r3_key', 'r3_suspects') then raise exception 'BAD_KEY'; end if;
  insert into app.settings(key, value) values (p_key, p_value)
  on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('ok', true);
end $$;

create function public.admin_r3_score(p_pass text, p_team uuid, p_timeline int, p_reasoning int, p_bonus int, p_hints int) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  insert into app.r3_scores(team_id, timeline, reasoning, bonus, hints)
  values (p_team, least(greatest(p_timeline, 0), 20), least(greatest(p_reasoning, 0), 10),
          least(greatest(p_bonus, 0), 8), greatest(p_hints, 0))
  on conflict (team_id) do update set timeline = excluded.timeline, reasoning = excluded.reasoning,
    bonus = excluded.bonus, hints = excluded.hints;
  return jsonb_build_object('ok', true);
end $$;

create function public.admin_change_password(p_pass text, p_new text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform app.check_admin(p_pass);
  if length(coalesce(p_new, '')) < 8 then raise exception 'WEAK_PASSWORD'; end if;
  update app.settings set value = to_jsonb(extensions.crypt(p_new, extensions.gen_salt('bf'))) where key = 'admin_hash';
  return jsonb_build_object('ok', true);
end $$;

-- Only the public functions are callable from the browser.
revoke execute on all functions in schema app from public, anon, authenticated;
do $$
declare f text;
begin
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'team\_%' or p.proname like 'r1\_%' or p.proname like 'r2\_%'
                 or p.proname like 'r3\_%' or p.proname like 'admin\_%') loop
    execute format('revoke execute on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated', f);
  end loop;
end $$;
