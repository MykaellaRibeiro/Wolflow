-- Números do painel (B3.10): dashboard_kpis no período [p_from, p_to) de 10/03 00:00 a 13/03 00:00 em São Paulo
-- (03:00 UTC), com dados semeados dentro, fora e nas bordas do período, na conta 2 (eventos às 01:00 UTC, que é o dia
-- anterior no fuso), noutro workspace e num fluxo apagado; skipped_paused, mensagem falha, mensagem manual, quick reply
-- e resposta pública fora das contas. Cada número com e sem p_account_id; top_flows em ordem, no máximo 5, sem o
-- apagado; daily com dias zerados e no fuso (UTC muda os dias); resolved_at gravado ao resolver e limpo ao reabrir pela
-- RPC, reaberta pelo ingest fora da conta, fechada sem data fora; erros na ordem (P0002 antes de 22023); viewer lê;
-- execute só de authenticated; uma versão de cada função. O usuário é um que já existe em auth.users.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_from timestamptz := '2026-03-10 03:00:00+00';
  v_to timestamptz := '2026-03-13 03:00:00+00';
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_acc1 uuid; v_acc2 uuid; v_acc3 uuid;
  v_k uuid[] := '{}';
  v_kw2 uuid;
  v_cv1 uuid; v_cv2 uuid; v_cv3 uuid; v_cv5 uuid; v_cvw2 uuid;
  v_f uuid[] := '{}';
  v_v uuid[] := '{}';
  v_t uuid[] := '{}';
  v_id uuid;
  v_fdel uuid; v_vdel uuid; v_tdel uuid;
  v_fw2 uuid; v_vw2 uuid; v_tw2 uuid; v_rw2 uuid;
  v_r1 uuid; v_r2 uuid; v_r4 uuid; v_r6 uuid;
  v_graph jsonb := '{"schema_version": 1, "nodes": [], "edges": []}'::jsonb;
  v_all jsonb;
  v_one jsonb;
  v_two jsonb;
  v_utc jsonb;
  v_zero jsonb;
  v_res jsonb;
  v_code text;
  v_n int;
  i int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  -- agent para resolver e reabrir; vira viewer antes das leituras
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig2') returning id into v_acc2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_ig3') returning id into v_acc3;
  for i in 1..7 loop
    insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'K' || i, v_tag || '_k' || i)
    returning id into v_id;
    v_k := v_k || v_id;
  end loop;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w2, 'W2', v_tag || '_kw2') returning id into v_kw2;

  -- comentários: conta 1 na borda de p_from (entra, dia 10), dia 11, último segundo do dia 12, em p_to (sai) e antes
  -- (sai); conta 2 às 01:00 UTC de 11/03 (22:00 de 10/03 no fuso); w2 dentro do período (sai)
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, media_id, contact_id, commented_at) values
    (v_w1, v_acc1, v_tag || '_c1', 'M1', v_k[1], '2026-03-10 03:00:00+00'),
    (v_w1, v_acc1, v_tag || '_c2', 'M1', v_k[1], '2026-03-11 12:00:00+00'),
    (v_w1, v_acc1, v_tag || '_c3', 'M1', v_k[1], '2026-03-13 02:59:59+00'),
    (v_w1, v_acc1, v_tag || '_c4', 'M1', v_k[1], '2026-03-13 03:00:00+00'),
    (v_w1, v_acc1, v_tag || '_c5', 'M1', v_k[1], '2026-03-10 02:59:59+00'),
    (v_w1, v_acc2, v_tag || '_c6', 'M2', v_k[2], '2026-03-11 01:00:00+00'),
    (v_w2, v_acc3, v_tag || '_c7', 'M3', v_kw2, '2026-03-11 12:00:00+00');

  -- fluxos: F1 'A' (conta 1), F2 'B' (conta 2), F3 a F6 'C' a 'F' (conta 1), apagado (conta 1), um em w2
  for i in 1..6 loop
    insert into manywolf.flows (workspace_id, name, status) values (v_w1, chr(64 + i) || ' fluxo ' || v_tag, 'active')
    returning id into v_id;
    v_f := v_f || v_id;
    insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f[i], 1, v_graph)
    returning id into v_id;
    v_v := v_v || v_id;
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
    values (v_w1, v_f[i], v_v[i], 'ig_comment', case when i = 2 then v_acc2 else v_acc1 end) returning id into v_id;
    v_t := v_t || v_id;
  end loop;
  insert into manywolf.flows (workspace_id, name, status, archived_at, deleted_at)
  values (v_w1, '0 apagado ' || v_tag, 'archived', now(), now()) returning id into v_fdel;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_fdel, 1, v_graph)
  returning id into v_vdel;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_fdel, v_vdel, 'ig_comment', v_acc1, false) returning id into v_tdel;
  insert into manywolf.flows (workspace_id, name, status) values (v_w2, 'w2 ' || v_tag, 'active') returning id into v_fw2;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w2, v_fw2, 1, v_graph)
  returning id into v_vw2;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w2, v_fw2, v_vw2, 'ig_comment', v_acc3) returning id into v_tw2;

  -- execuções. F1: r1 dia 10 concluída no dia 10; r2 dia 11 rodando; skipped_paused dia 11 (sai); r4 criada antes e
  -- concluída no dia 10 (só concluída); r5 dia 12 concluída depois de p_to (só iniciada) = 3 iniciadas, 2 concluídas.
  -- F2: r6 às 01:00 UTC de 11/03 (dia 10 no fuso), concluída = 1 e 1. F3 a F6: 1 rodando no dia 12 cada.
  -- Apagado: 5 no dia 11 (contam no total, não no top). w2: 1 concluída no período (sai)
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
    finished_at)
  values (v_w1, v_v[1], v_t[1], v_k[1], v_tag || '_r1', 'completed', '2026-03-10 12:00+00', '2026-03-10 13:00+00')
  returning id into v_r1;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  values (v_w1, v_v[1], v_t[1], v_k[1], v_tag || '_r2', 'running', '2026-03-11 12:00+00') returning id into v_r2;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
    finished_at)
  values (v_w1, v_v[1], v_t[1], v_k[1], v_tag || '_r3', 'skipped_paused', '2026-03-11 13:00+00', '2026-03-11 13:00+00');
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
    finished_at)
  values (v_w1, v_v[1], v_t[1], v_k[1], v_tag || '_r4', 'completed', '2026-03-09 12:00+00', '2026-03-10 12:00+00')
  returning id into v_r4;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
    finished_at)
  values (v_w1, v_v[1], v_t[1], v_k[1], v_tag || '_r5', 'completed', '2026-03-12 12:00+00', '2026-03-13 05:00+00');
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
    finished_at)
  values (v_w1, v_v[2], v_t[2], v_k[2], v_tag || '_r6', 'completed', '2026-03-11 01:00+00', '2026-03-11 02:00+00')
  returning id into v_r6;
  for i in 3..6 loop
    insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
    values (v_w1, v_v[i], v_t[i], v_k[3], v_tag || '_rf' || i, 'running', '2026-03-12 12:00+00');
  end loop;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  select v_w1, v_vdel, v_tdel, v_k[4], v_tag || '_rd' || g, 'running', '2026-03-11 12:00+00' from generate_series(1, 5) g;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at,
    finished_at)
  values (v_w2, v_vw2, v_tw2, v_kw2, v_tag || '_rw2', 'completed', '2026-03-11 12:00+00', '2026-03-11 13:00+00')
  returning id into v_rw2;

  -- conversas: cv1 (conta 1) engajada no dia 10; cv2 (conta 2) engajada às 01:30 UTC de 11/03 (dia 10 no fuso); cv3
  -- (conta 1) engajada no dia 12; cv4 (conta 1) engajada depois de p_to; cv5 (conta 1) fechada sem data (antes da
  -- migration); cvw2 de w2 engajada no período
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, lead_engaged_at)
  values (v_w1, v_k[1], 'instagram', v_acc1, '2026-03-10 12:30+00', '2026-03-10 12:30+00') returning id into v_cv1;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, lead_engaged_at)
  values (v_w1, v_k[2], 'instagram', v_acc2, '2026-03-11 01:30+00', '2026-03-11 01:30+00') returning id into v_cv2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, lead_engaged_at)
  values (v_w1, v_k[5], 'instagram', v_acc1, '2026-03-12 20:00+00', '2026-03-12 20:00+00') returning id into v_cv3;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, lead_engaged_at)
  values (v_w1, v_k[6], 'instagram', v_acc1, '2026-03-13 04:00+00', '2026-03-13 04:00+00');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, status)
  values (v_w1, v_k[7], 'instagram', v_acc1, '2026-03-11 12:00+00', 'closed') returning id into v_cv5;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, lead_engaged_at)
  values (v_w2, v_kw2, 'instagram', v_acc3, '2026-03-11 12:00+00', '2026-03-11 12:00+00') returning id into v_cvw2;

  -- mensagens. DMs da automação: r1 no dia 10, r2 no dia 11 (conta 1), r6 no dia 10 (conta 2) = 3; fora: r1 falha sem
  -- sent_at, manual sem run, r4 antes do período, w2. Cliques: postback na conta 1 (dia 10) e na conta 2 (dia 12) = 2;
  -- fora: quick reply, postback em p_to, postback em w2. Resposta pública de r1 não é DM
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id,
    sent_at) values
    (v_w1, v_cv1, 'outbound', 'oi', 'sent', 'instagram', v_r1, 'm1', '2026-03-10 12:01+00'),
    (v_w1, v_cv1, 'outbound', 'oi', 'failed', 'instagram', v_r1, 'm2', null),
    (v_w1, v_cv1, 'outbound', 'oi', 'sent', 'instagram', v_r2, 'm1', '2026-03-11 12:01+00'),
    (v_w1, v_cv1, 'outbound', 'oi', 'sent', 'instagram', v_r4, 'm1', '2026-03-09 12:01+00'),
    (v_w1, v_cv1, 'outbound', 'manual', 'sent', 'instagram', null, null, '2026-03-11 14:00+00'),
    (v_w1, v_cv2, 'outbound', 'oi', 'sent', 'instagram', v_r6, 'm1', '2026-03-11 01:05+00'),
    (v_w2, v_cvw2, 'outbound', 'oi', 'sent', 'instagram', v_rw2, 'm1', '2026-03-11 12:01+00');
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, raw_payload, sent_at)
  values
    (v_w1, v_cv1, 'inbound', 'Quero', 'received', 'instagram', '{"postback": {"payload": "b1"}}', '2026-03-10 15:00+00'),
    (v_w1, v_cv1, 'inbound', 'Sim', 'received', 'instagram', '{"message": {"quick_reply": {"payload": "q1"}}}',
      '2026-03-10 15:05+00'),
    (v_w1, v_cv1, 'inbound', 'Quero', 'received', 'instagram', '{"postback": {"payload": "b1"}}', '2026-03-13 03:00+00'),
    (v_w1, v_cv2, 'inbound', 'Quero', 'received', 'instagram', '{"postback": {"payload": "b1"}}', '2026-03-12 15:00+00'),
    (v_w2, v_cvw2, 'inbound', 'Quero', 'received', 'instagram', '{"postback": {"payload": "b1"}}', '2026-03-11 15:00+00');
  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body, status, sent_at)
  values (v_w1, v_r1, 'pr', v_tag || '_c1', 'oi', 'sent', '2026-03-10 12:02+00');

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- 1. resolved_at: cv1 resolvida fica; cv3 resolvida e reaberta pela RPC volta a nula; cv2 resolvida e reaberta pelo
  -- ingest (status open, marca fica) sai da conta; cv5 fechada sem data sai
  if not manywolf.set_conversation_resolved(v_cv1, true) or not manywolf.set_conversation_resolved(v_cv3, true)
     or not manywolf.set_conversation_resolved(v_cv2, true) or not manywolf.set_conversation_resolved(v_cv3, false) then
    reset role;
    raise exception 'FALHOU 1: resolver ou reabrir devolveu false';
  end if;
  reset role;
  update manywolf.conversations c set status = 'open' where c.id = v_cv2;
  if (select c.resolved_at from manywolf.conversations c where c.id = v_cv1) is distinct from now()
     or (select c.resolved_at from manywolf.conversations c where c.id = v_cv3) is not null
     or (select c.resolved_at from manywolf.conversations c where c.id = v_cv2) is distinct from now() then
    raise exception 'FALHOU 1: resolved_at ao resolver e reabrir';
  end if;

  -- daqui em diante só leitura, como viewer
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_all := manywolf.dashboard_kpis(v_w1, v_from, v_to);
  v_one := manywolf.dashboard_kpis(v_w1, v_from, v_to, v_acc1);
  v_two := manywolf.dashboard_kpis(v_w1, v_from, v_to, v_acc2);
  v_utc := manywolf.dashboard_kpis(v_w1, v_from, v_to, null, 'UTC');
  v_zero := manywolf.dashboard_kpis(v_w1, '2026-03-20 03:00+00', '2026-03-22 03:00+00');
  v_res := manywolf.dashboard_kpis(v_w1, now() - interval '1 hour', now() + interval '1 hour');
  reset role;

  -- 2. totais do workspace, da conta 1 e da conta 2
  if v_all - 'top_flows' - 'daily' is distinct from jsonb_build_object('comments_received', 4, 'flows_started', 13,
       'flows_completed', 3, 'automation_dms_sent', 3, 'button_clicks', 2, 'leads_engaged', 3,
       'conversations_resolved', 0) then
    raise exception 'FALHOU 2: workspace %', v_all - 'top_flows' - 'daily';
  end if;
  if v_one - 'top_flows' - 'daily' is distinct from jsonb_build_object('comments_received', 3, 'flows_started', 12,
       'flows_completed', 2, 'automation_dms_sent', 2, 'button_clicks', 1, 'leads_engaged', 2,
       'conversations_resolved', 0) then
    raise exception 'FALHOU 2: conta 1 %', v_one - 'top_flows' - 'daily';
  end if;
  if v_two - 'top_flows' - 'daily' is distinct from jsonb_build_object('comments_received', 1, 'flows_started', 1,
       'flows_completed', 1, 'automation_dms_sent', 1, 'button_clicks', 1, 'leads_engaged', 1,
       'conversations_resolved', 0) then
    raise exception 'FALHOU 2: conta 2 %', v_two - 'top_flows' - 'daily';
  end if;

  -- 3. top_flows: A (3 iniciadas, 2 concluídas), depois os de 1 por nome; no máximo 5; o apagado (5) fora
  if (select jsonb_agg(jsonb_build_array(x->>'name', (x->>'started')::int, (x->>'completed')::int)
        order by o) from jsonb_array_elements(v_all->'top_flows') with ordinality t(x, o))
     is distinct from jsonb_build_array(
       jsonb_build_array('A fluxo ' || v_tag, 3, 2), jsonb_build_array('B fluxo ' || v_tag, 1, 1),
       jsonb_build_array('C fluxo ' || v_tag, 1, 0), jsonb_build_array('D fluxo ' || v_tag, 1, 0),
       jsonb_build_array('E fluxo ' || v_tag, 1, 0))
     or (v_all->'top_flows'->0->>'flow_id')::uuid is distinct from v_f[1] then
    raise exception 'FALHOU 3: top do workspace %', v_all->'top_flows';
  end if;
  if (select jsonb_agg(x->>'name' order by o) from jsonb_array_elements(v_one->'top_flows') with ordinality t(x, o))
     is distinct from jsonb_build_array('A fluxo ' || v_tag, 'C fluxo ' || v_tag, 'D fluxo ' || v_tag,
       'E fluxo ' || v_tag, 'F fluxo ' || v_tag) then
    raise exception 'FALHOU 3: top da conta 1 %', v_one->'top_flows';
  end if;

  -- 4. daily no fuso de São Paulo: dias 10, 11 e 12, com o zero de leads no dia 11; em UTC, dias 10 a 13
  if v_all->'daily' is distinct from jsonb_build_array(
       jsonb_build_object('date', '2026-03-10', 'comments_received', 2, 'flows_started', 2, 'leads_engaged', 2),
       jsonb_build_object('date', '2026-03-11', 'comments_received', 1, 'flows_started', 6, 'leads_engaged', 0),
       jsonb_build_object('date', '2026-03-12', 'comments_received', 1, 'flows_started', 5, 'leads_engaged', 1)) then
    raise exception 'FALHOU 4: daily %', v_all->'daily';
  end if;
  if (select jsonb_agg(jsonb_build_array(x->>'date', (x->>'comments_received')::int) order by o)
      from jsonb_array_elements(v_utc->'daily') with ordinality t(x, o))
     is distinct from '[["2026-03-10", 1], ["2026-03-11", 2], ["2026-03-12", 0], ["2026-03-13", 1]]'::jsonb then
    raise exception 'FALHOU 4: daily em UTC %', v_utc->'daily';
  end if;
  if v_zero is distinct from jsonb_build_object('comments_received', 0, 'flows_started', 0, 'flows_completed', 0,
       'automation_dms_sent', 0, 'button_clicks', 0, 'leads_engaged', 0, 'conversations_resolved', 0,
       'top_flows', '[]'::jsonb, 'daily', jsonb_build_array(
         jsonb_build_object('date', '2026-03-20', 'comments_received', 0, 'flows_started', 0, 'leads_engaged', 0),
         jsonb_build_object('date', '2026-03-21', 'comments_received', 0, 'flows_started', 0, 'leads_engaged', 0))) then
    raise exception 'FALHOU 4: período sem dados %', v_zero;
  end if;

  -- 5. resolvidas agora: só cv1 (cv3 reaberta pela RPC, cv2 reaberta pelo ingest, cv5 sem data)
  if (v_res->>'conversations_resolved')::int <> 1 then
    raise exception 'FALHOU 5: resolvidas %', v_res->>'conversations_resolved';
  end if;

  -- 6. erros na ordem: não membro e workspace nulo P0002 antes do período; conta de outro workspace P0002; 22023 para
  -- período invertido, vazio, nulo, acima de 366 dias e fuso inválido; 366 dias exatos passam
  set local role authenticated;
  foreach v_code in array array[
      'select manywolf.dashboard_kpis(''' || v_w2 || ''', ''' || v_to || ''', ''' || v_from || ''')',
      'select manywolf.dashboard_kpis(null, ''' || v_to || ''', ''' || v_from || ''')',
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_to || ''', ''' || v_from || ''', ''' || v_acc3 || ''')']
  loop
    begin
      execute v_code;
      reset role;
      raise exception 'FALHOU 6: passou sem P0002: %', v_code;
    exception when sqlstate 'P0002' then null;
    end;
  end loop;
  foreach v_code in array array[
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_to || ''', ''' || v_from || ''')',
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_from || ''', ''' || v_from || ''')',
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_from || ''', null)',
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_from || ''', ''' || (v_from + interval '367 days') || ''')',
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_from || ''', ''' || v_to || ''', null, ''Marte/Olimpo'')',
      'select manywolf.dashboard_kpis(''' || v_w1 || ''', ''' || v_from || ''', ''' || v_to || ''', null, null)']
  loop
    begin
      execute v_code;
      reset role;
      raise exception 'FALHOU 6: passou sem 22023: %', v_code;
    exception when sqlstate '22023' then null;
    end;
  end loop;
  perform manywolf.dashboard_kpis(v_w1, v_from, v_from + interval '366 days');
  reset role;

  -- 7. grants, coluna, índices e versões
  if not has_function_privilege('authenticated', 'manywolf.dashboard_kpis(uuid, timestamptz, timestamptz, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.dashboard_kpis(uuid, timestamptz, timestamptz, uuid, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.dashboard_kpis(uuid, timestamptz, timestamptz, uuid, text)', 'execute')
     or not has_column_privilege('authenticated', 'manywolf.conversations', 'resolved_at', 'select') then
    raise exception 'FALHOU 7: grants';
  end if;
  if to_regclass('manywolf.messages_workspace_sent_idx') is null
     or to_regclass('manywolf.conversations_workspace_engaged_idx') is null
     or to_regclass('manywolf.conversations_workspace_resolved_idx') is null then
    raise exception 'FALHOU 7: índices';
  end if;
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('dashboard_kpis', 'set_conversation_resolved');
  if v_n <> 2 or not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'dashboard_kpis'
        and p.provolatile = 's' and p.prosecdef and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 7: versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: totais do workspace (4 comentários, 13 iniciadas, 3 concluídas, 3 DMs da automação, 2 cliques, 3 engajadas), da conta 1 e da conta 2 com bordas, skipped_paused, falha, manual, quick reply, resposta pública, outro workspace e apagado fora; top_flows com A 3/2 e os de 1 por nome, no máximo 5, sem o apagado; daily nos dias do fuso com zeros e em UTC com outros dias; período sem dados todo zerado; resolved_at gravado e limpo e só a resolvida que continua fechada contada; P0002 antes de 22023 e os 22023; viewer lê; só authenticated executa; coluna, índices e uma versão de cada passaram (rollback proposital)';
end
$$;
