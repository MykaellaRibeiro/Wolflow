-- lead_engaged_at dos dois lados (B3.23, 20261117120000). Antes dela: PENDENTE. Depois, pelo ingest_ig_event e pelo
-- mark_message_sent, como o webhook e o worker gravam: a resposta do contato processada antes de a nossa ter sent_at
-- marca quando o mark_message_sent grava; o eco de humano processado depois da resposta marca; o toque em botão nosso
-- (quick reply e postback com o payload do motor, "p" + 20 hexadecimais) com horário da Meta anterior ao nosso sent_at
-- marca; o postback de fora (ice breaker, menu) antes da nossa mensagem não marca; a resposta que cita uma mensagem
-- nossa já enviada marca; a DM do contato realmente anterior à nossa não marca (regra da B3.15); a marca gravada não muda; a
-- regra do backfill (a mesma auxiliar, só em conversa sem marca) corrige a presa e não toca na marcada; a auxiliar não
-- age em conversa inexistente ou de outro workspace; o ingest e o mark_message_sent pegam o mesmo lock da conversa
-- (visto no pg_locks da própria transação); uma versão de cada, atributos e grants. Cada chamada e cada leitura em
-- comandos separados. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_ms bigint := (extract(epoch from now()) * 1000)::bigint;
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_c uuid;
  v_c2 uuid;
  v_k uuid;
  v_m uuid;
  v_r jsonb;
  v_eng timestamptz;
  v_ok boolean;
  v_n int;
  v_lock bigint;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged') then
    raise exception 'PENDENTE: lead_engaged_at dos dois lados ainda não aplicado (antes da 20261117120000)';
  end if;

  v_ig := v_tag || '_ig';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig) returning id into v_acc;

  -- evento gravado e processado pelo ingest
  create function pg_temp.mw_ev(p_event_id text, p_entry text, p_event jsonb) returns jsonb
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', p_event_id, jsonb_build_object('entry_id', p_entry, 'entry_time', null, 'event', p_event))
    returning id into v_id;
    return manywolf.ingest_ig_event(v_id);
  end $f$;

  -- mensagem nova do contato: dm, quick_reply, postback (botão nosso: payload do motor, "p" + 20 hexadecimais),
  -- postback_fora (ice breaker ou menu, payload de fora) ou reply (cita p_ref, o mid de uma mensagem nossa)
  create function pg_temp.mw_in(p_entry text, p_sender text, p_kind text, p_mid text, p_ts bigint, p_ref text default null)
  returns jsonb language sql as $f$
    select pg_temp.mw_ev(case when p_kind like 'postback%' then 'postback:' else 'message:' end || p_entry || ':' || p_mid,
      p_entry, jsonb_build_object('sender', jsonb_build_object('id', p_sender),
        'recipient', jsonb_build_object('id', p_entry), 'timestamp', p_ts)
      || case p_kind
           when 'postback' then jsonb_build_object('postback',
             jsonb_build_object('mid', p_mid, 'title', 'Quero o guia', 'payload', 'p' || substr(md5(p_mid), 1, 20)))
           when 'postback_fora' then jsonb_build_object('postback',
             jsonb_build_object('mid', p_mid, 'title', 'Qual o preço?', 'payload', 'ICE_BREAKER_PRECO'))
           when 'quick_reply' then jsonb_build_object('message',
             jsonb_build_object('mid', p_mid, 'text', 'Sim', 'quick_reply', jsonb_build_object('payload', p_mid || '_qr')))
           when 'reply' then jsonb_build_object('message',
             jsonb_build_object('mid', p_mid, 'text', 'esse', 'reply_to', jsonb_build_object('mid', p_ref)))
           else jsonb_build_object('message', jsonb_build_object('mid', p_mid, 'text', 'oi'))
         end)
  $f$;

  -- eco de humano (mensagem nossa pelo app, sem o nosso metadata): da conta para o contato
  create function pg_temp.mw_echo(p_entry text, p_contact text, p_mid text, p_ts bigint) returns jsonb
  language sql as $f$
    select pg_temp.mw_ev('message:' || p_entry || ':' || p_mid, p_entry, jsonb_build_object(
      'sender', jsonb_build_object('id', p_entry), 'recipient', jsonb_build_object('id', p_contact), 'timestamp', p_ts,
      'message', jsonb_build_object('mid', p_mid, 'text', 'resposta pelo app', 'is_echo', true)))
  $f$;

  -- mensagem nossa como o worker grava: linha sending (sem sent_at) e, depois, mark_message_sent
  create function pg_temp.mw_sending(p_conv uuid) returns uuid language plpgsql as $f$
  declare v_id uuid; v_w uuid;
  begin
    select c.workspace_id into v_w from manywolf.conversations c where c.id = p_conv;
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider)
    values (v_w, p_conv, 'outbound', 'nossa', 'sending', 'instagram') returning id into v_id;
    return v_id;
  end $f$;

  create function pg_temp.mw_conv(p_w uuid, p_acc uuid, p_ext text) returns uuid language plpgsql as $f$
  begin
    return manywolf.upsert_ig_conversation(p_w, p_acc, manywolf.upsert_ig_contact(p_w, p_ext, null));
  end $f$;

  create function pg_temp.mw_eng(p_id uuid) returns timestamptz language sql as $f$
    select c.lead_engaged_at from manywolf.conversations c where c.id = p_id
  $f$;

  create function pg_temp.mw_at(p_ms bigint) returns timestamptz language sql as $f$
    select to_timestamp(p_ms::numeric / 1000)
  $f$;

  -- 1. a resposta do contato chega antes de a nossa ter sent_at: o ingest não marca; o mark_message_sent marca com o
  -- horário da resposta
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k1');
  v_m := pg_temp.mw_sending(v_c);
  v_r := pg_temp.mw_in(v_ig, v_tag || '_k1', 'dm', v_tag || '_i1', v_ms - 30000);
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is not null then raise exception 'FALHOU 1: marcou sem mensagem nossa enviada (%)', v_eng; end if;
  perform manywolf.mark_message_sent(v_m, v_tag || '_o1', pg_temp.mw_at(v_ms - 40000));
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is distinct from pg_temp.mw_at(v_ms - 30000) then
    raise exception 'FALHOU 1: depois do mark_message_sent, marca % (esperado o horário da resposta)', v_eng;
  end if;

  -- 5. marca gravada não muda: um toque mais antigo que chega depois não troca a marca
  v_r := pg_temp.mw_in(v_ig, v_tag || '_k1', 'quick_reply', v_tag || '_i1b', v_ms - 45000);
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is distinct from pg_temp.mw_at(v_ms - 30000) then raise exception 'FALHOU 5: a marca mudou para %', v_eng; end if;
  v_ok := manywolf.refresh_lead_engaged(v_c, v_w1);
  v_eng := pg_temp.mw_eng(v_c);
  if v_ok or v_eng is distinct from pg_temp.mw_at(v_ms - 30000) then
    raise exception 'FALHOU 5: a auxiliar mexeu na marca gravada (%, %)', v_ok, v_eng;
  end if;

  -- 2. eco de humano processado depois da resposta do contato: marca com o horário da resposta
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k2');
  v_r := pg_temp.mw_in(v_ig, v_tag || '_k2', 'dm', v_tag || '_i2', v_ms - 20000);
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is not null then raise exception 'FALHOU 2: marcou antes do eco (%)', v_eng; end if;
  v_r := pg_temp.mw_echo(v_ig, v_tag || '_k2', v_tag || '_e2', v_ms - 25000);
  v_eng := pg_temp.mw_eng(v_c);
  if v_r->>'result' is distinct from 'processed' or v_eng is distinct from pg_temp.mw_at(v_ms - 20000) then
    raise exception 'FALHOU 2: eco % e marca % (esperado o horário da resposta)', v_r->>'result', v_eng;
  end if;

  -- 3. toque em botão com horário da Meta anterior ao nosso sent_at (o do worker é o now() do apply): marca com o
  -- horário do toque; quick reply e postback
  foreach v_r in array array['{"k": "quick_reply"}'::jsonb, '{"k": "postback"}'::jsonb] loop
    v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k3' || (v_r->>'k'));
    v_m := pg_temp.mw_sending(v_c);
    perform pg_temp.mw_in(v_ig, v_tag || '_k3' || (v_r->>'k'), v_r->>'k', v_tag || '_i3' || (v_r->>'k'), v_ms - 15000);
    v_eng := pg_temp.mw_eng(v_c);
    if v_eng is not null then raise exception 'FALHOU 3 %: marcou sem mensagem nossa enviada', v_r->>'k'; end if;
    perform manywolf.mark_message_sent(v_m, v_tag || '_o3' || (v_r->>'k'), pg_temp.mw_at(v_ms - 10000));
    v_eng := pg_temp.mw_eng(v_c);
    if v_eng is distinct from pg_temp.mw_at(v_ms - 15000) then
      raise exception 'FALHOU 3 %: marca % (esperado o horário do toque)', v_r->>'k', v_eng;
    end if;
  end loop;

  -- 3b. resposta que cita uma mensagem nossa já enviada, com horário anterior ao nosso sent_at: marca
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k3r');
  v_m := pg_temp.mw_sending(v_c);
  perform manywolf.mark_message_sent(v_m, v_tag || '_o3r', pg_temp.mw_at(v_ms - 5000));
  v_r := pg_temp.mw_in(v_ig, v_tag || '_k3r', 'reply', v_tag || '_i3r', v_ms - 8000, v_tag || '_o3r');
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is distinct from pg_temp.mw_at(v_ms - 8000) then
    raise exception 'FALHOU 3b: marca % (esperado o horário da resposta que cita a nossa)', v_eng;
  end if;
  -- e a que cita um mid que não é nosso, com horário anterior, não marca
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k3x');
  v_m := pg_temp.mw_sending(v_c);
  perform manywolf.mark_message_sent(v_m, v_tag || '_o3x', pg_temp.mw_at(v_ms - 5000));
  v_r := pg_temp.mw_in(v_ig, v_tag || '_k3x', 'reply', v_tag || '_i3x', v_ms - 8000, v_tag || '_outro_mid');
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is not null then raise exception 'FALHOU 3b: resposta a um mid que não é nosso marcou (%)', v_eng; end if;

  -- 3c. postback de fora (ice breaker, menu) antes da nossa mensagem: segue a regra de sent_at e não marca; e um
  -- payload parecido com o nosso, mas fora do formato, também não
  foreach v_r in array array['{"k": "postback_fora"}'::jsonb] loop
    v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k3f');
    perform pg_temp.mw_in(v_ig, v_tag || '_k3f', v_r->>'k', v_tag || '_i3f', v_ms - 15000);
    v_m := pg_temp.mw_sending(v_c);
    perform manywolf.mark_message_sent(v_m, v_tag || '_o3f', pg_temp.mw_at(v_ms - 10000));
    v_eng := pg_temp.mw_eng(v_c);
    if v_eng is not null then raise exception 'FALHOU 3c: postback de fora antes da nossa marcou (%)', v_eng; end if;
  end loop;
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k3g');
  perform pg_temp.mw_ev('postback:' || v_ig || ':' || v_tag || '_i3g', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_k3g'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms - 15000, 'postback', jsonb_build_object('mid', v_tag || '_i3g', 'title', 'Menu',
      'payload', 'P0123456789ABCDEF0123')));
  v_m := pg_temp.mw_sending(v_c);
  perform manywolf.mark_message_sent(v_m, v_tag || '_o3g', pg_temp.mw_at(v_ms - 10000));
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is not null then raise exception 'FALHOU 3c: postback fora do formato nosso marcou (%)', v_eng; end if;

  -- 4. DM do contato realmente anterior à nossa (texto solto): não marca, nem no ingest nem no mark_message_sent
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k4');
  v_r := pg_temp.mw_in(v_ig, v_tag || '_k4', 'dm', v_tag || '_i4', v_ms - 60000);
  v_m := pg_temp.mw_sending(v_c);
  perform manywolf.mark_message_sent(v_m, v_tag || '_o4', pg_temp.mw_at(v_ms - 50000));
  v_eng := pg_temp.mw_eng(v_c);
  if v_eng is not null then raise exception 'FALHOU 4: DM anterior à nossa marcou (%)', v_eng; end if;

  -- 6. backfill (a mesma auxiliar, só em conversa sem marca): a presa é corrigida; a marcada não muda
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k6a');
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
    sent_at)
  values (v_w1, v_c, 'outbound', 'nossa', 'sent', 'instagram', v_tag || '_o6a', pg_temp.mw_at(v_ms - 90000)),
         (v_w1, v_c, 'inbound', 'oi', 'received', 'instagram', v_tag || '_i6a', pg_temp.mw_at(v_ms - 80000));
  v_c2 := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k6b');
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
    sent_at)
  values (v_w1, v_c2, 'outbound', 'nossa', 'sent', 'instagram', v_tag || '_o6b', pg_temp.mw_at(v_ms - 90000)),
         (v_w1, v_c2, 'inbound', 'oi', 'received', 'instagram', v_tag || '_i6b', pg_temp.mw_at(v_ms - 85000));
  update manywolf.conversations c set lead_engaged_at = pg_temp.mw_at(v_ms - 70000) where c.id = v_c2;
  if pg_temp.mw_eng(v_c) is not null then raise exception 'FALHOU 6: a conversa presa já tinha marca'; end if;
  select count(*) into v_n
  from manywolf.conversations c
  where c.id in (v_c, v_c2) and c.channel = 'instagram' and c.lead_engaged_at is null
    and manywolf.refresh_lead_engaged(c.id, c.workspace_id);
  if v_n <> 1 or pg_temp.mw_eng(v_c) is distinct from pg_temp.mw_at(v_ms - 80000) then
    raise exception 'FALHOU 6: backfill marcou % (presa com %)', v_n, pg_temp.mw_eng(v_c);
  end if;
  v_ok := manywolf.refresh_lead_engaged(v_c2, v_w1);
  if v_ok or pg_temp.mw_eng(v_c2) is distinct from pg_temp.mw_at(v_ms - 70000) then
    raise exception 'FALHOU 6: a marcada mudou para %', pg_temp.mw_eng(v_c2);
  end if;

  -- 7. tentar furar: conversa inexistente ou de outro workspace não é tocada (só existe conversa do Instagram: a check
  -- conversations_account_by_channel_check; o mark_message_sent recusa conversa sem conta do Instagram com 22023)
  v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_k7');
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
    sent_at)
  values (v_w1, v_c, 'outbound', 'nossa', 'sent', 'instagram', v_tag || '_o7', pg_temp.mw_at(v_ms - 90000)),
         (v_w1, v_c, 'inbound', 'oi', 'received', 'instagram', v_tag || '_i7', pg_temp.mw_at(v_ms - 80000));
  if manywolf.refresh_lead_engaged(gen_random_uuid(), v_w1) or manywolf.refresh_lead_engaged(v_c, v_w2) then
    raise exception 'FALHOU 7: a auxiliar agiu em conversa inexistente ou com outro workspace';
  end if;
  if pg_temp.mw_eng(v_c) is not null then raise exception 'FALHOU 7: marcou pela chamada com outro workspace'; end if;

  -- 8. o mark_message_sent e o ingest pegam o mesmo lock da conversa (conta + contato), visto no pg_locks desta
  -- transação; com ele, o ingest e o mark_message_sent da mesma conversa rodam um depois do outro
  select ct.id into v_k from manywolf.contacts ct
  join manywolf.contact_channels cc on cc.contact_id = ct.id and cc.workspace_id = ct.workspace_id
  where ct.workspace_id = v_w1 and cc.external_id = v_tag || '_k1';
  v_lock := hashtextextended(v_acc::text || ':' || v_k::text, 0);
  if not exists (select 1 from pg_catalog.pg_locks l
                 where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.granted
                   and ((l.classid::bigint << 32) | l.objid::bigint) = v_lock) then
    raise exception 'FALHOU 8: o lock da conversa não está com a transação depois do ingest e do mark_message_sent';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'mark_message_sent')
        and position('pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || '':'' || v_contact_id::text, 0))'
                     in p.prosrc) > 0) <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'upsert_ig_conversation'
                      and position('pg_advisory_xact_lock(hashtextextended(p_ig_account_id::text || '':'' || p_contact_id::text, 0))'
                                   in p.prosrc) > 0) then
    raise exception 'FALHOU 8: a chave do lock da conversa não é a mesma no ingest (upsert_ig_conversation) e no mark_message_sent';
  end if;

  -- 9. uma versão de cada, atributos e grants; a auxiliar sem grant e chamada pelas duas
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('refresh_lead_engaged', 'ingest_ig_event', 'mark_message_sent');
  if v_n <> 3
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged'
                      and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_conversation_id uuid, p_workspace_id uuid'
                      and not p.prosecdef and p.proconfig = array['search_path=""'])
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'mark_message_sent') and p.prosecdef
           and p.proconfig = array['search_path=""']
           and position('perform manywolf.refresh_lead_engaged(v_conversation_id, v_workspace_id);' in p.prosrc) > 0) <> 2 then
    raise exception 'FALHOU 9: versões ou atributos (% funções)', v_n;
  end if;
  if has_function_privilege('anon', 'manywolf.refresh_lead_engaged(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.refresh_lead_engaged(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.refresh_lead_engaged(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.mark_message_sent(uuid, text, timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.mark_message_sent(uuid, text, timestamptz)', 'execute') then
    raise exception 'FALHOU 9: grants';
  end if;

  raise exception 'OK: resposta antes do nosso sent_at marcada pelo mark_message_sent, eco de humano depois da resposta marcando, toque em botão nosso (quick reply e postback com o payload do motor) com horário anterior ao nosso marcando, postback de fora (ice breaker) e fora do formato antes da nossa sem marcar, resposta que cita a nossa marcando e a que cita outro mid não, DM anterior à nossa sem marcar, marca gravada sem mudar, backfill corrigindo a presa sem tocar na marcada, auxiliar sem efeito em conversa inexistente ou de outro workspace, mesmo lock da conversa no ingest e no mark_message_sent, versões, atributos e grants passaram (rollback proposital)';
end
$$;
