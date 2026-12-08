-- Coluna do kanban (B3.15): lead_replied = o contato mandou mensagem nova depois de uma nossa já enviada, para sempre;
-- awaiting_lead = o resto; in_service e resolved vencem. Pelo ingest_ig_event e pelo mark_message_sent, como o webhook
-- e o worker gravam: comentário com resposta da automação fica em awaiting_lead; clique vai para lead_replied e fica
-- quando a automação manda o link; lead que começou por DM fica em awaiting_lead com a nossa resposta e vai para
-- lead_replied quando responde; quick reply, resposta a story e eco de humano (mensagem nossa pelo app); DM atrasada
-- com sent_at anterior à nossa não marca; mensagem nossa sem envio (sending, failed) não conta; comentário depois da
-- nossa não conta; pausa, atribuição e resolvida vencem; reabrir (RPC e DM) mantém a marca; reprocessar o evento e o
-- mesmo mid em outro evento não mudam a linha; contadores = lista página a página, por conta e no workspace; coluna,
-- grants, versões e smoke estrutural do ingest.
-- O usuário é um que já existe em auth.users (agent em w1). As contas de w1 têm ig_user_id próprio do teste.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_ig text;
  v_ms bigint := (extract(epoch from now()) * 1000)::bigint;
  v_user uuid;
  v_w1 uuid;
  v_acc uuid;
  v_acc2 uuid;
  v_ka uuid; v_kc uuid; v_kd uuid; v_kg uuid;
  v_ca uuid; v_cb uuid; v_cc uuid; v_cd uuid; v_ce uuid; v_cf uuid; v_cg uuid;
  v_r jsonb;
  v_click bigint;
  v_seq bigint;
  v_ctid_before tid;
  v_ctid_after tid;
  v_s1 boolean; v_s2 boolean; v_s3 boolean;
  v_acc_f uuid;
  v_tab text;
  v_cursor text;
  v_j jsonb;
  v_total int;
  v_unread int;
  v_pages int;
  v_bad int;
  v_list_tabs jsonb;
  v_counters jsonb;
  v_expected jsonb;
  v_n int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  v_ig := v_tag || '_ig1';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_ig) returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig2') returning id into v_acc2;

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

  -- mensagem nova do contato para a conta: dm, quick_reply, story (resposta a story) ou postback (clique)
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

  -- comentário do contato num post
  create function pg_temp.mw_comment(p_entry text, p_sender text, p_cid text) returns jsonb
  language sql as $f$
    select pg_temp.mw_ev('comment:' || p_entry || ':' || p_cid, p_entry, jsonb_build_object(
      'field', 'comments', 'value', jsonb_build_object('id', p_cid, 'text', 'quero',
        'from', jsonb_build_object('id', p_sender, 'username', p_sender),
        'media', jsonb_build_object('id', p_cid || '_media'))))
  $f$;

  -- mensagem nossa (automação ou equipe) como o worker grava: linha sending e mark_message_sent com o mid da Meta
  create function pg_temp.mw_out(p_conv uuid, p_mid text, p_ts bigint) returns text
  language plpgsql as $f$
  declare v_id uuid; v_w uuid;
  begin
    select c.workspace_id into v_w from manywolf.conversations c where c.id = p_conv;
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider)
    values (v_w, p_conv, 'outbound', 'nossa ' || p_mid, 'sending', 'instagram') returning id into v_id;
    return manywolf.mark_message_sent(v_id, p_mid, to_timestamp(p_ts::numeric / 1000));
  end $f$;

  -- status:aba da conversa
  create function pg_temp.mw_tab(p_id uuid) returns text language sql as $f$
    select c.status || ':' || manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at)
    from manywolf.conversations c where c.id = p_id
  $f$;

  create function pg_temp.mw_eng(p_id uuid) returns timestamptz language sql as $f$
    select c.lead_engaged_at from manywolf.conversations c where c.id = p_id
  $f$;

  create function pg_temp.mw_at(p_ms bigint) returns timestamptz language sql as $f$
    select to_timestamp(p_ms::numeric / 1000)
  $f$;

  -- 1. comentário + private reply da automação: awaiting_lead; clique: lead_replied; a automação manda o link:
  -- continua lead_replied com a mesma marca
  v_r := pg_temp.mw_comment(v_ig, v_tag || '_ka', v_tag || '_cma');
  v_ka := (v_r->>'contact_id')::uuid;
  if v_r->>'event_kind' is distinct from 'comment' or v_ka is null
     or exists (select 1 from manywolf.conversations c where c.contact_id = v_ka) then
    raise exception 'FALHOU 1: comentário %', v_r;
  end if;
  v_ca := manywolf.upsert_ig_conversation(v_w1, v_acc, v_ka);
  perform pg_temp.mw_out(v_ca, v_tag || '_oa1', v_ms - 50000);
  if pg_temp.mw_tab(v_ca) is distinct from 'open:awaiting_lead' or pg_temp.mw_eng(v_ca) is not null then
    raise exception 'FALHOU 1: depois da resposta da automação %', pg_temp.mw_tab(v_ca);
  end if;
  v_r := pg_temp.mw_in(v_ig, v_tag || '_ka', 'postback', v_tag || '_pa1', v_ms - 40000);
  v_click := (v_r->>'webhook_event_id')::bigint;
  if v_r->>'event_kind' is distinct from 'postback' or (v_r->>'conversation_id')::uuid is distinct from v_ca
     or pg_temp.mw_tab(v_ca) is distinct from 'open:lead_replied'
     or pg_temp.mw_eng(v_ca) is distinct from pg_temp.mw_at(v_ms - 40000) then
    raise exception 'FALHOU 1: clique %, conversa %, marca %', v_r, pg_temp.mw_tab(v_ca), pg_temp.mw_eng(v_ca);
  end if;
  perform pg_temp.mw_out(v_ca, v_tag || '_oa2', v_ms - 30000);
  if pg_temp.mw_tab(v_ca) is distinct from 'open:lead_replied'
     or pg_temp.mw_eng(v_ca) is distinct from pg_temp.mw_at(v_ms - 40000)
     or (select c.last_inbound_at < c.last_message_at from manywolf.conversations c where c.id = v_ca) is not true then
    raise exception 'FALHOU 1: link da automação tirou de lead_replied: %', pg_temp.mw_tab(v_ca);
  end if;

  -- 2. reprocessar o clique (already_done) e o mesmo mid em outro evento (inserção em conflito): a linha não muda
  select c.ctid, c.inbound_seq into v_ctid_before, v_seq from manywolf.conversations c where c.id = v_ca;
  v_r := manywolf.ingest_ig_event(v_click);
  if v_r->>'result' is distinct from 'already_done' then raise exception 'FALHOU 2: reprocessar %', v_r; end if;
  v_r := pg_temp.mw_ev('postback:' || v_ig || ':' || v_tag || '_pa1:dup', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_tag || '_ka'), 'recipient', jsonb_build_object('id', v_ig),
    'timestamp', v_ms - 1000,
    'postback', jsonb_build_object('mid', v_tag || '_pa1', 'title', 'Quero o material', 'payload', 'x')));
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_ca;
  if v_r->>'result' is distinct from 'processed' or v_ctid_after is distinct from v_ctid_before
     or pg_temp.mw_eng(v_ca) is distinct from pg_temp.mw_at(v_ms - 40000)
     or (select c.inbound_seq from manywolf.conversations c where c.id = v_ca) <> v_seq then
    raise exception 'FALHOU 2: mesmo mid em outro evento % mudou a linha', v_r;
  end if;

  -- 3. lead que começou por DM: awaiting_lead; nossa resposta: awaiting_lead; DM atrasada com sent_at anterior à nossa:
  -- não marca; ele responde: lead_replied
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kb', 'dm', v_tag || '_db1', v_ms - 60000);
  v_cb := (v_r->>'conversation_id')::uuid;
  if v_cb is null or pg_temp.mw_tab(v_cb) is distinct from 'open:awaiting_lead' or pg_temp.mw_eng(v_cb) is not null then
    raise exception 'FALHOU 3: DM inicial %, conversa %', v_r, pg_temp.mw_tab(v_cb);
  end if;
  perform pg_temp.mw_out(v_cb, v_tag || '_ob1', v_ms - 50000);
  if pg_temp.mw_tab(v_cb) is distinct from 'open:awaiting_lead' then
    raise exception 'FALHOU 3: nossa resposta %', pg_temp.mw_tab(v_cb);
  end if;
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kb', 'dm', v_tag || '_db0', v_ms - 55000);
  if v_r->>'result' is distinct from 'processed' or pg_temp.mw_tab(v_cb) is distinct from 'open:awaiting_lead'
     or pg_temp.mw_eng(v_cb) is not null then
    raise exception 'FALHOU 3: DM atrasada anterior à nossa marcou: %', pg_temp.mw_tab(v_cb);
  end if;
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kb', 'dm', v_tag || '_db2', v_ms - 40000);
  if pg_temp.mw_tab(v_cb) is distinct from 'open:lead_replied'
     or pg_temp.mw_eng(v_cb) is distinct from pg_temp.mw_at(v_ms - 40000) then
    raise exception 'FALHOU 3: resposta do lead %, marca %', pg_temp.mw_tab(v_cb), pg_temp.mw_eng(v_cb);
  end if;

  -- 4. quick reply e resposta a story depois da nossa marcam
  v_r := pg_temp.mw_comment(v_ig, v_tag || '_kc', v_tag || '_cmc');
  v_kc := (v_r->>'contact_id')::uuid;
  v_cc := manywolf.upsert_ig_conversation(v_w1, v_acc, v_kc);
  perform pg_temp.mw_out(v_cc, v_tag || '_oc1', v_ms - 50000);
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kc', 'quick_reply', v_tag || '_qc1', v_ms - 40000);
  if pg_temp.mw_tab(v_cc) is distinct from 'open:lead_replied' then
    raise exception 'FALHOU 4: quick reply %', pg_temp.mw_tab(v_cc);
  end if;
  v_r := pg_temp.mw_comment(v_ig, v_tag || '_kd', v_tag || '_cmd');
  v_kd := (v_r->>'contact_id')::uuid;
  v_cd := manywolf.upsert_ig_conversation(v_w1, v_acc, v_kd);
  perform pg_temp.mw_out(v_cd, v_tag || '_od1', v_ms - 50000);
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kd', 'story', v_tag || '_sd1', v_ms - 40000);
  if pg_temp.mw_tab(v_cd) is distinct from 'open:lead_replied' then
    raise exception 'FALHOU 4: resposta a story %', pg_temp.mw_tab(v_cd);
  end if;

  -- 5. eco de humano (mensagem nossa pelo app) conta como nossa
  v_r := pg_temp.mw_in(v_ig, v_tag || '_ke', 'dm', v_tag || '_de1', v_ms - 60000);
  v_ce := (v_r->>'conversation_id')::uuid;
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_he1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_ig), 'recipient', jsonb_build_object('id', v_tag || '_ke'),
    'timestamp', v_ms - 50000,
    'message', jsonb_build_object('mid', v_tag || '_he1', 'text', 'humano pelo app', 'is_echo', true)));
  if (v_r->>'conversation_id')::uuid is distinct from v_ce or pg_temp.mw_tab(v_ce) is distinct from 'open:awaiting_lead' then
    raise exception 'FALHOU 5: eco de humano %, conversa %', v_r, pg_temp.mw_tab(v_ce);
  end if;
  v_r := pg_temp.mw_in(v_ig, v_tag || '_ke', 'dm', v_tag || '_de2', v_ms - 40000);
  if pg_temp.mw_tab(v_ce) is distinct from 'open:lead_replied' then
    raise exception 'FALHOU 5: resposta depois do eco de humano %', pg_temp.mw_tab(v_ce);
  end if;

  -- 6. mensagem nossa sem envio (sending e failed, sent_at nulo) não conta
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kf', 'dm', v_tag || '_df1', v_ms - 60000);
  v_cf := (v_r->>'conversation_id')::uuid;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider)
  values (v_w1, v_cf, 'outbound', 'presa', 'sending', 'instagram'), (v_w1, v_cf, 'outbound', 'falhou', 'failed', 'instagram');
  v_r := pg_temp.mw_in(v_ig, v_tag || '_kf', 'dm', v_tag || '_df2', v_ms - 40000);
  if pg_temp.mw_tab(v_cf) is distinct from 'open:awaiting_lead' or pg_temp.mw_eng(v_cf) is not null then
    raise exception 'FALHOU 6: mensagem sem envio contou: %', pg_temp.mw_tab(v_cf);
  end if;

  -- 7. comentário depois da nossa não conta
  v_r := pg_temp.mw_comment(v_ig, v_tag || '_kg', v_tag || '_cmg1');
  v_kg := (v_r->>'contact_id')::uuid;
  v_cg := manywolf.upsert_ig_conversation(v_w1, v_acc, v_kg);
  perform pg_temp.mw_out(v_cg, v_tag || '_og1', v_ms - 50000);
  v_r := pg_temp.mw_comment(v_ig, v_tag || '_kg', v_tag || '_cmg2');
  if v_r->>'event_kind' is distinct from 'comment' or pg_temp.mw_tab(v_cg) is distinct from 'open:awaiting_lead'
     or pg_temp.mw_eng(v_cg) is not null then
    raise exception 'FALHOU 7: comentário contou: %', pg_temp.mw_tab(v_cg);
  end if;

  -- 8. precedência em ca (engajada): pausa e atribuição dão in_service; resolver dá resolved; reabrir pela RPC e por DM
  -- volta a lead_replied com a mesma marca
  update manywolf.conversations c set automation_paused = true where c.id = v_ca;
  if pg_temp.mw_tab(v_ca) is distinct from 'open:in_service' then raise exception 'FALHOU 8: pausada %', pg_temp.mw_tab(v_ca); end if;
  update manywolf.conversations c set automation_paused = false, assigned_to = v_user where c.id = v_ca;
  if pg_temp.mw_tab(v_ca) is distinct from 'open:in_service' then raise exception 'FALHOU 8: atribuída %', pg_temp.mw_tab(v_ca); end if;
  update manywolf.conversations c set assigned_to = null where c.id = v_ca;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_s1 := manywolf.set_conversation_resolved(v_ca, true);
  reset role;
  if v_s1 is not true or pg_temp.mw_tab(v_ca) is distinct from 'closed:resolved' then
    raise exception 'FALHOU 8: resolver % %', v_s1, pg_temp.mw_tab(v_ca);
  end if;
  update manywolf.conversations c set automation_paused = true where c.id = v_ca;
  if pg_temp.mw_tab(v_ca) is distinct from 'closed:resolved' then
    raise exception 'FALHOU 8: resolved não venceu a pausa %', pg_temp.mw_tab(v_ca);
  end if;
  update manywolf.conversations c set automation_paused = false where c.id = v_ca;
  set local role authenticated;
  v_s2 := manywolf.set_conversation_resolved(v_ca, false);
  reset role;
  if v_s2 is not true or pg_temp.mw_tab(v_ca) is distinct from 'open:lead_replied'
     or pg_temp.mw_eng(v_ca) is distinct from pg_temp.mw_at(v_ms - 40000) then
    raise exception 'FALHOU 8: reabrir pela RPC % %', v_s2, pg_temp.mw_tab(v_ca);
  end if;
  set local role authenticated;
  v_s3 := manywolf.set_conversation_resolved(v_ca, true);
  reset role;
  v_r := pg_temp.mw_in(v_ig, v_tag || '_ka', 'dm', v_tag || '_da9', v_ms - 20000);
  if v_s3 is not true or pg_temp.mw_tab(v_ca) is distinct from 'open:lead_replied'
     or pg_temp.mw_eng(v_ca) is distinct from pg_temp.mw_at(v_ms - 40000) then
    raise exception 'FALHOU 8: reabrir por DM % %, marca %', v_s3, pg_temp.mw_tab(v_ca), pg_temp.mw_eng(v_ca);
  end if;
  -- não engajada pausada: in_service; despausada: awaiting_lead
  update manywolf.conversations c set automation_paused = true where c.id = v_cg;
  if pg_temp.mw_tab(v_cg) is distinct from 'open:in_service' then raise exception 'FALHOU 8: cg pausada %', pg_temp.mw_tab(v_cg); end if;
  update manywolf.conversations c set automation_paused = false where c.id = v_cg;

  -- 9. contadores = lista página a página (agent), na conta 2 com 75 conversas misturadas e no workspace inteiro
  insert into manywolf.contacts (workspace_id, name, username)
  select v_w1, 'Pag ' || g, v_tag || '_p' || g from generate_series(1, 75) g;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, automation_paused, status, lead_engaged_at)
  select v_w1, ct.id, 'instagram', v_acc2, now() - make_interval(mins => g), now() - make_interval(mins => g + (g % 2)),
    g % 2, g % 7 = 0, case when g % 11 = 0 then 'closed' else 'open' end,
    case when g % 3 = 0 then now() - make_interval(mins => g) end
  from generate_series(1, 75) g
  join manywolf.contacts ct on ct.workspace_id = v_w1 and ct.username = v_tag || '_p' || g;

  v_list_tabs := '{}'::jsonb;
  v_bad := 0;
  set local role authenticated;
  foreach v_acc_f in array array[v_acc2, null] loop
    foreach v_tab in array array['awaiting_lead', 'lead_replied', 'in_service', 'resolved'] loop
      v_cursor := null; v_total := 0; v_unread := 0; v_pages := 0;
      loop
        v_j := manywolf.conversations_list(v_w1, v_acc_f, v_tab, null, null, null, null, v_cursor);
        v_total := v_total + jsonb_array_length(v_j->'items');
        v_unread := v_unread + (select count(*) from jsonb_array_elements(v_j->'items') x where (x->>'unread_count')::int > 0);
        v_bad := v_bad + (select count(*) from jsonb_array_elements(v_j->'items') x where x->>'tab' is distinct from v_tab);
        v_cursor := v_j->>'next_cursor';
        v_pages := v_pages + 1;
        exit when v_cursor is null or v_pages > 20;
      end loop;
      v_list_tabs := v_list_tabs || jsonb_build_object(coalesce(v_acc_f::text, 'w1'),
        coalesce(v_list_tabs->(coalesce(v_acc_f::text, 'w1')), '{}'::jsonb)
        || jsonb_build_object(v_tab, jsonb_build_object('total', v_total, 'unread', v_unread)));
    end loop;
    v_counters := manywolf.inbox_counters(v_w1, v_acc_f);
    if v_counters->'tabs' is distinct from v_list_tabs->(coalesce(v_acc_f::text, 'w1')) then
      reset role;
      raise exception 'FALHOU 9: contadores % e lista % (conta %)', v_counters->'tabs',
        v_list_tabs->(coalesce(v_acc_f::text, 'w1')), v_acc_f;
    end if;
  end loop;
  reset role;
  -- esperado direto da tabela na conta 2: closed 6; abertas pausadas 10 (múltiplos de 7 sem os de 77); engajadas
  -- abertas sem pausa (múltiplos de 3 sem 21, 42, 63, 33, 66); o resto aguardando
  select jsonb_object_agg(t.tab, jsonb_build_object('total', t.total, 'unread', t.unread)) into v_expected
  from (select k.tab, count(c.id) as total, count(c.id) filter (where c.unread_count > 0) as unread
        from unnest(array['awaiting_lead', 'lead_replied', 'in_service', 'resolved']) k(tab)
        left join manywolf.conversations c on c.ig_account_id = v_acc2 and c.workspace_id = v_w1
          and (case when c.status = 'closed' then 'resolved'
                    when c.automation_paused then 'in_service'
                    when c.lead_engaged_at is not null then 'lead_replied'
                    else 'awaiting_lead' end) = k.tab
        group by k.tab) t;
  if v_bad <> 0 or v_list_tabs->(v_acc2::text) is distinct from v_expected
     or (v_expected->'resolved'->>'total')::int <> 6 or (v_expected->'in_service'->>'total')::int <> 10
     or (v_expected->'lead_replied'->>'total')::int <> 20 or (v_expected->'awaiting_lead'->>'total')::int <> 39 then
    raise exception 'FALHOU 9: item fora da aba (%) ou lista % diferente do esperado %', v_bad,
      v_list_tabs->(v_acc2::text), v_expected;
  end if;
  -- workspace inteiro: conta 1 (ca, cb, cc, cd, ce em lead_replied; cf e cg em awaiting_lead) somada à conta 2
  if (v_list_tabs->'w1'->'lead_replied'->>'total')::int <> 25
     or (v_list_tabs->'w1'->'awaiting_lead'->>'total')::int <> 41 then
    raise exception 'FALHOU 9: workspace inteiro %', v_list_tabs->'w1';
  end if;

  -- 10. coluna, leitura e Realtime para authenticated (grant de tabela), versões, grants e smoke do ingest
  if not exists (select 1 from information_schema.columns c
                 where c.table_schema = 'manywolf' and c.table_name = 'conversations' and c.column_name = 'lead_engaged_at'
                   and c.data_type = 'timestamp with time zone' and c.is_nullable = 'YES' and c.column_default is null)
     or not has_column_privilege('authenticated', 'manywolf.conversations', 'lead_engaged_at', 'select') then
    raise exception 'FALHOU 10: coluna ou leitura de authenticated';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'conversation_tab';
  if v_n <> 1 or not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'conversation_tab'
        and pg_get_function_identity_arguments(p.oid)
          = 'p_status text, p_automation_paused boolean, p_assigned_to uuid, p_lead_engaged_at timestamp with time zone'
        and p.provolatile = 'i' and not p.prosecdef and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 10: versões da conversation_tab (%)', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.conversation_tab(text, boolean, uuid, timestamptz)', 'execute')
     or has_function_privilege('anon', 'manywolf.conversation_tab(text, boolean, uuid, timestamptz)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.conversations_list(uuid, uuid, text, uuid, text, uuid[], text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.inbox_counters(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_ig_event(bigint)', 'execute') then
    raise exception 'FALHOU 10: grants';
  end if;
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event' and p.prosecdef
                   and p.proconfig = array['search_path=""']
                   and position('lead_engaged_at = coalesce(c.lead_engaged_at, v_engaged_at)' in p.prosrc) > 0)
     or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('conversations_list', 'inbox_counters')
                  and position('c.last_inbound_at)' in p.prosrc) > 0) then
    raise exception 'FALHOU 10: smoke do ingest ou da lista e contadores';
  end if;

  raise exception 'OK: comentário com resposta da automação em awaiting_lead, clique em lead_replied, link da automação mantendo lead_replied e a marca, reprocessar o clique e o mesmo mid em outro evento sem mudar a linha, DM inicial e nossa resposta em awaiting_lead, DM atrasada anterior à nossa sem marcar, resposta do lead em lead_replied, quick reply, resposta a story e eco de humano, mensagem sem envio e comentário sem contar, pausa, atribuição e resolvida vencendo, reabrir pela RPC e por DM mantendo a marca, contadores iguais à lista página a página por conta e no workspace e ao esperado da tabela, coluna, leitura de authenticated, versões, grants e smoke do ingest passaram (rollback proposital)';
end
$$;
