-- Espera automática depois da resposta privada (B24, 20270142120000). Antes dela: PENDENTE. Depois:
-- a) get_run_context.waiting_reply: true só com o run em waiting_input no nó com a mensagem outbound dele pendente;
--    false com a mensagem do nó já enviada (espera de botão) e com o run em running;
-- b) sweep_due_flow_runs: espera implícita com mensagem da pessoa depois da resposta privada ganha 1 job de retomada
--    (input text no nó atual), também rodando 2 vezes; sem mensagem dela depois da resposta, ou na espera de botão,
--    nenhum; o prazo vencido (waiting_until) segue criando o timeout de sempre;
-- c) versões, atributos e privilégios;
-- d) end_flow_off_wait: fluxo ativo não encerra (ended false); outro dono ou outro nó não mexe; fluxo arquivado: a
--    mensagem pending do nó vira failed com o motivo fixo e o run termina completed (passo skipped), no mesmo passo.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid; v_acc uuid; v_ct uuid; v_ct2 uuid; v_cv uuid; v_cv2 uuid; v_f uuid; v_v uuid; v_t uuid;
  v_run uuid; v_run2 uuid;
  v_ctx jsonb;
  v_n int;
  v_jobs jsonb;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_res jsonb;
  v_graph constant jsonb := jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi')),
      jsonb_build_object('id', 'm2', 'type', 'send_message', 'data', jsonb_build_object('text', 'o material'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1'),
      jsonb_build_object('id', 'e2', 'source', 'm1', 'target', 'm2')));
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'get_run_context' and p.prosrc like '%B24%') then
    raise exception 'PENDENTE: espera automática depois da resposta privada ainda não aplicada (antes da 20270142120000)';
  end if;

  -- montagem: conta, 2 contatos com conversa, o fluxo de comentário (m1 e m2) e 2 runs
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  v_ct := manywolf.upsert_ig_contact(v_w, v_tag || '_c', 'c');
  v_ct2 := manywolf.upsert_ig_contact(v_w, v_tag || '_c2', 'c2');
  v_cv := manywolf.upsert_ig_conversation(v_w, v_acc, v_ct);
  v_cv2 := manywolf.upsert_ig_conversation(v_w, v_acc, v_ct2);
  insert into manywolf.flows (workspace_id, name, status) values (v_w, 'fluxo b24', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w, v_f, 1, v_graph)
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_run := (manywolf.start_flow_run(v_t, v_ct, v_tag || '_cm')->>'run_id')::uuid;
  v_run2 := (manywolf.start_flow_run(v_t, v_ct2, v_tag || '_cm2')->>'run_id')::uuid;
  -- o 1º run: resposta privada enviada há 1 h, m1 sent, m2 pendente e o run esperando em m2 (espera implícita)
  update manywolf.flow_runs set status = 'waiting_input', current_node_id = 'm2',
    private_reply_sent_at = now() - interval '1 hour', waiting_until = now() + interval '6 days'
  where id = v_run;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id, sent_at)
  values (v_w, v_cv, 'outbound', 'oi', 'sent', 'instagram', v_run, 'm1', now() - interval '1 hour'),
         (v_w, v_cv, 'outbound', 'o material', 'pending', 'instagram', v_run, 'm2', null);
  -- o 2º run: espera de botão (a mensagem do nó já saiu)
  update manywolf.flow_runs set status = 'waiting_input', current_node_id = 'm1',
    private_reply_sent_at = now() - interval '1 hour', waiting_until = now() + interval '20 hours'
  where id = v_run2;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id, sent_at)
  values (v_w, v_cv2, 'outbound', 'oi', 'sent', 'instagram', v_run2, 'm1', now() - interval '1 hour');

  -- a) waiting_reply
  if (manywolf.get_run_context(v_run)->>'waiting_reply')::boolean is not true
     or (manywolf.get_run_context(v_run2)->>'waiting_reply')::boolean is not false then
    raise exception 'FALHOU a: waiting_reply na espera implícita e na de botão';
  end if;
  update manywolf.flow_runs set status = 'running' where id = v_run;
  if (manywolf.get_run_context(v_run)->>'waiting_reply')::boolean is not false then
    raise exception 'FALHOU a: waiting_reply com o run em running';
  end if;
  update manywolf.flow_runs set status = 'waiting_input' where id = v_run;
  v_ctx := manywolf.get_run_context(v_run);
  if v_ctx->>'status' <> 'waiting_input' or v_ctx->>'current_node_id' <> 'm2' or v_ctx->>'trigger_kind' <> 'ig_comment'
     or jsonb_typeof(v_ctx->'flow_active') <> 'boolean' then
    raise exception 'FALHOU a: o resto do contexto mudou %', v_ctx - 'graph';
  end if;

  -- b) sem mensagem da pessoa depois da resposta privada: nenhum job de retomada
  perform manywolf.sweep_due_flow_runs();
  if exists (select 1 from manywolf.jobs j where j.payload->>'run_id' in (v_run::text, v_run2::text)
             and j.payload->'input' is not null) then
    raise exception 'FALHOU b: retomada sem mensagem da pessoa';
  end if;
  -- mensagem da pessoa depois da resposta privada, nos 2 contatos: só a espera implícita retoma, 1 job, também com 2
  -- varreduras
  update manywolf.conversations set last_inbound_at = now() - interval '5 minutes' where id in (v_cv, v_cv2);
  perform manywolf.sweep_due_flow_runs();
  perform manywolf.sweep_due_flow_runs();
  select jsonb_agg(jsonb_build_object('run', j.payload->>'run_id', 'input', j.payload->'input', 'chave_ok',
      j.dedupe_key like 'run_flow:' || (j.payload->>'run_id') || ':text:%'))
    into v_jobs
  from manywolf.jobs j where j.payload->>'run_id' in (v_run::text, v_run2::text) and j.payload->'input' is not null;
  if v_jobs is distinct from jsonb_build_array(jsonb_build_object('run', v_run, 'input',
       jsonb_build_object('type', 'text', 'node_id', 'm2'), 'chave_ok', true)) then
    raise exception 'FALHOU b: retomada de reforço %', v_jobs;
  end if;
  -- o prazo vencido segue criando o timeout de sempre
  update manywolf.flow_runs set waiting_until = now() - interval '1 minute' where id = v_run2;
  perform manywolf.sweep_due_flow_runs();
  select count(*) into v_n from manywolf.jobs j
  where j.payload->>'run_id' = v_run2::text and j.payload->'input'->>'type' = 'timeout';
  if v_n <> 1 then
    raise exception 'FALHOU b: timeout da espera de botão (%)', v_n;
  end if;

  -- d) fluxo desligado durante a espera implícita (o 1º run, esperando em m2 com a mensagem pendente)
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
  values (v_w, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_b24:' || v_run, 'running', v_tok, now())
  returning id into v_job;
  update manywolf.flow_runs set owner_job_id = v_job, owner_claim_token = v_tok where id = v_run;
  v_res := manywolf.end_flow_off_wait(v_run, 'm2', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('ended', false, 'reason', 'flow_active') then
    raise exception 'FALHOU d: fluxo ativo encerrou %', v_res;
  end if;
  update manywolf.flows set archived_at = now() where id = v_f;
  if (manywolf.end_flow_off_wait(v_run, 'm2', v_job, gen_random_uuid()))->>'applied' <> 'false'
     or (manywolf.end_flow_off_wait(v_run, 'm1', v_job, v_tok))->>'applied' <> 'false'
     or (select r.status from manywolf.flow_runs r where r.id = v_run) <> 'waiting_input'
     or (select m.status from manywolf.messages m where m.run_id = v_run and m.node_id = 'm2') <> 'pending' then
    raise exception 'FALHOU d: outro dono ou outro nó mexeu no run';
  end if;
  v_res := manywolf.end_flow_off_wait(v_run, 'm2', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'completed', 'next_node_id', 'm2')
     or (select jsonb_build_array(m.status, m.error_code, m.error_message) from manywolf.messages m
         where m.run_id = v_run and m.node_id = 'm2')
        is distinct from jsonb_build_array('failed', 'flow_off',
          'Não enviada: o fluxo foi pausado ou arquivado antes de a pessoa responder.')
     or (select jsonb_build_array(r.status, r.last_error, r.current_node_id, r.finished_at is not null)
         from manywolf.flow_runs r where r.id = v_run)
        is distinct from jsonb_build_array('completed', 'fluxo desligado antes da resposta', 'm2', true)
     or (select s.status from manywolf.flow_run_steps s where s.run_id = v_run order by s.created_at desc, s.id desc
         limit 1) <> 'skipped'
     or (select m.status from manywolf.messages m where m.run_id = v_run and m.node_id = 'm1') <> 'sent' then
    raise exception 'FALHOU d: fluxo arquivado %', v_res;
  end if;

  -- c) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('get_run_context', 'sweep_due_flow_runs')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('get_run_context', 'sweep_due_flow_runs')) <> 2
     or has_function_privilege('authenticated', 'manywolf.sweep_due_flow_runs(integer)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.sweep_due_flow_runs(integer)', 'execute')
     or has_function_privilege('anon', 'manywolf.get_run_context(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.get_run_context(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.get_run_context(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.end_flow_off_wait(uuid, text, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.end_flow_off_wait(uuid, text, bigint, uuid)', 'execute')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'end_flow_off_wait' and p.prosecdef
           and p.proconfig = array['search_path=""']) <> 1 then
    raise exception 'FALHOU c: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B24: waiting_reply (implícita, botão, running), retomada de reforço (sem mensagem, com mensagem, 2 varreduras, botão fora), timeout de sempre, fluxo desligado na espera (ativo, outro dono, outro nó, arquivado) e privilégios passaram (rollback proposital)';
end
$$;
