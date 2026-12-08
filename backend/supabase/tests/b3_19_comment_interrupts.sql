-- Comentário novo encerra fluxo em espera (B3.19): gatilho de comentário com o contato em waiting_input ou
-- waiting_delay de outro fluxo interrompe o run antigo (interrupted, motivo, interrupted_by_run_id, passo skipped,
-- mensagem e resposta pública pending canceladas, sem espera) e começa o novo na mesma chamada; repetir devolve o mesmo
-- run sem interromper de novo. Running: contact_busy. DM com waiting_input: retomada e contact_busy, sem interromper.
-- Conversa pausada: skipped_paused. Mesmo fluxo e fluxo do interrompido: already_served. KPIs e flows_overview sem
-- contar o interrompido como concluído; pasta por fluxo (B3.18) com ele. Corrida nas duas ordens: interrompido antes,
-- o dono antigo não avança, não cria nem envia mensagem; retomado antes (running), o comentário dá contact_busy.
-- Erros, check, FK, coluna legível pelo membro, uma versão e execute só de service_role.
-- O usuário é um que já existe em auth.users (agent em w1).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_user uuid;
  v_w1 uuid;
  v_acc uuid;
  v_fa uuid; v_fb uuid;
  v_ta uuid; v_tb uuid; v_td uuid;
  v_k1 uuid; v_k2 uuid; v_k3 uuid; v_k4 uuid; v_k5 uuid; v_k6 uuid; v_k7 uuid;
  v_a1 uuid; v_a2 uuid; v_a3 uuid; v_a4 uuid; v_a5 uuid; v_a6 uuid; v_a7 uuid;
  v_new uuid;
  v_msg uuid;
  v_conv uuid;
  v_job bigint;
  v_tok uuid;
  v_ev bigint;
  v_r jsonb;
  v_kpis jsonb;
  v_list jsonb;
  v_row text;
  v_n int;
  v_code text;
  v_reason constant text := 'Interrompido: o contato comentou num post de outro fluxo.';
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  v_ig := v_tag || '_ig';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig) returning id into v_acc;

  -- dono de cada run do teste (B2.8c), como no b2_7b_resume_fix.sql
  create function pg_temp.mw_job(p_run uuid) returns manywolf.jobs
  language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), 'mwteste_dono:' || r.id, 'running',
      gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;
  -- fluxo ativo com um gatilho do tipo pedido; devolve o fluxo
  create function pg_temp.mw_flow(p_w uuid, p_acc uuid, p_name text, p_kind text) returns uuid
  language plpgsql as $f$
  declare v_f uuid; v_v uuid;
  begin
    insert into manywolf.flows (workspace_id, name, status) values (p_w, p_name, 'active') returning id into v_f;
    insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
    values (p_w, v_f, 1, jsonb_build_object('schema_version', 1,
      'nodes', jsonb_build_array(
        jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', p_kind))),
      'edges', '[]'::jsonb))
    returning id into v_v;
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
    values (p_w, v_f, v_v, p_kind, p_acc, true);
    update manywolf.flows set active_version_id = v_v where id = v_f;
    return v_f;
  end $f$;
  -- run do contato levado pelo dono até p_node em p_status (running, waiting_input ou waiting_delay), com o passo
  -- entered do nó; com p_pending, uma mensagem pending no nó aviso antes da espera
  create function pg_temp.mw_run(p_t uuid, p_c uuid, p_src text, p_node text, p_status text, p_pending boolean)
  returns uuid
  language plpgsql as $f$
  declare v_run uuid; v_job bigint; v_tok uuid; v_next_run_at timestamptz; v_waiting_until timestamptz;
  begin
    if p_status = 'waiting_delay' then v_next_run_at := now() + interval '1 hour'; end if;
    if p_status = 'waiting_input' then v_waiting_until := now() + interval '1 day'; end if;
    v_run := (manywolf.start_flow_run(p_t, p_c, p_src)->>'run_id')::uuid;
    select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_run) j;
    if v_run is null
       or not manywolf.acquire_run(v_run, v_job, v_tok)
       or not manywolf.advance_run(v_run, 'gatilho', 'completed', p_node, 'running', null, null, null, v_job, v_tok) then
      raise exception 'FALHOU preparo: run de %', p_src;
    end if;
    if p_pending then
      perform manywolf.create_outbound_message(v_run, 'aviso', 'oi', null, v_job, v_tok);
    end if;
    if p_status <> 'running' then
      if not manywolf.advance_run(v_run, p_node, 'entered', p_node, p_status, v_next_run_at, v_waiting_until, null,
           v_job, v_tok) then
        raise exception 'FALHOU preparo: espera de %', p_src;
      end if;
    end if;
    return v_run;
  end $f$;
  -- DM do contato para a conta, gravada pelo ingest, como no b2_7b_resume_fix.sql; devolve o id do evento
  create function pg_temp.mw_dm(p_entry text, p_sender text, p_mid text) returns bigint
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', 'message:' || p_entry || ':' || p_mid, jsonb_build_object('entry_id', p_entry,
      'entry_time', (extract(epoch from now() + interval '1 minute') * 1000)::bigint, 'event', jsonb_build_object(
        'sender', jsonb_build_object('id', p_sender), 'recipient', jsonb_build_object('id', p_entry),
        'timestamp', (extract(epoch from now() + interval '1 minute') * 1000)::bigint,
        'message', jsonb_build_object('mid', p_mid, 'text', 'oi'))))
    returning id into v_id;
    if manywolf.ingest_ig_event(v_id)->>'result' is distinct from 'processed' then
      raise exception 'FALHOU preparo: ingest de %', p_mid;
    end if;
    return v_id;
  end $f$;

  -- FA (comentário, o fluxo com botão), FB (comentário, o novo) e FD (só DM)
  v_fa := pg_temp.mw_flow(v_w1, v_acc, v_tag || ' FA', 'ig_comment');
  v_fb := pg_temp.mw_flow(v_w1, v_acc, v_tag || ' FB', 'ig_comment');
  perform pg_temp.mw_flow(v_w1, v_acc, v_tag || ' FD', 'ig_dm_keyword');
  select t.id into v_ta from manywolf.flow_triggers t where t.flow_id = v_fa;
  select t.id into v_tb from manywolf.flow_triggers t where t.flow_id = v_fb;
  select t.id into v_td from manywolf.flow_triggers t join manywolf.flows f on f.id = t.flow_id
  where f.workspace_id = v_w1 and f.name = v_tag || ' FD';
  v_k1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k1', 'k1');
  v_k2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k2', 'k2');
  v_k3 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k3', 'k3');
  v_k4 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k4', 'k4');
  v_k5 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k5', 'k5');
  v_k6 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k6', 'k6');
  v_k7 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k7', 'k7');

  -- 1. waiting_input + comentário de outro fluxo: antigo interrupted, novo running, na mesma chamada
  v_a1 := pg_temp.mw_run(v_ta, v_k1, v_tag || '_a1', 'botoes', 'waiting_input', true);
  select m.id into v_msg from manywolf.messages m where m.run_id = v_a1;
  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body)
  values (v_w1, v_a1, 'resposta', v_tag || '_a1', 'oi');
  v_r := manywolf.start_flow_run(v_tb, v_k1, v_tag || '_b1');
  v_new := (v_r->>'run_id')::uuid;
  if v_new is null or v_r is distinct from jsonb_build_object('run_id', v_new, 'created', true, 'reason', null,
       'interrupted_run_id', v_a1) then
    raise exception 'FALHOU 1: retorno %', v_r;
  end if;
  select r.status || ':' || coalesce(r.interrupted_by_run_id::text, '-') || ':' || (r.finished_at is not null) || ':'
         || coalesce(r.next_run_at::text, '-') || ':' || coalesce(r.waiting_until::text, '-') || ':' || r.last_error
    into v_row from manywolf.flow_runs r where r.id = v_a1;
  if v_row is distinct from 'interrupted:' || v_new || ':true:-:-:' || v_reason then
    raise exception 'FALHOU 1: run antigo %', v_row;
  end if;
  if (select r.status || ':' || r.current_node_id from manywolf.flow_runs r where r.id = v_new) is distinct from 'running:gatilho' then
    raise exception 'FALHOU 1: run novo';
  end if;
  select count(*) into v_n from manywolf.flow_run_steps s
  where s.run_id = v_a1 and s.node_id = 'botoes' and s.status = 'skipped' and s.error_message = v_reason;
  if v_n <> 1 then raise exception 'FALHOU 1: % passos skipped', v_n; end if;
  if (select m.status || ':' || m.error_code from manywolf.messages m where m.id = v_msg) is distinct from 'failed:interrupted'
     or (select p.status || ':' || p.error_code from manywolf.public_replies p where p.run_id = v_a1) is distinct from 'failed:interrupted' then
    raise exception 'FALHOU 1: mensagem ou resposta pública do antigo não canceladas';
  end if;
  -- repetir o mesmo comentário: o mesmo run, sem nova interrupção
  v_r := manywolf.start_flow_run(v_tb, v_k1, v_tag || '_b1');
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_a1 and s.status = 'skipped';
  if v_r is distinct from jsonb_build_object('run_id', v_new, 'created', false, 'reason', null) or v_n <> 1 then
    raise exception 'FALHOU 1: repetir deu % com % passos skipped', v_r, v_n;
  end if;
  -- fluxo do interrompido: already_served
  v_r := manywolf.start_flow_run(v_ta, v_k1, v_tag || '_a1b');
  if v_r->>'reason' is distinct from 'already_served' then raise exception 'FALHOU 1: FA de novo deu %', v_r; end if;

  -- 2. waiting_delay + comentário: interrupted, sem espera; a varredura e a DM não pegam o antigo
  v_a2 := pg_temp.mw_run(v_ta, v_k2, v_tag || '_a2', 'espera', 'waiting_delay', false);
  v_r := manywolf.start_flow_run(v_tb, v_k2, v_tag || '_b2');
  if v_r->>'created' is distinct from 'true' or v_r->>'interrupted_run_id' is distinct from v_a2::text
     or (select r.status from manywolf.flow_runs r where r.id = v_a2) is distinct from 'interrupted'
     or (select r.next_run_at from manywolf.flow_runs r where r.id = v_a2) is not null then
    raise exception 'FALHOU 2: %', v_r;
  end if;
  update manywolf.flow_runs set next_run_at = now() - interval '1 minute' where id = v_a2;
  perform manywolf.sweep_due_flow_runs(100000);
  select count(*) into v_n from manywolf.jobs j where j.payload->>'run_id' = v_a2::text and j.dedupe_key not like 'mwteste_dono:%';
  if v_n <> 0 then raise exception 'FALHOU 2: % jobs para o interrompido', v_n; end if;
  update manywolf.flow_runs set next_run_at = null where id = v_a2;
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_k1', v_tag || '_dm1');
  if manywolf.enqueue_flow_resume(v_ev) is distinct from jsonb_build_object('run_id', null, 'enqueued', false) then
    raise exception 'FALHOU 2: DM retomou o interrompido';
  end if;

  -- 3. running + comentário: contact_busy, nada muda
  v_a3 := pg_temp.mw_run(v_ta, v_k3, v_tag || '_a3', 'msg', 'running', false);
  v_r := manywolf.start_flow_run(v_tb, v_k3, v_tag || '_b3');
  if v_r is distinct from jsonb_build_object('run_id', null, 'created', false, 'reason', 'contact_busy')
     or (select r.status from manywolf.flow_runs r where r.id = v_a3) is distinct from 'running' then
    raise exception 'FALHOU 3: %', v_r;
  end if;

  -- 4. DM com waiting_input: retomada do run atual; gatilho de DM dá contact_busy, sem interromper
  v_a4 := pg_temp.mw_run(v_ta, v_k4, v_tag || '_a4', 'botoes', 'waiting_input', false);
  v_ev := pg_temp.mw_dm(v_ig, v_tag || '_k4', v_tag || '_dm4');
  if manywolf.enqueue_flow_resume(v_ev) is distinct from jsonb_build_object('run_id', v_a4, 'enqueued', true) then
    raise exception 'FALHOU 4: retomada';
  end if;
  v_r := manywolf.start_flow_run(v_td, v_k4, v_tag || '_dm4');
  if v_r->>'reason' is distinct from 'contact_busy'
     or (select r.status from manywolf.flow_runs r where r.id = v_a4) is distinct from 'waiting_input' then
    raise exception 'FALHOU 4: %', v_r;
  end if;

  -- 5. conversa pausada: skipped_paused, o antigo segue esperando
  v_a5 := pg_temp.mw_run(v_ta, v_k5, v_tag || '_a5', 'botoes', 'waiting_input', false);
  -- conversa criada antes do update: o update não vê a linha criada no mesmo comando
  v_conv := manywolf.upsert_ig_conversation(v_w1, v_acc, v_k5);
  update manywolf.conversations c set automation_paused = true where c.id = v_conv;
  v_r := manywolf.start_flow_run(v_tb, v_k5, v_tag || '_b5');
  if v_r->>'reason' is distinct from 'paused'
     or (select r.status from manywolf.flow_runs r where r.id = (v_r->>'run_id')::uuid) is distinct from 'skipped_paused'
     or (select r.status from manywolf.flow_runs r where r.id = v_a5) is distinct from 'waiting_input' then
    raise exception 'FALHOU 5: %', v_r;
  end if;

  -- 6. mesmo fluxo em espera: already_served, o antigo segue esperando
  v_a6 := pg_temp.mw_run(v_ta, v_k6, v_tag || '_a6', 'botoes', 'waiting_input', false);
  v_r := manywolf.start_flow_run(v_ta, v_k6, v_tag || '_a6b');
  if v_r->>'reason' is distinct from 'already_served'
     or (select r.status from manywolf.flow_runs r where r.id = v_a6) is distinct from 'waiting_input' then
    raise exception 'FALHOU 6: %', v_r;
  end if;

  -- 7. corrida, interrompido antes: o dono antigo pega o run (fora de running), mas não avança, não cria nem envia
  select j.id, j.claim_token into v_job, v_tok from manywolf.jobs j where j.dedupe_key = 'mwteste_dono:' || v_a1;
  if not manywolf.acquire_run(v_a1, v_job, v_tok) then raise exception 'FALHOU 7: acquire_run do antigo'; end if;
  if manywolf.advance_run(v_a1, 'botoes', 'completed', 'msg2', 'running', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 7: o dono antigo avançou o interrompido';
  end if;
  if manywolf.claim_outbound_send(v_msg, v_job, v_tok) then
    raise exception 'FALHOU 7: o dono antigo pegou o envio da mensagem cancelada';
  end if;
  begin
    perform manywolf.create_outbound_message(v_a1, 'msg2', 'oi', null, v_job, v_tok);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> '22023' or (select r.status from manywolf.flow_runs r where r.id = v_a1) is distinct from 'interrupted' then
    raise exception 'FALHOU 7: mensagem nova no interrompido deu %', v_code;
  end if;
  -- retomado antes: o dono leva o run de waiting_input a running; o comentário depois dá contact_busy
  v_a7 := pg_temp.mw_run(v_ta, v_k7, v_tag || '_a7', 'botoes', 'waiting_input', false);
  select j.id, j.claim_token into v_job, v_tok from manywolf.jobs j where j.dedupe_key = 'mwteste_dono:' || v_a7;
  if not manywolf.advance_run(v_a7, 'botoes', 'completed', 'msg2', 'running', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 7: retomada do a7';
  end if;
  v_r := manywolf.start_flow_run(v_tb, v_k7, v_tag || '_b7');
  if v_r->>'reason' is distinct from 'contact_busy'
     or (select r.status from manywolf.flow_runs r where r.id = v_a7) is distinct from 'running' then
    raise exception 'FALHOU 7: comentário depois da retomada deu %', v_r;
  end if;

  -- 8. KPIs e flows_overview: interrompidos (a1 e a2) iniciados e não concluídos; pasta FA com a conversa de k1
  v_conv := manywolf.upsert_ig_conversation(v_w1, v_acc, v_k1);
  update manywolf.conversations c set last_message_at = now() where c.id = v_conv;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_kpis := manywolf.dashboard_kpis(v_w1, now() - interval '1 hour', now() + interval '1 hour', null, 'UTC');
  v_list := manywolf.conversations_list(v_w1, v_acc, null, v_fa, null, null, null, null);
  select o.runs_7d::text || ':' || o.completed_7d into v_row from manywolf.flows_overview o where o.id = v_fa;
  reset role;
  select count(*) into v_n from manywolf.flow_runs r where r.workspace_id = v_w1 and r.status <> 'skipped_paused';
  if (v_kpis->>'flows_completed')::int <> 0 or (v_kpis->>'flows_started')::int <> v_n
     or (select (t->>'started')::int || ':' || (t->>'completed')
         from jsonb_array_elements(v_kpis->'top_flows') t where t->>'flow_id' = v_fa::text) is distinct from '7:0' then
    raise exception 'FALHOU 8: KPIs %', v_kpis;
  end if;
  if v_row is distinct from '7:0' then raise exception 'FALHOU 8: flows_overview de FA %', v_row; end if;
  if not exists (select 1 from jsonb_array_elements(v_list->'items') x
                 where (x->>'contact_id')::uuid = v_k1) then
    raise exception 'FALHOU 8: conversa de k1 fora da pasta FA';
  end if;

  -- 9. erros: origem vazia 22023, contato de fora P0002, authenticated sem execute 42501
  begin
    perform manywolf.start_flow_run(v_tb, v_k1, ' ');
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> '22023' then raise exception 'FALHOU 9: origem vazia deu %', v_code; end if;
  begin
    perform manywolf.start_flow_run(v_tb, gen_random_uuid(), v_tag || '_x');
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> 'P0002' then raise exception 'FALHOU 9: contato de fora deu %', v_code; end if;
  set local role authenticated;
  begin
    perform manywolf.start_flow_run(v_tb, v_k1, v_tag || '_y');
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  reset role;
  if v_code <> '42501' then raise exception 'FALHOU 9: authenticated deu %', v_code; end if;

  -- 10. check e FK: interrupted_by só em run interrupted e de um run do mesmo workspace
  begin
    update manywolf.flow_runs set interrupted_by_run_id = v_new where id = v_a3;
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> '23514' then raise exception 'FALHOU 10: interrupted_by em run running deu %', v_code; end if;
  begin
    update manywolf.flow_runs set interrupted_by_run_id = gen_random_uuid() where id = v_a1;
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> '23503' then raise exception 'FALHOU 10: interrupted_by sem run deu %', v_code; end if;

  -- 11. uma versão, atributos, execute só de service_role e a coluna nova legível por authenticated
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'start_flow_run';
  if v_n <> 1 or not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'start_flow_run' and p.prosecdef
        and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 11: versões ou atributos (%)', v_n;
  end if;
  select string_agg(r || '=' || has_function_privilege(r, 'manywolf.start_flow_run(uuid, uuid, text)', 'execute'),
           ', ' order by r)
    into v_code
  from unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'anon=false, authenticated=false, service_role=true' then
    raise exception 'FALHOU 11: grants %', v_code;
  end if;
  if not has_column_privilege('authenticated', 'manywolf.flow_runs', 'interrupted_by_run_id', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.flow_runs', 'owner_job_id', 'SELECT')
     or has_table_privilege('authenticated', 'manywolf.flow_runs', 'SELECT') then
    raise exception 'FALHOU 11: select de flow_runs para authenticated';
  end if;

  raise exception 'OK: comentário com waiting_input e com waiting_delay de outro fluxo interrompe o antigo (interrupted, motivo, interrupted_by, passo skipped, mensagem e resposta pública pending canceladas, sem espera, fora da varredura e da retomada por DM) e começa o novo na mesma chamada, repetir devolve o mesmo run, running dá contact_busy, DM com waiting_input retoma e o gatilho de DM dá contact_busy, conversa pausada dá skipped_paused, mesmo fluxo e fluxo do interrompido dão already_served, corrida nas duas ordens, KPIs e flows_overview sem contar o interrompido como concluído e pasta FA com ele, erros 22023, P0002 e 42501, check e FK, uma versão, execute só de service_role e coluna nova legível pelo membro passaram (rollback proposital)';
end
$$;
