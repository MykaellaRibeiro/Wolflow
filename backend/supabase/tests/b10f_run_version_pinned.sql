-- Run preso à versão em que começou (B10f; CLAUDE.md "run preso à flow_version em que começou"), sem migration. Um run
-- começa na v1; a v2 é publicada no meio (versão nova, gatilho novo, o da v1 desligado, active_version_id na v2). A
-- get_run_context do run segue devolvendo o grafo da v1 e o run continua na v1; um run novo, pelo gatilho da v2, já
-- nasce na v2. Como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid; v_acc uuid; v_c1 uuid; v_c2 uuid; v_f uuid; v_v1 uuid; v_v2 uuid; v_t1 uuid; v_t2 uuid;
  v_r1 uuid; v_r2 uuid;
  v_e jsonb;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  v_c1 := manywolf.upsert_ig_contact(v_w, v_tag || '_c1', 'c1');
  v_c2 := manywolf.upsert_ig_contact(v_w, v_tag || '_c2', 'c2');
  insert into manywolf.flows (workspace_id, name, status) values (v_w, 'fluxo b10f', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'texto da v1'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
  returning id into v_v1;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v1, 'ig_comment', v_acc, true) returning id into v_t1;
  update manywolf.flows set active_version_id = v_v1 where id = v_f;
  v_r1 := (manywolf.start_flow_run(v_t1, v_c1, v_tag || '_cm1')->>'run_id')::uuid;

  -- a v2 publicada no meio do run: versão nova, gatilho dela ativo, o da v1 desligado e a versão ativa na v2
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w, v_f, 2, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'texto da v2'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
  returning id into v_v2;
  update manywolf.flow_triggers set active = false where id = v_t1;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v2, 'ig_comment', v_acc, true) returning id into v_t2;
  update manywolf.flows set active_version_id = v_v2 where id = v_f;
  v_r2 := (manywolf.start_flow_run(v_t2, v_c2, v_tag || '_cm2')->>'run_id')::uuid;

  v_e := jsonb_build_object(
    'run_v1_grafo', manywolf.get_run_context(v_r1)->'graph'->'nodes'->1->'data'->>'text',
    'run_v1_versao', (select r.flow_version_id = v_v1 from manywolf.flow_runs r where r.id = v_r1),
    'run_v2_grafo', manywolf.get_run_context(v_r2)->'graph'->'nodes'->1->'data'->>'text',
    'run_v2_versao', (select r.flow_version_id = v_v2 from manywolf.flow_runs r where r.id = v_r2));
  if v_e is distinct from jsonb_build_object('run_v1_grafo', 'texto da v1', 'run_v1_versao', true,
      'run_v2_grafo', 'texto da v2', 'run_v2_versao', true) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  raise exception 'OK: B10f: run que começou na v1 segue no grafo da v1 depois da v2 publicada; run novo nasce na v2 passaram (rollback proposital)';
end
$$;
