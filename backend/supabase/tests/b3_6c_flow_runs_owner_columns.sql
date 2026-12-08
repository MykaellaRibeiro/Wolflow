-- Colunas do dono do run fora do front (B3.6c): como membro de w1, authenticated lê as 15 colunas de flow_runs só do
-- seu workspace; owner_job_id, owner_claim_token e select * falham com 42501; flows_overview continua contando o run;
-- privilégios por coluna, sem grant da tabela, service_role com as 17 e anon sem nenhuma.
-- O usuário é um que já existe em auth.users.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_cols text[] := array['id', 'workspace_id', 'flow_version_id', 'trigger_id', 'contact_id', 'source_ref', 'status',
    'current_node_id', 'next_run_at', 'waiting_until', 'last_error', 'created_at', 'updated_at', 'finished_at',
    'private_reply_sent_at'];
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_acc1 uuid; v_acc2 uuid;
  v_k1 uuid; v_k2 uuid;
  v_f1 uuid; v_f2 uuid;
  v_v1 uuid; v_v2 uuid;
  v_t1 uuid; v_t2 uuid;
  v_r1 uuid; v_r2 uuid;
  v_row text;
  v_n int;
  v_runs bigint;
  v_e_job text; v_e_token text; v_e_star text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_ig2') returning id into v_acc2;
  v_k1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k1', v_tag || 'k1');
  v_k2 := manywolf.upsert_ig_contact(v_w2, v_tag || '_k2', v_tag || 'k2');

  -- um fluxo publicado e um run com dono em cada workspace
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f1;
  insert into manywolf.flows (workspace_id, name, status) values (v_w2, 'fluxo teste', 'active') returning id into v_f2;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f1, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v1;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w2, v_f2, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v2;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f1, v_v1, 'ig_comment', v_acc1, true) returning id into v_t1;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w2, v_f2, v_v2, 'ig_comment', v_acc2, true) returning id into v_t2;
  update manywolf.flows set active_version_id = v_v1 where id = v_f1;
  update manywolf.flows set active_version_id = v_v2 where id = v_f2;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
    current_node_id, owner_job_id, owner_claim_token)
  values (v_w1, v_v1, v_t1, v_k1, v_tag || '_s1', 'running', 'gatilho', -1, gen_random_uuid())
  returning id into v_r1;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
    current_node_id, owner_job_id, owner_claim_token)
  values (v_w2, v_v2, v_t2, v_k2, v_tag || '_s2', 'running', 'gatilho', -1, gen_random_uuid())
  returning id into v_r2;

  -- 1. leituras como membro de w1
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select r.id || ':' || r.workspace_id || ':' || r.flow_version_id || ':' || r.trigger_id || ':' || r.contact_id || ':'
      || r.source_ref || ':' || r.status || ':' || r.current_node_id || ':' || coalesce(r.next_run_at::text, '-') || ':'
      || coalesce(r.waiting_until::text, '-') || ':' || coalesce(r.last_error, '-') || ':' || (r.created_at is not null)
      || ':' || (r.updated_at is not null) || ':' || coalesce(r.finished_at::text, '-') || ':'
      || coalesce(r.private_reply_sent_at::text, '-')
    into v_row
  from manywolf.flow_runs r where r.id = v_r1;
  select count(*) into v_n from manywolf.flow_runs r where r.id in (v_r1, v_r2);
  begin
    perform r.owner_job_id from manywolf.flow_runs r where r.id = v_r1;
  exception when insufficient_privilege then v_e_job := sqlstate;
  end;
  begin
    perform r.owner_claim_token from manywolf.flow_runs r where r.id = v_r1;
  exception when insufficient_privilege then v_e_token := sqlstate;
  end;
  begin
    perform r.* from manywolf.flow_runs r where r.id = v_r1;
  exception when insufficient_privilege then v_e_star := sqlstate;
  end;
  select o.runs_7d into v_runs from manywolf.flows_overview o where o.id = v_f1;
  reset role;

  if v_row is distinct from v_r1 || ':' || v_w1 || ':' || v_v1 || ':' || v_t1 || ':' || v_k1 || ':' || v_tag
       || '_s1:running:gatilho:-:-:-:true:true:-:-' then
    raise exception 'FALHOU 1: as 15 colunas não voltaram (%)', v_row;
  end if;
  if v_n is distinct from 1 then raise exception 'FALHOU 1: % runs visíveis, esperado 1 (só w1)', v_n; end if;
  if v_e_job is distinct from '42501' then raise exception 'FALHOU 1: owner_job_id legível'; end if;
  if v_e_token is distinct from '42501' then raise exception 'FALHOU 1: owner_claim_token legível'; end if;
  if v_e_star is distinct from '42501' then raise exception 'FALHOU 1: select * aceito'; end if;
  if v_runs is distinct from 1 then raise exception 'FALHOU 1: flows_overview com % runs', v_runs; end if;

  -- 2. privilégios: 15 colunas para authenticated, sem grant da tabela; service_role com as 17; anon sem nenhuma
  select count(*) into v_n from unnest(v_cols) c
  where has_column_privilege('authenticated', 'manywolf.flow_runs', c, 'SELECT');
  if v_n is distinct from 15 then raise exception 'FALHOU 2: % das 15 colunas legíveis', v_n; end if;
  if has_column_privilege('authenticated', 'manywolf.flow_runs', 'owner_job_id', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.flow_runs', 'owner_claim_token', 'SELECT') then
    raise exception 'FALHOU 2: coluna do dono com select para authenticated';
  end if;
  if has_table_privilege('authenticated', 'manywolf.flow_runs', 'SELECT') then
    raise exception 'FALHOU 2: grant da tabela inteira para authenticated';
  end if;
  if not has_column_privilege('service_role', 'manywolf.flow_runs', 'owner_job_id', 'SELECT')
     or not has_column_privilege('service_role', 'manywolf.flow_runs', 'owner_claim_token', 'SELECT') then
    raise exception 'FALHOU 2: service_role perdeu as colunas do dono';
  end if;
  if has_any_column_privilege('anon', 'manywolf.flow_runs', 'SELECT') then
    raise exception 'FALHOU 2: anon lê flow_runs';
  end if;

  raise exception 'OK: as 15 colunas de flow_runs só do workspace do membro, owner_job_id, owner_claim_token e select * com 42501, flows_overview contando o run, privilégios por coluna sem grant da tabela, service_role com as colunas do dono e anon sem nenhuma passaram (rollback proposital)';
end
$$;
