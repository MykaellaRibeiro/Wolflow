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
  v_res jsonb;
  v_n int;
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

  -- run parado em msg1 com a mensagem em sending; devolve o run, a mensagem e o job dono do run
  create function pg_temp.mw_sending(p_t uuid, p_c uuid, p_src text,
    out o_run uuid, out o_msg uuid, out o_job bigint, out o_tok uuid)
  language plpgsql as $f$
  begin
    o_run := (manywolf.start_flow_run(p_t, p_c, p_src)->>'run_id')::uuid;
    select j.id, j.claim_token into o_job, o_tok from pg_temp.mw_job(o_run) j;
    perform manywolf.acquire_run(o_run, o_job, o_tok);
    perform manywolf.advance_run(o_run, 'gatilho', 'completed', 'msg1', 'running', null, null, null, o_job, o_tok);
    o_msg := (manywolf.create_outbound_message(o_run, 'msg1', 'Olá', '[]'::jsonb, o_job, o_tok)->>'message_id')::uuid;
    perform manywolf.claim_outbound_send(o_msg, o_job, o_tok);
  end $f$;

  select * into v_r1, v_m1, v_job, v_tok from pg_temp.mw_sending(v_t, v_c1, v_tag || '_cm1');
  select * into v_r2, v_m2, v_job2, v_tok2 from pg_temp.mw_sending(v_t, v_c2, v_tag || '_cm2');

  -- 1. retry com pausa: notify_body do payload é ignorado, o texto é o fixo do kind
  v_res := manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', jsonb_build_object('kind', 'retry',
    'pause_until', now() + interval '1 hour', 'notify_body', 'texto do payload'), v_job, v_tok);
  if v_res->>'job_action' is distinct from 'reschedule' then raise exception 'FALHOU 1: %', v_res; end if;
  if (select n.body from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_account_paused')
     is distinct from 'O Instagram bloqueou os envios da conta temporariamente. Os envios voltam quando a pausa terminar.' then
    raise exception 'FALHOU 1: texto do aviso de pausa';
  end if;

  -- 2. notify_kind desconhecido: recusado e nada aplicado
  begin
    perform manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', jsonb_build_object('kind', 'final',
      'run_status', 'failed', 'last_error', 'x', 'error_code', '10', 'notify_kind', 'kind_inventado'), v_job2, v_tok2);
    raise exception 'FALHOU 2: aceitou kind desconhecido';
  exception when sqlstate '22023' then null;
  end;
  if (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'sending'
     or (select r.status from manywolf.flow_runs r where r.id = v_r2) is distinct from 'running'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'kind_inventado') then
    raise exception 'FALHOU 2: aplicou parte';
  end if;

  -- 3. final: o aviso usa o texto fixo do kind, não o last_error
  v_res := manywolf.apply_send_outcome(v_m2, v_r2, 'msg1', jsonb_build_object('kind', 'final',
    'run_status', 'failed', 'last_error', 'texto do run', 'error_code', '10', 'notify_kind', 'ig_permission_error'), v_job2, v_tok2);
  if v_res->>'applied' is distinct from 'true' then raise exception 'FALHOU 3: %', v_res; end if;
  if (select n.body from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_permission_error')
     is distinct from 'O Instagram recusou o envio por falta de permissão. Reconecte a conta; se continuar, fale com o suporte.'
     or (select r.last_error from manywolf.flow_runs r where r.id = v_r2) is distinct from 'texto do run' then
    raise exception 'FALHOU 3: texto do aviso ou last_error';
  end if;

  -- 4. textos dos três kinds e null para os outros
  if manywolf.notification_text('ig_account_needs_reconnect') is distinct from 'A conexão com o Instagram expirou. Reconecte a conta.'
     or manywolf.notification_text('outro') is not null or manywolf.notification_text(null) is not null then
    raise exception 'FALHOU 4: notification_text';
  end if;

  -- 5. uma versão de cada função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('apply_send_outcome', 'notification_text');
  if v_n is distinct from 2 then raise exception 'FALHOU 5: % versões', v_n; end if;

  -- 6. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.notification_text('ig_account_paused');
    raise exception 'FALHOU 6: notification_text';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.apply_send_outcome(v_m1, v_r1, 'msg1', '{"kind": "retry"}'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 6: apply_send_outcome';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: texto fixo na pausa, kind desconhecido recusado sem aplicar, texto fixo no final, notification_text, versões e permissões passaram (rollback proposital)';
end
$$;
