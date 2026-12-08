-- Painel completo (B14, 20270119120000): wa_daily_report, email_daily_report, wa_link_ranking e email_campaign_ranking.
-- Antes delas: PENDENTE. Dois workspaces com os mesmos dados (w1 no fuso Asia/Tokyo, w2 no padrão; o viewer só em w1,
-- então qualquer número do vizinho dobraria os de w1). Horários no fuso de w1: T_A 1 s antes da meia-noite que abre o
-- período R (3 dias: hoje - 3 a hoje - 1; fora), T_B na meia-noite (1º dia), T_D 1 s antes da meia-noite de hoje (3º
-- dia), T_E na meia-noite de hoje (fora); o 2º dia fica zerado. Confere: as séries dia a dia em R (com a conta do
-- WhatsApp e a de outra conta), os rankings (empate estável, até 20, disparos só até o fim do período, robô fora), as
-- somas de 7 dias iguais à kpis_overview(7), 1 e 92 dias com todos os dias, 93 recusado, erros na ordem (P0002 antes
-- de 22023), nada de contato na resposta, versões, atributos e grants. B14b (20270120120000): disparos e último disparo
-- do ranking de links só pelo envio sent antes do fim do período, no horário do envio; bordas de fuso em
-- America/New_York (início do horário de verão) e Asia/Kathmandu (+05:45) nas 4. Tudo num bloco que termina em raise.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_tz text := 'Asia/Tokyo';
  v_today date;
  v_m0 timestamptz; v_m3 timestamptz;
  t_a timestamptz; t_b timestamptz; t_d timestamptz; t_e timestamptz; t_old timestamptz; t_l timestamptz;
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_ws uuid;
  v_wa uuid; v_wb uuid; v_wa1 uuid; v_wa2 uuid;
  v_ga uuid; v_gb uuid;
  v_b uuid; v_s bigint;
  v_c uuid; v_k uuid;
  v_x1 uuid; v_x2 uuid;
  v_c1 uuid; v_c2 uuid; v_c4 uuid; v_c5 uuid;
  v_c1w1 uuid; v_c2w1 uuid; v_c4w1 uuid; v_c5w1 uuid; v_x2w1 uuid;
  v_r jsonb; v_ra jsonb; v_rb jsonb; v_e1 jsonb; v_l jsonb; v_cs jsonb; v_cc jsonb;
  v_w7 jsonb; v_e7 jsonb; v_l7 jsonb; v_c7 jsonb; v_k7 jsonb;
  v_ll jsonb; v_cl jsonb; v_d1 jsonb; v_d92 jsonb; v_cn jsonb;
  v_e jsonb := '{}'::jsonb;
  v_code text;
  v_n int;
  i int; j int;
  v_wz uuid; v_tzz text; v_dz date; v_tsz timestamptz[]; v_b4 uuid;
  v_zw jsonb; v_ze jsonb; v_zl jsonb; v_zc jsonb;
