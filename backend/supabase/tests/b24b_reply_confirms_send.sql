-- Resposta do contato confirma envio sem confirmação (B24b, 20270158120000). Antes dela: PENDENTE. Depois, com o run de
-- comentário em running no m1 (botões b1 → m2 e b2 → m3) e a mensagem do m1 em sending, sem mid, criada há 1 min:
-- a) sem resposta: confirmed false e nada muda; resposta de antes da mensagem, de outro contato e eco (outbound) não
--    contam;
-- b) clique no b1 depois da mensagem: sent (sem mid, sent_at = a criação), resposta privada marcada no run e no
--    comentário com esse horário (antes do clique), o run em m2 (running) com o passo m1 completed; 2ª chamada: nada;
-- c) texto: sent e o run pelo p_on_reply (espera do toque no m1 até o prazo); sem resposta privada, nada marcado;
-- d) quick reply com a marca: clique; marca de fora de p_targets seguida de texto: resposta (p_on_reply); 2 cliques:
--    vale o 1º pelo horário da Meta;
-- e) outro dono, outro nó, run fora de running e mensagem fora de sending: confirmed false e nada muda;
-- f) entrada inválida: 22023; mensagem de outro run: P0002;
-- g) 1 versão, atributos, ordem dos locks (run antes da conversa) e privilégios (só service_role).
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid; v_acc uuid; v_f uuid; v_v uuid; v_t uuid;
  v_x jsonb; v_y jsonb;
  v_res jsonb;
  v_state text;
  v_m1 text := 'p' || substr(md5(random()::text), 1, 20);
  v_m2 text := 'p' || substr(md5(random()::text), 1, 20);
  v_targets jsonb;
  v_wait jsonb := jsonb_build_object('step_status', 'entered', 'next_node_id', 'm1', 'run_status', 'waiting_input',
    'waiting_until', '2030-01-01T00:00:00Z');
  v_case record;
  v_graph constant jsonb := jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object('text', 'Quer?',
        'buttons', jsonb_build_array(jsonb_build_object('id', 'b1', 'title', 'Quero'),
                                     jsonb_build_object('id', 'b2', 'title', 'Depois')))),
      jsonb_build_object('id', 'm2', 'type', 'send_message', 'data', jsonb_build_object('text', 'o material')),
      jsonb_build_object('id', 'm3', 'type', 'send_message', 'data', jsonb_build_object('text', 'até mais'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1'),
      jsonb_build_object('id', 'e2', 'source', 'm1', 'target', 'm2', 'sourceHandle', 'b1'),
      jsonb_build_object('id', 'e3', 'source', 'm1', 'target', 'm3', 'sourceHandle', 'b2')));
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'confirm_send_by_reply') then
    raise exception 'PENDENTE: resposta do contato confirmando envio ainda não aplicada (antes da 20270158120000)';
  end if;
  v_targets := jsonb_build_object(v_m1, 'm2', v_m2, 'm3');

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  insert into manywolf.flows (workspace_id, name, status) values (v_w, 'fluxo b24b', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w, v_f, 1, v_graph)
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  -- um contato novo com conversa, o comentário, o run em running no m1 com dono e a mensagem do m1 em sending, sem
  -- mid, criada há 1 min (o envio caiu em timeout)
  create function pg_temp.mw_run(p_w uuid, p_acc uuid, p_t uuid, p_src text) returns jsonb language plpgsql as $f$
  declare v_c uuid; v_cv uuid; v_run uuid; v_msg uuid; v_job bigint; v_tok uuid := gen_random_uuid();
  begin
    v_c := manywolf.upsert_ig_contact(p_w, p_src, p_src);
    v_cv := manywolf.upsert_ig_conversation(p_w, p_acc, v_c);
    insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, contact_id, commented_at)
    values (p_w, p_acc, p_src || '_cm', v_c, now() - interval '5 minutes');
    v_run := (manywolf.start_flow_run(p_t, v_c, p_src || '_cm')->>'run_id')::uuid;
    update manywolf.flow_runs set status = 'running', current_node_id = 'm1' where id = v_run;
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id,
      created_at)
    values (p_w, v_cv, 'outbound', 'Quer?', 'sending', 'instagram', v_run, 'm1', now() - interval '1 minute')
    returning id into v_msg;
    -- B24c (20270164120000): a hora do sending, como a claim_outbound_send grava (aqui, a mesma da criação)
    if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'messages'
               and column_name = 'sending_at') then
      execute 'update manywolf.messages set sending_at = created_at where id = $1' using v_msg;
    end if;
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    values (p_w, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_b24b:' || v_run, 'running', v_tok, now())
    returning id into v_job;
    update manywolf.flow_runs set owner_job_id = v_job, owner_claim_token = v_tok where id = v_run;
    return jsonb_build_object('run', v_run, 'msg', v_msg, 'job', v_job, 'tok', v_tok, 'cv', v_cv, 'src', p_src || '_cm');
  end $f$;
  -- mensagem do contato gravada como a ingest grava (sent_at = horário da Meta; payload do botão ou da quick reply)
  create function pg_temp.mw_in(p_x jsonb, p_raw jsonb, p_created interval, p_sent interval, p_dir text default 'inbound')
  returns void language sql as $f$
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
      sent_at, raw_payload, created_at)
    select c.workspace_id, c.id, p_dir, 'x', case p_dir when 'inbound' then 'received' else 'sent' end, 'instagram',
      'mid_' || gen_random_uuid(), now() + p_sent, p_raw, now() + p_created
    from manywolf.conversations c where c.id = (p_x->>'cv')::uuid;
  $f$;
  create function pg_temp.mw_call(p_x jsonb, p_targets jsonb, p_on jsonb, p_pr boolean, p_node text default 'm1',
    p_tok uuid default null) returns jsonb language sql as $f$
    select manywolf.confirm_send_by_reply((p_x->>'msg')::uuid, (p_x->>'run')::uuid, p_node, p_targets, p_on, p_pr,
      (p_x->>'job')::bigint, coalesce(p_tok, (p_x->>'tok')::uuid));
  $f$;
  -- estado: mensagem (status, sent_at = criação, sem mid), run (status, nó, prazo, erro, resposta privada) e comentário
  create function pg_temp.mw_state(p_x jsonb) returns jsonb language sql as $f$
    select jsonb_build_object(
      'msg', m.status, 'sent_at_criacao', m.sent_at = m.created_at, 'mid', m.provider_message_id,
      'run', r.status, 'no', r.current_node_id, 'prazo', r.waiting_until, 'erro', r.last_error,
      'pr_run', r.private_reply_sent_at = m.created_at, 'pr_run_nulo', r.private_reply_sent_at is null,
      'pr_cm', (select ic.private_reply_sent_at = m.created_at from manywolf.ig_comments ic
                where ic.comment_id = p_x->>'src'),
      'passos', (select coalesce(jsonb_agg(jsonb_build_array(s.node_id, s.status) order by s.created_at, s.id), '[]')
                 from manywolf.flow_run_steps s where s.run_id = r.id))
    from manywolf.messages m join manywolf.flow_runs r on r.id = m.run_id
    where m.id = (p_x->>'msg')::uuid;
  $f$;

  -- a) sem resposta; resposta de antes da mensagem, de outro contato e eco não contam
  v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_a');
  v_y := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_a2');
  perform pg_temp.mw_in(v_x, jsonb_build_object('postback', jsonb_build_object('payload', v_m1)),
    interval '-2 minutes', interval '-2 minutes');
  perform pg_temp.mw_in(v_y, jsonb_build_object('postback', jsonb_build_object('payload', v_m1)), interval '0', interval '0');
  perform pg_temp.mw_in(v_x, null, interval '0', interval '0', 'outbound');
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, true);
  if v_res is distinct from '{"confirmed": false}'::jsonb
     or pg_temp.mw_state(v_x) is distinct from jsonb_build_object('msg', 'sending', 'sent_at_criacao', null, 'mid', null,
          'run', 'running', 'no', 'm1', 'prazo', null, 'erro', null, 'pr_run', null, 'pr_run_nulo', true, 'pr_cm', null,
          'passos', '[]'::jsonb) then
    raise exception 'FALHOU a: sem resposta depois da mensagem deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- b) clique no b1 depois da mensagem (o caso real); 2ª chamada não muda nada
  perform pg_temp.mw_in(v_x, jsonb_build_object('postback', jsonb_build_object('title', 'Quero', 'payload', v_m1)),
    interval '0', interval '-10 seconds');
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, true);
  if v_res is distinct from jsonb_build_object('confirmed', true, 'decided', 'click', 'run_status', 'running',
       'next_node_id', 'm2')
     or pg_temp.mw_state(v_x) is distinct from jsonb_build_object('msg', 'sent', 'sent_at_criacao', true, 'mid', null,
          'run', 'running', 'no', 'm2', 'prazo', null, 'erro', null, 'pr_run', true, 'pr_run_nulo', false, 'pr_cm', true,
          'passos', '[["m1", "completed"]]'::jsonb) then
    raise exception 'FALHOU b: clique deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, true);
  if v_res is distinct from '{"confirmed": false}'::jsonb
     or (pg_temp.mw_state(v_x)->>'no') <> 'm2' or jsonb_array_length(pg_temp.mw_state(v_x)->'passos') <> 1 then
    raise exception 'FALHOU b: 2ª chamada deu %', v_res;
  end if;

  -- c) texto: sent e espera do toque no m1 pelo p_on_reply; sem resposta privada, nada marcado
  v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_c');
  perform pg_temp.mw_in(v_x, jsonb_build_object('message', jsonb_build_object('text', 'oi')), interval '0', interval '0');
  v_res := pg_temp.mw_call(v_x, v_targets, v_wait, false);
  if v_res is distinct from jsonb_build_object('confirmed', true, 'decided', 'reply', 'run_status', 'waiting_input',
       'next_node_id', 'm1')
     or pg_temp.mw_state(v_x) is distinct from jsonb_build_object('msg', 'sent', 'sent_at_criacao', true, 'mid', null,
          'run', 'waiting_input', 'no', 'm1', 'prazo', '2030-01-01T00:00:00+00:00'::timestamptz, 'erro', null,
          'pr_run', null, 'pr_run_nulo', true, 'pr_cm', null, 'passos', '[["m1", "entered"]]'::jsonb) then
    raise exception 'FALHOU c: texto deu % e %', v_res, pg_temp.mw_state(v_x);
  end if;

  -- d) quick reply com a marca: clique (m3); marca de fora + texto: resposta; 2 cliques: o 1º pela Meta
  for v_case in select * from (values
      ('quick reply', jsonb_build_array(jsonb_build_object('message', jsonb_build_object('text', 'Depois',
         'quick_reply', jsonb_build_object('payload', v_m2)))), array[interval '0'], 'click', 'm3'),
      ('marca de fora', jsonb_build_array(
         jsonb_build_object('postback', jsonb_build_object('payload', 'p' || substr(md5(v_m1), 1, 20))),
         jsonb_build_object('message', jsonb_build_object('text', 'oi'))), array[interval '-20 seconds', interval '0'],
       'reply', 'm1'),
      ('2 cliques', jsonb_build_array(jsonb_build_object('postback', jsonb_build_object('payload', v_m1)),
         jsonb_build_object('postback', jsonb_build_object('payload', v_m2))), array[interval '-5 seconds',
         interval '-20 seconds'], 'click', 'm3')) c(nome, raws, quando, decided, destino)
  loop
    v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_d' || replace(v_case.nome, ' ', ''));
    for i in 1 .. jsonb_array_length(v_case.raws) loop
      perform pg_temp.mw_in(v_x, v_case.raws -> (i - 1), interval '0', v_case.quando[i]);
    end loop;
    v_res := pg_temp.mw_call(v_x, v_targets, v_wait, true);
    if v_res->>'decided' is distinct from v_case.decided or v_res->>'next_node_id' is distinct from v_case.destino
       or (pg_temp.mw_state(v_x)->>'msg') <> 'sent' then
      raise exception 'FALHOU d: % deu %', v_case.nome, v_res;
    end if;
  end loop;

  -- e) outro dono, outro nó, run fora de running e mensagem fora de sending: nada muda
  for v_case in select * from (values ('outro dono'), ('outro nó'), ('run esperando'), ('mensagem pending')) c(nome) loop
    v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_e' || replace(replace(v_case.nome, ' ', ''), 'ó', 'o'));
    perform pg_temp.mw_in(v_x, jsonb_build_object('postback', jsonb_build_object('payload', v_m1)), interval '0',
      interval '0');
    if v_case.nome = 'run esperando' then
      update manywolf.flow_runs set status = 'waiting_input' where id = (v_x->>'run')::uuid;
    elsif v_case.nome = 'mensagem pending' then
      update manywolf.messages set status = 'pending' where id = (v_x->>'msg')::uuid;
    end if;
    v_res := case v_case.nome
      when 'outro dono' then pg_temp.mw_call(v_x, v_targets, v_wait, true, 'm1', gen_random_uuid())
      when 'outro nó' then pg_temp.mw_call(v_x, v_targets, v_wait, true, 'm2')
      else pg_temp.mw_call(v_x, v_targets, v_wait, true) end;
    if v_res is distinct from '{"confirmed": false}'::jsonb
       or (pg_temp.mw_state(v_x)->>'msg') not in ('sending', 'pending') or (pg_temp.mw_state(v_x)->>'no') <> 'm1'
       or jsonb_array_length(pg_temp.mw_state(v_x)->'passos') <> 0 or (pg_temp.mw_state(v_x)->>'pr_run_nulo')::boolean is not true then
      raise exception 'FALHOU e: % deu %', v_case.nome, v_res;
    end if;
  end loop;

  -- f) entrada inválida: 22023; mensagem de outro run: P0002
  v_x := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_f');
  v_y := pg_temp.mw_run(v_w, v_acc, v_t, v_tag || '_f2');
  for v_case in select * from (values
      ('targets lista', '[]'::jsonb, v_wait),
      ('destino não texto', jsonb_build_object(v_m1, 1), v_wait),
      ('on_reply sem status', v_targets, v_wait - 'run_status'),
      ('on_reply status inválido', v_targets, v_wait || '{"run_status": "failed"}'),
      ('espera sem prazo', v_targets, v_wait || '{"waiting_until": null}'),
      ('prazo sem espera', v_targets, jsonb_build_object('step_status', 'completed', 'next_node_id', 'm2',
         'run_status', 'running', 'waiting_until', '2030-01-01T00:00:00Z')),
      ('running sem destino', v_targets, jsonb_build_object('step_status', 'completed', 'next_node_id', null,
         'run_status', 'running', 'waiting_until', null)),
      ('passo inválido', v_targets, v_wait || '{"step_status": "failed"}')) c(nome, targets, onr)
  loop
    v_state := null;
    begin
      perform pg_temp.mw_call(v_x, v_case.targets, v_case.onr, true);
    exception when others then
      v_state := sqlstate;
    end;
    if v_state is distinct from '22023' then
      raise exception 'FALHOU f: % deu %', v_case.nome, coalesce(v_state, 'sucesso');
    end if;
  end loop;
  v_state := null;
  begin
    perform manywolf.confirm_send_by_reply((v_y->>'msg')::uuid, (v_x->>'run')::uuid, 'm1', v_targets, v_wait, true,
      (v_x->>'job')::bigint, (v_x->>'tok')::uuid);
  exception when others then
    v_state := sqlstate;
  end;
  if v_state is distinct from 'P0002' then
    raise exception 'FALHOU f: mensagem de outro run deu %', coalesce(v_state, 'sucesso');
  end if;

  -- g) 1 versão, atributos, ordem dos locks e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'confirm_send_by_reply') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'confirm_send_by_reply' and p.prosecdef and p.provolatile = 'v'
         and p.proconfig = array['search_path=""'] and position('for update' in p.prosrc) > 0
         and position('for update' in p.prosrc)
             < position('pg_advisory_xact_lock(hashtextextended(v_account_id::text || '':'' || v_contact_id::text, 0))' in p.prosrc))
     or not has_function_privilege('service_role',
       'manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated',
       'manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)', 'execute')
     or has_function_privilege('anon',
       'manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)', 'execute') then
    raise exception 'FALHOU g: versões, atributos, ordem dos locks ou privilégios';
  end if;

  raise exception 'OK: B24b: sem resposta nada muda (antes da mensagem, outro contato e eco não contam); clique confirma, marca a resposta privada com o horário da criação e segue (2ª chamada sem efeito); texto espera o toque; quick reply, marca de fora e 2 cliques; outro dono, outro nó, run esperando e mensagem pending não mudam; entradas inválidas 22023 e mensagem de outro run P0002; versão, locks e privilégios passaram (rollback proposital)';
end
$$;
