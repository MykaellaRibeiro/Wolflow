do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_acc uuid;
  v_c1 uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_run uuid;
  v_m jsonb;
  v_r jsonb;
  v_id uuid;
  v_ev bigint;
  v_s text;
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

  -- fluxo publicado direto nas tabelas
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
  v_run := (manywolf.start_flow_run(v_t, v_c1, v_tag || '_cm1')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_run) j;
  perform manywolf.acquire_run(v_run, v_job, v_tok);

  -- 1. create_outbound_message cria pending; repetir devolve a mesma
  v_m := manywolf.create_outbound_message(v_run, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok);
  v_id := (v_m->>'message_id')::uuid;
  if v_m->>'existed' is distinct from 'false' or v_m->>'status' is distinct from 'pending' then raise exception 'FALHOU 1: %', v_m; end if;
  if (select m.status from manywolf.messages m where m.id = v_id) is distinct from 'pending' then raise exception 'FALHOU 1: status na tabela'; end if;
  v_r := manywolf.create_outbound_message(v_run, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok);
  if v_r->>'existed' is distinct from 'true' or v_r->>'status' is distinct from 'pending' or v_r->>'message_id' is distinct from v_id::text then
    raise exception 'FALHOU 1 2ª: %', v_r;
  end if;

  -- 2. pending não pode ser marcada como enviada nem liberada
  begin
    perform manywolf.mark_message_sent(v_id, v_tag || '_mid1', now());
    raise exception 'FALHOU 2: marcou pending como enviada';
  exception when sqlstate '22023' then null;
  end;
  if manywolf.release_outbound_send(v_id) then raise exception 'FALHOU 2: liberou pending'; end if;

  -- 3. claim pending → sending uma vez só
  if not manywolf.claim_outbound_send(v_id, v_job, v_tok) then raise exception 'FALHOU 3: claim recusado'; end if;
  if manywolf.claim_outbound_send(v_id, v_job, v_tok) then raise exception 'FALHOU 3: claim duas vezes'; end if;
  if (select m.status from manywolf.messages m where m.id = v_id) is distinct from 'sending' then raise exception 'FALHOU 3: status'; end if;

  -- 4. release sending → pending, e o claim volta a valer
  if not manywolf.release_outbound_send(v_id) then raise exception 'FALHOU 4: release recusado'; end if;
  if (select m.status from manywolf.messages m where m.id = v_id) is distinct from 'pending' then raise exception 'FALHOU 4: status'; end if;
  if not manywolf.claim_outbound_send(v_id, v_job, v_tok) then raise exception 'FALHOU 4: claim depois do release'; end if;

  -- 5. sending → sent; enviada não volta nem é pega de novo
  v_s := manywolf.mark_message_sent(v_id, v_tag || '_mid1', now());
  if v_s is distinct from 'sent' then raise exception 'FALHOU 5: %', v_s; end if;
  if manywolf.claim_outbound_send(v_id, v_job, v_tok) or manywolf.release_outbound_send(v_id) then raise exception 'FALHOU 5: mudou mensagem enviada'; end if;
  v_r := manywolf.create_outbound_message(v_run, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok);
  if v_r->>'status' is distinct from 'sent' or v_r->>'existed' is distinct from 'true' then raise exception 'FALHOU 5 contexto: %', v_r; end if;

  -- 6. run fora de running: mensagem já existente é recusada, e nova também
  if not manywolf.advance_run(v_run, 'gatilho', 'completed', null, 'completed', null, null, null, v_job, v_tok) then
    raise exception 'FALHOU 6: não completou o run';
  end if;
  begin
    perform manywolf.create_outbound_message(v_run, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 6: devolveu mensagem existente com run terminado';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.create_outbound_message(v_run, 'msg2', 'x', '[]'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 6: mensagem nova em run terminado';
  exception when sqlstate '22023' then null;
  end;
  select count(*) into v_n from manywolf.messages m where m.run_id = v_run;
  if v_n is distinct from 1 then raise exception 'FALHOU 6: % mensagens', v_n; end if;

  -- 7. mensagem inexistente: P0002
  begin
    perform manywolf.claim_outbound_send(gen_random_uuid(), v_job, v_tok);
    raise exception 'FALHOU 7: claim sem mensagem';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.release_outbound_send(gen_random_uuid());
    raise exception 'FALHOU 7: release sem mensagem';
  exception when sqlstate 'P0002' then null;
  end;

  -- 7b. ingest do mesmo evento duas vezes: a 2ª devolve already_done com o mesmo contexto
  insert into manywolf.webhook_events (provider, event_id, payload)
  values ('instagram', 'comment:' || v_tag || '_ig:' || v_tag || '_cm9', jsonb_build_object('entry_id', v_tag || '_ig',
    'entry_time', extract(epoch from now())::bigint, 'event', jsonb_build_object('field', 'comments',
      'value', jsonb_build_object('id', v_tag || '_cm9', 'text', 'quero manywolfteste',
        'from', jsonb_build_object('id', v_tag || '_c1', 'username', 'c1'), 'media', jsonb_build_object('id', v_tag || '_media')))))
  returning id into v_ev;
  v_m := manywolf.ingest_ig_event(v_ev);
  v_r := manywolf.ingest_ig_event(v_ev);
  if v_m->>'result' is distinct from 'processed' or v_r->>'result' is distinct from 'already_done'
     or v_r->>'contact_id' is distinct from v_c1::text or v_r->>'contact_id' is distinct from v_m->>'contact_id'
     or v_r->>'comment_id' is distinct from v_tag || '_cm9' or v_r->>'event_kind' is distinct from 'comment'
     or v_r->>'workspace_id' is distinct from v_w1::text or v_r->>'ig_account_id' is distinct from v_acc::text
     or v_r->>'text' is distinct from v_m->>'text' or v_r->>'media_id' is distinct from v_m->>'media_id' then
    raise exception 'FALHOU 7b comentário: 1ª % | 2ª %', v_m, v_r;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload)
  values ('instagram', 'message:' || v_tag || '_ig:' || v_tag || '_mid9', jsonb_build_object('entry_id', v_tag || '_ig',
    'entry_time', (extract(epoch from now()) * 1000)::bigint, 'event', jsonb_build_object(
      'sender', jsonb_build_object('id', v_tag || '_c1'), 'recipient', jsonb_build_object('id', v_tag || '_ig'),
      'timestamp', (extract(epoch from now()) * 1000)::bigint,
      'message', jsonb_build_object('mid', v_tag || '_mid9', 'text', 'oi'))))
  returning id into v_ev;
  v_m := manywolf.ingest_ig_event(v_ev);
  v_r := manywolf.ingest_ig_event(v_ev);
  if v_m->>'result' is distinct from 'processed' or v_r->>'result' is distinct from 'already_done'
     or v_r->>'event_kind' is distinct from 'message' or v_r->>'contact_id' is distinct from v_c1::text
     or v_r->>'mid' is distinct from v_tag || '_mid9' or v_r->>'text' is distinct from 'oi'
     or v_r->>'conversation_id' is null or v_r->>'conversation_id' is distinct from v_m->>'conversation_id' then
    raise exception 'FALHOU 7b mensagem: 1ª % | 2ª %', v_m, v_r;
  end if;

  -- 8. uma versão de cada função (create or replace não criou overload)
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('create_outbound_message', 'claim_outbound_send', 'release_outbound_send', 'mark_message_sent',
      'ingest_ig_event');
  if v_n is distinct from 5 then raise exception 'FALHOU 8: % versões', v_n; end if;

  -- 9. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.create_outbound_message(v_run, 'x', 'x', '[]'::jsonb, v_job, v_tok);
    raise exception 'FALHOU 9: create_outbound_message';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.claim_outbound_send(v_id, v_job, v_tok);
    raise exception 'FALHOU 9: claim_outbound_send';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.release_outbound_send(v_id);
    raise exception 'FALHOU 9: release_outbound_send';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_message_sent(v_id, 'x', now());
    raise exception 'FALHOU 9: mark_message_sent';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: pending na criação, claim, release, sent só de sending, run terminado recusado, ingest repetido com contexto, versões e permissões passaram (rollback proposital)';
end
$$;
