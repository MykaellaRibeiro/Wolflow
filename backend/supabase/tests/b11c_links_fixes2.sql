-- Correções do Codex na B11 + B11b (B11c, 20270113120000). Antes dela: PENDENTE. Depois:
-- 1) membro da base que sai e volta por 2 webhooks: evento de entrada e is_base = false;
-- 2) add atrasado (T1), remove processado (T2), sincronização vê a nova entrada (T4), o add de T1 chega por último: o
--    histórico fica add, remove, add (a sincronização de T4 não suprime o add de T1, porque há o remove no meio); e o
--    caso da B11b continua: webhook mais velho que a sincronização, sem transição oposta no meio, 1 evento só;
-- 3) cliques em blocos de 15 min (UTC): o clique nos primeiros 15, 30 e 45 min do dia local em Asia/Kolkata (+05:30) e
--    Asia/Kathmandu (+05:45) cai num bloco que começa dentro do dia e conta no KPI; o do minuto anterior à meia-noite
--    local fica fora; a open_wa_link grava no bloco de 15 min de agora;
-- 4) versões, atributos e grants (wa_link_bucket só para o dono).
-- Tudo como postgres (dono) numa transação desfeita no fim, menos as leituras do membro.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_wa1 uuid; v_inst text := 'mw-' || gen_random_uuid();
  v_pa text;
  v_g2 uuid; v_gj2 text;
  v_s timestamptz := now() - interval '50 minutes';
  v_e bigint;
  v_tz text; v_wk uuid; v_wak uuid; v_gk uuid; v_bk uuid; v_sk bigint; v_tk uuid; v_ck text;
  v_from timestamptz; v_k jsonb; v_n int;
  v_events text;
