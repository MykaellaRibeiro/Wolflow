do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_acc2 uuid;
  v_c1 uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_run uuid;
  v_run2 uuid;
  v_job manywolf.jobs;
  v_at timestamptz := date_trunc('second', now()) + interval '1 hour';
  v_ts timestamptz;
  v_ctx jsonb;
  v_s text;
  v_n int;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_ig2') returning id into v_acc2;
  v_c1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c1', 'c1');

  -- 1. reschedule_job: só com o claim_token atual, devolve a tentativa e agenda
  insert into manywolf.jobs (workspace_id, kind, payload) values (v_w1, v_tag || '_kind', '{}'::jsonb);
  select * into v_job from manywolf.claim_jobs(array[v_tag || '_kind'], 1, 1);
  if v_job.id is null or v_job.attempts is distinct from 1 then raise exception 'FALHOU 1: claim %', v_job; end if;
  v_s := manywolf.reschedule_job(v_job.id, gen_random_uuid(), v_at);
  if v_s is distinct from 'not_owner' then raise exception 'FALHOU 1: token errado devolveu %', v_s; end if;
  v_s := manywolf.reschedule_job(v_job.id, v_job.claim_token, v_at);
  if v_s is distinct from 'pending' then raise exception 'FALHOU 1: %', v_s; end if;
  if (select j.status || ':' || j.attempts || ':' || (j.next_run_at = v_at) || ':' || (j.locked_at is null) || ':' || (j.claim_token is null)
      from manywolf.jobs j where j.id = v_job.id) is distinct from 'pending:0:true:true:true' then
    raise exception 'FALHOU 1: estado do job';
  end if;
  v_s := manywolf.reschedule_job(v_job.id, v_job.claim_token, v_at);
  if v_s is distinct from 'not_owner' then raise exception 'FALHOU 1: job pending reagendado de novo: %', v_s; end if;
  -- attempts 0 não fica negativo
  update manywolf.jobs set status = 'running', claim_token = v_job.claim_token, attempts = 0 where id = v_job.id;
  perform manywolf.reschedule_job(v_job.id, v_job.claim_token, v_at);
  if (select j.attempts from manywolf.jobs j where j.id = v_job.id) is distinct from 0 then raise exception 'FALHOU 1: attempts negativo'; end if;

  -- 2. mark_ig_account_needs_reconnect: só a conta pedida
  perform manywolf.mark_ig_account_needs_reconnect(v_acc);
  if (select a.status from manywolf.ig_accounts a where a.id = v_acc) is distinct from 'needs_reconnect'
     or (select a.status from manywolf.ig_accounts a where a.id = v_acc2) is distinct from 'connected' then
    raise exception 'FALHOU 2: status das contas';
  end if;
  begin
    perform manywolf.mark_ig_account_needs_reconnect(gen_random_uuid());
    raise exception 'FALHOU 2: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 3. pause_ig_account_sends: grava, pausa mais curta não encurta, nulo recusado
  perform manywolf.pause_ig_account_sends(v_acc, v_at);
  perform manywolf.pause_ig_account_sends(v_acc, v_at - interval '30 minutes');
  if (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_acc) is distinct from v_at
     or (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_acc2) is not null then
    raise exception 'FALHOU 3: pausa';
  end if;
  begin
    perform manywolf.pause_ig_account_sends(v_acc, null);
    raise exception 'FALHOU 3: pausa sem fim';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.pause_ig_account_sends(gen_random_uuid(), v_at);
    raise exception 'FALHOU 3: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 4. mark_contact_unreachable
  perform manywolf.mark_contact_unreachable(v_c1);
  if (select ct.unreachable_at from manywolf.contacts ct where ct.id = v_c1) is null then raise exception 'FALHOU 4: não marcou'; end if;
  begin
    perform manywolf.mark_contact_unreachable(gen_random_uuid());
    raise exception 'FALHOU 4: contato inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 5. notify_workspace: mesmo kind não lido em 24 h não duplica
  if not manywolf.notify_workspace(v_w1, 'ig_account_paused', 'aviso') then raise exception 'FALHOU 5: 1º aviso'; end if;
  if manywolf.notify_workspace(v_w1, 'ig_account_paused', 'aviso') then raise exception 'FALHOU 5: duplicou'; end if;
  if not manywolf.notify_workspace(v_w1, 'ig_permission_error', 'aviso') then raise exception 'FALHOU 5: outro kind'; end if;
  if not manywolf.notify_workspace(v_w2, 'ig_account_paused', 'aviso') then raise exception 'FALHOU 5: outro workspace'; end if;
  select count(*) into v_n from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_account_paused';
  if v_n is distinct from 1 then raise exception 'FALHOU 5: % avisos', v_n; end if;
  update manywolf.notifications set read_at = now() where workspace_id = v_w1 and kind = 'ig_account_paused';
  if not manywolf.notify_workspace(v_w1, 'ig_account_paused', 'aviso') then raise exception 'FALHOU 5: depois de lido'; end if;
  update manywolf.notifications set created_at = now() - interval '25 hours' where workspace_id = v_w1 and kind = 'ig_permission_error';
  if not manywolf.notify_workspace(v_w1, 'ig_permission_error', 'aviso') then raise exception 'FALHOU 5: depois de 24 h'; end if;
  begin
    perform manywolf.notify_workspace(v_w1, '', 'aviso');
    raise exception 'FALHOU 5: kind vazio';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.notify_workspace(gen_random_uuid(), 'x', 'aviso');
    raise exception 'FALHOU 5: workspace inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 6. get_run_context com commented_at e sends_paused_until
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
  v_ts := date_trunc('second', now()) - interval '6 days';
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, contact_id, text, commented_at)
  values (v_w1, v_acc, v_tag || '_cm1', v_c1, 'quero', v_ts);
  v_run := (manywolf.start_flow_run(v_t, v_c1, v_tag || '_cm1')->>'run_id')::uuid;
  v_ctx := manywolf.get_run_context(v_run);
  if (v_ctx->>'commented_at')::timestamptz is distinct from v_ts or (v_ctx->>'sends_paused_until')::timestamptz is distinct from v_at
     or v_ctx->>'workspace_id' is distinct from v_w1::text or v_ctx->>'source_ref' is distinct from v_tag || '_cm1' then
    raise exception 'FALHOU 6: %', v_ctx - 'graph';
  end if;
  -- run sem comentário gravado: commented_at nulo
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, current_node_id)
  values (v_w1, v_v, v_t, v_c1, v_tag || '_sem', 'running', 'gatilho') returning id into v_run2;
  v_ctx := manywolf.get_run_context(v_run2);
  if v_ctx->'commented_at' is distinct from 'null'::jsonb or not (v_ctx ? 'sends_paused_until') then
    raise exception 'FALHOU 6 sem comentário: %', v_ctx - 'graph';
  end if;

  -- 7. uma versão de cada função (create or replace não criou overload)
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('get_run_context', 'reschedule_job', 'mark_ig_account_needs_reconnect', 'pause_ig_account_sends',
      'mark_contact_unreachable', 'notify_workspace');
  if v_n is distinct from 6 then raise exception 'FALHOU 7: % versões', v_n; end if;

  -- 8. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.reschedule_job(v_job.id, v_job.claim_token, v_at);
    raise exception 'FALHOU 8: reschedule_job';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_ig_account_needs_reconnect(v_acc);
    raise exception 'FALHOU 8: mark_ig_account_needs_reconnect';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.pause_ig_account_sends(v_acc, v_at);
    raise exception 'FALHOU 8: pause_ig_account_sends';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_contact_unreachable(v_c1);
    raise exception 'FALHOU 8: mark_contact_unreachable';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.notify_workspace(v_w1, 'x', 'x');
    raise exception 'FALHOU 8: notify_workspace';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.get_run_context(v_run);
    raise exception 'FALHOU 8: get_run_context';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: reschedule, needs_reconnect, pausa, unreachable, notify sem duplicar, contexto novo, versões e permissões passaram (rollback proposital)';
end
$$;
