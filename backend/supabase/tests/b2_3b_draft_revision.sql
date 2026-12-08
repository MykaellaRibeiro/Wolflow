do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_acc1 uuid;
  v_f1 uuid;
  v_graph_a jsonb;
  v_graph_b jsonb;
  v_rev1 bigint;
  v_rev2 bigint;
  v_n int;
begin
  -- usuário já existente (não cria em auth.users); vira editor em w1
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;

  v_graph_a := jsonb_build_object('schema_version', 1, 'edges', '[]'::jsonb, 'nodes', jsonb_build_array(
    jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object(
      'kind', 'ig_comment', 'ig_account_id', v_acc1, 'keywords', jsonb_build_array('link'), 'match_mode', 'contains'))));
  v_graph_b := jsonb_set(v_graph_a, '{nodes,0,data,keywords}', '["outra"]'::jsonb);

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- save incrementa a revisão: A vira 1, B vira 2
  v_f1 := manywolf.create_flow(v_w1, 'Fluxo revisão');
  select s.draft_revision into v_rev1 from manywolf.save_flow_draft(v_f1, v_graph_a) s;
  select s.draft_revision into v_rev2 from manywolf.save_flow_draft(v_f1, v_graph_b) s;
  if v_rev1 <> 1 or v_rev2 <> 2 then raise exception 'FALHOU: revisões % e %', v_rev1, v_rev2; end if;
  if (select f.draft_revision from manywolf.flows f where f.id = v_f1) is distinct from 2 then
    raise exception 'FALHOU: draft_revision gravado diferente do devolvido';
  end if;

  reset role;
  set local role service_role;

  -- publish com a revisão antiga (leu A, B foi salvo depois): PT409 (B3.11b, 20261121120000; antes 40001) e o
  -- rascunho continua B
  begin
    perform manywolf.publish_flow_version(v_f1, v_user, v_graph_a, v_rev1);
    raise exception 'FALHOU: publicou com revisão antiga';
  exception when sqlstate 'PT409' then null;
  end;
  if (select f.draft_graph from manywolf.flows f where f.id = v_f1) is distinct from v_graph_b then
    raise exception 'FALHOU: publish com revisão antiga alterou o rascunho';
  end if;
  if exists (select 1 from manywolf.flow_versions fv where fv.flow_id = v_f1) then
    raise exception 'FALHOU: publish com revisão antiga criou versão';
  end if;

  -- publish com a revisão certa passa
  select p.version into v_n from manywolf.publish_flow_version(v_f1, v_user, v_graph_b, v_rev2) p;
  if v_n is distinct from 1 then raise exception 'FALHOU: publish com revisão certa devolveu %', v_n; end if;

  -- sem overload: uma versão só de cada função
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'publish_flow_version';
  if v_n <> 1 then raise exception 'FALHOU: % versões de publish_flow_version em pg_proc', v_n; end if;
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'save_flow_draft';
  if v_n <> 1 then raise exception 'FALHOU: % versões de save_flow_draft em pg_proc', v_n; end if;

  raise exception 'OK: save incrementa revisão, publish com revisão antiga falha e com a certa passa (rollback proposital)';
end
$$;
