-- Resolver e reabrir (B3.5): set_conversation_resolved com papel certo e negado, outro workspace, inexistente, nulo,
-- não-membro e validação, nesta ordem; repetição sem UPDATE (ctid igual); resolver não muda pausa, não lidas,
-- atribuição nem o run em waiting_input. ingest_ig_event na conversa resolvida: eco nosso, eco de humano, reação, seen
-- (mid e watermark), message_deleted e comentário mantêm resolvida; DM e clique em botão reabrem; reprocessar a DM não
-- reabre. Abas resolved e lead_replied na conversations_list e no inbox_counters; permissões e versões. B3.5b: quick
-- reply e resposta a story reabrem em lead_replied; a pausada e a atribuída reabrem em in_service sem mudar pausa nem
-- atribuição (cada uma começa resolvida); fechar a conversa sem inbound. B3.5c: inbound_seq sobe 1 em DM, quick reply,
-- resposta a story e clique, inclusive com sent_at igual e anterior ao last_inbound_at (que não muda), reabrindo a
-- conversa resolvida; não sobe em eco nosso, eco de humano, reação, seen, message_deleted, comentário nem
-- reprocessamento. A corrida (DM entre a leitura e o UPDATE de fechar) precisa de duas conexões; aqui, o contador
-- muda a cada mensagem nova e o corpo das funções é conferido só como smoke estrutural.
-- O usuário é um que já existe em auth.users; o papel dele em w1 muda entre as chamadas. As contas de w1 têm ig_user_id
-- próprio do teste: o ingest resolve w1 por elas. Os casos da B3.5b ficam na 2ª conta, fora da lista do bloco 10.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_ig2 text;
  v_ms bigint := (extract(epoch from now()) * 1000)::bigint;
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_acc2 uuid;
  v_accb uuid;
  v_k1 uuid; v_k2 uuid; v_k3 uuid; v_kb uuid;
  v_k4 uuid; v_k5 uuid; v_k6 uuid; v_k7 uuid; v_k8 uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_cb uuid;
  v_c4 uuid; v_c5 uuid; v_c6 uuid; v_c7 uuid; v_c8 uuid;
  v_s7 boolean;
  v_s8 boolean;
  v_li timestamptz;
  v_kind text;
  v_ts bigint;
  v_seq bigint;
  v_f uuid;
  v_v uuid;
  v_trg uuid;
  v_r1 uuid;
  v_job manywolf.jobs;
  v_r1_before jsonb;
  v_c1_before text;
  v_ctid_before tid;
  v_ctid_after tid;
  v_s1 boolean; v_s1b boolean; v_s2 boolean; v_s2b boolean; v_s3 boolean; v_s4 boolean; v_s5 boolean; v_s6 boolean;
  v_e_null text; v_e_null_conv text; v_e_cb text; v_e_none text;
  v_e_nm text; v_e_nm_null text; v_e_viewer text; v_e_viewer_null text; v_e_editor text;
  v_r jsonb;
  v_dm bigint;
  v_list_resolved jsonb;
  v_list_replied jsonb;
  v_counters jsonb;
  v_n int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  v_ig := v_tag || '_ig1';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig) returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_igb') returning id into v_accb;
  v_k1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k1', v_tag || 'k1');
  v_k2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k2', v_tag || 'k2');
  v_k3 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k3', v_tag || 'k3');
  v_kb := manywolf.upsert_ig_contact(v_w2, v_tag || '_kb', v_tag || 'kb');

  -- c1 das RPCs, com 2 não lidas e o run r1 esperando; c2 do ingest, resolvida e com a última mensagem nossa; c3
  -- pausada; cb de w2. B3.15: c1 já engajada (lead_engaged_at); c2 engaja no bloco 7 (DM depois do eco de humano)
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, lead_engaged_at)
  values (v_w1, v_k1, 'instagram', v_acc, now() - interval '1 hour', now() - interval '1 hour', 2, now() - interval '1 hour')
  returning id into v_c1;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    status)
  values (v_w1, v_k2, 'instagram', v_acc, now() - interval '1 hour', now() - interval '2 hours', 'closed')
  returning id into v_c2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    automation_paused)
  values (v_w1, v_k3, 'instagram', v_acc, now() - interval '1 hour', now() - interval '1 hour', true) returning id into v_c3;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at)
  values (v_w2, v_kb, 'instagram', v_accb, now() - interval '1 hour') returning id into v_cb;

  -- B3.5b, na 2ª conta de w1: c4 (quick reply), c5 (resposta a story), c6 (pausada) e c7 (atribuída) resolvidas, com a
  -- última mensagem nossa; c8 aberta e sem inbound (last_inbound_at nulo). B3.15: c4 e c5 já engajadas (lead_engaged_at)
  v_ig2 := v_tag || '_ig2';
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig2) returning id into v_acc2;
  v_k4 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k4', v_tag || 'k4');
  v_k5 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k5', v_tag || 'k5');
  v_k6 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k6', v_tag || 'k6');
  v_k7 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k7', v_tag || 'k7');
  v_k8 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k8', v_tag || 'k8');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    status, lead_engaged_at)
  values (v_w1, v_k4, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '2 hours', 'closed',
    now() - interval '2 hours')
  returning id into v_c4;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    status, lead_engaged_at)
  values (v_w1, v_k5, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '2 hours', 'closed',
    now() - interval '2 hours')
  returning id into v_c5;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    status, automation_paused)
  values (v_w1, v_k6, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '2 hours', 'closed', true)
  returning id into v_c6;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    status, assigned_to)
  values (v_w1, v_k7, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '2 hours', 'closed', v_user)
  returning id into v_c7;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at)
  values (v_w1, v_k8, 'instagram', v_acc2, now() - interval '1 hour') returning id into v_c8;

  -- evento gravado e processado pelo ingest; devolve o retorno do ingest com o id do evento
  create function pg_temp.mw_ev(p_event_id text, p_entry text, p_event jsonb) returns jsonb
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', p_event_id, jsonb_build_object('entry_id', p_entry, 'entry_time', null, 'event', p_event))
    returning id into v_id;
    return manywolf.ingest_ig_event(v_id) || jsonb_build_object('webhook_event_id', v_id);
  end $f$;

  -- status, aba e não lidas da conversa
  create function pg_temp.mw_conv(p_id uuid) returns text language sql as $f$
    select c.status || ':' || manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at)
      || ':' || c.unread_count
    from manywolf.conversations c where c.id = p_id
  $f$;

  -- B3.5c: contador de mensagens novas do contato
  create function pg_temp.mw_seq(p_id uuid) returns bigint language sql as $f$
    select c.inbound_seq from manywolf.conversations c where c.id = p_id
  $f$;

  -- B3.5c: mensagem nova do contato para a conta: dm, quick_reply, story (resposta a story) ou postback (clique)
  create function pg_temp.mw_in(p_entry text, p_sender text, p_kind text, p_mid text, p_ts bigint) returns jsonb
  language sql as $f$
    select pg_temp.mw_ev(case when p_kind = 'postback' then 'postback:' else 'message:' end || p_entry || ':' || p_mid,
      p_entry, jsonb_build_object('sender', jsonb_build_object('id', p_sender),
        'recipient', jsonb_build_object('id', p_entry), 'timestamp', p_ts)
      || case p_kind
           when 'postback' then jsonb_build_object('postback',
             jsonb_build_object('mid', p_mid, 'title', 'Quero o material', 'payload', p_mid || '_payload'))
           when 'quick_reply' then jsonb_build_object('message',
             jsonb_build_object('mid', p_mid, 'text', 'Sim', 'quick_reply', jsonb_build_object('payload', p_mid || '_qr')))
           when 'story' then jsonb_build_object('message', jsonb_build_object('mid', p_mid, 'text', 'amei',
             'reply_to', jsonb_build_object('story', jsonb_build_object('id', p_mid || '_story', 'url', 'https://example.com/s'))))
           else jsonb_build_object('message', jsonb_build_object('mid', p_mid, 'text', 'oi'))
         end)
  $f$;

  -- run r1 de c1 em waiting_input, montado como o motor deixa (job dono, B2.8c)
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_trg;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_r1 := (manywolf.start_flow_run(v_trg, v_k1, v_tag || '_cm1')->>'run_id')::uuid;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
  values (v_w1, 'run_flow', jsonb_build_object('run_id', v_r1), v_tag || '_a1', 'running', gen_random_uuid(), now())
  returning * into v_job;
  if not manywolf.acquire_run(v_r1, v_job.id, v_job.claim_token)
     or not manywolf.advance_run(v_r1, 'gatilho', 'entered', 'gatilho', 'waiting_input', null, now() + interval '1 day',
       null, v_job.id, v_job.claim_token) then
    raise exception 'FALHOU: run r1 não montado em waiting_input';
  end if;

  -- 1. agent resolve, repete, reabre e repete; resolver não muda pausa, não lidas, atribuição nem o run
  select to_jsonb(r) into v_r1_before from manywolf.flow_runs r where r.id = v_r1;
  select c.automation_paused::text || ':' || c.unread_count || ':' || coalesce(c.assigned_to::text, '-')
    into v_c1_before
  from manywolf.conversations c where c.id = v_c1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_s1 := manywolf.set_conversation_resolved(v_c1, true);
  reset role;
  select c.ctid into v_ctid_before from manywolf.conversations c where c.id = v_c1;
  set local role authenticated;
  v_s1b := manywolf.set_conversation_resolved(v_c1, true);
  reset role;
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_c1;
  if v_s1 is not true or v_s1b is not false or v_ctid_after is distinct from v_ctid_before
     or pg_temp.mw_conv(v_c1) is distinct from 'closed:resolved:2' then
    raise exception 'FALHOU 1: resolver % e repetição % (ctid % → %), conversa %', v_s1, v_s1b, v_ctid_before,
      v_ctid_after, pg_temp.mw_conv(v_c1);
  end if;
  if (select c.automation_paused::text || ':' || c.unread_count || ':' || coalesce(c.assigned_to::text, '-')
      from manywolf.conversations c where c.id = v_c1) is distinct from v_c1_before
     or v_r1_before->>'status' is distinct from 'waiting_input'
     or (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r1) is distinct from v_r1_before then
    raise exception 'FALHOU 1: resolver mudou pausa, não lidas, atribuição ou o run';
  end if;

  set local role authenticated;
  v_s2 := manywolf.set_conversation_resolved(v_c1, false);
  reset role;
  select c.ctid into v_ctid_before from manywolf.conversations c where c.id = v_c1;
  set local role authenticated;
  v_s2b := manywolf.set_conversation_resolved(v_c1, false);
  reset role;
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_c1;
  if v_s2 is not true or v_s2b is not false or v_ctid_after is distinct from v_ctid_before
     or pg_temp.mw_conv(v_c1) is distinct from 'open:lead_replied:2'
     or (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r1) is distinct from v_r1_before then
    raise exception 'FALHOU 1: reabrir % e repetição %, conversa %', v_s2, v_s2b, pg_temp.mw_conv(v_c1);
  end if;

  -- 2. validação depois de papel e de não encontrado
  set local role authenticated;
  begin perform manywolf.set_conversation_resolved(v_c1, null); v_e_null := 'ok';
  exception when others then v_e_null := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_conversation_resolved(null, true); v_e_null_conv := 'ok';
  exception when others then v_e_null_conv := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_conversation_resolved(v_cb, true); v_e_cb := 'ok';
  exception when others then v_e_cb := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_conversation_resolved(gen_random_uuid(), true); v_e_none := 'ok';
  exception when others then v_e_none := sqlstate || ' ' || sqlerrm; end;
  reset role;

  -- 3. quem não é membro, também com p_resolved null (não encontrado vem antes da validação)
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.set_conversation_resolved(v_c1, true); v_e_nm := 'ok';
  exception when others then v_e_nm := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_conversation_resolved(v_c1, null); v_e_nm_null := 'ok';
  exception when others then v_e_nm_null := sqlstate || ' ' || sqlerrm; end;
  reset role;

  -- 4. viewer e editor recusados (viewer também com null: papel antes da validação); admin resolve e reabre
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.set_conversation_resolved(v_c1, true); v_e_viewer := 'ok';
  exception when others then v_e_viewer := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_conversation_resolved(v_c1, null); v_e_viewer_null := 'ok';
  exception when others then v_e_viewer_null := sqlstate || ' ' || sqlerrm; end;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.set_conversation_resolved(v_c1, true); v_e_editor := 'ok';
  exception when others then v_e_editor := sqlstate || ' ' || sqlerrm; end;
  reset role;
  if pg_temp.mw_conv(v_c1) is distinct from 'open:lead_replied:2'
     or (select c.status from manywolf.conversations c where c.id = v_cb) is distinct from 'open' then
    raise exception 'FALHOU 4: recusa mudou a conversa';
  end if;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_s3 := manywolf.set_conversation_resolved(v_c1, true);
  v_s4 := manywolf.set_conversation_resolved(v_c1, false);
  reset role;

  if v_e_null <> '22023 Informe se a conversa fica resolvida ou não.' then
    raise exception 'FALHOU 2: p_resolved null %', v_e_null;
  end if;
  if v_e_cb <> 'P0002 Conversa não encontrada.' or v_e_none <> v_e_cb or v_e_null_conv <> v_e_cb then
    raise exception 'FALHOU 2: outro workspace % inexistente % nulo %', v_e_cb, v_e_none, v_e_null_conv;
  end if;
  if v_e_nm <> 'P0002 Conversa não encontrada.' or v_e_nm_null <> v_e_nm then
    raise exception 'FALHOU 3: não-membro % | null %', v_e_nm, v_e_nm_null;
  end if;
  if v_e_viewer <> '42501 Seu papel neste workspace não permite resolver ou reabrir a conversa.'
     or v_e_viewer_null <> v_e_viewer or v_e_editor <> v_e_viewer then
    raise exception 'FALHOU 4: viewer % | null % editor %', v_e_viewer, v_e_viewer_null, v_e_editor;
  end if;
  if v_s3 is not true or v_s4 is not true or pg_temp.mw_conv(v_c1) is distinct from 'open:lead_replied:2'
     or (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r1) is distinct from v_r1_before then
    raise exception 'FALHOU 4: admin % %, conversa %', v_s3, v_s4, pg_temp.mw_conv(v_c1);
  end if;

  -- 5. resolver a conversa pausada (agent) não retoma a automação
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_s5 := manywolf.set_conversation_resolved(v_c3, true);
  reset role;
  if v_s5 is not true or pg_temp.mw_conv(v_c3) is distinct from 'closed:resolved:0'
     or (select c.automation_paused from manywolf.conversations c where c.id = v_c3) is not true then
    raise exception 'FALHOU 5: resolver a pausada % mudou a pausa, conversa %', v_s5, pg_temp.mw_conv(v_c3);
  end if;

  -- 6. ingest na conversa resolvida c2: o que não é mensagem nova do contato não reabre
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_e1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_ig), 'recipient', jsonb_build_object('id', v_tag || '_k2'),
    'timestamp', v_ms - 3000,
    'message', jsonb_build_object('mid', v_tag || '_e1', 'text', 'nosso', 'is_echo', true,
      'metadata', 'SENT_BY_AUTOMACOES')));
  if v_r->>'reason' is distinct from 'own_echo' then raise exception 'FALHOU 6: eco nosso %', v_r; end if;
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_e2', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_ig), 'recipient', jsonb_build_object('id', v_tag || '_k2'),
    'timestamp', v_ms - 2000,
    'message', jsonb_build_object('mid', v_tag || '_e2', 'text', 'humano pelo app', 'is_echo', true)));
  if v_r->>'result' is distinct from 'processed' or (v_r->>'conversation_id')::uuid is distinct from v_c2
     or v_r->>'event_kind' is not null then
    raise exception 'FALHOU 6: eco de humano %', v_r;
  end if;
  v_r := pg_temp.mw_ev('reaction:' || v_ig || ':' || v_tag || '_k2:' || v_tag || '_e2:react:' || v_ms, v_ig,
    jsonb_build_object('sender', jsonb_build_object('id', v_tag || '_k2'), 'recipient', jsonb_build_object('id', v_ig),
      'timestamp', v_ms - 1500,
      'reaction', jsonb_build_object('mid', v_tag || '_e2', 'action', 'react', 'reaction', 'love')));
  if v_r->>'reason' is distinct from 'reaction' then raise exception 'FALHOU 6: reação %', v_r; end if;
  v_r := pg_temp.mw_ev('seen:' || v_ig || ':' || v_tag || '_k2:' || v_tag || '_e2', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k2'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms - 1400, 'read', jsonb_build_object('mid', v_tag || '_e2')));
  if v_r->>'result' is distinct from 'processed' or v_r->>'reason' is not null then
    raise exception 'FALHOU 6: seen com mid %', v_r;
  end if;
  v_r := pg_temp.mw_ev('seen:' || v_ig || ':' || v_tag || '_k2:' || (v_ms - 1300), v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k2'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms - 1300, 'read', jsonb_build_object('watermark', v_ms - 1300)));
  if v_r->>'result' is distinct from 'processed' or v_r->>'reason' is not null then
    raise exception 'FALHOU 6: seen com watermark %', v_r;
  end if;
  v_r := pg_temp.mw_ev('message_deleted:' || v_ig || ':' || v_tag || '_e2', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k2'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms - 1200, 'message', jsonb_build_object('mid', v_tag || '_e2', 'is_deleted', true)));
  if v_r->>'result' is distinct from 'processed' or v_r->>'reason' is not null then
    raise exception 'FALHOU 6: message_deleted %', v_r;
  end if;
  v_r := pg_temp.mw_ev('comment:' || v_ig || ':' || v_tag || '_cm2', v_ig, jsonb_build_object(
    'field', 'comments', 'value', jsonb_build_object('id', v_tag || '_cm2', 'text', 'quero',
      'from', jsonb_build_object('id', v_tag || '_k2', 'username', v_tag || 'k2'),
      'media', jsonb_build_object('id', v_tag || '_media'))));
  if v_r->>'result' is distinct from 'processed' or v_r->>'event_kind' is distinct from 'comment'
     or (v_r->>'contact_id')::uuid is distinct from v_k2 then
    raise exception 'FALHOU 6: comentário %', v_r;
  end if;
  if pg_temp.mw_conv(v_c2) is distinct from 'closed:resolved:0' or pg_temp.mw_seq(v_c2) <> 0
     or (select m.direction || ':' || m.status from manywolf.messages m
         where m.provider = 'instagram' and m.provider_message_id = v_tag || '_e2') is distinct from 'outbound:deleted' then
    raise exception 'FALHOU 6: eventos que não são mensagem nova do contato reabriram ou faltou o eco, conversa %',
      pg_temp.mw_conv(v_c2);
  end if;

  -- 7. DM do contato reabre: open, lead_replied e 1 não lida
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_d1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k2'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms, 'message', jsonb_build_object('mid', v_tag || '_d1', 'text', 'teste b35')));
  v_dm := (v_r->>'webhook_event_id')::bigint;
  if v_r->>'result' is distinct from 'processed' or v_r->>'event_kind' is distinct from 'message'
     or (v_r->>'conversation_id')::uuid is distinct from v_c2 or pg_temp.mw_conv(v_c2) is distinct from 'open:lead_replied:1'
     or (select c.last_inbound_at = to_timestamp(v_ms::numeric / 1000) from manywolf.conversations c where c.id = v_c2)
        is not true
     or pg_temp.mw_seq(v_c2) <> 1 then
    raise exception 'FALHOU 7: DM % não reabriu, conversa %', v_r, pg_temp.mw_conv(v_c2);
  end if;

  -- 8. resolvida de novo (agent), reprocessar a DM não reabre nem muda a linha
  set local role authenticated;
  v_s6 := manywolf.set_conversation_resolved(v_c2, true);
  reset role;
  select c.ctid into v_ctid_before from manywolf.conversations c where c.id = v_c2;
  v_r := manywolf.ingest_ig_event(v_dm);
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_c2;
  if v_s6 is not true or v_r->>'result' is distinct from 'already_done' or v_r->>'event_kind' is distinct from 'message'
     or v_ctid_after is distinct from v_ctid_before or pg_temp.mw_conv(v_c2) is distinct from 'closed:resolved:1'
     or pg_temp.mw_seq(v_c2) <> 1 then
    raise exception 'FALHOU 8: resolver % e reprocessar %, conversa %', v_s6, v_r, pg_temp.mw_conv(v_c2);
  end if;

  -- 9. clique em botão (postback) reabre
  v_r := pg_temp.mw_ev('postback:' || v_ig || ':' || v_tag || '_p1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k2'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms + 1000,
    'postback', jsonb_build_object('mid', v_tag || '_p1', 'title', 'Quero o material', 'payload', v_tag || '_payload')));
  if v_r->>'result' is distinct from 'processed' or v_r->>'event_kind' is distinct from 'postback'
     or pg_temp.mw_conv(v_c2) is distinct from 'open:lead_replied:2' or pg_temp.mw_seq(v_c2) <> 2 then
    raise exception 'FALHOU 9: clique % não reabriu, conversa %', v_r, pg_temp.mw_conv(v_c2);
  end if;

  -- 9b. B3.5b, cada conversa começa resolvida: quick reply e resposta a story reabrem em lead_replied; a pausada e a
  -- atribuída reabrem em in_service, sem mudar pausa nem atribuição
  v_r := pg_temp.mw_ev('message:' || v_ig2 || ':' || v_tag || '_q1', v_ig2, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k4'), 'recipient', jsonb_build_object('id', v_ig2),
    'timestamp', v_ms, 'message', jsonb_build_object('mid', v_tag || '_q1', 'text', 'Sim',
      'quick_reply', jsonb_build_object('payload', v_tag || '_qr'))));
  if v_r->>'event_kind' is distinct from 'message' or (v_r->>'conversation_id')::uuid is distinct from v_c4
     or pg_temp.mw_conv(v_c4) is distinct from 'open:lead_replied:1' or pg_temp.mw_seq(v_c4) <> 1 then
    raise exception 'FALHOU 9b: quick reply % não reabriu, conversa %', v_r, pg_temp.mw_conv(v_c4);
  end if;
  v_r := pg_temp.mw_ev('message:' || v_ig2 || ':' || v_tag || '_s1', v_ig2, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k5'), 'recipient', jsonb_build_object('id', v_ig2),
    'timestamp', v_ms, 'message', jsonb_build_object('mid', v_tag || '_s1', 'text', 'amei',
      'reply_to', jsonb_build_object('story', jsonb_build_object('id', v_tag || '_story', 'url', 'https://example.com/s')))));
  if v_r->>'event_kind' is distinct from 'message' or (v_r->>'conversation_id')::uuid is distinct from v_c5
     or pg_temp.mw_conv(v_c5) is distinct from 'open:lead_replied:1' or pg_temp.mw_seq(v_c5) <> 1 then
    raise exception 'FALHOU 9b: resposta a story % não reabriu, conversa %', v_r, pg_temp.mw_conv(v_c5);
  end if;
  v_r := pg_temp.mw_ev('message:' || v_ig2 || ':' || v_tag || '_d6', v_ig2, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k6'), 'recipient', jsonb_build_object('id', v_ig2),
    'timestamp', v_ms, 'message', jsonb_build_object('mid', v_tag || '_d6', 'text', 'oi')));
  if (v_r->>'conversation_id')::uuid is distinct from v_c6 or pg_temp.mw_conv(v_c6) is distinct from 'open:in_service:1'
     or (select c.automation_paused from manywolf.conversations c where c.id = v_c6) is not true
     or pg_temp.mw_seq(v_c6) <> 1 then
    raise exception 'FALHOU 9b: pausada % não reabriu em in_service ou perdeu a pausa, conversa %', v_r,
      pg_temp.mw_conv(v_c6);
  end if;
  v_r := pg_temp.mw_ev('message:' || v_ig2 || ':' || v_tag || '_d7', v_ig2, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k7'), 'recipient', jsonb_build_object('id', v_ig2),
    'timestamp', v_ms, 'message', jsonb_build_object('mid', v_tag || '_d7', 'text', 'oi')));
  if (v_r->>'conversation_id')::uuid is distinct from v_c7 or pg_temp.mw_conv(v_c7) is distinct from 'open:in_service:1'
     or (select c.assigned_to from manywolf.conversations c where c.id = v_c7) is distinct from v_user
     or pg_temp.mw_seq(v_c7) <> 1 then
    raise exception 'FALHOU 9b: atribuída % não reabriu em in_service ou perdeu a atribuição, conversa %', v_r,
      pg_temp.mw_conv(v_c7);
  end if;

  -- 9c. B3.5b: fechar (agent) a conversa sem inbound (last_inbound_at nulo, inbound_seq 0 lido e conferido no UPDATE)
  set local role authenticated;
  v_s7 := manywolf.set_conversation_resolved(v_c8, true);
  reset role;
  if v_s7 is not true or pg_temp.mw_conv(v_c8) is distinct from 'closed:resolved:0' or pg_temp.mw_seq(v_c8) <> 0 then
    raise exception 'FALHOU 9c: fechar a conversa sem inbound %, conversa %', v_s7, pg_temp.mw_conv(v_c8);
  end if;

  -- 9d. B3.5c: em c4 (last_inbound_at = v_ms), cada tipo de mensagem nova do contato com sent_at igual e anterior. O
  -- agent fecha antes de cada uma (lê o inbound_seq atual: true); a mensagem não muda last_inbound_at, mas sobe
  -- inbound_seq em 1 e reabre: um fechar que tivesse lido o valor anterior não acharia a linha
  select c.last_inbound_at into v_li from manywolf.conversations c where c.id = v_c4;
  if v_li is distinct from to_timestamp(v_ms::numeric / 1000) then
    raise exception 'FALHOU 9d: last_inbound_at de partida %', v_li;
  end if;
  foreach v_kind in array array['dm', 'quick_reply', 'story', 'postback'] loop
    foreach v_ts in array array[v_ms, v_ms - 5000] loop
      set local role authenticated;
      v_s8 := manywolf.set_conversation_resolved(v_c4, true);
      reset role;
      v_seq := pg_temp.mw_seq(v_c4);
      v_r := pg_temp.mw_in(v_ig2, v_tag || '_k4', v_kind, v_tag || '_' || v_kind || '_' || v_ts, v_ts);
      if v_s8 is not true or v_r->>'result' is distinct from 'processed'
         or (v_r->>'conversation_id')::uuid is distinct from v_c4
         or pg_temp.mw_seq(v_c4) <> v_seq + 1
         or (select c.last_inbound_at from manywolf.conversations c where c.id = v_c4) is distinct from v_li
         or (select c.status from manywolf.conversations c where c.id = v_c4) is distinct from 'open' then
        raise exception 'FALHOU 9d: % com sent_at % ms do last_inbound_at (fechar %, inbound_seq % → %), conversa %',
          v_kind, v_ts - v_ms, v_s8, v_seq, pg_temp.mw_seq(v_c4), pg_temp.mw_conv(v_c4);
      end if;
    end loop;
  end loop;
  if pg_temp.mw_conv(v_c4) is distinct from 'open:lead_replied:9' or pg_temp.mw_seq(v_c4) <> 9 then
    raise exception 'FALHOU 9d: conversa no fim %, inbound_seq %', pg_temp.mw_conv(v_c4), pg_temp.mw_seq(v_c4);
  end if;

  -- 10. lista e contadores da conta (agent): c3 resolvida; c1 e c2 em lead_replied, com 2 não lidas cada
  set local role authenticated;
  v_list_resolved := manywolf.conversations_list(p_workspace_id => v_w1, p_account_id => v_acc, p_tab => 'resolved');
  v_list_replied := manywolf.conversations_list(p_workspace_id => v_w1, p_account_id => v_acc, p_tab => 'lead_replied');
  v_counters := manywolf.inbox_counters(v_w1, v_acc);
  reset role;
  if jsonb_array_length(v_list_resolved->'items') <> 1
     or (v_list_resolved->'items'->0->>'id')::uuid is distinct from v_c3
     or v_list_resolved->'items'->0->>'tab' is distinct from 'resolved' then
    raise exception 'FALHOU 10: lista resolved %', v_list_resolved;
  end if;
  if jsonb_array_length(v_list_replied->'items') <> 2
     or (select count(*) from jsonb_array_elements(v_list_replied->'items') i
         where (i->>'id')::uuid in (v_c1, v_c2) and i->>'tab' = 'lead_replied') <> 2 then
    raise exception 'FALHOU 10: lista lead_replied %', v_list_replied;
  end if;
  if v_counters->'tabs' is distinct from '{"awaiting_lead": {"total": 0, "unread": 0},
      "lead_replied": {"total": 2, "unread": 2}, "in_service": {"total": 0, "unread": 0},
      "resolved": {"total": 1, "unread": 0}}'::jsonb then
    raise exception 'FALHOU 10: contadores %', v_counters->'tabs';
  end if;

  -- 11. permissões, uma versão de cada, security definer com search_path vazio; a RPC só mexe no status
  if not has_function_privilege('authenticated', 'manywolf.set_conversation_resolved(uuid, boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.set_conversation_resolved(uuid, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_ig_event(bigint)', 'execute') then
    raise exception 'FALHOU 11: permissões';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('set_conversation_resolved', 'ingest_ig_event')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 2 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('set_conversation_resolved', 'ingest_ig_event')) <> 2 then
    raise exception 'FALHOU 11: versões';
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved'
               and p.prosrc ~* 'flow_runs|automation_paused|unread_count|assigned_to') then
    raise exception 'FALHOU 11: set_conversation_resolved mexe em mais que o status';
  end if;
  -- B3.5c, smoke estrutural (a corrida com duas conexões não roda aqui): o ingest sobe inbound_seq no UPDATE da conversa
  -- e o fechar lê inbound_seq com o workspace e exige o valor lido, sem citar mais last_inbound_at
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event'
                   and position('inbound_seq = c.inbound_seq + case when v_direction = ''inbound'' then 1 else 0 end'
                     in p.prosrc) > 0)
     or not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved'
                      and position('select c.workspace_id, c.inbound_seq into v_workspace_id, v_inbound_seq'
                        in p.prosrc) > 0
                      and position('and (not p_resolved or c.inbound_seq = v_inbound_seq)' in p.prosrc) > 0
                      and position('last_inbound_at' in p.prosrc) = 0) then
    raise exception 'FALHOU 11: smoke estrutural do inbound_seq no ingest e no fechar';
  end if;

  raise exception 'OK: resolver e reabrir do agent e do admin, repetição sem UPDATE, resolver sem mudar pausa, não lidas, atribuição nem run em waiting_input, p_resolved null, outro workspace, inexistente, nulo e não-membro com P0002 antes da validação, viewer e editor com 42501 antes da validação e sem mudar a conversa, resolver a pausada sem retomar, eco nosso, eco de humano, reação, seen com mid e com watermark, message_deleted e comentário sem reabrir, DM reabrindo em lead_replied, reprocessar a DM sem reabrir nem mudar a linha, clique em botão reabrindo, lista e contadores das abas resolved e lead_replied, permissões e versões, B3.5b: quick reply e resposta a story reabrindo em lead_replied, pausada e atribuída reabrindo em in_service sem mudar pausa nem atribuição, fechar a conversa sem inbound, B3.5c: inbound_seq subindo 1 em DM, quick reply, resposta a story e clique com sent_at igual e anterior ao last_inbound_at e reabrindo, sem subir em eco nosso, eco de humano, reação, seen, message_deleted, comentário nem reprocessamento, smoke estrutural do ingest e do fechar passaram (rollback proposital)';
end
$$;
