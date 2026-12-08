-- "Tentar de novo" de run_flow e send_manual_message (B10e, 20261227120000). Antes dela: PENDENTE. Depois: só admin
-- (P0002 → 42501 → 22023); libera só quando é certo que a DM não saiu (mensagem manual pending com a janela aberta;
-- run running com a mensagem do nó ausente ou pending, conta connected e, no próximo envio, janela de 24 h aberta ou
-- private reply até 7 dias); o resto recusa com o texto da tabela da B10e. O 2º clique não muda nada; o retry não
-- mexe no contador de 750/h. A list_failed_jobs mostra o mesmo motivo e can_retry. Montagem como postgres; as
-- chamadas como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_cautious text := 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.';
  v_window text := 'A janela de 24 h fechou. Aguarde o contato responder.';
  v_ok text := 'A mensagem não foi enviada. Você pode tentar de novo.';
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_acc uuid; v_acc_dc uuid;
  v_open uuid; v_closed uuid; v_w2_contact uuid;
  v_cv_open uuid; v_cv_closed uuid; v_cv_w2 uuid;
  v_t_dm uuid; v_t_cm uuid; v_t_dc uuid; v_t_del uuid;
  v_jobs jsonb := '{}'::jsonb;
  v_e jsonb := '{}'::jsonb;
  v_case record;
  v_job bigint;
  v_r jsonb;
  v_counters_before bigint;
  v_list jsonb;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'retry_job' and p.prosrc like '%send_job_retry_block%'
  ) then
    raise exception 'PENDENTE: tentar de novo de run_flow e envio manual ainda não aplicado (antes da 20261227120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem: w (usuário admin) com a conta connected e uma disconnected; w2 sem o usuário
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_igdc', 'disconnected')
  returning id into v_acc_dc;
  v_open := manywolf.upsert_ig_contact(v_w, v_tag || '_aberta', 'aberta');
  v_closed := manywolf.upsert_ig_contact(v_w, v_tag || '_fechada', 'fechada');
  v_w2_contact := manywolf.upsert_ig_contact(v_w2, v_tag || '_w2c', 'w2c');
  v_cv_open := manywolf.upsert_ig_conversation(v_w, v_acc, v_open);
  v_cv_closed := manywolf.upsert_ig_conversation(v_w, v_acc, v_closed);
  update manywolf.conversations set last_inbound_at = now() - interval '1 hour' where id = v_cv_open;
  update manywolf.conversations set last_inbound_at = now() - interval '25 hours' where id = v_cv_closed;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w2, v_tag || '_ig2', 'connected');
  v_cv_w2 := manywolf.upsert_ig_conversation(v_w2, (select a.id from manywolf.ig_accounts a where a.workspace_id = v_w2),
    v_w2_contact);
  update manywolf.conversations set last_inbound_at = now() - interval '1 hour' where id = v_cv_w2;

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
  -- mensagem manual com o job send_manual_message dela em dead
  create function pg_temp.mw_manual(p_ws uuid, p_conv uuid, p_status text, p_code text) returns bigint
  language plpgsql as $f$
  declare v_m uuid; v_j bigint;
  begin
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, client_message_id,
      error_code, provider, provider_message_id)
    values (p_ws, p_conv, 'outbound', 'oi', p_status, gen_random_uuid(), p_code,
      case when p_status in ('sent', 'delivered', 'read') then 'instagram' end,
      case when p_status in ('sent', 'delivered', 'read') then 'mid_' || gen_random_uuid() end)
    returning id into v_m;
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts)
    values (p_ws, 'send_manual_message', jsonb_build_object('message_id', v_m), 'mwteste_retry:' || v_m, 'dead', 5, 5)
    returning id into v_j;
    return v_j;
  end
  $f$;

  v_t_dm := pg_temp.mw_trigger(v_w, 'ig_dm_keyword', v_acc);
  v_t_cm := pg_temp.mw_trigger(v_w, 'ig_comment', v_acc);
  v_t_dc := pg_temp.mw_trigger(v_w, 'ig_dm_keyword', v_acc_dc);
  v_t_del := pg_temp.mw_trigger(v_w, 'ig_dm_keyword', v_acc);
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, commented_at)
  values (v_w, v_acc, v_tag || '_cm_novo', now() - interval '1 hour'),
         (v_w, v_acc, v_tag || '_cm_velho', now() - interval '8 days');

  v_jobs := jsonb_build_object(
    -- run_flow
    'run_sem_mensagem', pg_temp.mw_run(v_t_dm, true, v_tag || '_s1', 'running', null, null),
    'run_pending', pg_temp.mw_run(v_t_dm, true, v_tag || '_s2', 'running', 'pending', null),
    'run_sending', pg_temp.mw_run(v_t_dm, true, v_tag || '_s3', 'running', 'sending', null),
    'run_sem_confirmacao', pg_temp.mw_run(v_t_dm, true, v_tag || '_s4', 'running', 'failed', 'unconfirmed'),
    'run_enviada', pg_temp.mw_run(v_t_dm, true, v_tag || '_s5', 'running', 'sent', null),
    'run_terminou', pg_temp.mw_run(v_t_dm, true, v_tag || '_s6', 'completed', null, null),
    'run_interrompido', pg_temp.mw_run(v_t_dm, true, v_tag || '_s7', 'interrupted', null, null),
    'run_aguardando', pg_temp.mw_run(v_t_dm, true, v_tag || '_s8', 'waiting_input', null, null),
    'run_fluxo_apagado', pg_temp.mw_run(v_t_del, true, v_tag || '_s9', 'running', null, null),
    'run_conta', pg_temp.mw_run(v_t_dc, true, v_tag || '_s10', 'running', null, null),
    'run_janela', pg_temp.mw_run(v_t_dm, false, v_tag || '_s11', 'running', 'pending', null),
    'run_7_dias', pg_temp.mw_run(v_t_cm, true, v_tag || '_cm_velho', 'running', 'pending', null),
    'run_private_reply', pg_temp.mw_run(v_t_cm, false, v_tag || '_cm_novo', 'running', 'pending', null),
    -- envio manual
    'manual_pending', pg_temp.mw_manual(v_w, v_cv_open, 'pending', null),
    'manual_janela', pg_temp.mw_manual(v_w, v_cv_closed, 'pending', null),
    'manual_sending', pg_temp.mw_manual(v_w, v_cv_open, 'sending', null),
    'manual_sem_confirmacao', pg_temp.mw_manual(v_w, v_cv_open, 'failed', 'unconfirmed'),
    'manual_recusada', pg_temp.mw_manual(v_w, v_cv_open, 'failed', 'window_closed'),
    'manual_enviada', pg_temp.mw_manual(v_w, v_cv_open, 'sent', null),
    -- fica sem retry, para a lista
    'lista_pending', pg_temp.mw_manual(v_w, v_cv_open, 'pending', null),
    -- outro workspace: P0002 antes de qualquer motivo
    'outro_ws', pg_temp.mw_manual(v_w2, v_cv_w2, 'sending', null));
  -- fluxo apagado: arquivado e com deleted_at (a regra da delete_flow)
  update manywolf.flows f set status = 'archived', archived_at = now(), deleted_at = now()
  where f.id = (select t.flow_id from manywolf.flow_triggers t where t.id = v_t_del);
  select coalesce(sum(r.count), 0) into v_counters_before from manywolf.ig_rate_counters r where r.ig_account_id = v_acc;

  -- 1) cada caso como admin
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  for v_case in select e.key as caso, e.value::bigint as job from jsonb_each_text(v_jobs) e where e.key <> 'lista_pending'
  loop
    begin
      v_r := manywolf.retry_job(v_case.job);
      v_e := v_e || jsonb_build_object(v_case.caso, 'requeued:' || (v_r->>'requeued'));
    exception when others then
      v_e := v_e || jsonb_build_object(v_case.caso, sqlstate || ' ' || sqlerrm);
    end;
  end loop;
  -- 2º clique num liberado: nada muda
  begin
    v_e := v_e || jsonb_build_object('segundo_clique',
      'requeued:' || (manywolf.retry_job((v_jobs->>'manual_pending')::bigint)->>'requeued'));
  exception when others then v_e := v_e || jsonb_build_object('segundo_clique', sqlstate || ' ' || sqlerrm);
  end;
  select jsonb_agg(to_jsonb(x) order by x.id) into v_list from manywolf.list_failed_jobs(v_w) x;
  reset role;
  if v_e is distinct from jsonb_build_object(
      'run_sem_mensagem', 'requeued:true',
      'run_pending', 'requeued:true',
      'run_sending', '22023 ' || v_cautious,
      'run_sem_confirmacao', '22023 ' || v_cautious,
      'run_enviada', '22023 A mensagem já foi enviada.',
      'run_terminou', '22023 Este fluxo já terminou para este contato.',
      'run_interrompido', '22023 Este fluxo foi interrompido por um comentário novo do contato.',
      'run_aguardando', '22023 Este fluxo está aguardando o contato e continua sozinho.',
      'run_fluxo_apagado', '22023 O fluxo foi apagado.',
      'run_conta', '22023 A conta do Instagram precisa ser reconectada antes de tentar de novo.',
      'run_janela', '22023 ' || v_window,
      'run_7_dias', '22023 Passaram 7 dias desde o comentário.',
      'run_private_reply', 'requeued:true')
    || jsonb_build_object(
      'manual_pending', 'requeued:true',
      'manual_janela', '22023 ' || v_window,
      'manual_sending', '22023 ' || v_cautious,
      'manual_sem_confirmacao', '22023 ' || v_cautious,
      'manual_recusada', '22023 A mensagem não foi enviada. Envie de novo pela conversa.',
      'manual_enviada', '22023 A mensagem já foi enviada.',
      'outro_ws', 'P0002 Tarefa não encontrada.',
      'segundo_clique', 'requeued:false') then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) liberado: pending com 1 tentativa a mais, mensagem ainda pending, contador de 750/h intacto
  if exists (select 1 from manywolf.jobs j
             where j.id in ((v_jobs->>'manual_pending')::bigint, (v_jobs->>'run_pending')::bigint,
                            (v_jobs->>'run_private_reply')::bigint)
               and (j.status <> 'pending' or j.max_attempts <> j.attempts + 1 or j.next_run_at > now()))
     or (select m.status from manywolf.messages m where m.id::text =
           (select j.payload->>'message_id' from manywolf.jobs j where j.id = (v_jobs->>'manual_pending')::bigint))
        <> 'pending'
     or (select coalesce(sum(r.count), 0) from manywolf.ig_rate_counters r where r.ig_account_id = v_acc)
        <> v_counters_before
     -- recusado: o job segue dead
     or exists (select 1 from manywolf.jobs j
                where j.id in ((v_jobs->>'run_sending')::bigint, (v_jobs->>'manual_janela')::bigint)
                  and j.status <> 'dead') then
    raise exception 'FALHOU 2: estado dos jobs depois do tentar de novo';
  end if;

  -- 3) lista: o motivo é o mesmo da recusa; o liberado aparece com o texto de "pode tentar" e can_retry
  if (select x->>'reason' || ':' || (x->>'can_retry') from jsonb_array_elements(v_list) x
      where (x->>'id')::bigint = (v_jobs->>'lista_pending')::bigint) is distinct from v_ok || ':true'
     or (select x->>'reason' || ':' || (x->>'can_retry') from jsonb_array_elements(v_list) x
         where (x->>'id')::bigint = (v_jobs->>'run_sending')::bigint) is distinct from v_cautious || ':false'
     or (select x->>'reason' || ':' || (x->>'can_retry') from jsonb_array_elements(v_list) x
         where (x->>'id')::bigint = (v_jobs->>'manual_janela')::bigint) is distinct from v_window || ':false' then
    raise exception 'FALHOU 3: lista %', v_list;
  end if;

  -- 4) editor: 42501 antes do motivo, mesmo no caso incerto
  update manywolf.memberships set role = 'editor' where workspace_id = v_w and user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform manywolf.retry_job((v_jobs->>'run_sending')::bigint);
    v_e := '{"editor": "aceito"}';
  exception when others then v_e := jsonb_build_object('editor', sqlstate || ' ' || sqlerrm);
  end;
  reset role;
  if v_e is distinct from jsonb_build_object('editor', '42501 Seu papel neste workspace não permite reprocessar tarefas.')
  then
    raise exception 'FALHOU 4: %', v_e;
  end if;

  raise exception 'OK: B10e: tentar de novo de run_flow e envio manual só para admin, P0002 → 42501 → 22023; libera só quando é certo que a DM não saiu e recusa sending, sem confirmação, enviada, terminado, interrompido, aguardando, fluxo apagado, conta desconectada, janela de 24 h e 7 dias com os textos da B10e; 2º clique sem efeito; contador de 750/h intacto; lista com o mesmo motivo passaram (rollback proposital)';
end
$$;
