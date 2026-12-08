-- Compras e receita por campanha (B21, 20270133120000). Antes dela: PENDENTE. Depois:
-- 1) atribuição na 1ª entrega: link (e-, w- e d- da B16b) → clique_email → utm_campaign → sem; código repetido no
--    workspace: ambiguo (sem fallback); código no formato e não achado (outro workspace, disparo de campanha com d-):
--    fallback e, sem nada, nao_encontrado; utm.id de outra ferramenta é aceito e não resolve; clique de 8 dias,
--    depois da venda, de outro contato ou no descadastro não conta; o último clique vale; WhatsApp só com 1 candidato
--    com envio nos 7 dias (2 disparos avulsos do mesmo dia: nenhum; envio de 8 dias: nenhum); o link vence o clique e
--    o clique vence a UTM;
-- 2) leituras (todo papel): por moeda (compras = pagas, mesmo reembolsadas; reembolsos = pagas com refunded,
--    chargeback ou canceled; líquida), pelo_link, estimadas, pendentes, ultima_venda_em; reembolso sem pagamento não
--    conta; de fora P0002; disparo de campanha 22023;
-- 3) B22e: o link de resultados da campanha abre o painel, sem vendas;
-- 4) sales_list: a campanha (nome, "Disparo de ..." ou "Não identificada") e o selo;
-- 5) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_pfx text := substr(md5(random()::text), 1, 8);
  v_nf text := substr(md5(random()::text), 1, 8);
  c_tz constant text := 'America/Recife';
  v_t timestamptz := date_trunc('minute', now()) - interval '1 hour';
  v_u uuid;
  v_w uuid; v_w2 uuid; v_s uuid; v_a uuid; v_g uuid;
  k1 uuid; k2 uuid; k3 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  r1 uuid; r2 uuid; r3 uuid; r4 uuid;
  v_w1 uuid; v_wold uuid; v_bw1 uuid; v_bwold uuid; v_bd1 uuid; v_bd2 uuid; v_bd3 uuid;
  v_d5 text;
  v_got jsonb := '{}';
  v_want jsonb;
  v_e jsonb := '{}';
  v_rev jsonb; v_revw jsonb; v_revd jsonb;
  v_open jsonb;
  v_list jsonb;
  v_x jsonb;
  r record;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'sales'
                 and column_name = 'attribution') then
    raise exception 'PENDENTE: compras por campanha ainda não aplicadas (antes da 20270133120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;

  -- montagem: w (o usuário é viewer) e w2 de fora
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', c_tz) returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'viewer');
  insert into manywolf.sales_sources (workspace_id, name) values (v_w, 'Fonte B21') returning id into v_s;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w, 'Um', 'um+' || v_tag || '@example.com') returning id into k1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w, 'Dois', 'dois+' || v_tag || '@example.com') returning id into k2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w, 'Tres', 'tres+' || v_tag || '@example.com') returning id into k3;

  -- e-mail: E1 e E2 no w, E3 no w2, 2 campanhas com o mesmo começo de id (código repetido)
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w, 'Black Friday', 'A') returning id into v_e1;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w, 'Natal', 'A') returning id into v_e2;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w2, 'De fora', 'A') returning id into v_e3;
  insert into manywolf.email_campaigns (id, workspace_id, name, subject)
  values ((v_pfx || '-0000-4000-8000-000000000001')::uuid, v_w, 'Repetida 1', 'A'),
         ((v_pfx || '-0000-4000-8000-000000000002')::uuid, v_w, 'Repetida 2', 'A');
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    resend_email_id, unsubscribe_token_hash, sent_at)
  values (v_e1, v_w, k1, 'um+' || v_tag || '@example.com', 'sent', 1, 1, v_tag || '-r1',
          encode(sha256(convert_to(v_tag || 'r1', 'UTF8')), 'hex'), v_t - interval '10 days')
  returning id into r1;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    resend_email_id, unsubscribe_token_hash, sent_at)
  values (v_e2, v_w, k1, 'um+' || v_tag || '@example.com', 'sent', 1, 1, v_tag || '-r2',
          encode(sha256(convert_to(v_tag || 'r2', 'UTF8')), 'hex'), v_t - interval '10 days')
  returning id into r2;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    resend_email_id, unsubscribe_token_hash, sent_at)
  values (v_e1, v_w, k2, 'dois+' || v_tag || '@example.com', 'sent', 1, 2, v_tag || '-r3',
          encode(sha256(convert_to(v_tag || 'r3', 'UTF8')), 'hex'), v_t - interval '10 days')
  returning id into r3;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    resend_email_id, unsubscribe_token_hash, sent_at)
  values (v_e2, v_w, k3, 'tres+' || v_tag || '@example.com', 'sent', 1, 2, v_tag || '-r4',
          encode(sha256(convert_to(v_tag || 'r4', 'UTF8')), 'hex'), v_t - interval '10 days')
  returning id into r4;
  -- k1: E2 há 3 dias, E1 há 2 dias (o último que vale), descadastro do E2 depois (front e Edge: não contam) e E2 depois
  -- da venda; k2: E1 há 8 dias (fora); k3: E2 ontem (perde para o link)
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, link_url)
  values (v_w, v_e2, r2, 'clicked', v_t - interval '3 days', v_tag || '_c1', 'https://loja.com.br/natal'),
         (v_w, v_e1, r1, 'clicked', v_t - interval '2 days', v_tag || '_c2', 'https://loja.com.br/black'),
         (v_w, v_e2, r2, 'clicked', v_t - interval '1 day', v_tag || '_c3', 'https://app.exemplo.com/descadastro'),
         (v_w, v_e2, r2, 'clicked', v_t - interval '1 hour', v_tag || '_c4',
          'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-unsubscribe'),
         (v_w, v_e2, r2, 'opened', v_t - interval '30 minutes', v_tag || '_c5', null),
         (v_w, v_e2, r2, 'clicked', v_t + interval '1 hour', v_tag || '_c6', 'https://loja.com.br/depois'),
         (v_w, v_e1, r3, 'clicked', v_t - interval '8 days', v_tag || '_c7', 'https://loja.com.br/black'),
         (v_w, v_e2, r4, 'clicked', v_t - interval '1 day', v_tag || '_c8', 'https://loja.com.br/natal');

  -- WhatsApp: campanha W1 ("Lançamento Nov", envio há 2 dias), campanha antiga (envio há 8 dias), avulso bd1 (ontem) e
  -- 2 avulsos do mesmo dia (há 5 dias: a mesma UTM disparo-AAAA-MM-DD)
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581977770031', now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'Turma', true) returning id into v_g;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w, v_a, 'Lançamento Nov', array[v_g], 'done') returning id into v_w1;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w, v_a, 'Antiga', array[v_g], 'done') returning id into v_wold;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770031', 'done', v_t - interval '2 days', 'Oferta', 1) returning id into v_bw1;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770031', 'done', v_t - interval '8 days', 'Velha', 1) returning id into v_bwold;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770031', 'done', v_t - interval '1 day', 'Avulso', 1) returning id into v_bd1;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770031', 'done', v_t - interval '5 days', 'Dia A', 1) returning id into v_bd2;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770031', 'done', v_t - interval '5 days', 'Dia B', 1) returning id into v_bd3;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id, status)
  values (v_w, v_w1, v_t - interval '2 days', 'text', 'Oferta', v_bw1, 'sent'),
         (v_w, v_wold, v_t - interval '8 days', 'text', 'Velha', v_bwold, 'sent');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bw1, v_g, 'text', 1, 'sent', v_t - interval '2 days'),
         (v_w, v_bwold, v_g, 'text', 1, 'sent', v_t - interval '8 days'),
         (v_w, v_bd1, v_g, 'text', 1, 'sent', v_t - interval '1 day'),
         (v_w, v_bd2, v_g, 'text', 1, 'sent', v_t - interval '5 days'),
         (v_w, v_bd3, v_g, 'text', 1, 'sent', v_t - interval '5 days');
  v_d5 := to_char((v_t - interval '5 days') at time zone c_tz, 'YYYY-MM-DD');

  -- 1) as vendas, cada uma com o caso que prova (e-mail e telefone só os dos contatos de teste)
  for r in select * from (values
      ('L-E', 'paid', 10000, 'BRL', null, jsonb_build_object('id', 'e-' || left(v_e1::text, 8))),
      ('L-W', 'paid', 5000, 'BRL', null, jsonb_build_object('id', 'w-' || left(v_w1::text, 8), 'source', 'whatsapp',
        'campaign', 'lancamento-nov')),
      ('L-D', 'paid', 500, 'USD', null, jsonb_build_object('id', 'd-' || left(v_bd1::text, 8))),
      ('L-DC', 'paid', 100, 'BRL', null, jsonb_build_object('id', 'd-' || left(v_bw1::text, 8))),
      ('AMB', 'paid', 100, 'BRL', 'um+' || v_tag || '@example.com', jsonb_build_object('id', 'e-' || v_pfx)),
      ('OUT', 'paid', 100, 'BRL', null, jsonb_build_object('id', 'e-' || left(v_e3::text, 8))),
      ('GA', 'paid', 100, 'BRL', null, jsonb_build_object('id', 'spring_2026', 'source', 'google')),
      ('CLK', 'paid', 2000, 'BRL', 'um+' || v_tag || '@example.com', null),
      ('OLD', 'paid', 100, 'BRL', 'dois+' || v_tag || '@example.com', null),
      ('PRI', 'paid', 300, 'USD', 'tres+' || v_tag || '@example.com', jsonb_build_object('id', 'e-' || left(v_e1::text, 8))),
      ('WAU', 'paid', 700, 'BRL', null, jsonb_build_object('source', 'whatsapp', 'campaign', 'lancamento-nov')),
      ('WAD', 'paid', 100, 'BRL', null, jsonb_build_object('source', 'whatsapp', 'campaign', 'disparo-' || v_d5)),
      ('WAOLD', 'paid', 100, 'BRL', null, jsonb_build_object('source', 'whatsapp', 'campaign', 'antiga')),
      ('PRI2', 'paid', 1500, 'BRL', 'um+' || v_tag || '@example.com',
        jsonb_build_object('source', 'whatsapp', 'campaign', 'lancamento-nov')),
      ('NFC', 'pending', 999, 'BRL', 'um+' || v_tag || '@example.com', jsonb_build_object('id', 'e-' || v_nf)),
      ('REF', 'refunded', 4000, 'BRL', null, jsonb_build_object('id', 'e-' || left(v_e1::text, 8)))
    ) as x(ord, st, amt, cur, mail, utm) loop
    perform manywolf.sales_ingest(v_s, 'ev-' || r.ord, r.ord, r.st, r.amt::bigint, r.cur, v_t, r.mail, null, null, r.utm,
      null);
  end loop;
  -- depois: PRI reembolsada, PRI2 cancelada (as 2 pagas antes); a atribuição não muda
  perform manywolf.sales_ingest(v_s, 'ev-PRI-2', 'PRI', 'refunded', 300, 'USD', v_t + interval '10 minutes', null, null,
    null, null, null);
  perform manywolf.sales_ingest(v_s, 'ev-PRI2-2', 'PRI2', 'canceled', 1500, 'BRL', v_t + interval '20 minutes', null, null,
    null, null, null);
  select coalesce(jsonb_object_agg(s.order_id, jsonb_build_array(s.attribution, s.attributed_kind,
           case when s.attributed_id is null then null when s.attributed_id = v_e1 then 'E1'
             when s.attributed_id = v_e2 then 'E2' when s.attributed_id = v_w1 then 'W1' when s.attributed_id = v_bd1 then 'D1'
             else 'outro' end)), '{}')
    into v_got
  from manywolf.sales s where s.workspace_id = v_w;
  v_want := jsonb_build_object(
    'L-E', jsonb_build_array('link', 'email_campaign', 'E1'),
    'L-W', jsonb_build_array('link', 'wa_campaign', 'W1'),
    'L-D', jsonb_build_array('link', 'wa_broadcast', 'D1'),
    'L-DC', jsonb_build_array('nao_encontrado', null, null),
    'AMB', jsonb_build_array('ambiguo', null, null),
    'OUT', jsonb_build_array('nao_encontrado', null, null),
    'GA', jsonb_build_array('sem', null, null),
    'CLK', jsonb_build_array('clique_email', 'email_campaign', 'E1'),
    'OLD', jsonb_build_array('sem', null, null),
    'PRI', jsonb_build_array('link', 'email_campaign', 'E1'),
    'WAU', jsonb_build_array('utm_campaign', 'wa_campaign', 'W1'),
    'WAD', jsonb_build_array('sem', null, null),
    'WAOLD', jsonb_build_array('sem', null, null),
    'PRI2', jsonb_build_array('clique_email', 'email_campaign', 'E1'),
    'NFC', jsonb_build_array('clique_email', 'email_campaign', 'E1'),
    'REF', jsonb_build_array('link', 'email_campaign', 'E1'));
  if v_got is distinct from v_want
     or (select s.utm from manywolf.sales s where s.workspace_id = v_w and s.order_id = 'GA')
        is distinct from '{"id": "spring_2026", "source": "google"}'::jsonb
     or (select s.status from manywolf.sales s where s.workspace_id = v_w and s.order_id = 'PRI') <> 'refunded'
     or (select s.status from manywolf.sales s where s.workspace_id = v_w and s.order_id = 'PRI2') <> 'canceled' then
    raise exception 'FALHOU 1: atribuição %', (select jsonb_object_agg(k, v_got -> k) from jsonb_object_keys(v_got || v_want) k
      where v_got -> k is distinct from v_want -> k);
  end if;

  -- 2) leituras como viewer
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_rev := manywolf.email_campaign_revenue(v_w, v_e1);
  v_revw := manywolf.wa_campaign_revenue(v_w1);
  v_revd := manywolf.wa_broadcast_revenue(v_bd1);
  v_e := jsonb_build_object(
    'fora', pg_temp.err(format('select manywolf.email_campaign_revenue(%L, %L)', v_w2, v_e3)),
    'outra', pg_temp.err(format('select manywolf.email_campaign_revenue(%L, %L)', v_w, v_e3)),
    'wa_inexistente', pg_temp.err(format('select manywolf.wa_campaign_revenue(%L)', gen_random_uuid())),
    'disparo_inexistente', pg_temp.err(format('select manywolf.wa_broadcast_revenue(%L)', gen_random_uuid())),
    'disparo_de_campanha', pg_temp.err(format('select manywolf.wa_broadcast_revenue(%L)', v_bw1)));
  v_list := manywolf.sales_list(v_w, (v_t at time zone c_tz)::date - 1, (v_t at time zone c_tz)::date + 1, null, null, 100);
  reset role;
  if v_rev - 'ultima_venda_em' <> jsonb_build_object(
       'por_moeda', jsonb_build_array(
         jsonb_build_object('moeda', 'BRL', 'compras', 3, 'receita_minor', 13500, 'reembolsos', 1,
           'reembolso_minor', 1500, 'liquida_minor', 12000),
         jsonb_build_object('moeda', 'USD', 'compras', 1, 'receita_minor', 300, 'reembolsos', 1,
           'reembolso_minor', 300, 'liquida_minor', 0)),
       'pelo_link', jsonb_build_object('compras', 2), 'estimadas', jsonb_build_object('compras', 2), 'pendentes', 1)
     or (v_rev ->> 'ultima_venda_em')::timestamptz is distinct from v_t
     or v_revw - 'ultima_venda_em' <> jsonb_build_object(
       'por_moeda', jsonb_build_array(jsonb_build_object('moeda', 'BRL', 'compras', 2, 'receita_minor', 5700,
         'reembolsos', 0, 'reembolso_minor', 0, 'liquida_minor', 5700)),
       'pelo_link', jsonb_build_object('compras', 1), 'estimadas', jsonb_build_object('compras', 1), 'pendentes', 0)
     or v_revd - 'ultima_venda_em' <> jsonb_build_object(
       'por_moeda', jsonb_build_array(jsonb_build_object('moeda', 'USD', 'compras', 1, 'receita_minor', 500,
         'reembolsos', 0, 'reembolso_minor', 0, 'liquida_minor', 500)),
       'pelo_link', jsonb_build_object('compras', 1), 'estimadas', jsonb_build_object('compras', 0), 'pendentes', 0)
     or manywolf.campaign_revenue_core(v_w, 'email_campaign', v_e2) <> jsonb_build_object('por_moeda', '[]'::jsonb,
       'pelo_link', jsonb_build_object('compras', 0), 'estimadas', jsonb_build_object('compras', 0), 'pendentes', 0,
       'ultima_venda_em', null)
     or v_e is distinct from jsonb_build_object(
       'fora', 'P0002 Campanha não encontrada.',
       'outra', 'P0002 Campanha não encontrada.',
       'wa_inexistente', 'P0002 Campanha não encontrada.',
       'disparo_inexistente', 'P0002 Disparo não encontrado.',
       'disparo_de_campanha', '22023 Este disparo faz parte de uma campanha; as vendas aparecem na campanha.') then
    raise exception 'FALHOU 2: leituras % | % | % | %', v_rev, v_revw, v_revd, v_e;
  end if;

  -- 3) B22e: o link de resultados da W1 abre o painel, sem vendas (as vendas ficam na tela, pela wa_campaign_revenue)
  insert into manywolf.wa_results_links (workspace_id, campaign_id, token_hash, expires_at)
  values (v_w, v_w1, encode(sha256(convert_to(v_tag, 'UTF8')), 'hex'), now() + interval '1 day');
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_tag, 'UTF8')), 'hex'));
  if v_open ->> 'status' <> 'ok' or v_open #>> '{resultado,tipo}' <> 'relatorio'
     or v_open::text ~ '(vendas|receita|compras|por_moeda|ultima_venda_em)' then
    raise exception 'FALHOU 3: vendas no link %', left(v_open::text, 400);
  end if;

  -- 4) sales_list: a campanha e o selo
  select jsonb_object_agg(x ->> 'order_id', x -> 'campanha') into v_x
  from jsonb_array_elements(v_list -> 'items') x where x ->> 'order_id' in ('L-E', 'L-D', 'CLK', 'WAU', 'GA', 'AMB');
  if v_x is distinct from jsonb_build_object(
       'L-E', jsonb_build_object('tipo', 'email_campaign', 'id', v_e1, 'nome', 'Black Friday', 'selo', 'pelo_link',
         'atribuicao', 'link'),
       'L-D', jsonb_build_object('tipo', 'wa_broadcast', 'id', v_bd1,
         'nome', 'Disparo de ' || to_char((v_t - interval '1 day') at time zone c_tz, 'DD/MM/YYYY HH24:MI'),
         'selo', 'pelo_link', 'atribuicao', 'link'),
       'CLK', jsonb_build_object('tipo', 'email_campaign', 'id', v_e1, 'nome', 'Black Friday', 'selo', 'estimada',
         'atribuicao', 'clique_email'),
       'WAU', jsonb_build_object('tipo', 'wa_campaign', 'id', v_w1, 'nome', 'Lançamento Nov', 'selo', 'estimada',
         'atribuicao', 'utm_campaign'),
       'GA', jsonb_build_object('tipo', null, 'id', null, 'nome', 'Não identificada', 'selo', null, 'atribuicao', 'sem'),
       'AMB', jsonb_build_object('tipo', null, 'id', null, 'nome', 'Não identificada', 'selo', null,
         'atribuicao', 'ambiguo')) then
    raise exception 'FALHOU 4: sales_list %', v_x;
  end if;

  -- 5) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('sales_attribute', 'campaign_revenue_core', 'email_campaign_revenue',
        'wa_campaign_revenue', 'wa_broadcast_revenue', 'sales_ingest', 'sales_list', 'wa_results_link_open')) <> 8
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef
           and p.proname in ('email_campaign_revenue', 'wa_campaign_revenue', 'wa_broadcast_revenue')) <> 3
     or has_function_privilege('authenticated', 'manywolf.sales_attribute(uuid, jsonb, uuid, timestamptz)', 'execute')
     or has_function_privilege('service_role', 'manywolf.sales_attribute(uuid, jsonb, uuid, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.campaign_revenue_core(uuid, text, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.campaign_revenue_core(uuid, text, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_revenue(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_campaign_revenue(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_broadcast_revenue(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_revenue(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_broadcast_revenue(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_campaign_revenue(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz,
       text, text, text, jsonb, jsonb)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.sales_ingest(uuid, text, text, text, bigint, text,
       timestamptz, text, text, text, jsonb, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_link_open(text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.sales_list(uuid, date, date, text, text, int)', 'execute')
     or pg_temp.err('update manywolf.sales set attribution = ''link'' where workspace_id = ''' || v_w || ''' and order_id = ''GA''')
        not like '23514 %' then
    raise exception 'FALHOU 5: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B21: atribuição na 1ª entrega (link e-, w- e d-; ambíguo sem fallback; não achado com fallback; utm.id de outra ferramenta aceito; último clique de e-mail em 7 dias sem descadastro; WhatsApp só com 1 candidato em 7 dias; link vence clique, clique vence UTM); leituras por moeda com reembolsos, pelo link e estimadas, pendentes; de fora P0002; disparo de campanha 22023; o link da B22 sem vendas (B22e); campanha e selo na sales_list; privilégios (rollback proposital)';
end
$$;
