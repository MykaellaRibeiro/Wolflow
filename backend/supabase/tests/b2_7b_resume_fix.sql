do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_w1 uuid;
  v_acc uuid;
  v_c1 uuid;
  v_c2 uuid;
  v_c uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r1 uuid;
  v_r2 uuid;
  v_ev bigint;
  v_r jsonb;
  v_n int;
  v_vencidos uuid[] := '{}';
  v_lotes int[] := '{}';
  v_espera int;
  v_espera_ok int;
  v_vencido int;
  v_vencido_ok int;
  v_none jsonb := jsonb_build_object('run_id', null, 'enqueued', false);
  v_iso text := 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"';
  -- deploy do mw-job-worker v16 (B2.7): antes dele, espera de botões nascia sem waiting_until
  v_deploy timestamptz := '2026-09-28 19:21:51.178+00';
begin
  v_ig := v_tag || '_ig';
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
  v_c1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c1', 'c1');
  v_c2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c2', 'c2');

  -- fluxo ativo com gatilho de DM; o SQL não lê o grafo além do gatilho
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

  -- run do contato parado numa espera, com o passo entered do nó como o engine grava, pelo job dono dele
  create function pg_temp.mw_run(p_t uuid, p_c uuid, p_src text, p_node text, p_status text,
    p_next_run_at timestamptz, p_waiting_until timestamptz) returns uuid
  language plpgsql as $f$
  declare v_run uuid; v_job bigint; v_tok uuid;
  begin
    v_run := (manywolf.start_flow_run(p_t, p_c, p_src)->>'run_id')::uuid;
    select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_run) j;
    if v_run is null
       or not manywolf.acquire_run(v_run, v_job, v_tok)
       or not manywolf.advance_run(v_run, 'gatilho', 'completed', p_node, 'running', null, null, null, v_job, v_tok)
       or not manywolf.advance_run(v_run, p_node, 'entered', p_node, p_status, p_next_run_at, p_waiting_until, null, v_job, v_tok) then
      raise exception 'FALHOU preparo: run de %', p_src;
    end if;
    return v_run;
  end $f$;

  -- mensagem do contato para a conta com o horário da Meta pedido, gravada pelo ingest; devolve o id do evento
  create function pg_temp.mw_dm(p_entry text, p_sender text, p_body jsonb, p_at timestamptz) returns bigint
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', 'message:' || p_entry || ':' || (p_body->>'mid'), jsonb_build_object('entry_id', p_entry,
      'entry_time', (extract(epoch from p_at) * 1000)::bigint, 'event', jsonb_build_object(
        'sender', jsonb_build_object('id', p_sender), 'recipient', jsonb_build_object('id', p_entry),
        'timestamp', (extract(epoch from p_at) * 1000)::bigint, 'message', p_body)))
    returning id into v_id;
    if manywolf.ingest_ig_event(v_id)->>'result' is distinct from 'processed' then
      raise exception 'FALHOU preparo: ingest de %', p_body->>'mid';
    end if;
    return v_id;
  end $f$;

  -- 1. a DM que iniciou o run, reprocessada com ele em waiting_input: sem job. Horário da Meta à frente do
  --    entered, para só a regra do source_ref barrar; outra DM depois da espera retoma
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c1', jsonb_build_object('mid', v_tag || '_inicio', 'text', 'quero'),
    now() + interval '1 minute');
  v_r1 := pg_temp.mw_run(v_t, v_c1, v_tag || '_inicio', 'botoes', 'waiting_input', null, now() + interval '1 day');
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from v_none then raise exception 'FALHOU 1: %', v_r; end if;
  select count(*) into v_n from manywolf.jobs j where j.dedupe_key = 'run_flow:' || v_r1 || ':resume:' || v_tag || '_inicio';
  if v_n is distinct from 0 then raise exception 'FALHOU 1: % jobs', v_n; end if;
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c1', jsonb_build_object('mid', v_tag || '_depois1', 'text', 'oi'),
    now() + interval '2 minutes');
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from jsonb_build_object('run_id', v_r1, 'enqueued', true) then raise exception 'FALHOU 1 outra DM: %', v_r; end if;

  -- 2. mensagem enviada antes de o run entrar na espera atual: sem job; a enviada depois retoma
  v_r2 := pg_temp.mw_run(v_t, v_c2, v_tag || '_src2', 'espera', 'waiting_input', null, now() + interval '1 day');
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c2', jsonb_build_object('mid', v_tag || '_antes', 'text', 'oi'),
    now() - interval '1 minute');
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from v_none then raise exception 'FALHOU 2: %', v_r; end if;
  select count(*) into v_n from manywolf.jobs j where j.dedupe_key = 'run_flow:' || v_r2 || ':resume:' || v_tag || '_antes';
  if v_n is distinct from 0 then raise exception 'FALHOU 2: % jobs', v_n; end if;
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_c2', jsonb_build_object('mid', v_tag || '_depois2', 'text', 'oi'),
    now() + interval '1 minute');
  v_r := manywolf.enqueue_flow_resume(v_ev);
  if v_r is distinct from jsonb_build_object('run_id', v_r2, 'enqueued', true) then raise exception 'FALHOU 2 depois: %', v_r; end if;

  -- 3. varredura em lote com 5 vencidos e p_limit 2: 2, 2, 1 e depois 0, o mais antigo primeiro e sem duplicar.
  --    Vencidos reais do banco ganham job antes, nesta transação (rollback no fim), para a conta ficar só com os 5
  perform manywolf.sweep_due_flow_runs(100000);
  for i in 1..5 loop
    v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_v' || i, 'v' || i);
    v_vencidos := v_vencidos || pg_temp.mw_run(v_t, v_c, v_tag || '_srcv' || i, 'espera', 'waiting_input', null,
      now() - make_interval(mins => 10 - i));
  end loop;
  for i in 1..4 loop
    v_lotes := v_lotes || manywolf.sweep_due_flow_runs(2);
    if i = 1 then
      select count(*) into v_n from manywolf.jobs j
      where j.payload->>'run_id' = any (v_vencidos[1:2]::text[]) and j.dedupe_key not like 'mwteste_dono:%';
      if v_n is distinct from 2 then raise exception 'FALHOU 3: o 1º lote não pegou os 2 mais antigos (%)', v_n; end if;
    end if;
  end loop;
  if v_lotes is distinct from array[2, 2, 1, 0] then raise exception 'FALHOU 3: lotes %', v_lotes; end if;
  select count(*) into v_n from manywolf.jobs j
  where j.payload->>'run_id' = any (v_vencidos::text[]) and j.dedupe_key not like 'mwteste_dono:%';
  if v_n is distinct from 5 then raise exception 'FALHOU 3: % jobs para 5 vencidos', v_n; end if;

  -- 4. conferência do backfill com dados reais: runs cuja espera em nó de botões começou antes do deploy.
  --    Os que ainda esperam têm waiting_until = updated_at + 24 h (o update só mexeu no waiting_until); os que
  --    já venceram têm o job de timeout com o vencimento = entrada na espera + 24 h (entrada = updated_at dela)
  select count(*), count(*) filter (where r.waiting_until = r.updated_at + interval '24 hours')
    into v_espera, v_espera_ok
  from manywolf.flow_runs r
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  where r.status = 'waiting_input'
    and exists (select 1 from jsonb_array_elements(v.graph->'nodes') n
                where n->>'id' = r.current_node_id and n->>'type' = 'send_message')
    and (select max(s.created_at) from manywolf.flow_run_steps s
         where s.run_id = r.id and s.workspace_id = r.workspace_id and s.node_id = r.current_node_id
           and s.status = 'entered') < v_deploy;
  select count(*), count(*) filter (where j.dedupe_key = 'run_flow:' || r.id || ':timeout:'
      || to_char((e.entered_at + interval '24 hours') at time zone 'UTC', v_iso))
    into v_vencido, v_vencido_ok
  from manywolf.jobs j
  join manywolf.flow_runs r on r.id::text = j.payload->>'run_id' and r.workspace_id = j.workspace_id
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  cross join lateral (
    select max(s.created_at) as entered_at
    from manywolf.flow_run_steps s
    where s.run_id = r.id and s.workspace_id = r.workspace_id and s.node_id = j.payload->'input'->>'node_id'
      and s.status = 'entered'
  ) e
  where j.kind = 'run_flow' and j.payload->'input'->>'type' = 'timeout' and e.entered_at < v_deploy
    and exists (select 1 from jsonb_array_elements(v.graph->'nodes') n
                where n->>'id' = j.payload->'input'->>'node_id' and n->>'type' = 'send_message');
  if v_espera_ok is distinct from v_espera or v_vencido_ok is distinct from v_vencido or v_espera + v_vencido = 0 then
    raise exception 'FALHOU 4: esperando %/% e vencidos %/% com o prazo do backfill', v_espera_ok, v_espera, v_vencido_ok, v_vencido;
  end if;

  -- 5. uma versão de cada função, a varredura com o limite
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('enqueue_flow_resume', 'sweep_due_flow_runs');
  if v_n is distinct from 2 then raise exception 'FALHOU 5: % versões', v_n; end if;
  if (select pg_get_function_identity_arguments(p.oid) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'sweep_due_flow_runs') is distinct from 'p_limit integer' then
    raise exception 'FALHOU 5: assinatura da varredura';
  end if;

  -- 6. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.enqueue_flow_resume(0);
    raise exception 'FALHOU 6: enqueue_flow_resume';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.sweep_due_flow_runs(1);
    raise exception 'FALHOU 6: sweep_due_flow_runs';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: DM de início ignorada, mensagem de antes da espera ignorada, varredura em lotes 2, 2, 1 e 0 sem duplicar, backfill (% runs esperando e % já vencidos com o prazo de updated_at + 24 h), versões e permissões passaram (rollback proposital)', v_espera, v_vencido;
end
$$;
