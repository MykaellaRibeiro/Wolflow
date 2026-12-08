-- Apagar fluxo (B3.9): delete_flow com erros na ordem P0002, 42501, 22023; true ao apagar e false na repetição; só
-- arquivado e sem run vivo (running, waiting_input, waiting_delay, com o número na mensagem); o apagado some da
-- flows_overview e das pastas da inbox_counters, continua no select direto de flows com deleted_at, na origem da conversa
-- (flow_id e flow_name), na pasta do post e na lista por fluxo; save e publish recusam; histórico intacto. O usuário é
-- um que já existe em auth.users e troca de papel em w1; w2 é de outro time.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_now timestamptz := date_trunc('second', now());
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc1 uuid;
  v_k1 uuid;
  v_k2 uuid;
  v_c1 uuid;
  v_f1 uuid; v_f2 uuid; v_f3 uuid; v_f4 uuid; v_f5 uuid; v_f6 uuid; v_fw2 uuid;
  v_v1 uuid; v_v5 uuid;
  v_t1 uuid; v_t5 uuid;
  v_r1 uuid; v_r5a uuid;
  v_graph jsonb := '{"schema_version": 1, "nodes": [], "edges": []}'::jsonb;
  v_hist_before jsonb;
  v_hist_after jsonb;
  v_counters_before jsonb;
  v_counters_after jsonb;
  v_list_f1 jsonb;
  v_list_all jsonb;
  v_overview_before int;
  v_overview_f1 int;
  v_overview_f2 int;
  v_seen_deleted_at timestamptz;
  v_first boolean;
  v_second boolean;
  v_admin boolean;
  v_ok boolean;
  v_code text;
  v_msg text;
  v_status text;
  v_flow uuid;
  v_item jsonb;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Ana', v_tag || 'ana') returning id into v_k1;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Bia', v_tag || 'bia') returning id into v_k2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  values (v_w1, v_k1, 'instagram', v_acc1, v_now - interval '1 minute', v_now - interval '1 minute', 1, 'open')
  returning id into v_c1;
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, media_id, contact_id)
  values (v_w1, v_acc1, v_tag || '_ck1', v_tag || '_M1', v_k1);

  -- F1: arquivado, com versão, gatilho, run concluído com passo, mensagem e resposta pública (o que vai ser apagado)
  insert into manywolf.flows (workspace_id, name, status, archived_at) values (v_w1, v_tag || ' F1', 'archived', v_now)
  returning id into v_f1;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f1, 1, v_graph)
  returning id into v_v1;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f1, v_v1, 'ig_comment', v_acc1, false) returning id into v_t1;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  values (v_w1, v_v1, v_t1, v_k1, v_tag || '_ck1', 'completed', v_now - interval '10 minutes') returning id into v_r1;
  insert into manywolf.flow_run_steps (workspace_id, run_id, node_id, status) values (v_w1, v_r1, 'gatilho', 'completed');
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id)
  values (v_w1, v_c1, 'outbound', 'oi', 'sent', 'instagram', v_r1, 'n1');
  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body, status)
  values (v_w1, v_r1, 'pr', v_tag || '_ck1', 'oi', 'sent');
  -- F2 ativo, F3 pausado, F4 rascunho, F6 arquivado sem run; Fw2 arquivado em outro workspace
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' F2', 'active') returning id into v_f2;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' F3', 'paused') returning id into v_f3;
  insert into manywolf.flows (workspace_id, name) values (v_w1, v_tag || ' F4') returning id into v_f4;
  insert into manywolf.flows (workspace_id, name, status, archived_at) values (v_w1, v_tag || ' F6', 'archived', v_now)
  returning id into v_f6;
  insert into manywolf.flows (workspace_id, name, status, archived_at) values (v_w2, v_tag || ' Fw2', 'archived', v_now)
  returning id into v_fw2;
  -- F5: arquivado com 3 runs vivos de Bia (sem conversa: não mexe na origem de Ana)
  insert into manywolf.flows (workspace_id, name, status, archived_at) values (v_w1, v_tag || ' F5', 'archived', v_now)
  returning id into v_f5;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f5, 1, v_graph)
  returning id into v_v5;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f5, v_v5, 'ig_dm_keyword', v_acc1, false) returning id into v_t5;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  values (v_w1, v_v5, v_t5, v_k2, v_tag || '_m5a', 'running', v_now - interval '1 hour') returning id into v_r5a;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  values (v_w1, v_v5, v_t5, v_k2, v_tag || '_m5b', 'waiting_input', v_now - interval '1 hour'),
         (v_w1, v_v5, v_t5, v_k2, v_tag || '_m5c', 'waiting_delay', v_now - interval '1 hour');

  v_hist_before := jsonb_build_object(
    'versions', (select count(*) from manywolf.flow_versions v where v.flow_id = v_f1),
    'triggers', (select count(*) from manywolf.flow_triggers t where t.flow_id = v_f1),
    'runs', (select count(*) from manywolf.flow_runs r where r.flow_version_id = v_v1),
    'steps', (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1),
    'messages', (select count(*) from manywolf.messages m where m.run_id = v_r1),
    'public_replies', (select count(*) from manywolf.public_replies p where p.run_id = v_r1));

  -- 1. viewer: P0002 antes do papel (outro workspace, inexistente); 42501 antes de status (F1 arquivado, F2 ativo)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_counters_before := manywolf.inbox_counters(v_w1);
  select count(*) into v_overview_before from manywolf.flows_overview o where o.id = v_f1;
  foreach v_flow in array array[v_fw2, gen_random_uuid()] loop
    begin
      v_ok := manywolf.delete_flow(v_flow);
      v_code := 'ok';
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    end;
    if v_code is distinct from 'P0002' then raise exception 'FALHOU 1: fluxo % sem acesso: % %', v_flow, v_code, v_msg; end if;
  end loop;
  foreach v_flow in array array[v_f1, v_f2] loop
    begin
      v_ok := manywolf.delete_flow(v_flow);
      v_code := 'ok';
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    end;
    if v_code is distinct from '42501' then raise exception 'FALHOU 1: viewer em %: % %', v_flow, v_code, v_msg; end if;
  end loop;

  -- 2. agent: 42501
  reset role;
  update manywolf.memberships set role = 'agent' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin
    v_ok := manywolf.delete_flow(v_f1);
    v_code := 'ok';
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
  end;
  if v_code is distinct from '42501' then raise exception 'FALHOU 2: agent: % %', v_code, v_msg; end if;

  -- 3. editor: não arquivado (ativo, pausado, rascunho) e outro workspace recusados
  reset role;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  foreach v_flow in array array[v_f2, v_f3, v_f4] loop
    begin
      v_ok := manywolf.delete_flow(v_flow);
      v_code := 'ok';
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    end;
    if v_code is distinct from '22023' or v_msg is distinct from 'Arquive o fluxo antes de apagar.' then
      raise exception 'FALHOU 3: não arquivado %: % %', v_flow, v_code, v_msg;
    end if;
  end loop;
  begin
    v_ok := manywolf.delete_flow(v_fw2);
    v_code := 'ok';
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
  end;
  if v_code is distinct from 'P0002' then raise exception 'FALHOU 3: editor no outro workspace: % %', v_code, v_msg; end if;

  -- 4. run vivo: 3 de uma vez, depois 1 de cada status
  begin
    v_ok := manywolf.delete_flow(v_f5);
    v_code := 'ok';
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
  end;
  if v_code is distinct from '22023' or position('tem 3 execuções em andamento' in v_msg) = 0 then
    raise exception 'FALHOU 4: 3 runs vivos: % %', v_code, v_msg;
  end if;
  foreach v_status in array array['running', 'waiting_input', 'waiting_delay'] loop
    reset role;
    update manywolf.flow_runs r set status = case when r.id = v_r5a then v_status else 'completed' end
    where r.flow_version_id = v_v5;
    set local role authenticated;
    begin
      v_ok := manywolf.delete_flow(v_f5);
      v_code := 'ok';
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    end;
    if v_code is distinct from '22023' or position('tem 1 execução em andamento' in v_msg) = 0 then
      raise exception 'FALHOU 4: run %: % %', v_status, v_code, v_msg;
    end if;
  end loop;

  -- 5. editor apaga F1: true, depois false; o que o authenticated vê depois
  v_first := manywolf.delete_flow(v_f1);
  v_second := manywolf.delete_flow(v_f1);
  select count(*) into v_overview_f1 from manywolf.flows_overview o where o.id = v_f1;
  select count(*) into v_overview_f2 from manywolf.flows_overview o where o.id = v_f2;
  select f.deleted_at into v_seen_deleted_at from manywolf.flows f where f.id = v_f1;
  v_counters_after := manywolf.inbox_counters(v_w1);
  v_list_f1 := manywolf.conversations_list(v_w1, v_acc1, null, v_f1, null, null, null, null);
  v_list_all := manywolf.conversations_list(v_w1, null, null, null, null, null, null, null);
  begin
    perform manywolf.save_flow_draft(v_f1, v_graph);
    v_code := 'ok';
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
  end;
  if v_code is distinct from '22023' then raise exception 'FALHOU 5: save no apagado: % %', v_code, v_msg; end if;

  -- 6. publish no apagado (service_role, editor no p_user_id): 22023 com a mensagem da guarda de arquivado. O grafo não
  -- tem gatilho e a revisão 0 é a do F1: sem a guarda, a validação do grafo daria 22023 com 'O fluxo precisa de
  -- exatamente 1 gatilho.', e a mensagem exata separa os dois casos
  reset role;
  set local role service_role;
  begin
    perform manywolf.publish_flow_version(v_f1, v_user, v_graph, 0);
    v_code := 'ok';
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
  end;
  if v_code is distinct from '22023' or v_msg is distinct from 'Fluxo arquivado não pode ser publicado.' then
    raise exception 'FALHOU 6: publish no apagado: % %', v_code, v_msg;
  end if;

  -- 7. admin apaga F6; viewer em fluxo já apagado: 42501 (papel antes do false)
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_admin := manywolf.delete_flow(v_f6);
  reset role;
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin
    v_ok := manywolf.delete_flow(v_f1);
    v_code := 'ok';
  exception when others then
    get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
  end;
  if v_code is distinct from '42501' then raise exception 'FALHOU 7: viewer no apagado: % %', v_code, v_msg; end if;
  reset role;

  -- conferências
  if v_first is distinct from true or v_second is distinct from false or v_admin is distinct from true then
    raise exception 'FALHOU 5: retornos % % e admin %', v_first, v_second, v_admin;
  end if;
  if (select f.deleted_at is null from manywolf.flows f where f.id = v_f1)
     or (select f.status from manywolf.flows f where f.id = v_f1) is distinct from 'archived'
     or (select f.deleted_at is null from manywolf.flows f where f.id = v_f6)
     or exists (select 1 from manywolf.flows f where f.id in (v_f2, v_f3, v_f4, v_f5, v_fw2) and f.deleted_at is not null) then
    raise exception 'FALHOU 5: deleted_at gravado no fluxo errado';
  end if;
  if v_overview_before <> 1 or v_overview_f1 <> 0 or v_overview_f2 <> 1 then
    raise exception 'FALHOU 8: flows_overview antes %, F1 depois %, F2 %', v_overview_before, v_overview_f1, v_overview_f2;
  end if;
  if v_seen_deleted_at is null then raise exception 'FALHOU 8: select direto de flows sem o F1 apagado'; end if;
  if not exists (select 1 from jsonb_array_elements(v_counters_before->'folders') g where g->>'flow_id' = v_f1::text)
     or exists (select 1 from jsonb_array_elements(v_counters_after->'folders') g where g->>'flow_id' = v_f1::text) then
    raise exception 'FALHOU 9: pasta do F1 antes % e depois %', v_counters_before->'folders', v_counters_after->'folders';
  end if;
  if v_counters_after->'tabs' is distinct from v_counters_before->'tabs'
     or v_counters_after->'post_folders' is distinct from v_counters_before->'post_folders'
     or not exists (select 1 from jsonb_array_elements(v_counters_after->'post_folders') g where g->>'media_id' = v_tag || '_M1') then
    raise exception 'FALHOU 9: abas ou pasta do post mudaram: % e %', v_counters_after->'tabs', v_counters_after->'post_folders';
  end if;
  foreach v_item in array array[
      (select x from jsonb_array_elements(v_list_f1->'items') x where (x->>'id')::uuid = v_c1),
      (select x from jsonb_array_elements(v_list_all->'items') x where (x->>'id')::uuid = v_c1)] loop
    if v_item is null or v_item->'origin'->>'flow_id' is distinct from v_f1::text
       or v_item->'origin'->>'flow_name' is distinct from v_tag || ' F1' then
      raise exception 'FALHOU 10: origem da conversa depois de apagar %', v_item->'origin';
    end if;
  end loop;
  v_hist_after := jsonb_build_object(
    'versions', (select count(*) from manywolf.flow_versions v where v.flow_id = v_f1),
    'triggers', (select count(*) from manywolf.flow_triggers t where t.flow_id = v_f1),
    'runs', (select count(*) from manywolf.flow_runs r where r.flow_version_id = v_v1),
    'steps', (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1),
    'messages', (select count(*) from manywolf.messages m where m.run_id = v_r1),
    'public_replies', (select count(*) from manywolf.public_replies p where p.run_id = v_r1));
  if v_hist_after is distinct from v_hist_before
     or v_hist_before is distinct from '{"versions": 1, "triggers": 1, "runs": 1, "steps": 1, "messages": 1, "public_replies": 1}'::jsonb then
    raise exception 'FALHOU 11: histórico antes % e depois %', v_hist_before, v_hist_after;
  end if;

  -- 12. check: deleted_at só em arquivado
  begin
    update manywolf.flows f set deleted_at = now() where f.id = v_f2;
    raise exception 'FALHOU 12: deleted_at em fluxo ativo aceito';
  exception when check_violation then null;
  end;

  -- 12b. DML direto no apagado como authenticated (editor) e como anon: desfazer e apagar de verdade recusados (42501)
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  foreach v_status in array array['authenticated', 'anon'] loop
    if v_status = 'authenticated' then
      set local role authenticated;
    else
      set local role anon;
    end if;
    begin
      update manywolf.flows f set deleted_at = null where f.id = v_f1;
      v_code := 'ok';
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    end;
    if v_code is distinct from '42501' then raise exception 'FALHOU 12b: update como %: % %', v_status, v_code, v_msg; end if;
    begin
      delete from manywolf.flows f where f.id = v_f1;
      v_code := 'ok';
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate, v_msg = message_text;
    end;
    if v_code is distinct from '42501' then raise exception 'FALHOU 12b: delete como %: % %', v_status, v_code, v_msg; end if;
    reset role;
  end loop;
  v_hist_after := jsonb_build_object(
    'versions', (select count(*) from manywolf.flow_versions v where v.flow_id = v_f1),
    'triggers', (select count(*) from manywolf.flow_triggers t where t.flow_id = v_f1),
    'runs', (select count(*) from manywolf.flow_runs r where r.flow_version_id = v_v1),
    'steps', (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1),
    'messages', (select count(*) from manywolf.messages m where m.run_id = v_r1),
    'public_replies', (select count(*) from manywolf.public_replies p where p.run_id = v_r1));
  if (select f.deleted_at is null from manywolf.flows f where f.id = v_f1) is distinct from false
     or v_hist_after is distinct from v_hist_before then
    raise exception 'FALHOU 12b: depois do DML, apagado % e histórico %',
      (select f.deleted_at is not null from manywolf.flows f where f.id = v_f1), v_hist_after;
  end if;

  -- 13. permissões e versões
  if not has_function_privilege('authenticated', 'manywolf.delete_flow(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.delete_flow(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.delete_flow(uuid)', 'execute') then
    raise exception 'FALHOU 13: execute da delete_flow fora de só authenticated';
  end if;
  if not has_column_privilege('authenticated', 'manywolf.flows', 'deleted_at', 'select') then
    raise exception 'FALHOU 13: authenticated não lê flows.deleted_at';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'delete_flow' and p.prosecdef
        and p.prorettype = 'boolean'::regtype and p.proconfig = array['search_path=""']) <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('delete_flow', 'inbox_counters')) <> 2 then
    raise exception 'FALHOU 13: versões ou atributos da delete_flow e da inbox_counters';
  end if;
  if (select c.reloptions from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'manywolf' and c.relname = 'flows_overview') is distinct from array['security_invoker=true'] then
    raise exception 'FALHOU 13: flows_overview sem security_invoker';
  end if;

  raise exception 'OK: P0002 para outro workspace e inexistente antes do papel, 42501 para viewer e agent antes do status (inclusive no já apagado), 22023 para ativo, pausado e rascunho, 22023 com 3 e com 1 run vivo em running, waiting_input e waiting_delay, editor e admin apagam (true) e a repetição devolve false, o apagado some da flows_overview e das pastas e continua no select de flows com deleted_at, na origem da conversa com flow_id e flow_name, na lista por fluxo, nas abas e na pasta do post, save e publish recusam com 22023 (publish com a mensagem da guarda de arquivado, não a do validador), versões, gatilhos, runs, passos, mensagens e respostas públicas intactos, check só em arquivado, B3.9b: update deleted_at = null e delete direto em flows como authenticated e anon com 42501, fluxo ainda apagado e histórico igual, só authenticated executa, uma versão de cada passaram (rollback proposital)';
end
$$;
