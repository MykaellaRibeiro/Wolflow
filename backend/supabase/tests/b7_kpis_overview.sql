-- Painel dos 3 canais (B7, 20261222120000): kpis_overview(p_workspace_id, p_days). Antes dela: PENDENTE.
-- Dois workspaces com os mesmos dados (w1 no fuso Asia/Tokyo, w2 no padrão); cada número semeado em 6 horários: na
-- meia-noite local que abre os 7 dias (T1, entra), 1 s antes dela (T2), 1 h depois da abertura dos 30 dias (T3), 1 h
-- depois da abertura dos 90 dias (T4), 1 s antes dos 90 dias (T5, nunca entra) e 1 h depois de agora (T6, nunca
-- entra): 7 dias = 1, 30 dias = 3, 90 dias = 4 em cada número por horário. Fora da conta, por canal: execução
-- skipped_paused; grupo inativo, grupo de conta removida, o número da própria conta, quem saiu; envio pulado ou
-- cancelado; destinatário de e-mail sem envio e o enviado antes do período com eventos dentro dele (a conta é pelos
-- enviados no período). Confere também: o bloco do Instagram igual ao dashboard_kpis do mesmo período; conectado por
-- canal (needs_reconnect conta; conta removida não; domínio pendente ou em remoção não); erros na ordem (P0002 antes
-- de 22023); viewer lê; índices, versão, atributos e grants. O usuário é um que já existe em auth.users. Tudo num
-- bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_tz text := 'Asia/Tokyo';
  v_now timestamptz := now();
  v_today date;
  v_f7 timestamptz;
  v_f30 timestamptz;
  v_f90 timestamptz;
  v_ts timestamptz[];
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid;
  v_ws uuid;
  v_ig uuid; v_ig1 uuid;
  v_wa uuid; v_wa1 uuid; v_war uuid;
  v_dom1 uuid;
  v_pa text; v_pr text;
  v_g1 uuid; v_g2 uuid; v_g3 uuid; v_gr uuid;
  v_f uuid; v_v uuid; v_t uuid; v_r uuid;
  v_k uuid; v_cv uuid; v_c uuid; v_b uuid;
  v_7 jsonb; v_30 jsonb; v_90 jsonb; v_dk jsonb; v_x jsonb;
  v_code text;
  v_n int;
  i int;
