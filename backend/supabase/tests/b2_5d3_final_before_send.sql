do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_acc uuid;
  v_c1 uuid;
  v_c2 uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r1 uuid;
  v_r2 uuid;
  v_m1 uuid;
  v_m2 uuid;
  v_final jsonb;
  v_res jsonb;
  v_n bigint;
  v_job bigint;
  v_tok uuid;
  v_job2 bigint;
  v_tok2 uuid;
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

  -- run parado em msg1 com a mensagem em pending (sem claim)
  v_r1 := (manywolf.start_flow_run(v_t, v_c1, v_tag || '_cm1')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r1) j;
  perform manywolf.acquire_run(v_r1, v_job, v_tok);
  perform manywolf.advance_run(v_r1, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok);
  v_m1 := (manywolf.create_outbound_message(v_r1, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok)->>'message_id')::uuid;
  v_r2 := (manywolf.start_flow_run(v_t, v_c2, v_tag || '_cm2')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job2, v_tok2 from pg_temp.mw_job(v_r2) j;
  perform manywolf.acquire_run(v_r2, v_job2, v_tok2);
  perform manywolf.advance_run(v_r2, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job2, v_tok2);
  v_m2 := (manywolf.create_outbound_message(v_r2, 'msg1', 'Olá', '[]'::jsonb, v_job2, v_tok2)->>'message_id')::uuid;

  v_final := jsonb_build_object('kind', 'final', 'category', 'window_closed', 'run_status', 'ended_window_closed',
    'last_error', 'A janela de 24 horas fechou.', 'error_code', 'window_closed', 'reconnect', false,
    'unreachable', false, 'notify_kind', null, 'slot_window_start', null);

  -- 1. sem before_send continua exigindo sending: pending dá applied false e nada muda
  v_res := manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', v_final, v_job, v_tok);
  if v_res is distinct from '{"applied": false, "job_action": "done"}'::jsonb
     or (select m.status from manywolf.messages m where m.id = v_m1) is distinct from 'pending'
     or (select r.status from manywolf.flow_runs r where r.id = v_r1) is distinct from 'running' then
    raise exception 'FALHOU 1: %', v_res;
  end if;

  -- 2. before_send a partir de pending: mensagem failed e run terminal na mesma chamada
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r1;
  v_res := manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', v_final || '{"before_send": true}'::jsonb, v_job, v_tok);
  if v_res is distinct from '{"applied": true, "job_action": "done"}'::jsonb then raise exception 'FALHOU 2: %', v_res; end if;
  if (select m.status || ':' || m.error_code || ':' || m.error_message from manywolf.messages m where m.id = v_m1)
       is distinct from 'failed:window_closed:A janela de 24 horas fechou.'
     or (select r.status || ':' || r.last_error || ':' || r.current_node_id || ':' || (r.finished_at is not null)
         from manywolf.flow_runs r where r.id = v_r1) is distinct from 'ended_window_closed:A janela de 24 horas fechou.:msg1:true'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1 and s.node_id = 'msg1' and s.status = 'failed') is distinct from 1::bigint
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1) is distinct from v_n + 1 then
    raise exception 'FALHOU 2: estado depois do final antes do envio';
  end if;

  -- 3. repetição: applied false sem mudar nada
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r1;
  v_res := manywolf.apply_send_outcome(v_m1, v_r1, 'msg1',
    v_final || '{"before_send": true, "last_error": "outro", "error_code": "outro"}'::jsonb, v_job, v_tok);
  if v_res is distinct from '{"applied": false, "job_action": "done"}'::jsonb
     or (select m.error_code from manywolf.messages m where m.id = v_m1) is distinct from 'window_closed'
     or (select r.last_error from manywolf.flow_runs r where r.id = v_r1) is distinct from 'A janela de 24 horas fechou.'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1) is distinct from v_n then
    raise exception 'FALHOU 3: %', v_res;
  end if;

  -- 4. before_send com a mensagem em sending: applied false e nada muda
  perform manywolf.claim_outbound_send(v_m2, v_job2, v_tok2);
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', v_final || '{"before_send": true}'::jsonb, v_job2, v_tok2);
  if v_res is distinct from '{"applied": false, "job_action": "done"}'::jsonb
     or (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'sending'
     or (select r.status from manywolf.flow_runs r where r.id = v_r2) is distinct from 'running' then
    raise exception 'FALHOU 4: %', v_res;
  end if;
  -- e o final sem before_send a partir de sending segue aplicando
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', v_final, v_job2, v_tok2);
  if v_res->>'applied' is distinct from 'true'
     or (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'failed' then
    raise exception 'FALHOU 4 sem before_send: %', v_res;
  end if;

  -- 5. uma versão da função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'apply_send_outcome';
  if v_n is distinct from 1 then raise exception 'FALHOU 5: % versões', v_n; end if;

  -- 6. authenticated não executa
  set local role authenticated;
  begin
    perform manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', v_final || '{"before_send": true}'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 6: apply_send_outcome';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: sem before_send exige sending, final antes do envio a partir de pending, repetição sem efeito, before_send com sending recusado, versões e permissões passaram (rollback proposital)';
end
$$;
