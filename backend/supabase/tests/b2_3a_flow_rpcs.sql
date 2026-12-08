do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_w3 uuid;
  v_acc1 uuid;
  v_acc3 uuid;
  v_f1 uuid;
  v_f2 uuid;
  v_f3 uuid;
  v_graph jsonb;
  v_graph_outra jsonb;
  v_ts timestamptz;
  v_rev bigint;
  v_v1 uuid;
  v_v2 uuid;
  v_n1 int;
  v_n2 int;
  v_n int;
begin
  -- usuário já existente (não cria em auth.users); vira editor em w1 e viewer em w2; w3 é de outro time
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor'), (v_w2, v_user, 'viewer');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w3, v_tag || '_ig3') returning id into v_acc3;
  insert into manywolf.flows (workspace_id, name) values (v_w2, 'fluxo w2') returning id into v_f2;
  insert into manywolf.flows (workspace_id, name) values (v_w3, 'fluxo w3') returning id into v_f3;

  v_graph := jsonb_build_object('schema_version', 1, 'edges', '[]'::jsonb, 'nodes', jsonb_build_array(
    jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object(
      'kind', 'ig_comment', 'ig_account_id', v_acc1, 'keywords', jsonb_build_array('link'), 'match_mode', 'contains'))));
  v_graph_outra := jsonb_set(v_graph, '{nodes,0,data,ig_account_id}', to_jsonb(v_acc3));

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- editor cria e salva
  v_f1 := manywolf.create_flow(v_w1, '  Fluxo teste  ');
  if v_f1 is null then raise exception 'FALHOU: create_flow sem id'; end if;
  select s.updated_at, s.draft_revision into v_ts, v_rev from manywolf.save_flow_draft(v_f1, v_graph) s;
  if v_ts is null then raise exception 'FALHOU: save_flow_draft sem updated_at'; end if;
  if (select f.name from manywolf.flows f where f.id = v_f1) is distinct from 'Fluxo teste' then
    raise exception 'FALHOU: nome sem trim';
  end if;

  -- nome vazio
  begin
    perform manywolf.create_flow(v_w1, '   ');
    raise exception 'FALHOU: nome vazio aceito';
  exception when sqlstate '22023' then null;
  end;

  -- viewer não cria nem salva
  begin
    perform manywolf.create_flow(v_w2, 'x');
    raise exception 'FALHOU: viewer criou fluxo';
  exception when sqlstate '42501' then null;
  end;
  begin
    perform manywolf.save_flow_draft(v_f2, v_graph);
    raise exception 'FALHOU: viewer salvou rascunho';
  exception when sqlstate '42501' then null;
  end;

  -- authenticated não executa publish_flow_version
  begin
    perform manywolf.publish_flow_version(v_f1, v_user, v_graph, v_rev);
    raise exception 'FALHOU: authenticated publicou';
  exception when insufficient_privilege then null;
  end;

  -- publish como service_role: versão 1 e 2, só o gatilho da 2 ativo
  reset role;
  set local role service_role;
  select p.version_id, p.version into v_v1, v_n1 from manywolf.publish_flow_version(v_f1, v_user, v_graph, v_rev) p;
  select p.version_id, p.version into v_v2, v_n2 from manywolf.publish_flow_version(v_f1, v_user, v_graph, v_rev) p;
  if v_n1 <> 1 or v_n2 <> 2 then raise exception 'FALHOU: versões % e %', v_n1, v_n2; end if;
  if (select t.active from manywolf.flow_triggers t where t.flow_version_id = v_v1) is distinct from false then
    raise exception 'FALHOU: gatilho da versão 1 continua ativo';
  end if;
  if (select t.active from manywolf.flow_triggers t where t.flow_version_id = v_v2) is distinct from true then
    raise exception 'FALHOU: gatilho da versão 2 não está ativo';
  end if;
  if (select t.ig_account_id from manywolf.flow_triggers t where t.flow_version_id = v_v2) is distinct from v_acc1
     or (select t.keywords from manywolf.flow_triggers t where t.flow_version_id = v_v2) is distinct from array['link']
     or (select t.match_mode from manywolf.flow_triggers t where t.flow_version_id = v_v2) is distinct from 'contains' then
    raise exception 'FALHOU: gatilho gravado diferente do grafo';
  end if;
  if (select f.active_version_id from manywolf.flows f where f.id = v_f1) is distinct from v_v2
     or (select f.status from manywolf.flows f where f.id = v_f1) is distinct from 'active' then
    raise exception 'FALHOU: fluxo não aponta para a versão 2 ativa';
  end if;

  -- conta de outro workspace
  begin
    perform manywolf.publish_flow_version(v_f1, v_user, v_graph_outra, v_rev);
    raise exception 'FALHOU: publicou com conta de outro workspace';
  exception when foreign_key_violation then null;
  end;

  -- usuário viewer não publica
  begin
    perform manywolf.publish_flow_version(v_f2, v_user, v_graph, 0);
    raise exception 'FALHOU: viewer publicou';
  exception when sqlstate '42501' then null;
  end;

  -- pause desativa e active reativa
  reset role;
  set local role authenticated;
  if manywolf.set_flow_status(v_f1, 'paused') is distinct from 'paused' then raise exception 'FALHOU: pause'; end if;
  if (select t.active from manywolf.flow_triggers t where t.flow_version_id = v_v2) is distinct from false then
    raise exception 'FALHOU: pause não desativou o gatilho';
  end if;
  perform manywolf.set_flow_status(v_f1, 'active');
  if (select t.active from manywolf.flow_triggers t where t.flow_version_id = v_v2) is distinct from true then
    raise exception 'FALHOU: active não reativou o gatilho';
  end if;
  if (select t.active from manywolf.flow_triggers t where t.flow_version_id = v_v1) is distinct from false then
    raise exception 'FALHOU: active reativou gatilho de versão antiga';
  end if;
  begin
    perform manywolf.set_flow_status(v_f1, 'draft');
    raise exception 'FALHOU: status inválido aceito';
  exception when sqlstate '22023' then null;
  end;

  -- archived bloqueia save e publish
  perform manywolf.set_flow_status(v_f1, 'archived');
  if (select f.archived_at from manywolf.flows f where f.id = v_f1) is null then
    raise exception 'FALHOU: archived_at não gravado';
  end if;
  if exists (select 1 from manywolf.flow_triggers t where t.flow_id = v_f1 and t.active) then
    raise exception 'FALHOU: arquivado com gatilho ativo';
  end if;
  begin
    perform manywolf.save_flow_draft(v_f1, v_graph);
    raise exception 'FALHOU: salvou fluxo arquivado';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.set_flow_status(v_f1, 'active');
    raise exception 'FALHOU: reativou fluxo arquivado';
  exception when sqlstate '22023' then null;
  end;

  -- flows_overview só com os workspaces do usuário
  select count(*) into v_n from manywolf.flows_overview o where o.workspace_id = v_w3;
  if v_n <> 0 then raise exception 'FALHOU: overview mostra fluxo de outro workspace'; end if;
  select count(*) into v_n from manywolf.flows_overview o where o.id = v_f1 and o.runs_7d = 0 and o.completed_7d = 0;
  if v_n <> 1 then raise exception 'FALHOU: overview não mostra o fluxo do usuário'; end if;

  reset role;
  set local role service_role;
  begin
    perform manywolf.publish_flow_version(v_f1, v_user, v_graph, v_rev);
    raise exception 'FALHOU: publicou fluxo arquivado';
  exception when sqlstate '22023' then null;
  end;

  raise exception 'OK: create, save, publish, status, arquivado e overview passaram (rollback proposital)';
end
$$;
