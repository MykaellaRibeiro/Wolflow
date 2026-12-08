do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_w1 uuid;
  v_acc uuid;
  v_c1 uuid;
  v_c2 uuid;
  v_c3 uuid;
  v_conv3 uuid;
  v_t1 uuid;
  v_t1_off uuid;
  v_t1_dm uuid;
  v_t2 uuid;
  v_t3 uuid;
  v_r1 uuid;
  v_r2 uuid;
  v_r3 uuid;
  v_r jsonb;
  v_m jsonb;
  v_ctx jsonb;
  v_n int;
  v_ts timestamptz;
  v_ms bigint := (extract(epoch from now()) * 1000)::bigint;
  v_job bigint;
  v_tok uuid;
  v_job2 bigint;
  v_tok2 uuid;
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
  v_c3 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c3', 'c3');

  -- fluxo publicado direto nas tabelas: devolve o gatilho da versão
  create function pg_temp.mw_flow(p_w uuid, p_acc uuid, p_status text, p_trigger_active boolean) returns uuid
  language plpgsql as $f$
  declare v_f uuid; v_v uuid; v_t uuid;
  begin
    insert into manywolf.flows (workspace_id, name, status) values (p_w, 'fluxo teste', p_status) returning id into v_f;
    insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
    values (p_w, v_f, 1, jsonb_build_object('schema_version', 1,
      'nodes', jsonb_build_array(
        jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
        jsonb_build_object('id', 'msg1', 'type', 'message', 'data', jsonb_build_object('text', 'oi'))),
      'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
    returning id into v_v;
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
    values (p_w, v_f, v_v, 'ig_comment', p_acc, p_trigger_active) returning id into v_t;
    update manywolf.flows set active_version_id = v_v where id = v_f;
    return v_t;
  end $f$;

  create function pg_temp.mw_ev(p_event_id text, p_entry text, p_event jsonb) returns jsonb
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', p_event_id, jsonb_build_object('entry_id', p_entry,
      'entry_time', extract(epoch from now())::bigint, 'event', p_event))
    returning id into v_id;
    return manywolf.ingest_ig_event(v_id);
  end $f$;

  v_t1 := pg_temp.mw_flow(v_w1, v_acc, 'active', true);
  v_t2 := pg_temp.mw_flow(v_w1, v_acc, 'active', true);
  v_t3 := pg_temp.mw_flow(v_w1, v_acc, 'paused', true);
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  select t.workspace_id, t.flow_id, t.flow_version_id, 'ig_dm_keyword', t.ig_account_id, false
  from manywolf.flow_triggers t where t.id = v_t1
  returning id into v_t1_off;

  -- 1. cria na 1ª vez e devolve o mesmo run na 2ª e na 3ª
  v_r := manywolf.start_flow_run(v_t1, v_c1, v_tag || '_src1');
  v_r1 := (v_r->>'run_id')::uuid;
  if v_r1 is null or v_r->>'created' is distinct from 'true' or v_r->>'reason' is not null then raise exception 'FALHOU 1: %', v_r; end if;
  if (select r.status || ':' || r.current_node_id from manywolf.flow_runs r where r.id = v_r1) is distinct from 'running:gatilho' then
    raise exception 'FALHOU 1: status ou nó inicial';
  end if;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r1) j;
  perform manywolf.acquire_run(v_r1, v_job, v_tok);
  for i in 2..3 loop
    v_r := manywolf.start_flow_run(v_t1, v_c1, v_tag || '_src1');
    if (v_r->>'run_id')::uuid is distinct from v_r1 or v_r->>'created' is distinct from 'false' then raise exception 'FALHOU 1 (%ª): %', i, v_r; end if;
  end loop;

  -- 2. mesmo fluxo, outro source_ref: already_served sem run novo
  v_r := manywolf.start_flow_run(v_t1, v_c1, v_tag || '_src2');
  if v_r->>'reason' is distinct from 'already_served' or v_r->>'run_id' is not null then raise exception 'FALHOU 2: %', v_r; end if;
  select count(*) into v_n from manywolf.flow_runs r where r.contact_id = v_c1;
  if v_n is distinct from 1 then raise exception 'FALHOU 2: % runs', v_n; end if;

  -- 3. contato com run em waiting_input em outro fluxo e gatilho de DM: contact_busy (comentário interrompe desde a
  --    B3.19, em tests/b3_19_comment_interrupts.sql)
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  select t.workspace_id, t.flow_id, t.flow_version_id, 'ig_dm_keyword', t.ig_account_id, true
  from manywolf.flow_triggers t where t.id = v_t1
  returning id into v_t1_dm;
  v_r := manywolf.start_flow_run(v_t2, v_c2, v_tag || '_cm2');
  v_r2 := (v_r->>'run_id')::uuid;
  select j.id, j.claim_token into v_job2, v_tok2 from pg_temp.mw_job(v_r2) j;
  perform manywolf.acquire_run(v_r2, v_job2, v_tok2);
  if not manywolf.advance_run(v_r2, 'gatilho', 'completed', 'msg1', 'waiting_input', null, now() + interval '1 day', null, v_job2, v_tok2) then
    raise exception 'FALHOU 3: não pôs em waiting_input';
  end if;
  v_r := manywolf.start_flow_run(v_t1_dm, v_c2, v_tag || '_src3');
  if v_r->>'reason' is distinct from 'contact_busy' or v_r->>'run_id' is not null then raise exception 'FALHOU 3: %', v_r; end if;

  -- 3b (B2.5a2). contato com run em running em outro fluxo: contact_busy
  v_r := manywolf.start_flow_run(v_t2, v_c1, v_tag || '_src6');
  if v_r->>'reason' is distinct from 'contact_busy' or v_r->>'run_id' is not null then raise exception 'FALHOU 3b: %', v_r; end if;

  -- 4. conversa pausada: cria skipped_paused, repetir devolve o mesmo, e não conta como atendido
  v_conv3 := manywolf.upsert_ig_conversation(v_w1, v_acc, v_c3);
  update manywolf.conversations set automation_paused = true where id = v_conv3;
  v_r := manywolf.start_flow_run(v_t1, v_c3, v_tag || '_sp1');
  v_r3 := (v_r->>'run_id')::uuid;
  if v_r->>'reason' is distinct from 'paused' or v_r->>'created' is distinct from 'true' then raise exception 'FALHOU 4: %', v_r; end if;
  if (select r.status from manywolf.flow_runs r where r.id = v_r3 and r.finished_at is not null) is distinct from 'skipped_paused' then
    raise exception 'FALHOU 4: run não ficou skipped_paused finalizado';
  end if;
  v_r := manywolf.start_flow_run(v_t1, v_c3, v_tag || '_sp1');
  if (v_r->>'run_id')::uuid is distinct from v_r3 or v_r->>'created' is distinct from 'false' then raise exception 'FALHOU 4 repetição: %', v_r; end if;
  update manywolf.conversations set automation_paused = false where id = v_conv3;
  v_r := manywolf.start_flow_run(v_t1, v_c3, v_tag || '_sp2');
  if v_r->>'created' is distinct from 'true' or v_r->>'reason' is not null then raise exception 'FALHOU 4 depois de despausar: %', v_r; end if;

  -- 5. fluxo pausado: flow_inactive; gatilho inativo: trigger_inactive; nenhum cria run
  v_r := manywolf.start_flow_run(v_t3, v_c1, v_tag || '_src4');
  if v_r->>'reason' is distinct from 'flow_inactive' then raise exception 'FALHOU 5 fluxo: %', v_r; end if;
  v_r := manywolf.start_flow_run(v_t1_off, v_c1, v_tag || '_src5');
  if v_r->>'reason' is distinct from 'trigger_inactive' then raise exception 'FALHOU 5 gatilho: %', v_r; end if;
  select count(*) into v_n from manywolf.flow_runs r where r.trigger_id in (v_t3, v_t1_off);
  if v_n is distinct from 0 then raise exception 'FALHOU 5: % runs criados', v_n; end if;

  -- 6. create_outbound_message duas vezes: 1 mensagem, existed true na 2ª
  v_m := manywolf.create_outbound_message(v_r1, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok);
  if v_m->>'existed' is distinct from 'false' or v_m->>'status' is distinct from 'pending' then raise exception 'FALHOU 6: %', v_m; end if;
  v_r := manywolf.create_outbound_message(v_r1, 'msg1', 'Olá de novo', '[]'::jsonb, v_job, v_tok);
  if v_r->>'existed' is distinct from 'true' or v_r->>'message_id' is distinct from v_m->>'message_id' then raise exception 'FALHOU 6 2ª: %', v_r; end if;
  select count(*) into v_n from manywolf.messages m where m.run_id = v_r1;
  if v_n is distinct from 1 then raise exception 'FALHOU 6: % mensagens', v_n; end if;
  if (select m.direction || ':' || m.provider || ':' || m.body from manywolf.messages m where m.id = (v_m->>'message_id')::uuid)
     is distinct from 'outbound:instagram:Olá' then
    raise exception 'FALHOU 6: mensagem gravada diferente';
  end if;

  -- 7. advance_run com nó errado: false e sem step
  if manywolf.advance_run(v_r1, 'errado', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 7: avançou com nó errado';
  end if;
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r1;
  if v_n is distinct from 0 then raise exception 'FALHOU 7: % steps', v_n; end if;

  -- 8. advance_run certo: true, step gravado; repetir é false; status terminal grava finished_at
  if not manywolf.advance_run(v_r1, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 8: não avançou';
  end if;
  if manywolf.advance_run(v_r1, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 8: avançou duas vezes';
  end if;
  if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r1 and r.finished_at is null) is distinct from 'msg1' then
    raise exception 'FALHOU 8: nó atual';
  end if;
  if not manywolf.advance_run(v_r1, 'msg1', 'completed', null, 'completed', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 8: não completou';
  end if;
  if (select r.status from manywolf.flow_runs r where r.id = v_r1 and r.finished_at is not null) is distinct from 'completed' then
    raise exception 'FALHOU 8: finished_at não gravado';
  end if;
  select count(*) into v_n from manywolf.flow_run_steps s
  where s.run_id = v_r1 and s.status = 'completed' and s.node_id in ('gatilho', 'msg1');
  if v_n is distinct from 2 then raise exception 'FALHOU 8: % steps', v_n; end if;
  if manywolf.advance_run(v_r1, null, 'completed', null, 'completed', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 8: avançou run terminado';
  end if;
  begin
    perform manywolf.create_outbound_message(v_r1, 'msg2', 'x', '[]'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 8: mensagem nova em run terminado';
  exception when sqlstate '22023' then null;
  end;

  -- 9. get_run_context com os campos
  v_ctx := manywolf.get_run_context(v_r1);
  if v_ctx->>'workspace_id' is distinct from v_w1::text or v_ctx->>'status' is distinct from 'completed'
     or v_ctx->'current_node_id' is distinct from 'null'::jsonb or v_ctx->'graph'->'nodes'->0->>'id' is distinct from 'gatilho'
     or v_ctx->>'source_ref' is distinct from v_tag || '_src1' or v_ctx->>'trigger_kind' is distinct from 'ig_comment'
     or v_ctx->>'ig_account_id' is distinct from v_acc::text
     or v_ctx->'contact'->>'id' is distinct from v_c1::text or v_ctx->'contact'->>'username' is distinct from 'c1'
     or v_ctx->'contact'->>'igsid' is distinct from v_tag || '_c1' or not (v_ctx->'contact' ? 'name') or not (v_ctx->'contact' ? 'first_name')
     or v_ctx->'conversation'->>'id' is null or not (v_ctx->'conversation' ? 'last_inbound_at')
     or v_ctx->'private_reply_sent_at' is distinct from 'null'::jsonb or v_ctx->>'created_at' is null then
    raise exception 'FALHOU 9: %', v_ctx;
  end if;
  v_ctx := manywolf.get_run_context(v_r2);
  if v_ctx->>'status' is distinct from 'waiting_input' or v_ctx->>'current_node_id' is distinct from 'msg1' or v_ctx->'conversation' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 9 run 2: %', v_ctx;
  end if;

  -- 10. mark_private_reply_sent grava no run e no comentário; repetir mantém o horário
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, contact_id, text)
  values (v_w1, v_acc, v_tag || '_cm2', v_c2, 'quero');
  perform manywolf.mark_private_reply_sent(v_r2, v_job2, v_tok2);
  select r.private_reply_sent_at into v_ts from manywolf.flow_runs r where r.id = v_r2;
  if v_ts is null or (select ic.private_reply_sent_at from manywolf.ig_comments ic where ic.comment_id = v_tag || '_cm2') is null then
    raise exception 'FALHOU 10: não marcou';
  end if;
  perform manywolf.mark_private_reply_sent(v_r2, v_job2, v_tok2);
  if (select r.private_reply_sent_at from manywolf.flow_runs r where r.id = v_r2) is distinct from v_ts then
    raise exception 'FALHOU 10: horário mudou na repetição';
  end if;
  if (manywolf.get_run_context(v_r2)->>'private_reply_sent_at') is null then raise exception 'FALHOU 10: contexto'; end if;

  -- 11. ingest_ig_event devolve o contexto
  v_r := pg_temp.mw_ev('comment:' || v_ig || ':' || v_tag || '_cm9', v_ig, jsonb_build_object('field', 'comments',
    'value', jsonb_build_object('id', v_tag || '_cm9', 'text', 'quero link',
      'from', jsonb_build_object('id', v_tag || '_c1', 'username', 'c1'), 'media', jsonb_build_object('id', v_tag || '_media'))));
  if v_r->>'result' is distinct from 'processed' or v_r->>'event_kind' is distinct from 'comment' or v_r->>'workspace_id' is distinct from v_w1::text
     or v_r->>'ig_account_id' is distinct from v_acc::text or v_r->>'contact_id' is distinct from v_c1::text
     or v_r->>'comment_id' is distinct from v_tag || '_cm9' or v_r->>'media_id' is distinct from v_tag || '_media' or v_r->>'text' is distinct from 'quero link'
     or v_r->'conversation_id' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 11 comentário: %', v_r;
  end if;
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_mid1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_c2'), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_ms,
    'message', jsonb_build_object('mid', v_tag || '_mid1', 'text', 'oi')));
  if v_r->>'event_kind' is distinct from 'message' or v_r->>'contact_id' is distinct from v_c2::text or v_r->>'mid' is distinct from v_tag || '_mid1'
     or v_r->>'text' is distinct from 'oi' or v_r->>'conversation_id' is null then
    raise exception 'FALHOU 11 mensagem: %', v_r;
  end if;
  v_r := pg_temp.mw_ev('postback:' || v_ig || ':' || v_tag || '_mid2', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_c2'), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_ms,
    'postback', jsonb_build_object('mid', v_tag || '_mid2', 'title', 'Quero', 'payload', 'BTN_1')));
  if v_r->>'event_kind' is distinct from 'postback' or v_r->>'postback_payload' is distinct from 'BTN_1' or v_r->>'text' is distinct from 'Quero' then
    raise exception 'FALHOU 11 postback: %', v_r;
  end if;
  -- eco de humano pelo app é gravado mas não dispara fluxo
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_mid3', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_ig), 'recipient', jsonb_build_object('id', v_tag || '_c2'), 'timestamp', v_ms,
    'message', jsonb_build_object('mid', v_tag || '_mid3', 'text', 'humano', 'is_echo', true)));
  if v_r->>'result' is distinct from 'processed' or v_r->'event_kind' is distinct from 'null'::jsonb then raise exception 'FALHOU 11 eco: %', v_r; end if;

  -- 12. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.start_flow_run(v_t1, v_c1, 'x');
    raise exception 'FALHOU 12: start_flow_run';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.get_run_context(v_r1);
    raise exception 'FALHOU 12: get_run_context';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.create_outbound_message(v_r2, 'x', 'x', '[]'::jsonb, v_job2, v_tok2);
    raise exception 'FALHOU 12: create_outbound_message';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.advance_run(v_r2, 'msg1', 'completed', null, 'completed', null, null, null, v_job2, v_tok2);
    raise exception 'FALHOU 12: advance_run';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_private_reply_sent(v_r2, v_job2, v_tok2);
    raise exception 'FALHOU 12: mark_private_reply_sent';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.ingest_ig_event(0);
    raise exception 'FALHOU 12: ingest_ig_event';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: start_flow_run, already_served, contact_busy, paused, inativos, mensagem única, advance_run, contexto, private reply, ingest e permissões passaram (rollback proposital)';
end
$$;
