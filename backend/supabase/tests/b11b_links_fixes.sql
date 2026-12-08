-- Correções do Codex na B11 (B11b, 20270112120000). Antes dela: PENDENTE. Depois:
-- 1) cliques somados: milhares de aberturas do mesmo código (pessoa e robô) redirecionam todas, mas a wa_link_clicks
--    fica com 1 linha por link, bloco e tipo, e o contador para em 250 por link, bloco de 15 min e tipo (B11c); relatório e KPI mostram
--    as somas (formato igual);
-- 2) entrada e saída da ingest só quando a alteração dela vence pelo changed_at e é transição: sincronização primeiro e
--    depois o webhook mais velho (add e remove) dão 1 evento só; webhook primeiro e depois a sincronização, 1 evento;
--    webhook mais novo de quem a sincronização já pôs no grupo, nenhum evento a mais;
-- 3) versões, atributos, grants e a tabela de somas (chave única por link, hora e tipo; fora da leitura do membro).
-- Tudo como postgres (dono) numa transação desfeita no fim, menos as leituras do membro.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_wa1 uuid; v_inst text := 'mw-' || gen_random_uuid();
  v_pa text;
  v_g1 uuid; v_g2 uuid; v_gj2 text;
  v_b1 uuid; v_s1 bigint; v_t1 uuid := gen_random_uuid();
  v_u1 text := 'https://exemplo.com.br/oferta';
  v_code text;
  v_r text; v_bad int := 0;
  v_x jsonb; v_k jsonb;
  v_s timestamptz := now() - interval '50 minutes';
  v_e bigint;
  v_n int;
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_attribute a
                 where a.attrelid = 'manywolf.wa_link_clicks'::regclass and a.attname = 'clicks' and not a.attisdropped) then
    raise exception 'PENDENTE: cliques somados e eventos da ingest só em transição ainda não aplicados (antes da 20270112120000)';
  end if;

  -- 0) montagem: membro (viewer) do w1; conta conectada; G1 com disparo e envio em sending; G2 já sincronizado
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  -- B16: sem UTM no workspace do teste (aqui se prova o clique e o redirecionamento; só com a tabela no banco)
  if to_regclass('manywolf.workspace_utm') is not null then
    execute 'insert into manywolf.workspace_utm (workspace_id, enabled) values ($1, false)' using v_w1;
  end if;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', v_inst, 'connected', v_pa, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, v_pa, 'sending', now(), 'Veja ' || v_u1, 1) returning id into v_b1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_b1, v_g1, 'text', 1, 'sending', v_t1, now()) returning id into v_s1;
  v_code := (manywolf.register_wa_links(v_s1, v_t1, array[v_u1]))[1];

  -- 1) 1.500 aberturas de pessoa e 1.500 de robô: todas redirecionam; 2 linhas; contadores param em 250 (B11c)
  for i in 1 .. 1500 loop
    if manywolf.open_wa_link(v_code, false) is distinct from v_u1 then v_bad := v_bad + 1; end if;
    if manywolf.open_wa_link(v_code, true) is distinct from v_u1 then v_bad := v_bad + 1; end if;
  end loop;
  if v_bad <> 0
     or (select count(*) from manywolf.wa_link_clicks k where k.code = v_code) <> 2
     or (select k.clicks from manywolf.wa_link_clicks k where k.code = v_code and not k.is_bot) is distinct from 250
     or (select k.clicks from manywolf.wa_link_clicks k where k.code = v_code and k.is_bot) is distinct from 250
     or (select count(*) from manywolf.wa_link_clicks k
         where k.code = v_code and k.workspace_id = v_w1
           and k.clicked_at = date_bin('15 minutes', now(), timestamptz '2000-01-01 00:00:00+00')) <> 2 then
    raise exception 'FALHOU 1: % sem destino; linhas % e contadores %', v_bad,
      (select count(*) from manywolf.wa_link_clicks k where k.code = v_code),
      (select jsonb_agg(jsonb_build_object('robo', k.is_bot, 'cliques', k.clicks)) from manywolf.wa_link_clicks k
       where k.code = v_code);
  end if;
  -- relatório e KPI pelo membro: as somas de pessoa, no formato de antes
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_x := manywolf.wa_link_report(v_w1, v_b1);
  v_k := manywolf.kpis_overview(v_w1, 7);
  reset role;
  if v_x is distinct from jsonb_build_object('links', jsonb_build_array(
       jsonb_build_object('position', 1, 'url', v_u1, 'clicks', 250, 'groups', jsonb_build_array(
         jsonb_build_object('group_id', v_g1, 'subject', 'G1', 'clicks', 250)))))
     or (v_k -> 'whatsapp' ->> 'links_rastreados')::int is distinct from 250 then
    raise exception 'FALHOU 1b: relatório % kpi %', v_x, v_k -> 'whatsapp' ->> 'links_rastreados';
  end if;

  -- 2) G2 já sincronizado (1ª sincronização completa com a e o próprio número)
  v_gj2 := v_tag || '2@g.us';
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj2, 'G2', true) returning id into v_g2;
  perform manywolf.apply_wa_group_members(v_g2, v_s, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);

  -- 2a) sincronização vê x entrar; depois o webhook add de x, mais velho que a leitura: 1 evento add só
  perform manywolf.apply_wa_group_members(v_g2, v_s + interval '10 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'x@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':xadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'x@s.whatsapp.net'))), v_s + interval '9 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  -- 2b) sincronização vê x sair; depois o webhook remove de x, mais velho que a leitura: 1 evento remove só
  perform manywolf.apply_wa_group_members(v_g2, v_s + interval '20 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':xrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'x@s.whatsapp.net'))), v_s + interval '19 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_group_events e
      where e.group_id = v_g2 and e.participant_jid = v_tag || 'x@s.whatsapp.net' and e.action = 'add') <> 1
     or (select count(*) from manywolf.wa_group_events e
         where e.group_id = v_g2 and e.participant_jid = v_tag || 'x@s.whatsapp.net' and e.action = 'remove') <> 1 then
    raise exception 'FALHOU 2a: sincronização e webhook mais velho contaram 2 vezes (% eventos de x)',
      (select count(*) from manywolf.wa_group_events e
       where e.group_id = v_g2 and e.participant_jid = v_tag || 'x@s.whatsapp.net');
  end if;

  -- 2c) o outro sentido: webhook add de y primeiro, depois a sincronização com y: 1 evento add
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':yadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'y@s.whatsapp.net'))), v_s + interval '25 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  perform manywolf.apply_wa_group_members(v_g2, v_s + interval '30 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'y@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  -- 2d) webhook add de y mais novo que a leitura, com y já no grupo: não é transição, nenhum evento a mais
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':yadd2', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'y@s.whatsapp.net'))), v_s + interval '35 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  -- 2e) saída de verdade pelo webhook (y estava): 1 evento remove
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':yrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj2, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'y@s.whatsapp.net'))), v_s + interval '40 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_group_events e
      where e.group_id = v_g2 and e.participant_jid = v_tag || 'y@s.whatsapp.net' and e.action = 'add') <> 1
     or (select count(*) from manywolf.wa_group_events e
         where e.group_id = v_g2 and e.participant_jid = v_tag || 'y@s.whatsapp.net' and e.action = 'remove') <> 1
     or (select p.left_at from manywolf.wa_group_participants p
         where p.group_id = v_g2 and p.participant_jid = v_tag || 'y@s.whatsapp.net') is distinct from v_s + interval '40 minutes' then
    raise exception 'FALHOU 2c: webhook e sincronização de y (% eventos)',
      (select count(*) from manywolf.wa_group_events e
       where e.group_id = v_g2 and e.participant_jid = v_tag || 'y@s.whatsapp.net');
  end if;

  -- 3) versões, atributos, grants e a tabela de somas
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
    and p.proname in ('open_wa_link', 'wa_link_report', 'kpis_overview', 'apply_wa_group_members', 'ingest_wa_event');
  if v_n <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('open_wa_link', 'wa_link_report', 'kpis_overview', 'apply_wa_group_members', 'ingest_wa_event')) <> 5
     or not has_function_privilege('service_role', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_link_report(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.kpis_overview(uuid, int)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_any_column_privilege('authenticated', 'manywolf.wa_link_clicks', 'select')
     or has_any_column_privilege('anon', 'manywolf.wa_link_clicks', 'select')
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.wa_link_clicks'::regclass)
     or not exists (select 1 from pg_catalog.pg_constraint c
                    where c.conrelid = 'manywolf.wa_link_clicks'::regclass and c.contype = 'u'
                      and c.conname = 'wa_link_clicks_code_hour_bot_key') then
    raise exception 'FALHOU 3: versões, atributos, grants ou tabela de somas (%)', v_n;
  end if;

  raise exception 'OK: B11b: 3.000 aberturas redirecionam todas, 2 linhas (pessoa e robô) com contador parado em 250; relatório e KPI com as somas no formato de antes; sincronização e webhook mais velho (add e remove) dão 1 evento; webhook primeiro e sincronização depois, 1 evento; webhook mais novo sem transição não grava evento; saída de verdade pelo webhook grava; versões, grants e a tabela de somas (rollback proposital)';
end
$$;