begin
  -- as 4 desde a 20270119120000; a wa_link_ranking pelo envio desde a 20270120120000 (B14b)
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_daily_report', 'email_daily_report', 'wa_link_ranking', 'email_campaign_ranking')) < 4
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_link_ranking' and p.prosrc like '%B14b%') then
    raise exception 'PENDENTE: ranking de links pelo envio (B14b) ainda não aplicado (antes da 20270120120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  v_today := (now() at time zone v_tz)::date;
  v_m0 := v_today::timestamp at time zone v_tz;
  v_m3 := (v_today - 3)::timestamp at time zone v_tz;
  t_a := v_m3 - interval '1 second';
  t_b := v_m3;
  t_d := v_m0 - interval '1 second';
  t_e := v_m0;
  t_old := (v_today - 10)::timestamp at time zone v_tz + interval '1 hour';
  t_l := (v_today - 8)::timestamp at time zone v_tz + interval '1 hour';
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', v_tz) returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');

  foreach v_ws in array array[v_w1, v_w2] loop
    -- WhatsApp: contas A e B, um grupo em cada; um disparo por envio
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (v_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0'),
      now(), now()) returning id into v_wa;
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (v_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0'),
      now(), now()) returning id into v_wb;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_ws, v_wa, v_tag || 'a' || v_ws || '@g.us', 'GA', true) returning id into v_ga;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_ws, v_wb, v_tag || 'b' || v_ws || '@g.us', 'GB', true) returning id into v_gb;
    -- envios (conta, status, sent_at, updated_at): em R, dia 1 = A e B enviados e A failed; dia 3 = A enviado e A
    -- unknown; fora: T_A, T_E, T_OLD, pulado e cancelado
    for i in 1..10 loop
      insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text,
        group_count)
      values (v_ws, case when i = 3 then v_wb else v_wa end, '5500', 'done', t_b, 'Oi', 1) returning id into v_b;
      insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
        error_code, updated_at)
      select v_ws, v_b, case when i = 3 then v_gb else v_ga end, 'text', 1, s, at_sent, e, at_upd
      from (values
        (1, 'sent', t_a, null::text, t_a), (2, 'sent', t_b, null, t_b), (3, 'sent', t_b, null, t_b),
        (4, 'sent', t_d, null, t_d), (5, 'sent', t_e, null, t_e), (6, 'failed', null, 'provider_error', t_b),
        (7, 'unknown', null, 'not_confirmed', t_d), (8, 'skipped', null, 'not_member', t_b),
        (9, 'canceled', null, 'canceled', t_b), (10, 'sent', t_old, null, t_old)) x(n, s, at_sent, e, at_upd)
      where x.n = i;
    end loop;

    -- links (B14b: disparos e último disparo pelo envio sent antes do fim de R, no horário do envio): X1 com U1 e U2,
    -- X2 com U1 (registrado em T_OLD + 2 h, enviado em T_OLD + 3 h: o último de U1), X3 com U3, todos sent; fora dos
    -- disparos de U1: X4 (registrado e enviado na meia-noite que fecha R), X5 (registrado antes do fim de R, enviado na
    -- meia-noite que o fecha), X6 (failed), X8 (failed com sent_at, dado incoerente: só o status o tira); X7 com U4,
    -- unknown, com 1 clique em R (U4 fica com 0 disparos e sem último). Cliques de pessoa U1 3 + 2, U2 5 (+1 fora), U3
    -- 2, U4 1; robô 10 em U1 (fora)
    for i in 1..8 loop
      insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text,
        group_count)
      values (v_ws, v_wa, '5500', 'done', t_old, 'Link', 1) returning id into v_b;
      insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
        error_code, updated_at)
      select v_ws, v_b, v_ga, 'text', 1, s, at_sent, e, coalesce(at_sent, t_old)
      from (values
        (1, 'sent', t_old, null::text), (2, 'sent', t_old + interval '3 hours', null), (3, 'sent', t_old, null),
        (4, 'sent', t_e, null), (5, 'sent', t_e, null), (6, 'failed', null, 'provider_error'),
        (7, 'unknown', null, 'not_confirmed'), (8, 'failed', t_old, 'provider_error')) x(n, s, at_sent, e)
      where x.n = i
      returning id into v_s;
      insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url,
        created_at)
      select substr(md5(v_tag || v_ws || i || '-' || p), 1, 10), v_ws, v_b, v_ga, v_s, p, u, at
      from (values
        (1, 1, 'https://a.example/1', t_old), (1, 2, 'https://a.example/2', t_old),
        (2, 1, 'https://a.example/1', t_old + interval '2 hours'), (3, 1, 'https://a.example/3', t_old),
        (4, 1, 'https://a.example/1', t_e), (5, 1, 'https://a.example/1', t_old + interval '1 hour'),
        (6, 1, 'https://a.example/1', t_old + interval '1 hour'), (7, 1, 'https://a.example/4', t_old),
        (8, 1, 'https://a.example/1', t_old + interval '4 hours')) x(n, p, u, at)
      where x.n = i;
      if i = 2 then v_x2 := v_b; end if;
    end loop;
    insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
    values
      (v_ws, substr(md5(v_tag || v_ws || '1-1'), 1, 10), false, t_b, 3),
      (v_ws, substr(md5(v_tag || v_ws || '1-1'), 1, 10), true, t_b, 10),
      (v_ws, substr(md5(v_tag || v_ws || '2-1'), 1, 10), false, t_d, 2),
      (v_ws, substr(md5(v_tag || v_ws || '1-2'), 1, 10), false, t_b, 5),
      (v_ws, substr(md5(v_tag || v_ws || '1-2'), 1, 10), false, t_a, 1),
      (v_ws, substr(md5(v_tag || v_ws || '3-1'), 1, 10), false, t_d, 2),
      (v_ws, substr(md5(v_tag || v_ws || '7-1'), 1, 10), false, t_b, 1);
    -- 25 destinos com 1 a 25 cliques em T_L (o limite de 20), em 5 envios de 5 links
    for i in 1..5 loop
      insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text,
        group_count)
      values (v_ws, v_wa, '5500', 'done', t_old, 'Lote', 1) returning id into v_b;
      insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
        updated_at)
      values (v_ws, v_b, v_ga, 'text', 1, 'sent', t_old, t_old) returning id into v_s;
      for j in 1..5 loop
        insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url,
          created_at)
        values (substr(md5(v_tag || v_ws || 'L' || i || '-' || j), 1, 10), v_ws, v_b, v_ga, v_s, j,
          'https://b.example/' || lpad(((i - 1) * 5 + j)::text, 2, '0'), t_old);
        insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
        values (v_ws, substr(md5(v_tag || v_ws || 'L' || i || '-' || j), 1, 10), false, t_l, (i - 1) * 5 + j);
      end loop;
    end loop;

    -- e-mail: C1 (3 em T_B, 2 abertos, 1 clicado; 1 bounce e 1 descadastro em T_D; 1 sem envio), C2 (2 em T_B, abertos
    -- e clicados), C3 (5 em T_A e 1 em T_E, fora de R), C4 e C5 (1 cada em T_D, empate; C5 mais nova)
    insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, created_at)
    values (v_ws, 'C1 ' || v_tag, 'A', 'done', t_old, t_old) returning id into v_c1;
    insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, created_at)
    values (v_ws, 'C2 ' || v_tag, 'A', 'done', t_old, t_old + interval '1 minute') returning id into v_c2;
    insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, created_at)
    values (v_ws, 'C3 ' || v_tag, 'A', 'done', t_old, t_old + interval '2 minutes') returning id into v_c;
    insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, created_at)
    values (v_ws, 'C4 ' || v_tag, 'A', 'done', t_old, t_old + interval '3 minutes') returning id into v_c4;
    insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, created_at)
    values (v_ws, 'C5 ' || v_tag, 'A', 'done', t_old, t_old + interval '4 minutes') returning id into v_c5;
    for i in 1..15 loop
      insert into manywolf.contacts (workspace_id, name, email, phone)
      values (v_ws, v_tag || '_nome' || i, v_tag || '-' || i || '@x.com', '5500800000' || lpad(i::text, 3, '0'))
      returning id into v_k;
      insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
        position, resend_email_id, unsubscribe_token_hash, sent_at, delivered_at, opened_at, open_count, clicked_at,
        click_count, unsubscribed_at)
      select camp, v_ws, v_k, v_tag || '-' || i || '@x.com', s, 1, i, v_tag || '-' || v_ws || '-' || i,
        encode(sha256(convert_to(v_tag || v_ws || i, 'UTF8')), 'hex'), at_sent, dl, op,
        case when op is null then 0 else 1 end, cl, case when cl is null then 0 else 1 end, un
      from (values
        (1, v_c1, 'sent', t_b, t_b, t_b, t_b, null::timestamptz), (2, v_c1, 'sent', t_b, t_b, t_b, null, null),
        (3, v_c1, 'sent', t_b, t_b, null, null, null), (4, v_c1, 'bounced', t_d, null, null, null, null),
        (5, v_c1, 'sent', t_d, t_d, null, null, t_d), (6, v_c1, 'unknown', null, null, null, null, null),
        (7, v_c2, 'sent', t_b, t_b, t_b, t_b, null), (8, v_c2, 'sent', t_b, t_b, t_b, t_b, null),
        (9, v_c, 'sent', t_a, t_a, null, null, null), (10, v_c, 'sent', t_a, t_a, null, null, null),
        (11, v_c, 'sent', t_a, t_a, null, null, null), (12, v_c, 'sent', t_a, t_a, null, null, null),
        (13, v_c, 'sent', t_e, t_e, null, null, null), (14, v_c4, 'sent', t_d, null, null, null, null),
        (15, v_c5, 'sent', t_d, null, null, null, null)
      ) x(n, camp, s, at_sent, dl, op, cl, un)
      where x.n = i;
    end loop;
    -- C3 com 5 em T_A: o 5º
    insert into manywolf.contacts (workspace_id, name, email) values (v_ws, v_tag || '_nome16', v_tag || '-16@x.com')
    returning id into v_k;
    insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
      position, resend_email_id, unsubscribe_token_hash, sent_at, delivered_at)
    values (v_c, v_ws, v_k, v_tag || '-16@x.com', 'sent', 1, 16, v_tag || '-' || v_ws || '-16',
      encode(sha256(convert_to(v_tag || v_ws || 16, 'UTF8')), 'hex'), t_a, t_a);
    -- 25 campanhas com 1 a 25 enviados em T_L (o limite de 20)
    for i in 1..25 loop
      insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at)
      values (v_ws, 'L' || lpad(i::text, 2, '0') || ' ' || v_tag, 'A', 'done', t_old) returning id into v_c;
      for j in 1..i loop
        insert into manywolf.contacts (workspace_id, name, email)
        values (v_ws, v_tag || '_nomeL', v_tag || '-l' || i || '-' || j || '@x.com') returning id into v_k;
        insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
          position, resend_email_id, unsubscribe_token_hash, sent_at)
        values (v_c, v_ws, v_k, v_tag || '-l' || i || '-' || j || '@x.com', 'sent', 1, j,
          v_tag || '-' || v_ws || '-l' || i || '-' || j,
          encode(sha256(convert_to(v_tag || v_ws || 'l' || i || '-' || j, 'UTF8')), 'hex'), t_l);
      end loop;
    end loop;
    if v_ws = v_w1 then
      v_wa1 := v_wa; v_c1w1 := v_c1; v_c2w1 := v_c2; v_c4w1 := v_c4; v_c5w1 := v_c5; v_x2w1 := v_x2;
    else
      v_wa2 := v_wa;
    end if;
  end loop;

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_daily_report(v_w1, v_today - 3, v_today - 1);
  v_ra := manywolf.wa_daily_report(v_w1, v_today - 3, v_today - 1, v_wa1);
  v_e1 := manywolf.email_daily_report(v_w1, v_today - 3, v_today - 1);
  v_l := manywolf.wa_link_ranking(v_w1, v_today - 3, v_today - 1);
  v_cs := manywolf.email_campaign_ranking(v_w1, v_today - 3, v_today - 1);
  v_cc := manywolf.email_campaign_ranking(v_w1, v_today - 3, v_today - 1, 'clicks');
  v_cn := manywolf.email_campaign_ranking(v_w1, v_today - 3, v_today - 1, null);
  v_w7 := manywolf.wa_daily_report(v_w1, v_today - 6, v_today);
  v_e7 := manywolf.email_daily_report(v_w1, v_today - 6, v_today);
  v_l7 := manywolf.wa_link_ranking(v_w1, v_today - 6, v_today);
  v_c7 := manywolf.email_campaign_ranking(v_w1, v_today - 6, v_today);
  v_k7 := manywolf.kpis_overview(v_w1, 7);
  v_ll := manywolf.wa_link_ranking(v_w1, v_today - 8, v_today - 8);
  v_cl := manywolf.email_campaign_ranking(v_w1, v_today - 8, v_today - 8);
  v_d1 := manywolf.wa_daily_report(v_w1, v_today - 2, v_today - 2);
  v_d92 := manywolf.email_daily_report(v_w1, v_today - 91, v_today);
  reset role;

  -- 1. série do WhatsApp em R: dia a dia (com o dia zerado), totais, a conta A e o período no fuso
  if v_r -> 'periodo' is distinct from jsonb_build_object('de', v_today - 3, 'ate', v_today - 1, 'fuso', v_tz)
     or v_r -> 'dias' is distinct from jsonb_build_array(
       jsonb_build_object('dia', v_today - 3, 'enviados', 2, 'falhas', 1),
       jsonb_build_object('dia', v_today - 2, 'enviados', 0, 'falhas', 0),
       jsonb_build_object('dia', v_today - 1, 'enviados', 1, 'falhas', 1))
     or v_r -> 'totais' is distinct from '{"enviados": 3, "falhas": 2}'::jsonb then
    raise exception 'FALHOU 1: série do WhatsApp %', v_r;
  end if;
  if v_ra -> 'dias' -> 0 is distinct from jsonb_build_object('dia', v_today - 3, 'enviados', 1, 'falhas', 1)
     or v_ra -> 'totais' is distinct from '{"enviados": 2, "falhas": 2}'::jsonb then
    raise exception 'FALHOU 1: série do WhatsApp da conta A %', v_ra;
  end if;

  -- 2. série do e-mail em R
  if v_e1 -> 'dias' is distinct from jsonb_build_array(
       jsonb_build_object('dia', v_today - 3, 'enviados', 5, 'entregues', 5, 'aberturas', 4, 'cliques', 3, 'bounces', 0,
         'descadastros', 0),
       jsonb_build_object('dia', v_today - 2, 'enviados', 0, 'entregues', 0, 'aberturas', 0, 'cliques', 0, 'bounces', 0,
         'descadastros', 0),
       jsonb_build_object('dia', v_today - 1, 'enviados', 4, 'entregues', 1, 'aberturas', 0, 'cliques', 0, 'bounces', 1,
         'descadastros', 1))
     or v_e1 -> 'totais' is distinct from
       '{"enviados": 9, "entregues": 6, "aberturas": 4, "cliques": 3, "bounces": 1, "descadastros": 1}'::jsonb
     or v_e1 -> 'aberturas_aproximadas' is distinct from 'true'::jsonb then
    raise exception 'FALHOU 2: série do e-mail %', v_e1;
  end if;

  -- 3. ranking de links em R: empate pela URL, robô e clique fora de R fora; disparos e último disparo só pelo envio
  -- sent antes do fim de R, no horário do envio (B14b); destino só com envio unknown: 0 disparos, sem último
  if v_l -> 'links' is distinct from jsonb_build_array(
       jsonb_build_object('url', 'https://a.example/1', 'cliques', 5, 'disparos', 2,
         'ultimo_disparo', jsonb_build_object('broadcast_id', v_x2w1, 'em', t_old + interval '3 hours')),
       jsonb_build_object('url', 'https://a.example/2', 'cliques', 5, 'disparos', 1,
         'ultimo_disparo', (v_l -> 'links' -> 1 -> 'ultimo_disparo')),
       jsonb_build_object('url', 'https://a.example/3', 'cliques', 2, 'disparos', 1,
         'ultimo_disparo', (v_l -> 'links' -> 2 -> 'ultimo_disparo')),
       jsonb_build_object('url', 'https://a.example/4', 'cliques', 1, 'disparos', 0, 'ultimo_disparo', null))
     or (v_l -> 'links' -> 1 -> 'ultimo_disparo' ->> 'em')::timestamptz is distinct from t_old
     or v_l -> 'cliques_aproximados' is distinct from 'true'::jsonb then
    raise exception 'FALHOU 3: ranking de links %', v_l;
  end if;

  -- 4. ranking de campanhas em R: por enviados e por cliques, empate pela mais nova; null = enviados
  if (select jsonb_agg(x -> 'campaign_id') from jsonb_array_elements(v_cs -> 'campanhas') x)
       is distinct from jsonb_build_array(v_c1w1, v_c2w1, v_c5w1, v_c4w1)
     or (select jsonb_agg(x -> 'campaign_id') from jsonb_array_elements(v_cc -> 'campanhas') x)
       is distinct from jsonb_build_array(v_c2w1, v_c1w1, v_c5w1, v_c4w1)
     or v_cs -> 'campanhas' -> 0 is distinct from jsonb_build_object('campaign_id', v_c1w1, 'nome', 'C1 ' || v_tag,
       'status', 'done', 'enviados', 5, 'entregues', 4, 'aberturas', 2, 'cliques', 1, 'bounces', 1, 'descadastros', 1)
     or v_cs ->> 'ordem' is distinct from 'sent' or v_cc ->> 'ordem' is distinct from 'clicks'
     or v_cn -> 'campanhas' is distinct from v_cs -> 'campanhas' or v_cn ->> 'ordem' is distinct from 'sent' then
    raise exception 'FALHOU 4: ranking de campanhas % / %', v_cs, v_cc;
  end if;

  -- 5. 7 dias: as somas batem com a kpis_overview(7)
  if (v_w7 -> 'totais' ->> 'enviados')::int is distinct from (v_k7 -> 'whatsapp' ->> 'enviados')::int
     or (v_w7 -> 'totais' ->> 'falhas')::int is distinct from (v_k7 -> 'whatsapp' ->> 'falhas')::int
     or (v_w7 -> 'totais' ->> 'enviados')::int <> 7
     or (select bool_or((v_e7 -> 'totais' ->> k)::int is distinct from (v_k7 -> 'email' ->> k)::int)
         from unnest(array['enviados', 'entregues', 'aberturas', 'cliques', 'bounces', 'descadastros']) k)
     or (v_e7 -> 'totais' ->> 'enviados')::int <> 15
     or (select sum((x ->> 'cliques')::int) from jsonb_array_elements(v_l7 -> 'links') x)
       is distinct from (v_k7 -> 'whatsapp' ->> 'links_rastreados')::int
     or (select sum((x ->> 'enviados')::int) from jsonb_array_elements(v_c7 -> 'campanhas') x)
       is distinct from (v_k7 -> 'email' ->> 'enviados')::int then
    raise exception 'FALHOU 5: 7 dias contra a kpis_overview: % % % % / %', v_w7 -> 'totais', v_e7 -> 'totais',
      v_l7 -> 'links', v_c7 -> 'campanhas', v_k7;
  end if;

  -- 6. limite de 20 nos rankings, na ordem
  if jsonb_array_length(v_ll -> 'links') <> 20 or v_ll -> 'links' -> 0 ->> 'url' <> 'https://b.example/25'
     or v_ll -> 'links' -> 19 ->> 'url' <> 'https://b.example/06'
     or jsonb_array_length(v_cl -> 'campanhas') <> 20 or v_cl -> 'campanhas' -> 0 ->> 'nome' <> 'L25 ' || v_tag
     or v_cl -> 'campanhas' -> 19 ->> 'nome' <> 'L06 ' || v_tag then
    raise exception 'FALHOU 6: limite de 20: % / %', v_ll -> 'links', v_cl -> 'campanhas';
  end if;

  -- 7. 1 dia e 92 dias com todos os dias, em ordem
  if jsonb_array_length(v_d1 -> 'dias') <> 1 or v_d1 -> 'dias' -> 0 is distinct from
       jsonb_build_object('dia', v_today - 2, 'enviados', 0, 'falhas', 0)
     or jsonb_array_length(v_d92 -> 'dias') <> 92
     or (v_d92 -> 'dias' -> 0 ->> 'dia')::date <> v_today - 91 or (v_d92 -> 'dias' -> 91 ->> 'dia')::date <> v_today
     or exists (select 1 from jsonb_array_elements(v_d92 -> 'dias') with ordinality x(v, i)
                where (x.v ->> 'dia')::date <> v_today - 91 + (x.i::int - 1)) then
    raise exception 'FALHOU 7: 1 e 92 dias: % / %', v_d1, jsonb_array_length(v_d92 -> 'dias');
  end if;

  -- 8. nada de contato na resposta
  if position(v_tag || '_nome' in (v_r || v_ra || v_e1 || v_l || v_cs || v_cc || v_ll || v_cl)::text) > 0
     or position('@x.com' in (v_e1 || v_cs || v_cc || v_cl)::text) > 0
     or position('@g.us' in (v_r || v_ra || v_l || v_ll)::text) > 0
     or exists (select 1 from jsonb_each(v_cs -> 'campanhas' -> 0) e where e.key not in ('campaign_id', 'nome', 'status',
                  'enviados', 'entregues', 'aberturas', 'cliques', 'bounces', 'descadastros'))
     or exists (select 1 from jsonb_each(v_l -> 'links' -> 0) e where e.key not in ('url', 'cliques', 'disparos',
                  'ultimo_disparo')) then
    raise exception 'FALHOU 8: dado de contato ou de grupo na resposta';
  end if;

  -- 9. erros na ordem: P0002 (workspace; conta da série do WhatsApp) antes de 22023 (período; ordem)
  set local role authenticated;
  begin v_r := manywolf.wa_daily_report(v_w2, v_today - 92, v_today); v_e := v_e || '{"wa_outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wa_outro_ws', sqlstate); end;
  begin v_r := manywolf.wa_daily_report(null, v_today, v_today); v_e := v_e || '{"wa_ws_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wa_ws_nulo', sqlstate); end;
  begin v_r := manywolf.wa_daily_report(v_w1, v_today - 92, v_today, v_wa2); v_e := v_e || '{"wa_conta_vizinha": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wa_conta_vizinha', sqlerrm); end;
  begin v_r := manywolf.wa_daily_report(v_w1, v_today, v_today, gen_random_uuid()); v_e := v_e || '{"wa_conta": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wa_conta', sqlstate); end;
  begin v_r := manywolf.wa_daily_report(v_w1, v_today - 92, v_today); v_e := v_e || '{"wa_93": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wa_93', sqlstate || ' ' || sqlerrm); end;
  begin v_r := manywolf.email_daily_report(v_w2, v_today - 92, v_today); v_e := v_e || '{"em_outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('em_outro_ws', sqlstate); end;
  begin v_r := manywolf.email_daily_report(v_w1, v_today, v_today - 1); v_e := v_e || '{"em_invertido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('em_invertido', sqlstate); end;
  begin v_r := manywolf.email_daily_report(v_w1, null, v_today); v_e := v_e || '{"em_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('em_nulo', sqlstate); end;
  begin v_r := manywolf.wa_link_ranking(v_w2, v_today - 92, v_today); v_e := v_e || '{"ln_outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ln_outro_ws', sqlstate); end;
  begin v_r := manywolf.wa_link_ranking(v_w1, v_today - 92, v_today); v_e := v_e || '{"ln_93": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ln_93', sqlstate); end;
  begin v_r := manywolf.email_campaign_ranking(v_w2, v_today - 92, v_today, 'x'); v_e := v_e || '{"cp_outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cp_outro_ws', sqlstate); end;
  begin v_r := manywolf.email_campaign_ranking(v_w1, v_today - 92, v_today, 'x'); v_e := v_e || '{"cp_93_ordem": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cp_93_ordem', sqlerrm); end;
  begin v_r := manywolf.email_campaign_ranking(v_w1, v_today, v_today, 'x'); v_e := v_e || '{"cp_ordem": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cp_ordem', sqlstate || ' ' || sqlerrm); end;
  begin v_r := manywolf.email_campaign_ranking(v_w1, v_today, v_today, ''); v_e := v_e || '{"cp_ordem_vazia": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cp_ordem_vazia', sqlstate); end;
  reset role;
  if v_e is distinct from jsonb_build_object('wa_outro_ws', 'P0002', 'wa_ws_nulo', 'P0002',
      'wa_conta_vizinha', 'Conta não encontrada.', 'wa_conta', 'P0002',
      'wa_93', '22023 Escolha um período de 1 a 92 dias.', 'em_outro_ws', 'P0002', 'em_invertido', '22023',
      'em_nulo', '22023', 'ln_outro_ws', 'P0002', 'ln_93', '22023', 'cp_outro_ws', 'P0002',
      'cp_93_ordem', 'Escolha um período de 1 a 92 dias.', 'cp_ordem', '22023 Ordem inválida. Use sent ou clicks.',
      'cp_ordem_vazia', '22023') then
    raise exception 'FALHOU 9: erros %', v_e;
  end if;

  -- 10. uma versão de cada, atributos e só authenticated executando
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('wa_daily_report', 'email_daily_report', 'wa_link_ranking', 'email_campaign_ranking')
    and p.prorettype = 'jsonb'::regtype and p.provolatile = 's' and p.prosecdef
    and p.proconfig = array['search_path=""']
    and pg_get_function_identity_arguments(p.oid) in (
      'p_workspace_id uuid, p_from date, p_to date, p_account_id uuid',
      'p_workspace_id uuid, p_from date, p_to date',
      'p_workspace_id uuid, p_from date, p_to date, p_order text');
  if v_n <> 4 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('wa_daily_report', 'email_daily_report',
                    'wa_link_ranking', 'email_campaign_ranking')) <> 4 then
    raise exception 'FALHOU 10: versões ou atributos (%)', v_n;
  end if;
  select string_agg(f || ' ' || r || '=' || has_function_privilege(r, f, 'execute'), ', ' order by f, r) into v_code
  from unnest(array['manywolf.wa_daily_report(uuid, date, date, uuid)', 'manywolf.email_daily_report(uuid, date, date)',
                    'manywolf.wa_link_ranking(uuid, date, date)', 'manywolf.email_campaign_ranking(uuid, date, date, text)']) f
  cross join unnest(array['anon', 'authenticated', 'service_role']) r
  where has_function_privilege(r, f, 'execute') is distinct from (r = 'authenticated');
  if v_code is not null then
    raise exception 'FALHOU 10: grants fora do esperado: %', v_code;
  end if;
  -- B14b: o índice dos links por destino (a medição de 506 mil links pediu); auditoria 14/11: pelo md5 do destino
  if not exists (select 1 from pg_indexes i where i.schemaname = 'manywolf'
                 and i.indexname in ('wa_tracked_links_workspace_url_idx', 'wa_tracked_links_workspace_url_md5_idx')
                 and (i.indexdef like '%(workspace_id, md5(target_url), created_at DESC)%'
                      or (i.indexdef like '%(workspace_id, target_url, created_at DESC)%'
                          and to_regclass('manywolf.wa_group_create_attempts') is null))) then
    raise exception 'FALHOU 10: índice dos links por destino ausente';
  end if;

  -- 11. bordas de fuso nas 4 (B14b, sugestão do Codex): America/New_York no dia em que começa o horário de verão
  -- (08/03/2026, 23 h) e Asia/Kathmandu (+05:45); um evento de cada tipo 1 s antes da meia-noite que abre o dia D, na
  -- meia-noite, 1 s depois, 1 s antes da meia-noite que o fecha e nela: D conta 3, os vizinhos 1 cada
  for i in 1..2 loop
    v_tzz := (array['America/New_York', 'Asia/Kathmandu'])[i];
    v_dz := (array['2026-03-08', '2026-10-20'])[i]::date;
    v_tsz := array[v_dz::timestamp at time zone v_tzz - interval '1 second', v_dz::timestamp at time zone v_tzz,
      v_dz::timestamp at time zone v_tzz + interval '1 second', (v_dz + 1)::timestamp at time zone v_tzz - interval '1 second',
      (v_dz + 1)::timestamp at time zone v_tzz];
    insert into manywolf.workspaces (name, timezone) values (v_tag || '_z' || i, v_tzz) returning id into v_wz;
    insert into manywolf.memberships (workspace_id, user_id, role) values (v_wz, v_user, 'viewer');
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (v_wz, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0'),
      now(), now()) returning id into v_wa;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_wz, v_wa, v_tag || 'z' || v_wz || '@g.us', 'GZ', true) returning id into v_ga;
    insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at)
    values (v_wz, 'Z ' || v_tag, 'A', 'done', v_tsz[1]) returning id into v_c;
    for j in 1..5 loop
      insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text,
        group_count)
      values (v_wz, v_wa, '5500', 'done', v_tsz[j], 'Oi', 1) returning id into v_b;
      insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
        updated_at)
      values (v_wz, v_b, v_ga, 'text', 1, 'sent', v_tsz[j], v_tsz[j]) returning id into v_s;
      insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url,
        created_at)
      values (substr(md5(v_tag || v_wz || 'z' || j), 1, 10), v_wz, v_b, v_ga, v_s, 1, 'https://c.example/z', v_tsz[j]);
      insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
      values (v_wz, substr(md5(v_tag || v_wz || 'z' || j), 1, 10), false, v_tsz[j], 1);
      insert into manywolf.contacts (workspace_id, name, email)
      values (v_wz, v_tag || '_nomez', v_tag || '-z' || i || '-' || j || '@x.com') returning id into v_k;
      insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
        position, resend_email_id, unsubscribe_token_hash, sent_at)
      values (v_c, v_wz, v_k, v_tag || '-z' || i || '-' || j || '@x.com', 'sent', 1, j, v_tag || '-z' || i || '-' || j,
        encode(sha256(convert_to(v_tag || 'z' || i || '-' || j, 'UTF8')), 'hex'), v_tsz[j]);
      if j = 4 then v_b4 := v_b; end if;
    end loop;
    set local role authenticated;
    v_zw := manywolf.wa_daily_report(v_wz, v_dz - 1, v_dz + 1);
    v_ze := manywolf.email_daily_report(v_wz, v_dz - 1, v_dz + 1);
    v_zl := manywolf.wa_link_ranking(v_wz, v_dz, v_dz);
    v_zc := manywolf.email_campaign_ranking(v_wz, v_dz, v_dz);
    reset role;
    if v_zw -> 'dias' is distinct from jsonb_build_array(
         jsonb_build_object('dia', v_dz - 1, 'enviados', 1, 'falhas', 0),
         jsonb_build_object('dia', v_dz, 'enviados', 3, 'falhas', 0),
         jsonb_build_object('dia', v_dz + 1, 'enviados', 1, 'falhas', 0))
       or (select jsonb_agg(x -> 'enviados') from jsonb_array_elements(v_ze -> 'dias') x) is distinct from '[1, 3, 1]'::jsonb
       or (select jsonb_agg(x -> 'dia') from jsonb_array_elements(v_ze -> 'dias') x)
         is distinct from jsonb_build_array(v_dz - 1, v_dz, v_dz + 1)
       or v_zl -> 'links' is distinct from jsonb_build_array(jsonb_build_object('url', 'https://c.example/z', 'cliques', 3,
         'disparos', 4, 'ultimo_disparo', jsonb_build_object('broadcast_id', v_b4, 'em', v_tsz[4])))
       or (v_zc -> 'campanhas' -> 0 ->> 'enviados')::int is distinct from 3 then
      raise exception 'FALHOU 11: bordas no fuso %: % / % / % / %', v_tzz, v_zw -> 'dias', v_ze -> 'dias', v_zl -> 'links',
        v_zc -> 'campanhas';
    end if;
  end loop;

  raise exception 'OK: como viewer, a série do WhatsApp (enviados e falhas por dia, dia zerado, meia-noite no fuso, conta A e conta do vizinho recusada), a série do e-mail (enviados, entregues, aberturas, cliques, bounces e descadastros pelo dia do envio), o ranking de links (cliques de pessoa no período, robô fora, empate pela URL, disparos e último disparo só pelo envio sent antes do fim do período e no horário do envio, destino só com envio unknown com 0 disparos) e o de campanhas (por enviados e por cliques, empate pela mais nova, null = enviados), somas de 7 dias iguais à kpis_overview, limite de 20 nos 2 rankings, 1 e 92 dias com todos os dias, nada de contato nem de grupo na resposta, erros na ordem (P0002 antes de 22023), uma versão de cada, atributos e só authenticated executando, e as bordas de fuso nas 4 (America/New_York no dia em que começa o horário de verão e Asia/Kathmandu com +05:45: 1 s antes, na meia-noite e 1 s depois, nas 2 pontas do dia) passaram (rollback proposital)';
end
$$;
