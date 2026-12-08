do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_acc uuid;
  v_c1 uuid;
  v_c2 uuid;
  v_c3 uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r1 uuid;
  v_r2 uuid;
  v_r3 uuid;
  v_m1 uuid;
  v_m2 uuid;
  v_m3 uuid;
  v_slot timestamptz;
  v_long timestamptz := date_trunc('second', now()) + interval '2 hours';
  v_res jsonb;
  v_n int;
  v_job bigint;
  v_tok uuid;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  -- dono de cada run do teste (B2.8c): job run_flow do workspace do run, em execução com claim próprio e o run no
  -- payload, como o claim_jobs deixa; dedupe_key mwteste_dono: fora das contagens de job
  create function pg_temp.mw_job(p_run uuid) returns manywolf.jobs
  language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), 'mwteste_dono:' || r.id, 'running',
      gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;
  v_c1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c1', 'c1');
  v_c2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c2', 'c2');
  v_c3 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c3', 'c3');

  -- fluxo publicado direto nas tabelas; cada contato com um run parado em msg1 e a mensagem em sending
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  -- devolve o run e o job dono dele
  create function pg_temp.mw_run(p_t uuid, p_c uuid, p_src text, p_w uuid, p_acc uuid,
    out o_run uuid, out o_job bigint, out o_tok uuid)
  language plpgsql as $f$
  begin
    insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, contact_id, text, commented_at)
    values (p_w, p_acc, p_src, p_c, 'quero', now());
    o_run := (manywolf.start_flow_run(p_t, p_c, p_src)->>'run_id')::uuid;
    select j.id, j.claim_token into o_job, o_tok from pg_temp.mw_job(o_run) j;
    perform manywolf.acquire_run(o_run, o_job, o_tok);
    perform manywolf.advance_run(o_run, 'gatilho', 'completed', 'msg1', 'running', null, null, null, o_job, o_tok);
  end $f$;
  create function pg_temp.mw_sending(p_run uuid, p_job bigint, p_tok uuid) returns uuid
  language plpgsql as $f$
  declare v_id uuid;
  begin
    v_id := (manywolf.create_outbound_message(p_run, 'msg1', 'Olá', '[]'::jsonb, p_job, p_tok)->>'message_id')::uuid;
    perform manywolf.claim_outbound_send(v_id, p_job, p_tok);
    return v_id;
  end $f$;

  select * into v_r1, v_job, v_tok from pg_temp.mw_run(v_t, v_c1, v_tag || '_cm1', v_w1, v_acc);
  v_m1 := pg_temp.mw_sending(v_r1, v_job, v_tok);

  -- 1. sent: mid, pendente read aplicado, private reply marcada e run avançado numa chamada
  insert into manywolf.pending_message_states (workspace_id, provider, provider_message_id, state)
  values (v_w1, 'instagram', v_tag || '_mid1', 'read');
  v_res := manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', jsonb_build_object('kind', 'sent', 'mid', v_tag || '_mid1',
    'via_private_reply', true, 'step_status', 'entered', 'next_node_id', 'msg1', 'run_status', 'waiting_input',
    'waiting_until', null, 'next_run_at', null), v_job, v_tok);
  if v_res is distinct from '{"applied": true, "job_action": "done"}'::jsonb then raise exception 'FALHOU 1: %', v_res; end if;
  if (select m.status || ':' || m.provider_message_id from manywolf.messages m where m.id = v_m1) is distinct from 'read:' || v_tag || '_mid1'
     or exists (select 1 from manywolf.pending_message_states p where p.provider_message_id = v_tag || '_mid1')
     or (select r.status || ':' || r.current_node_id || ':' || (r.private_reply_sent_at is not null) from manywolf.flow_runs r where r.id = v_r1)
        is distinct from 'waiting_input:msg1:true'
     or (select ic.private_reply_sent_at from manywolf.ig_comments ic where ic.comment_id = v_tag || '_cm1') is null
     or (select c.last_message_at from manywolf.conversations c where c.workspace_id = v_w1 and c.contact_id = v_c1) is null then
    raise exception 'FALHOU 1: estado depois do sent';
  end if;
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r1;

  -- 2. mesma chamada de novo: applied false e nada muda
  v_res := manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', jsonb_build_object('kind', 'sent', 'mid', v_tag || '_mid1',
    'via_private_reply', true, 'step_status', 'entered', 'next_node_id', 'msg1', 'run_status', 'waiting_input'), v_job, v_tok);
  if v_res->>'applied' is distinct from 'false' or v_res->>'job_action' is distinct from 'done' then raise exception 'FALHOU 2: %', v_res; end if;
  if (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1) is distinct from v_n::bigint then
    raise exception 'FALHOU 2: step a mais';
  end if;

  -- 3. retry com pausa menor que a gravada: não encurta, reagenda no fim da maior, vaga e mensagem voltam
  select * into v_r2, v_job, v_tok from pg_temp.mw_run(v_t, v_c2, v_tag || '_cm2', v_w1, v_acc);
  v_m2 := pg_temp.mw_sending(v_r2, v_job, v_tok);
  perform manywolf.pause_ig_account_sends(v_acc, v_long);
  v_slot := manywolf.reserve_private_reply_slot(v_acc);
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', jsonb_build_object('kind', 'retry',
    'pause_until', v_long - interval '1 hour', 'notify_body', 'Pausa', 'slot_window_start', v_slot), v_job, v_tok);
  if v_res->>'applied' is distinct from 'true' or v_res->>'job_action' is distinct from 'reschedule'
     or (v_res->>'run_at')::timestamptz is distinct from v_long then
    raise exception 'FALHOU 3: %', v_res;
  end if;
  if (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_acc) is distinct from v_long
     or (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'pending'
     or (select rc.count from manywolf.ig_rate_counters rc where rc.ig_account_id = v_acc and rc.window_start = v_slot) is distinct from 0
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_account_paused') is distinct from 1::bigint
     or (select r.status || ':' || r.current_node_id from manywolf.flow_runs r where r.id = v_r2) is distinct from 'running:msg1' then
    raise exception 'FALHOU 3: estado depois do retry';
  end if;
  -- retry sem pausa: job_action retry
  perform manywolf.claim_outbound_send(v_m2, v_job, v_tok);
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', jsonb_build_object('kind', 'retry'), v_job, v_tok);
  if v_res is distinct from '{"applied": true, "job_action": "retry"}'::jsonb
     or (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'pending' then
    raise exception 'FALHOU 3 sem pausa: %', v_res;
  end if;

  -- 4. final com reconnect, unreachable e aviso numa chamada só; repetir não muda nada
  perform manywolf.claim_outbound_send(v_m2, v_job, v_tok);
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', jsonb_build_object('kind', 'final', 'category', 'auth',
    'run_status', 'failed', 'last_error', 'Reconecte a conta.', 'error_code', '190', 'reconnect', true,
    'unreachable', true, 'notify_kind', 'ig_account_needs_reconnect'), v_job, v_tok);
  if v_res is distinct from '{"applied": true, "job_action": "done"}'::jsonb then raise exception 'FALHOU 4: %', v_res; end if;
  if (select m.status || ':' || m.error_code || ':' || m.error_message from manywolf.messages m where m.id = v_m2)
       is distinct from 'failed:190:Reconecte a conta.'
     or (select r.status || ':' || r.last_error || ':' || (r.finished_at is not null) from manywolf.flow_runs r where r.id = v_r2)
       is distinct from 'failed:Reconecte a conta.:true'
     or (select a.status from manywolf.ig_accounts a where a.id = v_acc) is distinct from 'needs_reconnect'
     or (select ct.unreachable_at from manywolf.contacts ct where ct.id = v_c2) is null
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_account_needs_reconnect') is distinct from 1::bigint then
    raise exception 'FALHOU 4: estado depois do final';
  end if;
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r2;
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', jsonb_build_object('kind', 'final', 'category', 'auth',
    'run_status', 'failed', 'last_error', 'outro', 'error_code', '190', 'notify_kind', 'ig_permission_error'), v_job, v_tok);
  if v_res->>'applied' is distinct from 'false'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r2) is distinct from v_n::bigint
     or (select r.last_error from manywolf.flow_runs r where r.id = v_r2) is distinct from 'Reconecte a conta.'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_permission_error') then
    raise exception 'FALHOU 4 repetição: %', v_res;
  end if;

  -- 5. erro no meio (data inválida depois do mark_message_sent): nada aplicado
  select * into v_r3, v_job, v_tok from pg_temp.mw_run(v_t, v_c3, v_tag || '_cm3', v_w1, v_acc);
  v_m3 := pg_temp.mw_sending(v_r3, v_job, v_tok);
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r3;
  begin
    perform manywolf.apply_send_outcome(v_m3, v_r3, 'msg1', jsonb_build_object('kind', 'sent', 'mid', v_tag || '_mid3',
      'via_private_reply', true, 'step_status', 'entered', 'next_node_id', 'msg1', 'run_status', 'waiting_input',
      'waiting_until', 'nao-e-data'), v_job, v_tok);
    raise exception 'FALHOU 5: aceitou data inválida';
  exception when invalid_datetime_format then null;
  end;
  if (select m.status || ':' || coalesce(m.provider_message_id, '-') from manywolf.messages m where m.id = v_m3) is distinct from 'sending:-'
     or (select r.status || ':' || r.current_node_id || ':' || (r.private_reply_sent_at is null) from manywolf.flow_runs r where r.id = v_r3)
       is distinct from 'running:msg1:true'
     or (select ic.private_reply_sent_at from manywolf.ig_comments ic where ic.comment_id = v_tag || '_cm3') is not null
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r3) is distinct from v_n::bigint then
    raise exception 'FALHOU 5: aplicou parte';
  end if;

  -- 6. kind inválido e final com status não terminal: recusados antes de qualquer lock
  begin
    perform manywolf.apply_send_outcome(v_m3, v_r3, 'msg1', '{"kind": "outro"}'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 6: kind inválido';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.apply_send_outcome(v_m3, v_r3, 'msg1', '{"kind": "final", "run_status": "completed"}'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 6: final completed';
  exception when sqlstate '22023' then null;
  end;

  -- 7. uma versão da função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'apply_send_outcome';
  if v_n is distinct from 1 then raise exception 'FALHOU 7: % versões', v_n; end if;

  -- 8. authenticated não executa
  set local role authenticated;
  begin
    perform manywolf.apply_send_outcome(v_m3, v_r3, 'msg1', '{"kind": "retry"}'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 8: apply_send_outcome';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: sent, repetição sem efeito, retry com pausa sem encurtar, final completo, erro no meio sem aplicar, validação, versões e permissões passaram (rollback proposital)';
end
$$;
