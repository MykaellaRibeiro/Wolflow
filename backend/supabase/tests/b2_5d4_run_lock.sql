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

  -- dois runs em msg1 com a mensagem pending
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

  -- 1. run running: claim e release seguem como antes
  if not manywolf.claim_outbound_send(v_m1, v_job, v_tok) then raise exception 'FALHOU 1: claim com run running'; end if;
  if not manywolf.release_outbound_send(v_m1) then raise exception 'FALHOU 1: release com run running'; end if;

  -- 2. run fora de running: claim false e a mensagem continua pending
  if not manywolf.advance_run(v_r1, 'msg1', 'entered', 'msg1', 'waiting_input', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 2: não pôs em waiting_input';
  end if;
  if manywolf.claim_outbound_send(v_m1, v_job, v_tok) then raise exception 'FALHOU 2: claim com run waiting_input'; end if;
  if (select m.status from manywolf.messages m where m.id = v_m1) is distinct from 'pending' then
    raise exception 'FALHOU 2: status mudou';
  end if;

  -- 3. run fora de running: release false e a mensagem continua sending
  if not manywolf.claim_outbound_send(v_m2, v_job2, v_tok2) then raise exception 'FALHOU 3: claim com run running'; end if;
  if not manywolf.advance_run(v_r2, 'msg1', 'failed', 'msg1', 'failed', null, null, 'x', v_job2, v_tok2) then
    raise exception 'FALHOU 3: não terminou o run';
  end if;
  if manywolf.release_outbound_send(v_m2) then raise exception 'FALHOU 3: release com run failed'; end if;
  if (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'sending' then
    raise exception 'FALHOU 3: status mudou';
  end if;

  -- 4. mark_private_reply_sent segue gravando com o lock explícito
  perform manywolf.mark_private_reply_sent(v_r1, v_job, v_tok);
  if (select r.private_reply_sent_at from manywolf.flow_runs r where r.id = v_r1) is null then
    raise exception 'FALHOU 4: mark_private_reply_sent';
  end if;

  -- 5. uma versão de cada função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('claim_outbound_send', 'release_outbound_send', 'mark_private_reply_sent');
  if v_n is distinct from 3 then raise exception 'FALHOU 5: % versões', v_n; end if;

  -- 6. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.claim_outbound_send(v_m1, v_job, v_tok);
    raise exception 'FALHOU 6: claim_outbound_send';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.release_outbound_send(v_m1);
    raise exception 'FALHOU 6: release_outbound_send';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_private_reply_sent(v_r1, v_job, v_tok);
    raise exception 'FALHOU 6: mark_private_reply_sent';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: claim e release com run running, claim e release com run fora de running recusados, private reply, versões e permissões passaram (rollback proposital)';
end
$$;
