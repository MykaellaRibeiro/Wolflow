do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_ig2 text;
  v_w1 uuid;
  v_acc uuid;
  v_c1 uuid;
  v_c2 uuid;
  v_c3 uuid;
  v_c4 uuid;
  v_c5 uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r1 uuid;
  v_r3 uuid;
  v_r4 uuid;
  v_r5 uuid;
  v_ev1 bigint;
  v_ev bigint;
  v_r jsonb;
  v_ctx jsonb;
  v_n int;
  v_none jsonb := jsonb_build_object('run_id', null, 'enqueued', false);
  v_iso text := 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"';
  v_job bigint;
  v_tok uuid;
begin
  v_ig := v_tag || '_ig';
  v_ig2 := v_tag || '_ig2';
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
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig) returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig2);
  v_c1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c1', 'c1');
  v_c2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c2', 'c2');
  v_c3 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c3', 'c3');
  v_c4 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c4', 'c4');
  v_c5 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c5', 'c5');

  -- fluxo ativo com gatilho de DM na 1ª conta; o SQL não lê o grafo além do gatilho
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_dm_keyword'))),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_dm_keyword', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  -- run do contato parado numa espera, pelo job dono dele
  create function pg_temp.mw_run(p_t uuid, p_c uuid, p_src text, p_node text, p_status text,
    p_next_run_at timestamptz, p_waiting_until timestamptz) returns uuid
  language plpgsql as $f$
  declare v_run uuid; v_job bigint; v_tok uuid;
  begin
    v_run := (manywolf.start_flow_run(p_t, p_c, p_src)->>'run_id')::uuid;
    select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_run) j;
    if v_run is null or not manywolf.acquire_run(v_run, v_job, v_tok) or not manywolf.advance_run(v_run, 'gatilho', 'completed', p_node, p_status, p_next_run_at,
      p_waiting_until, null, v_job, v_tok) then
      raise exception 'FALHOU preparo: run de %', p_src;
    end if;
    return v_run;
  end $f$;

  -- mensagem ou postback do contato para a conta, gravado pelo ingest; devolve o id do evento
  create function pg_temp.mw_dm(p_entry text, p_sender text, p_kind text, p_body jsonb) returns bigint
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', p_kind || ':' || p_entry || ':' || (p_body->>'mid'), jsonb_build_object('entry_id', p_entry,
      'entry_time', (extract(epoch from now()) * 1000)::bigint, 'event', jsonb_build_object(
        'sender', jsonb_build_object('id', p_sender), 'recipient', jsonb_build_object('id', p_entry),
        'timestamp', (extract(epoch from now()) * 1000)::bigint, p_kind, p_body)))
    returning id into v_id;
    if manywolf.ingest_ig_event(v_id)->>'result' is distinct from 'processed' then
      raise exception 'FALHOU preparo: ingest de %', p_body->>'mid';
    end if;
    return v_id;
  end $f$;

  -- 1. postback de contato em waiting_input: 1 job na 1ª chamada, nenhum na 2ª, com o input exato
  v_r1 := pg_temp.mw_run(v_t, v_c1, v_tag || '_src1', 'botoes', 'waiting_input', null, now() + interval '1 day');
  v_ev1 := pg_temp.mw_dm(v_ig, v_tag || '_c1', 'postback',
    jsonb_build_object('mid', v_tag || '_mid1', 'title', 'Quero', 'payload', 'b1'));
  v_r := manywolf.enqueue_flow_resume(v_ev1);
  if v_r is distinct from jsonb_build_object('run_id', v_r1, 'enqueued', true) then raise exception 'FALHOU 1: %', v_r; end if;
  v_r := manywolf.enqueue_flow_resume(v_ev1);
  if v_r is distinct from jsonb_build_object('run_id', v_r1, 'enqueued', false) then raise exception 'FALHOU 1 2ª: %', v_r; end if;
  select count(*) into v_n from manywolf.jobs j where j.dedupe_key = 'run_flow:' || v_r1 || ':resume:' || v_tag || '_mid1';
  if v_n is distinct from 1 then raise exception 'FALHOU 1: % jobs', v_n; end if;
  select jsonb_build_object('workspace_id', j.workspace_id, 'kind', j.kind, 'status', j.status, 'payload', j.payload) into v_r
  from manywolf.jobs j where j.dedupe_key = 'run_flow:' || v_r1 || ':resume:' || v_tag || '_mid1';
  if v_r is distinct from jsonb_build_object('workspace_id', v_w1, 'kind', 'run_flow', 'status', 'pending',
     'payload', jsonb_build_object('run_id', v_r1, 'input', jsonb_build_object(
       'type', 'postback', 'payload', 'b1', 'is_echo', false, 'node_id', 'botoes'))) then
    raise exception 'FALHOU 1 job: %', v_r;
  end if;

  -- 2. quick reply e texto: type e payload certos
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c1', 'message',
    jsonb_build_object('mid', v_tag || '_mid2', 'text', 'Sim', 'quick_reply', jsonb_build_object('payload', 'q1')));
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from jsonb_build_object('run_id', v_r1, 'enqueued', true) then raise exception 'FALHOU 2 quick reply: %', v_r; end if;
  select j.payload->'input' into v_r from manywolf.jobs j where j.dedupe_key = 'run_flow:' || v_r1 || ':resume:' || v_tag || '_mid2';
  if v_r is distinct from jsonb_build_object('type', 'quick_reply', 'payload', 'q1', 'is_echo', false, 'node_id', 'botoes') then
    raise exception 'FALHOU 2 input da quick reply: %', v_r;
  end if;
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c1', 'message', jsonb_build_object('mid', v_tag || '_mid3', 'text', 'oi'));
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from jsonb_build_object('run_id', v_r1, 'enqueued', true) then raise exception 'FALHOU 2 texto: %', v_r; end if;
  select j.payload->'input' into v_r from manywolf.jobs j where j.dedupe_key = 'run_flow:' || v_r1 || ':resume:' || v_tag || '_mid3';
  if v_r is distinct from jsonb_build_object('type', 'text', 'payload', null, 'is_echo', false, 'node_id', 'botoes') then
    raise exception 'FALHOU 2 input do texto: %', v_r;
  end if;

  -- 3. contato sem run, e o contato com run esperando na 1ª conta falando com a 2ª: sem job
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c2', 'message', jsonb_build_object('mid', v_tag || '_mid4', 'text', 'oi'));
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from v_none then raise exception 'FALHOU 3 sem run: %', v_r; end if;
  v_ev := pg_temp.mw_dm(v_ig2, v_tag || '_c1', 'message', jsonb_build_object('mid', v_tag || '_mid5', 'text', 'oi'));
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from v_none then raise exception 'FALHOU 3 outra conta: %', v_r; end if;
  select count(*) into v_n from manywolf.jobs j where split_part(j.dedupe_key, ':', 4) in (v_tag || '_mid4', v_tag || '_mid5');
  if v_n is distinct from 0 then raise exception 'FALHOU 3: % jobs', v_n; end if;

  -- 4. o run anda e o mesmo evento chega de novo: devolve o mesmo run, sem job; mensagem nova sem espera: sem job
  select j.id, j.claim_token into v_job, v_tok from manywolf.jobs j where j.dedupe_key = 'mwteste_dono:' || v_r1;
  if not manywolf.advance_run(v_r1, 'botoes', 'completed', null, 'completed', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 4: o run não andou';
  end if;
  v_r := manywolf.enqueue_flow_resume(v_ev1);
  if v_r is distinct from jsonb_build_object('run_id', v_r1, 'enqueued', false) then raise exception 'FALHOU 4 reprocessado: %', v_r; end if;
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c1', 'message', jsonb_build_object('mid', v_tag || '_mid6', 'text', 'oi'));
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from v_none then raise exception 'FALHOU 4 sem espera: %', v_r; end if;
  select count(*) into v_n from manywolf.jobs j
  where j.payload->>'run_id' = v_r1::text and j.dedupe_key not like 'mwteste_dono:%';
  if v_n is distinct from 3 then raise exception 'FALHOU 4: % jobs do run', v_n; end if;

  -- 5. varredura duas vezes: 1 job de timeout e 1 de delay_done com o vencimento na chave; nada para prazo futuro
  v_r3 := pg_temp.mw_run(v_t, v_c3, v_tag || '_src3', 'espera', 'waiting_input', null, now() - interval '1 minute');
  v_r4 := pg_temp.mw_run(v_t, v_c4, v_tag || '_src4', 'atraso', 'waiting_delay', now() - interval '1 minute', null);
  v_r5 := pg_temp.mw_run(v_t, v_c5, v_tag || '_src5', 'espera', 'waiting_input', null, now() + interval '1 hour');
  v_n := manywolf.sweep_due_flow_runs();
  if v_n < 2 then raise exception 'FALHOU 5: % jobs na 1ª varredura', v_n; end if;
  select j.payload into v_r from manywolf.jobs j
  where j.dedupe_key = 'run_flow:' || v_r3 || ':timeout:' || to_char((now() - interval '1 minute') at time zone 'UTC', v_iso);
  if v_r is distinct from jsonb_build_object('run_id', v_r3, 'input', jsonb_build_object('type', 'timeout', 'node_id', 'espera')) then
    raise exception 'FALHOU 5 timeout: %', v_r;
  end if;
  select j.payload into v_r from manywolf.jobs j
  where j.dedupe_key = 'run_flow:' || v_r4 || ':delay_done:' || to_char((now() - interval '1 minute') at time zone 'UTC', v_iso);
  if v_r is distinct from jsonb_build_object('run_id', v_r4, 'input', jsonb_build_object('type', 'delay_done', 'node_id', 'atraso')) then
    raise exception 'FALHOU 5 delay: %', v_r;
  end if;
  v_n := manywolf.sweep_due_flow_runs();
  if v_n is distinct from 0 then raise exception 'FALHOU 5: % jobs na 2ª varredura', v_n; end if;
  select count(*) into v_n from manywolf.jobs j
  where j.payload->>'run_id' in (v_r3::text, v_r4::text, v_r5::text) and j.dedupe_key not like 'mwteste_dono:%';
  if v_n is distinct from 2 then raise exception 'FALHOU 5: % jobs dos runs', v_n; end if;

  -- 6. backfill: nenhum run em waiting_input sem waiting_until
  select count(*) into v_n from manywolf.flow_runs r where r.status = 'waiting_input' and r.waiting_until is null;
  if v_n is distinct from 0 then raise exception 'FALHOU 6: % runs em waiting_input sem waiting_until', v_n; end if;

  -- 7. contexto: flow_active true com o fluxo ativo, false pausado e false arquivado; campos do B2.5c seguem
  v_ctx := manywolf.get_run_context(v_r5);
  if v_ctx->'flow_active' is distinct from 'true'::jsonb or v_ctx->>'current_node_id' is distinct from 'espera'
     or not (v_ctx ? 'commented_at') or not (v_ctx ? 'sends_paused_until') then
    raise exception 'FALHOU 7 ativo: %', v_ctx;
  end if;
  update manywolf.flows set status = 'paused' where id = v_f;
  if manywolf.get_run_context(v_r5)->'flow_active' is distinct from 'false'::jsonb then raise exception 'FALHOU 7 pausado'; end if;
  update manywolf.flows set status = 'active', archived_at = now() where id = v_f;
  if manywolf.get_run_context(v_r5)->'flow_active' is distinct from 'false'::jsonb then raise exception 'FALHOU 7 arquivado'; end if;

  -- 8. uma versão de cada função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('enqueue_flow_resume', 'sweep_due_flow_runs', 'get_run_context');
  if v_n is distinct from 3 then raise exception 'FALHOU 8: % versões', v_n; end if;

  -- 9. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.enqueue_flow_resume(0);
    raise exception 'FALHOU 9: enqueue_flow_resume';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.sweep_due_flow_runs();
    raise exception 'FALHOU 9: sweep_due_flow_runs';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.get_run_context(v_r5);
    raise exception 'FALHOU 9: get_run_context';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: retomada sem duplicar, quick reply e texto, sem run e outra conta, evento reprocessado, vencimento de wait_reply e delay sem duplicar, backfill, fluxo desligado no contexto, versões e permissões passaram (rollback proposital)';
end
$$;