begin
  if to_regprocedure('manywolf.wa_link_bucket(timestamptz)') is null then
    raise exception 'PENDENTE: base na volta pelo webhook, supressão com transição oposta e blocos de 15 min ainda não aplicados (antes da 20270113120000)';
  end if;

  -- 0) montagem: membro (viewer) do w1; conta conectada; G2 já sincronizado com a, b e o próprio número
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', v_inst, 'connected', v_pa, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa1;
  v_gj2 := v_tag || '2@g.us';
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj2, 'G2', true) returning id into v_g2;
  perform manywolf.apply_wa_group_members(v_g2, v_s, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);

  -- 1) b é base; sai e volta por 2 webhooks: evento de saída e de entrada, e b sai da base; a continua base
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':brem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'b@s.whatsapp.net'))), v_s + interval '5 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':badd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'b@s.whatsapp.net'))), v_s + interval '6 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_group_events e
      where e.group_id = v_g2 and e.participant_jid = v_tag || 'b@s.whatsapp.net' and e.action = 'add') <> 1
     or (select count(*) from manywolf.wa_group_events e
         where e.group_id = v_g2 and e.participant_jid = v_tag || 'b@s.whatsapp.net' and e.action = 'remove') <> 1
     or (select p.is_base from manywolf.wa_group_participants p
         where p.group_id = v_g2 and p.participant_jid = v_tag || 'b@s.whatsapp.net') is distinct from false
     or (select p.left_at from manywolf.wa_group_participants p
         where p.group_id = v_g2 and p.participant_jid = v_tag || 'b@s.whatsapp.net') is not null
     or (select p.is_base from manywolf.wa_group_participants p
         where p.group_id = v_g2 and p.participant_jid = v_tag || 'a@s.whatsapp.net') is distinct from true then
    raise exception 'FALHOU 1: volta pelo webhook (is_base de b %)',
      (select p.is_base from manywolf.wa_group_participants p
       where p.group_id = v_g2 and p.participant_jid = v_tag || 'b@s.whatsapp.net');
  end if;

  -- 2) z: add de T1 atrasado; remove de T2 processado; a sincronização de T4 vê z de volta; o add de T1 chega por último
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':zrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'z@s.whatsapp.net'))), v_s + interval '12 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  perform manywolf.apply_wa_group_members(v_g2, v_s + interval '14 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'z@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':zadd1', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'z@s.whatsapp.net'))), v_s + interval '11 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ',' order by e.occurred_at)
  into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g2 and e.participant_jid = v_tag || 'z@s.whatsapp.net';
  if v_events is distinct from 'add@11,remove@12,add@14' then
    raise exception 'FALHOU 2: histórico de z % (esperado add@11,remove@12,add@14)', v_events;
  end if;
  -- 2b) o caso da B11b continua: y entra pela sincronização (T20) e o webhook add de T19 chega depois: 1 evento só
  perform manywolf.apply_wa_group_members(v_g2, v_s + interval '20 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'z@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'y@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':yadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'y@s.whatsapp.net'))), v_s + interval '19 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_group_events e
      where e.group_id = v_g2 and e.participant_jid = v_tag || 'y@s.whatsapp.net') <> 1 then
    raise exception 'FALHOU 2b: sincronização e webhook mais velho sem transição no meio contaram 2 vezes';
  end if;

  -- 3) blocos de 15 min: a open_wa_link grava no bloco de agora; borda do dia local em Kolkata e Kathmandu
  if manywolf.wa_link_bucket(timestamptz '2026-10-27 18:44:59+00') <> timestamptz '2026-10-27 18:30:00+00'
     or manywolf.wa_link_bucket(timestamptz '2026-10-27 18:45:00+00') <> timestamptz '2026-10-27 18:45:00+00'
     or manywolf.wa_link_bucket(timestamptz '2026-10-27 18:14:59+00') <> timestamptz '2026-10-27 18:00:00+00' then
    raise exception 'FALHOU 3: blocos de 15 min';
  end if;
  foreach v_tz in array array['Asia/Kolkata', 'Asia/Kathmandu'] loop
    insert into manywolf.workspaces (name, timezone) values (v_tag || '_' || v_tz, v_tz) returning id into v_wk;
    insert into manywolf.memberships (workspace_id, user_id, role) values (v_wk, v_user, 'viewer');
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (v_wk, 'evolution', 'mw-' || gen_random_uuid(), 'connected',
            '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0'), now(), now()) returning id into v_wak;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_wk, v_wak, v_tag || v_tz || '@g.us', 'GK', true) returning id into v_gk;
    insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
    values (v_wk, v_wak, v_pa, 'sending', now(), 'Veja https://exemplo.com.br/k', 1) returning id into v_bk;
    v_tk := gen_random_uuid();
    insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
      sending_at)
    values (v_wk, v_bk, v_gk, 'text', 1, 'sending', v_tk, now()) returning id into v_sk;
    v_ck := (manywolf.register_wa_links(v_sk, v_tk, array['https://exemplo.com.br/k']))[1];
    -- o clique de agora: bloco de 15 min de agora, 1 de pessoa
    perform manywolf.open_wa_link(v_ck, false);
    if (select k.clicked_at from manywolf.wa_link_clicks k where k.code = v_ck and not k.is_bot)
       is distinct from manywolf.wa_link_bucket(now()) then
      raise exception 'FALHOU 3: % gravou fora do bloco de agora', v_tz;
    end if;
    -- a meia-noite local de 6 dias atrás é o início do período de 7 dias
    perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
    set local role authenticated;
    v_k := manywolf.kpis_overview(v_wk, 7);
    reset role;
    v_from := (v_k -> 'periodo' ->> 'de')::timestamptz;
    -- cliques nos primeiros 15, 30 e 45 min do dia local (dentro) e 1 min antes da meia-noite (fora), nos blocos que a
    -- open_wa_link usaria
    insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks) values
      (v_wk, v_ck, false, manywolf.wa_link_bucket(v_from + interval '15 minutes'), 10),
      (v_wk, v_ck, false, manywolf.wa_link_bucket(v_from + interval '30 minutes'), 20),
      (v_wk, v_ck, false, manywolf.wa_link_bucket(v_from + interval '45 minutes'), 40),
      (v_wk, v_ck, false, manywolf.wa_link_bucket(v_from - interval '1 minute'), 1000);
    set local role authenticated;
    v_k := manywolf.kpis_overview(v_wk, 7);
    reset role;
    v_n := (v_k -> 'whatsapp' ->> 'links_rastreados')::int;
    if v_n is distinct from 71 then
      raise exception 'FALHOU 3: % contou % cliques no período (esperado 71: 10 + 20 + 40 + 1 de agora)', v_tz, v_n;
    end if;
  end loop;

  -- 4) versões, atributos e grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('open_wa_link', 'ingest_wa_event', 'wa_link_bucket')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
           and p.proname in ('open_wa_link', 'ingest_wa_event')) <> 2
     or not has_function_privilege('service_role', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_link_bucket(timestamptz)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_link_bucket(timestamptz)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_link_bucket(timestamptz)', 'execute') then
    raise exception 'FALHOU 4: versões, atributos ou grants';
  end if;

  raise exception 'OK: B11c: base que sai e volta pelo webhook sai da base com evento; add atrasado com remove no meio e sincronização depois fica add, remove, add; sincronização sem transição no meio continua suprimindo o webhook velho; blocos de 15 min contam a borda do dia local em Kolkata e Kathmandu; versões e grants (rollback proposital)';
end
$$;
