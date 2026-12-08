-- "Tentar de novo" de job de retomada morto (B10e2, 20261231120000). Antes dela: PENDENTE. Depois: run_flow com run em
-- waiting_delay ou waiting_input libera só quando o job tem input, o input.node_id é o nó atual e o tipo combina com o
-- estado (delay_done com waiting_delay; timeout, text, postback e quick_reply com waiting_input), a mesma conferência
-- do engine (waitingFor); a mensagem já enviada do nó em espera não bloqueia. Sem input, nó diferente, tipo que não
-- combina ou desconhecido: recusa com "Este fluxo está aguardando o contato e continua sozinho.". Liberado: pending
-- com 1 tentativa a mais; a list_failed_jobs mostra can_retry true com "O fluxo parou antes de continuar. Você pode
-- tentar de novo.". Só admin. Montagem como postgres; as chamadas como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_waiting text := 'Este fluxo está aguardando o contato e continua sozinho.';
  v_resume text := 'O fluxo parou antes de continuar. Você pode tentar de novo.';
  v_user uuid;
  v_w uuid;
  v_acc uuid;
  v_t uuid;
  v_jobs jsonb := '{}'::jsonb;
  v_e jsonb := '{}'::jsonb;
  v_case record;
  v_r jsonb;
  v_list jsonb;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'list_failed_jobs' and p.prosrc like '%O fluxo parou antes de continuar%'
  ) then
    raise exception 'PENDENTE: tentar de novo de job de retomada ainda não aplicado (antes da 20261231120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem: w com o usuário admin e a conta connected
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;

  -- fluxo com gatilho e uma mensagem, um por gatilho (kind, conta); devolve o gatilho
  create function pg_temp.mw_trigger(p_ws uuid, p_kind text, p_acc uuid) returns uuid
  language plpgsql as $f$
  declare v_f uuid; v_v uuid; v_t uuid;
  begin
    insert into manywolf.flows (workspace_id, name, status) values (p_ws, 'fluxo b10e', 'active') returning id into v_f;
    insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
    values (p_ws, v_f, 1, jsonb_build_object('schema_version', 1,
      'nodes', jsonb_build_array(
        jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', p_kind)),
        jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
      'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
    returning id into v_v;
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
    values (p_ws, v_f, v_v, p_kind, p_acc, true) returning id into v_t;
    update manywolf.flows set active_version_id = v_v where id = v_f;
    return v_t;
  end
  $f$;
  -- run parado em msg1 com o job run_flow dele em dead, cada um com um contato próprio (1 run por contato e fluxo) e a
  -- janela de 24 h aberta ou fechada; p_msg: status da mensagem do nó (null: sem mensagem)
  create function pg_temp.mw_run(p_trigger uuid, p_open boolean, p_source text, p_run text, p_msg text, p_code text)
  returns bigint
  language plpgsql as $f$
  declare v_r uuid; v_j bigint; v_tok uuid := gen_random_uuid(); v_m uuid; v_ws uuid; v_acc uuid; v_ct uuid; v_cv uuid;
  begin
    select t.workspace_id, t.ig_account_id into v_ws, v_acc from manywolf.flow_triggers t where t.id = p_trigger;
    v_ct := manywolf.upsert_ig_contact(v_ws, p_source || '_ct', 'ct');
    v_cv := manywolf.upsert_ig_conversation(v_ws, v_acc, v_ct);
    update manywolf.conversations set last_inbound_at = now() - case when p_open then interval '1 hour'
      else interval '25 hours' end
    where id = v_cv;
    v_r := (manywolf.start_flow_run(p_trigger, v_ct, p_source)->>'run_id')::uuid;
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at, attempts,
      max_attempts)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), 'mwteste_retry:' || r.id, 'running', v_tok,
      now(), 5, 5
    from manywolf.flow_runs r where r.id = v_r
    returning id into v_j;
    perform manywolf.acquire_run(v_r, v_j, v_tok);
    perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_j, v_tok);
    if p_msg is not null then
      v_m := (manywolf.create_outbound_message(v_r, 'msg1', 'Olá', '[]'::jsonb, v_j, v_tok)->>'message_id')::uuid;
      update manywolf.messages set status = p_msg, error_code = p_code,
        provider = case when p_msg in ('sent', 'delivered', 'read') then 'instagram' end,
        provider_message_id = case when p_msg in ('sent', 'delivered', 'read') then 'mid_' || v_m end
      where id = v_m;
    end if;
    update manywolf.flow_runs set status = p_run where id = v_r;
    update manywolf.jobs set status = 'dead', claim_token = null, locked_at = null where id = v_j;
    return v_j;
  end
  $f$;

  -- job de retomada morto: o run_flow dead do run, com o input no payload (null: sem input)
  create function pg_temp.mw_resume(p_job bigint, p_input jsonb) returns bigint
  language plpgsql as $f$
  begin
    update manywolf.jobs j
    set payload = case when p_input is null then j.payload else j.payload || jsonb_build_object('input', p_input) end
    where j.id = p_job;
    return p_job;
  end
  $f$;

  v_t := pg_temp.mw_trigger(v_w, 'ig_dm_keyword', v_acc);
  -- o run para em msg1 (o nó atual); a mensagem dele já saiu nos casos de resposta (nó de botões em espera)
  v_jobs := jsonb_build_object(
    'delay_done', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r1', 'waiting_delay', null, null),
      '{"type": "delay_done", "node_id": "msg1"}'),
    'timeout', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r2', 'waiting_input', 'sent', null),
      '{"type": "timeout", "node_id": "msg1"}'),
    'timeout_janela_fechada', pg_temp.mw_resume(pg_temp.mw_run(v_t, false, v_tag || '_r3', 'waiting_input', 'sent', null),
      '{"type": "timeout", "node_id": "msg1"}'),
    'resposta_texto', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r4', 'waiting_input', 'sent', null),
      '{"type": "text", "payload": null, "is_echo": false, "node_id": "msg1"}'),
    'resposta_botao', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r5', 'waiting_input', 'sent', null),
      '{"type": "postback", "payload": "p0", "is_echo": false, "node_id": "msg1"}'),
    'resposta_quick_reply', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r6', 'waiting_input', 'sent', null),
      '{"type": "quick_reply", "payload": "p0", "is_echo": false, "node_id": "msg1"}'),
    'sem_input', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r7', 'waiting_input', 'sent', null), null),
    'no_diferente', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r8', 'waiting_input', 'sent', null),
      '{"type": "timeout", "node_id": "outro"}'),
    'delay_em_waiting_input', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r9', 'waiting_input', 'sent', null),
      '{"type": "delay_done", "node_id": "msg1"}'),
    'timeout_em_waiting_delay', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r10', 'waiting_delay', null, null),
      '{"type": "timeout", "node_id": "msg1"}'),
    'resposta_em_waiting_delay', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r11', 'waiting_delay', null, null),
      '{"type": "text", "payload": null, "is_echo": false, "node_id": "msg1"}'),
    'tipo_desconhecido', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r12', 'waiting_input', 'sent', null),
      '{"type": "xyz", "node_id": "msg1"}'),
    -- ficam sem retry, para a lista
    'lista_liberado', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r13', 'waiting_delay', null, null),
      '{"type": "delay_done", "node_id": "msg1"}'),
    'lista_recusado', pg_temp.mw_resume(pg_temp.mw_run(v_t, true, v_tag || '_r14', 'waiting_input', 'sent', null),
      '{"type": "timeout", "node_id": "outro"}'));

  -- 1) cada caso como admin
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  for v_case in select e.key as caso, e.value::bigint as job from jsonb_each_text(v_jobs) e
                where e.key not like 'lista_%'
  loop
    begin
      v_r := manywolf.retry_job(v_case.job);
      v_e := v_e || jsonb_build_object(v_case.caso, 'requeued:' || (v_r->>'requeued'));
    exception when others then
      v_e := v_e || jsonb_build_object(v_case.caso, sqlstate || ' ' || sqlerrm);
    end;
  end loop;
  select jsonb_agg(to_jsonb(x) order by x.id) into v_list from manywolf.list_failed_jobs(v_w) x;
  reset role;
  if v_e is distinct from jsonb_build_object(
      'delay_done', 'requeued:true',
      'timeout', 'requeued:true',
      'timeout_janela_fechada', 'requeued:true',
      'resposta_texto', 'requeued:true',
      'resposta_botao', 'requeued:true',
      'resposta_quick_reply', 'requeued:true',
      'sem_input', '22023 ' || v_waiting,
      'no_diferente', '22023 ' || v_waiting,
      'delay_em_waiting_input', '22023 ' || v_waiting,
      'timeout_em_waiting_delay', '22023 ' || v_waiting,
      'resposta_em_waiting_delay', '22023 ' || v_waiting,
      'tipo_desconhecido', '22023 ' || v_waiting) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) liberado: pending com 1 tentativa a mais e o input de antes; recusado: segue dead
  if exists (select 1 from manywolf.jobs j
             where j.id in ((v_jobs->>'delay_done')::bigint, (v_jobs->>'timeout')::bigint,
                            (v_jobs->>'resposta_texto')::bigint)
               and (j.status <> 'pending' or j.max_attempts <> j.attempts + 1 or j.next_run_at > now()
                    or j.payload->'input' is null))
     or exists (select 1 from manywolf.jobs j
                where j.id in ((v_jobs->>'sem_input')::bigint, (v_jobs->>'no_diferente')::bigint)
                  and j.status <> 'dead') then
    raise exception 'FALHOU 2: estado dos jobs depois do tentar de novo';
  end if;

  -- 3) lista: liberado com o texto da retomada e can_retry; recusado com o texto de hoje
  if (select x->>'reason' || ':' || (x->>'can_retry') from jsonb_array_elements(v_list) x
      where (x->>'id')::bigint = (v_jobs->>'lista_liberado')::bigint) is distinct from v_resume || ':true'
     or (select x->>'reason' || ':' || (x->>'can_retry') from jsonb_array_elements(v_list) x
         where (x->>'id')::bigint = (v_jobs->>'lista_recusado')::bigint) is distinct from v_waiting || ':false' then
    raise exception 'FALHOU 3: lista %', v_list;
  end if;

  -- 4) editor: 42501 antes do motivo
  update manywolf.memberships set role = 'editor' where workspace_id = v_w and user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform manywolf.retry_job((v_jobs->>'lista_liberado')::bigint);
    v_e := '{"editor": "aceito"}';
  exception when others then v_e := jsonb_build_object('editor', sqlstate || ' ' || sqlerrm);
  end;
  reset role;
  if v_e is distinct from jsonb_build_object('editor', '42501 Seu papel neste workspace não permite reprocessar tarefas.')
  then
    raise exception 'FALHOU 4: %', v_e;
  end if;

  raise exception 'OK: B10e2: job de retomada morto (delay_done, timeout e resposta do contato) com o nó atual e o tipo do estado volta com tentar de novo, 1 tentativa a mais; sem input, nó diferente, tipo que não combina ou desconhecido seguem recusados; lista com o texto da retomada; editor 42501 passaram (rollback proposital)';
end
$$;