begin
  -- antes da B7: a função ainda não existe
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'kpis_overview') then
    raise exception 'PENDENTE: kpis_overview ainda não aplicado (antes da 20261222120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  v_today := (v_now at time zone v_tz)::date;
  v_f7 := (v_today - 6)::timestamp at time zone v_tz;
  v_f30 := (v_today - 29)::timestamp at time zone v_tz;
  v_f90 := (v_today - 89)::timestamp at time zone v_tz;
  v_ts := array[v_f7, v_f7 - interval '1 second', v_f30 + interval '1 hour', v_f90 + interval '1 hour',
    v_f90 - interval '1 second', v_now + interval '1 hour'];
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', v_tz) returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');

  -- os mesmos dados nos dois workspaces
  foreach v_ws in array array[v_w1, v_w2] loop
    -- Instagram: 1 execução, 1 DM da automação, 1 clique (postback) e 1 conversa engajada por horário; skipped_paused
    -- em T1 fora
    insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_ws, v_tag || '_ig_' || v_ws) returning id into v_ig;
    insert into manywolf.flows (workspace_id, name, status) values (v_ws, 'fluxo ' || v_tag, 'active') returning id into v_f;
    insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
    values (v_ws, v_f, 1, '{"schema_version": 1, "nodes": [], "edges": []}') returning id into v_v;
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
    values (v_ws, v_f, v_v, 'ig_comment', v_ig) returning id into v_t;
    for i in 1..6 loop
      insert into manywolf.contacts (workspace_id, name, username) values (v_ws, 'K' || i, v_tag || '_k' || i || v_ws)
      returning id into v_k;
      insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
      values (v_ws, v_v, v_t, v_k, v_tag || '_r' || i, 'running', v_ts[i]) returning id into v_r;
      insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, lead_engaged_at)
      values (v_ws, v_k, 'instagram', v_ig, v_ts[i], v_ts[i]) returning id into v_cv;
      insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id, sent_at)
      values (v_ws, v_cv, 'outbound', 'oi', 'sent', 'instagram', v_r, 'm1', v_ts[i]);
      insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, raw_payload, sent_at)
      values (v_ws, v_cv, 'inbound', 'Quero', 'received', 'instagram', '{"postback": {"payload": "b1"}}', v_ts[i]);
    end loop;
    insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
      finished_at)
    values (v_ws, v_v, v_t, v_k, v_tag || '_rp', 'skipped_paused', v_ts[1], v_ts[1]);

    -- Grupos: conta A conectada; conta R removida (conectada) com um grupo ativo, fora. G1 ativo; G2 inativo; G3 sem
    -- membros sincronizados (null), fora
    v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
    v_pr := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (v_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_pa, now(), now()) returning id into v_wa;
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at,
      removed_at)
    values (v_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_pr, now(), now(), now()) returning id into v_war;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_ws, v_wa, v_tag || '1' || v_ws || '@g.us', 'G1', true) returning id into v_g1;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_ws, v_wa, v_tag || '2' || v_ws || '@g.us', 'G2', false) returning id into v_g2;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject)
    values (v_ws, v_wa, v_tag || '3' || v_ws || '@g.us', 'G3') returning id into v_g3;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_ws, v_war, v_tag || 'r' || v_ws || '@g.us', 'GR', true) returning id into v_gr;
    -- participantes: em G1, p1 e p2 presentes, p3 saiu, o número da conta presente; um presente em G2, G3 e GR
    insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, left_at, changed_at)
    values
      (v_ws, v_g1, v_tag || 'p1@s.whatsapp.net', '5500900000001', null, now()),
      (v_ws, v_g1, v_tag || 'p2@s.whatsapp.net', '5500900000002', null, now()),
      (v_ws, v_g1, v_tag || 'p3@s.whatsapp.net', '5500900000003', now(), now()),
      (v_ws, v_g1, v_pa || '@s.whatsapp.net', v_pa, null, now()),
      (v_ws, v_g2, v_tag || 'q1@s.whatsapp.net', '5500900000004', null, now()),
      (v_ws, v_g3, v_tag || 's1@s.whatsapp.net', '5500900000005', null, now()),
      (v_ws, v_gr, v_tag || 'r1@s.whatsapp.net', '5500900000006', null, now());
    -- entradas e saídas em G1, 1 de cada por horário; fora: o número da conta entrando em T1 e uma entrada em G2
    for i in 1..6 loop
      insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action,
        occurred_at)
      values
        (v_ws, v_g1, (floor(random() * 1e12))::bigint, v_tag || 'e' || i || '@s.whatsapp.net', '55009100000' || i, 'add',
         v_ts[i]),
        (v_ws, v_g1, (floor(random() * 1e12))::bigint, v_tag || 'e' || i || '@s.whatsapp.net', '55009100000' || i,
         'remove', v_ts[i]);
    end loop;
    insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action, occurred_at)
    values
      (v_ws, v_g1, (floor(random() * 1e12))::bigint, v_pa || '@s.whatsapp.net', v_pa, 'add', v_ts[1]),
      (v_ws, v_g2, (floor(random() * 1e12))::bigint, v_tag || 'q9@s.whatsapp.net', '5500900000009', 'add', v_ts[1]);
    -- envios: 1 parte enviada e 1 falha por horário; em T1, 1 não confirmada (conta como falha), 1 pulada e 1
    -- cancelada (fora)
    for i in 1..9 loop
      insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text,
        group_count)
      values (v_ws, v_wa, v_pa, 'done', v_ts[least(i, 6)], 'Oi', 1) returning id into v_b;
      insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
        error_code, updated_at)
      select v_ws, v_b, g, 'text', 1, s, at_sent, e, at_upd
      from (values
        (1, v_g1, 'sent', v_ts[1], null::text, v_ts[1]), (2, v_g1, 'sent', v_ts[2], null, v_ts[2]),
        (3, v_g1, 'sent', v_ts[3], null, v_ts[3]), (4, v_g1, 'sent', v_ts[4], null, v_ts[4]),
        (5, v_g1, 'sent', v_ts[5], null, v_ts[5]), (6, v_g1, 'sent', v_ts[6], null, v_ts[6]),
        (7, v_g2, 'unknown', null, 'not_confirmed', v_ts[1]), (8, v_g2, 'skipped', null, 'not_member', v_ts[1]),
        (9, v_g2, 'canceled', null, 'canceled', v_ts[1])) x(n, g, s, at_sent, e, at_upd)
      where x.n = i;
      insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status,
        error_code, updated_at)
      select v_ws, v_b, v_g3, 'text', 1, 'failed', 'provider_error', v_ts[i] where i <= 6;
    end loop;

    -- E-mail: domínio verificado; por horário, 1 destinatário enviado com entrega, abertura, clique e descadastro; em
    -- T1, 1 bounce; fora: 1 sem envio (unknown) e 1 enviado em T5 com os eventos em T1
    insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
    values (v_ws, 'n' || v_tag || substr(md5(v_ws::text), 1, 6) || '.com.br', v_tag || '-rs-' || v_ws, 'verified')
    returning id into v_dom1;
    insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_ws, 'B7 ' || v_tag, 'Assunto')
    returning id into v_c;
    for i in 1..9 loop
      insert into manywolf.contacts (workspace_id, name, email)
      values (v_ws, 'E' || i, 'e' || i || '-' || v_tag || '@x.com') returning id into v_k;
      insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
        position, resend_email_id, unsubscribe_token_hash, sent_at, delivered_at, opened_at, open_count, clicked_at,
        click_count, unsubscribed_at)
      select v_c, v_ws, v_k, 'e' || i || '-' || v_tag || '@x.com', s, 1, i, v_tag || '-' || v_ws || '-' || i,
        encode(sha256(convert_to(v_tag || v_ws || i, 'UTF8')), 'hex'), at_sent, at_ev, at_ev,
        case when at_ev is null then 0 else 1 end, at_ev, case when at_ev is null then 0 else 1 end, at_ev
      from (values
        (1, 'sent', v_ts[1], v_ts[1]), (2, 'sent', v_ts[2], v_ts[2]), (3, 'sent', v_ts[3], v_ts[3]),
        (4, 'sent', v_ts[4], v_ts[4]), (5, 'sent', v_ts[5], v_ts[5]), (6, 'sent', v_ts[6], v_ts[6]),
        (7, 'bounced', v_ts[1], null::timestamptz), (8, 'unknown', null, null), (9, 'sent', v_ts[5], v_ts[1])
      ) x(n, s, at_sent, at_ev)
      where x.n = i;
    end loop;
    if v_ws = v_w1 then
      v_ig1 := v_ig;
      v_wa1 := v_wa;
    end if;
  end loop;
  select d.id into v_dom1 from manywolf.email_domains d where d.workspace_id = v_w1;

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_7 := manywolf.kpis_overview(v_w1, 7);
  v_30 := manywolf.kpis_overview(v_w1, 30);
  v_90 := manywolf.kpis_overview(v_w1, 90);
  v_dk := manywolf.dashboard_kpis(v_w1, v_f90, v_now, null, v_tz);
  reset role;

  -- 1. período: meia-noite local de p_days - 1 dias atrás até agora, no fuso do workspace
  if (v_7 -> 'periodo' ->> 'dias')::int is distinct from 7 or (v_7 -> 'periodo' ->> 'fuso') is distinct from v_tz
     or (v_7 -> 'periodo' ->> 'de')::timestamptz is distinct from v_f7
     or (v_30 -> 'periodo' ->> 'de')::timestamptz is distinct from v_f30
     or (v_90 -> 'periodo' ->> 'de')::timestamptz is distinct from v_f90
     or (v_90 -> 'periodo' ->> 'ate')::timestamptz is distinct from v_now then
    raise exception 'FALHOU 1: período %', v_90 -> 'periodo';
  end if;

  -- 2. Instagram nos 3 períodos
  if v_7 -> 'instagram' is distinct from '{"conectado": true, "gatilhos": 1, "dms": 1, "cliques": 1, "conversas": 1}'
     or v_30 -> 'instagram' is distinct from '{"conectado": true, "gatilhos": 3, "dms": 3, "cliques": 3, "conversas": 3}'
     or v_90 -> 'instagram' is distinct from '{"conectado": true, "gatilhos": 4, "dms": 4, "cliques": 4, "conversas": 4}' then
    raise exception 'FALHOU 2: instagram % % %', v_7 -> 'instagram', v_30 -> 'instagram', v_90 -> 'instagram';
  end if;
  -- as regras são as do dashboard_kpis: os mesmos números para o mesmo período
  if (v_90 -> 'instagram' ->> 'gatilhos')::int is distinct from (v_dk ->> 'flows_started')::int
     or (v_90 -> 'instagram' ->> 'dms')::int is distinct from (v_dk ->> 'automation_dms_sent')::int
     or (v_90 -> 'instagram' ->> 'cliques')::int is distinct from (v_dk ->> 'button_clicks')::int
     or (v_90 -> 'instagram' ->> 'conversas')::int is distinct from (v_dk ->> 'leads_engaged')::int then
    raise exception 'FALHOU 2: diferente do dashboard_kpis % %', v_90 -> 'instagram', v_dk - 'top_flows' - 'daily';
  end if;

  -- 3. Grupos: 1 grupo ativo, 2 participantes, enviados por sent_at, falhas (failed e unknown) por updated_at
  if v_7 -> 'whatsapp' is distinct from '{"conectado": true, "grupos": 1, "participantes": 2, "enviados": 1, "falhas": 2,
       "entradas": 1, "saidas": 1, "links_rastreados": 0}'
     or v_30 -> 'whatsapp' is distinct from '{"conectado": true, "grupos": 1, "participantes": 2, "enviados": 3,
       "falhas": 4, "entradas": 3, "saidas": 3, "links_rastreados": 0}'
     or v_90 -> 'whatsapp' is distinct from '{"conectado": true, "grupos": 1, "participantes": 2, "enviados": 4,
       "falhas": 5, "entradas": 4, "saidas": 4, "links_rastreados": 0}' then
    raise exception 'FALHOU 3: whatsapp % % %', v_7 -> 'whatsapp', v_30 -> 'whatsapp', v_90 -> 'whatsapp';
  end if;

  -- 4. E-mail pelos enviados no período (o de T5 com eventos em T1 fica fora)
  if v_7 -> 'email' is distinct from '{"conectado": true, "enviados": 2, "entregues": 1, "aberturas": 1,
       "aberturas_aproximadas": true, "cliques": 1, "bounces": 1, "descadastros": 1}'
     or v_30 -> 'email' is distinct from '{"conectado": true, "enviados": 4, "entregues": 3, "aberturas": 3,
       "aberturas_aproximadas": true, "cliques": 3, "bounces": 1, "descadastros": 3}'
     or v_90 -> 'email' is distinct from '{"conectado": true, "enviados": 5, "entregues": 4, "aberturas": 4,
       "aberturas_aproximadas": true, "cliques": 4, "bounces": 1, "descadastros": 4}' then
    raise exception 'FALHOU 4: email % % %', v_7 -> 'email', v_30 -> 'email', v_90 -> 'email';
  end if;
  if (select count(*) from jsonb_object_keys(v_90)) <> 4 then
    raise exception 'FALHOU 4: chaves %', v_90;
  end if;

  -- 5. conectado por canal: needs_reconnect conta; disconnected não; conta de WhatsApp removida não conta (a R está
  -- conectada); pending_qr não; domínio pendente não; em remoção há menos de 10 min não, há mais, sim
  update manywolf.ig_accounts a set status = 'needs_reconnect' where a.id = v_ig1;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_wa1;
  update manywolf.email_domains d set removing_at = now() where d.id = v_dom1;
  set local role authenticated;
  v_x := manywolf.kpis_overview(v_w1, 7);
  reset role;
  if (v_x -> 'instagram' -> 'conectado') is distinct from 'true' or (v_x -> 'whatsapp' -> 'conectado') is distinct from 'false'
     or (v_x -> 'email' -> 'conectado') is distinct from 'false' then
    raise exception 'FALHOU 5: needs_reconnect, conta removida ou remoção recente %', v_x;
  end if;
  update manywolf.ig_accounts a set status = 'disconnected' where a.id = v_ig1;
  update manywolf.wa_accounts a set status = 'pending_qr' where a.id = v_wa1;
  update manywolf.email_domains d set removing_at = now() - interval '11 minutes' where d.id = v_dom1;
  set local role authenticated;
  v_x := manywolf.kpis_overview(v_w1, 7);
  reset role;
  if (v_x -> 'instagram' -> 'conectado') is distinct from 'false' or (v_x -> 'whatsapp' -> 'conectado') is distinct from 'false'
     or (v_x -> 'email' -> 'conectado') is distinct from 'true' then
    raise exception 'FALHOU 5: disconnected, pending_qr ou remoção vencida %', v_x;
  end if;
  update manywolf.email_domains d set removing_at = null, status = 'pending' where d.id = v_dom1;
  set local role authenticated;
  v_x := manywolf.kpis_overview(v_w1, 7);
  reset role;
  if (v_x -> 'email' -> 'conectado') is distinct from 'false' then
    raise exception 'FALHOU 5: domínio pendente %', v_x -> 'email';
  end if;
  -- os números não dependem do conectado
  if v_x -> 'whatsapp' -> 'enviados' is distinct from '1' or v_x -> 'email' -> 'enviados' is distinct from '2' then
    raise exception 'FALHOU 5: números com canal desconectado %', v_x;
  end if;

  -- 6. erros: P0002 (nulo, não membro) antes de 22023 (dias fora de 7, 30 e 90)
  set local role authenticated;
  foreach v_x in array array[
    jsonb_build_object('w', v_w3, 'd', 7, 'c', 'P0002'), jsonb_build_object('w', null, 'd', 15, 'c', 'P0002'),
    jsonb_build_object('w', v_w3, 'd', 15, 'c', 'P0002'), jsonb_build_object('w', v_w1, 'd', 15, 'c', '22023'),
    jsonb_build_object('w', v_w1, 'd', null, 'c', '22023'), jsonb_build_object('w', v_w1, 'd', 1, 'c', '22023'),
    jsonb_build_object('w', v_w1, 'd', 91, 'c', '22023')] loop
    begin
      perform manywolf.kpis_overview((v_x ->> 'w')::uuid, (v_x ->> 'd')::int);
      reset role;
      raise exception 'FALHOU 6: % aceito', v_x;
    exception when others then
      get stacked diagnostics v_code = returned_sqlstate;
      if v_code is distinct from v_x ->> 'c' then
        reset role;
        raise exception 'FALHOU 6: % deu %', v_x, v_code;
      end if;
    end;
  end loop;
  reset role;

  -- 7. índices, uma versão, atributos e grants
  if (select count(*) from pg_indexes i where i.schemaname = 'manywolf' and i.indexname in (
        'email_campaign_recipients_workspace_sent_idx', 'wa_group_broadcast_sends_workspace_sent_idx',
        'wa_group_broadcast_sends_workspace_failed_idx')) <> 3 then
    raise exception 'FALHOU 7: índices';
  end if;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'kpis_overview';
  if v_n <> 1 or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'kpis_overview' and p.prosecdef and p.provolatile = 's'
         and p.proconfig = array['search_path=""']
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_days integer'
         and pg_catalog.pg_get_function_result(p.oid) = 'jsonb') then
    raise exception 'FALHOU 7: versões ou atributos (% versões)', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.kpis_overview(uuid, int)', 'execute')
     or has_function_privilege('anon', 'manywolf.kpis_overview(uuid, int)', 'execute')
     or has_function_privilege('service_role', 'manywolf.kpis_overview(uuid, int)', 'execute') then
    raise exception 'FALHOU 7: grants';
  end if;

  raise exception 'OK: B7: kpis_overview nos 7, 30 e 90 dias pelo fuso do workspace (bordas na meia-noite local), sem o outro workspace; Instagram igual ao dashboard_kpis; grupos ativos, participantes sem o número da conta, enviados, falhas com unknown, entradas e saídas; e-mail pelos enviados no período; conectado por canal (needs_reconnect, conta removida, pending_qr, domínio pendente e em remoção); viewer lê; P0002 antes de 22023; índices, versão, atributos e grants (rollback proposital)';
end
$$;
