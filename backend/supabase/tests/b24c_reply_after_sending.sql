-- Resposta só confirma envio se veio depois do sending (B24c, 20270164120000). Antes dela: PENDENTE. Cenário da espera
-- implícita da B24: comentário, resposta privada enviada, a DM do m1 criada pendente há 2 dias (sem a janela), a pessoa
-- responde (a resposta retoma o run), o motor reserva a DM (claim_outbound_send_until: pending → sending) e o HTTP cai
-- em timeout:
-- a) a claim grava sending_at entre o relógio de antes e o de depois da chamada;
-- b) a resposta que retomou o run (sent_at da Meta antes do sending) não confirma: confirmed false e nada muda;
-- c) clique no b1 com o sent_at da Meta depois do sending: confirma; sent_at da mensagem = sending_at; run em m2;
-- d) resposta privada confirmada por resposta depois do sending: marcada com o sending_at (no run e no comentário);
-- e) mensagem em sending sem sending_at (de antes da 20270164120000) com resposta depois: confirmed false;
-- f) uma versão de cada, atributos, privilégios; sending_at não legível pelo authenticated.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid; v_acc uuid; v_f uuid; v_v uuid; v_t uuid;
  v_x jsonb;
  v_res jsonb;
  v_before timestamptz; v_after timestamptz; v_sending timestamptz;
  v_m1 text := 'p' || substr(md5(random()::text), 1, 20);
  v_targets jsonb;
  v_wait jsonb := jsonb_build_object('step_status', 'entered', 'next_node_id', 'm1', 'run_status', 'waiting_input',
    'waiting_until', '2030-01-01T00:00:00Z');
  v_graph constant jsonb := jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object('text', 'Quer?',
        'buttons', jsonb_build_array(jsonb_build_object('id', 'b1', 'title', 'Quero')))),
      jsonb_build_object('id', 'm2', 'type', 'send_message', 'data', jsonb_build_object('text', 'o material'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1'),
      jsonb_build_object('id', 'e2', 'source', 'm1', 'target', 'm2', 'sourceHandle', 'b1')));
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'messages'
                 and column_name = 'sending_at') then
    raise exception 'PENDENTE: confirmação só por resposta depois do sending ainda não aplicada (antes da 20270164120000)';
  end if;
  v_targets := jsonb_build_object(v_m1, 'm2');

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  insert into manywolf.flows (workspace_id, name, status) values (v_w, 'fluxo b24c', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w, v_f, 1, v_graph)
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  -- comentário de 2 dias atrás, resposta privada já enviada (p_pr false) ou não (true: a mensagem do m1 é a própria
  -- resposta privada), a mensagem do m1 pendente criada há 2 dias, o run de volta em running no m1 com dono; e a
  -- resposta da pessoa que retomou o run, gravada como a ingest grava (sent_at = horário da Meta, 30 s atrás)
  create function pg_temp.mw_run(p_w uuid, p_acc uuid, p_t uuid, p_src text, p_pr boolean) returns jsonb
  language plpgsql as $f$
  declare v_c uuid; v_cv uuid; v_run uuid; v_msg uuid; v_job bigint; v_tok uuid := gen_random_uuid();
  begin
    v_c := manywolf.upsert_ig_contact(p_w, p_src, p_src);
    v_cv := manywolf.upsert_ig_conversation(p_w, p_acc, v_c);
    insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, contact_id, commented_at)
    values (p_w, p_acc, p_src || '_cm', v_c, now() - interval '2 days');
    v_run := (manywolf.start_flow_run(p_t, v_c, p_src || '_cm')->>'run_id')::uuid;
    update manywolf.flow_runs
    set status = 'running', current_node_id = 'm1',
        private_reply_sent_at = case when p_pr then null else now() - interval '2 days' end
    where id = v_run;
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id,
      created_at)
    values (p_w, v_cv, 'outbound', 'Quer?', 'pending', 'instagram', v_run, 'm1', now() - interval '2 days')
    returning id into v_msg;
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
      sent_at, raw_payload, created_at)
    values (p_w, v_cv, 'inbound', 'oi', 'received', 'instagram', 'mid_' || gen_random_uuid(), now() - interval '30 seconds',
      jsonb_build_object('message', jsonb_build_object('text', 'oi')), now() - interval '30 seconds');
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    values (p_w, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_b24c:' || v_run, 'running', v_tok, now())
    returning id into v_job;
    update manywolf.flow_runs set owner_job_id = v_job, owner_claim_token = v_tok where id = v_run;
    return jsonb_build_object('run', v_run, 'msg', v_msg, 'job', v_job, 'tok', v_tok, 'cv', v_cv, 'src', p_src || '_cm');
  end $f$;
  create function pg_temp.mw_claim(p_x jsonb) returns jsonb language sql as $f$
    select manywolf.claim_outbound_send_until((p_x->>'msg')::uuid, now() + interval '1 day', null,
      (p_x->>'job')::bigint, (p_x->>'tok')::uuid);
  $f$;
  create function pg_temp.mw_call(p_x jsonb, p_targets jsonb, p_on jsonb, p_pr boolean) returns jsonb language sql as $f$
    select manywolf.confirm_send_by_reply((p_x->>'msg')::uuid, (p_x->>'run')::uuid, 'm1', p_targets, p_on, p_pr,
      (p_x->>'job')::bigint, (p_x->>'tok')::uuid);
  $f$;
  -- clique no b1 com o horário da Meta 1 s depois do relógio de agora (depois do sending)
  create function pg_temp.mw_click(p_x jsonb, p_payload text) returns void language sql as $f$
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
      sent_at, raw_payload)
    select c.workspace_id, c.id, 'inbound', 'Quero', 'received', 'instagram', 'mid_' || gen_random_uuid(),
      clock_timestamp() + interval '1 second', jsonb_build_object('postback', jsonb_build_object('title', 'Quero',
        'payload', p_payload))
    from manywolf.conversations c where c.id = (p_x->>'cv')::uuid;
  $f$;
  create function pg_temp.mw_state(p_x jsonb) returns jsonb language sql as $f$
    select jsonb_build_object('msg', m.status, 'sent_at', m.sent_at, 'sending_at', m.sending_at, 'run', r.status,
      'no', r.current_node_id, 'pr_run', r.private_reply_sent_at,
      'pr_cm', (select ic.private_reply_sent_at from manywolf.ig_comments ic where ic.comment_id = p_x->>'src'),
      'passos', (select count(*) from manywolf.flow_run_steps s where s.run_id = r.id))
    from manywolf.messages m join manywolf.flow_runs r on r.id = m.run_id
    where m.id = (p_x->>'msg')::uuid;
  $f$;

  -- a) a claim grava a hora do sending
  v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_a', false);
  v_before := clock_timestamp();
  v_res := pg_temp.mw_claim(v_x);
  v_after := clock_timestamp();
  v_sending := (pg_temp.mw_state(v_x)->>'sending_at')::timestamptz;
  if v_res ->> 'claimed' is distinct from 'true' or (pg_temp.mw_state(v_x)->>'msg') <> 'sending'
     or v_sending is null or v_sending < v_before or v_sending > v_after then
    raise exception 'FALHOU a: claim deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- b) a resposta que retomou o run não confirma (o caso da auditoria: hoje vira sent sem prova)
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, false);
  if v_res is distinct from '{"confirmed": false}'::jsonb
     or (pg_temp.mw_state(v_x) - 'sending_at' - 'pr_run' - 'pr_cm')
        is distinct from jsonb_build_object('msg', 'sending', 'sent_at', null, 'run', 'running', 'no', 'm1', 'passos', 0) then
    raise exception 'FALHOU b: a resposta que retomou o run confirmou: % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- c) clique depois do sending: confirma, sent_at = sending_at, run em m2
  perform pg_temp.mw_click(v_x, v_m1);
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, false);
  if v_res is distinct from jsonb_build_object('confirmed', true, 'decided', 'click', 'run_status', 'running',
       'next_node_id', 'm2')
     or (pg_temp.mw_state(v_x)->>'msg') <> 'sent' or (pg_temp.mw_state(v_x)->>'no') <> 'm2'
     or (pg_temp.mw_state(v_x)->>'sent_at')::timestamptz is distinct from v_sending then
    raise exception 'FALHOU c: clique depois do sending deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- d) resposta privada confirmada: marcada com o sending_at
  v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_d', true);
  perform pg_temp.mw_claim(v_x);
  v_sending := (pg_temp.mw_state(v_x)->>'sending_at')::timestamptz;
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, true);
  if v_res is distinct from '{"confirmed": false}'::jsonb then
    raise exception 'FALHOU d: resposta de antes do sending confirmou a resposta privada: %', v_res;
  end if;
  perform pg_temp.mw_click(v_x, v_m1);
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, true);
  if v_res ->> 'confirmed' is distinct from 'true'
     or (pg_temp.mw_state(v_x)->>'pr_run')::timestamptz is distinct from v_sending
     or (pg_temp.mw_state(v_x)->>'pr_cm')::timestamptz is distinct from v_sending then
    raise exception 'FALHOU d: resposta privada deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- e) sending sem sending_at (de antes da migration): nada muda, mesmo com resposta depois
  v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_e', false);
  update manywolf.messages set status = 'sending' where id = (v_x->>'msg')::uuid;
  perform pg_temp.mw_click(v_x, v_m1);
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, false);
  if v_res is distinct from '{"confirmed": false}'::jsonb or (pg_temp.mw_state(v_x)->>'msg') <> 'sending' then
    raise exception 'FALHOU e: sem sending_at deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- f) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('claim_outbound_send', 'confirm_send_by_reply')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('claim_outbound_send', 'confirm_send_by_reply')) <> 2
     or has_function_privilege('service_role', 'manywolf.claim_outbound_send(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_outbound_send(uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role',
       'manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated',
       'manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)', 'execute')
     or has_column_privilege('authenticated', 'manywolf.messages', 'sending_at', 'select') then
    raise exception 'FALHOU f: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B24c: a claim grava a hora do sending; a resposta que retomou o run da espera implícita não confirma; clique depois do sending confirma com sent_at = sending_at; resposta privada marcada com o sending_at; sending sem a hora não confirma; versões e privilégios passaram (rollback proposital)';
end
$$;
