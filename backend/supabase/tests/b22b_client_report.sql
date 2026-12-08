-- Relatório para o cliente por grupo e/ou campanha e período (B22b, 20270150120000). Antes dela: PENDENTE. Depois:
-- 1) recusas na ordem P0002 → 42501 → 22023: workspace de fora ou nulo, grupo e campanha de fora (ou nulos, ou
--    arquivada); viewer e agent 42501 (leem a lista); nenhum grupo nem campanha; mais de 50 grupos; mais de 20
--    campanhas; campanha em rascunho, em andamento (com envio) e cancelada sem envio; período fora de 1 a 92 dias; validade fora de 1 a 90;
--    nenhuma recusa grava;
-- 2) token: 43 caracteres base64url (B39, 20270177120000: ou o código de 12 base62, com o caminho), devolvido 1 vez; só o sha256 guardado; repetidos contam uma vez; a lista do
--    workspace sem token nem hash, com o que cada relatório cobre; a lista da B22 por campanha não mostra relatório;
-- 3) abertura do relatório: só as chaves aprovadas; por grupo os 6 números iguais aos da wa_group_results_summary no
--    mesmo período; o total pelo núcleo da B17 com os grupos juntos; cada campanha igual à resposta da B22 (sem o
--    vencimento e sem vendas); nenhuma isca (nome, telefone, e-mail, jid, convite, query, número usado, ids, vendas);
-- 4) o link da B22 (B22e): o mesmo painel, só com a campanha, sem mensagem nem vendas;
-- 5) limite de 60 por minuto também no relatório;
-- 6) desligar (wa_results_link_revoke: viewer 42501), vencido e inexistente: null (a Edge responde o mesmo 404);
--    campanha arquivada e grupo apagado saem do relatório;
-- 7) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_phone constant text := '5581977770001';
  c_pphone constant text := '5581966660009';
  c_name constant text := 'Maria Isca';
  c_mail constant text := 'isca@exemplo.com';
  c_invite constant text := 'ConviteIsca123456';
  c_tz constant text := 'America/Recife';
  v_u uuid;
  v_w uuid; v_w2 uuid; v_a uuid; v_a2 uuid; v_g1 uuid; v_g2 uuid; v_g3 uuid;
  v_c uuid; v_cc uuid; v_cn uuid; v_cd uuid; v_cr uuid; v_ca uuid; v_c2 uuid;
  v_bt uuid; v_bp uuid; v_bk uuid; v_br uuid;
  v_st bigint; v_sp bigint;
  v_t0 timestamptz := date_trunc('minute', now()) - interval '2 days';
  v_from date;
  v_to date;
  v_g51 uuid[];
  v_c21 uuid[];
  v_e jsonb := '{}';
  v_r jsonb; v_r2 jsonb; v_b22 jsonb;
  v_open jsonb;
  v_out jsonb;
  v_list jsonb;
  v_txt text;
  v_s1 jsonb; v_s2 jsonb; v_core jsonb;
  i int;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'manywolf'
                 and table_name = 'wa_results_links' and column_name = 'kind') then
    raise exception 'PENDENTE: relatório para o cliente ainda não aplicado (antes da 20270150120000)';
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
  -- os 6 números aprovados de um resumo da B17
  create function pg_temp.six(p jsonb) returns jsonb language sql as $f$
    select jsonb_build_object('entradas', p->'entradas', 'saidas', p->'saidas',
      'tempo_medio_segundos', p->'tempo_medio_segundos', 'ainda_no_grupo', p->'ainda_no_grupo',
      'ja_estavam', p->'ja_estavam', 'votos', p->'votos')
  $f$;

  -- montagem: w (usuário editor) e w2 de fora
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', c_tz) returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', c_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581977770002', now(), now()) returning id into v_a2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'Turma 1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '2@g.us', 'Turma 2', true) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_a2, v_tag || '3@g.us', 'Outra', true) returning id into v_g3;
  with g as (
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    select v_w, v_a, v_tag || 'x' || n || '@g.us', 'Extra ' || n, true from generate_series(1, 49) n returning id)
  select array_agg(id) || array[v_g1, v_g2] into v_g51 from g;
  -- campanhas: concluída com envio, cancelada com envio, cancelada sem envio, rascunho, arquivada e de fora
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, created_by)
  values (v_w, v_a, 'Lançamento Nov', array[v_g1, v_g2], 'done', v_u) returning id into v_c;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w, v_a, 'Cancelada com envio', array[v_g2], 'canceled') returning id into v_cc;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w, v_a, 'Cancelada sem envio', array[v_g1], 'canceled') returning id into v_cn;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w, v_a, 'Rascunho', array[v_g1]) returning id into v_cd;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w, v_a, 'Em andamento', array[v_g1], 'running') returning id into v_cr;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, archived_at)
  values (v_w, v_a, 'Arquivada', array[v_g1], 'done', now()) returning id into v_ca;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w2, v_a2, 'De fora', array[v_g3], 'done') returning id into v_c2;
  with c as (
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
    select v_w, v_a, 'Muitas ' || n, array[v_g1], 'done' from generate_series(1, 21) n returning id)
  select array_agg(id) into v_c21 from c;
  -- etapas da concluída: texto com links e enquete; uma pendente (não aparece); a cancelada com 1 envio
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0, 'Veja', 2) returning id into v_bt;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0 + interval '2 hours', 'Qual sabor?', array['Chocolate', 'Morango'], 2)
  returning id into v_bp;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0 + interval '1 hour', 'Cancelada', 1) returning id into v_bk;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0 + interval '1 hour', 'Andamento', 1) returning id into v_br;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id, status)
  values (v_w, v_c, v_t0, 'text', 'Veja a oferta: https://loja.com.br/a', v_bt, 'sent'),
         (v_w, v_cc, v_t0 + interval '1 hour', 'text', 'Aviso', v_bk, 'sent'),
         (v_w, v_cr, v_t0 + interval '1 hour', 'text', 'Andamento', v_br, 'sent');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, poll_question, poll_options,
    broadcast_id, status)
  values (v_w, v_c, v_t0 + interval '2 hours', 'poll', 'Qual sabor?', array['Chocolate', 'Morango'], v_bp, 'sent');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, status)
  values (v_w, v_c, now() + interval '1 day', 'text', 'Pendente ' || c_name, 'pending');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bt, v_g1, 'text', 1, 'sent', v_t0) returning id into v_st;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bt, v_g2, 'text', 2, 'sent', v_t0 + interval '1 minute'),
         (v_w, v_bk, v_g2, 'text', 1, 'sent', v_t0 + interval '1 hour'),
         (v_w, v_br, v_g1, 'text', 1, 'sent', v_t0 + interval '1 hour');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bp, v_g1, 'poll', 1, 'sent', v_t0 + interval '2 hours', v_tag || 'P1')
  returning id into v_sp;
  insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
  values (substr(md5(v_tag || '1'), 1, 10), v_w, v_bt, v_g1, v_st, 1, 'https://loja.com.br/a?email=' || c_mail || '#topo'),
         (substr(md5(v_tag || '3'), 1, 10), v_w, v_bt, v_g1, v_st, 2, 'https://wa.me/' || c_phone),
         (substr(md5(v_tag || '4'), 1, 10), v_w, v_bt, v_g1, v_st, 3, 'https://chat.whatsapp.com/' || c_invite);
  insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
  values (v_w, substr(md5(v_tag || '1'), 1, 10), false, manywolf.wa_link_bucket(now()), 3),
         (v_w, substr(md5(v_tag || '3'), 1, 10), false, manywolf.wa_link_bucket(now()), 7);
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at,
    voter_jid, voter_phone, voter_name)
  values (v_w, v_sp, v_bp, v_g1, repeat('a', 64), array['Chocolate'], now(), c_pphone || '@s.whatsapp.net', c_pphone, c_name);
  -- entradas e saídas: uma fora do período, uma estadia fechada no G1, uma entrada no G2; atividade com votos no G1
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, name, changed_at, changed_pos)
  values (v_w, v_g1, c_pphone || '@s.whatsapp.net', c_pphone, c_name, now(), 1);
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action, occurred_at)
  values (v_w, v_g1, null, v_tag || 'velho@s.whatsapp.net', null, 'add', v_t0 - interval '10 days'),
         (v_w, v_g1, null, c_pphone || '@s.whatsapp.net', c_pphone, 'add', v_t0 + interval '3 hours'),
         (v_w, v_g1, null, c_pphone || '@s.whatsapp.net', c_pphone, 'remove', v_t0 + interval '5 hours'),
         (v_w, v_g2, null, v_tag || 'b@lid', null, 'add', v_t0 + interval '6 hours');
  insert into manywolf.wa_group_activity (workspace_id, group_id, day, participant_jid, phone, name, messages, votes,
    first_at, last_at)
  values (v_w, v_g1, (v_t0 at time zone c_tz)::date, c_pphone || '@s.whatsapp.net', c_pphone, c_name, 2, 1, v_t0, v_t0);
  v_from := (v_t0 at time zone c_tz)::date;
  v_to := (now() at time zone c_tz)::date;

  -- 1) recusas
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := jsonb_build_object(
    'ws_fora', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w2, array[v_g3], '{}', v_from, v_to)),
    'ws_nulo', pg_temp.err(format('select manywolf.wa_client_report_create(null, %L, %L, %L, %L)', array[v_g1], '{}', v_from, v_to)),
    'grupo_fora', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, array[v_g1, v_g3], '{}', v_from, v_to)),
    'grupo_nulo', pg_temp.err(format('select manywolf.wa_client_report_create(%L, array[null]::uuid[], %L, %L, %L)', v_w, '{}', v_from, v_to)),
    'camp_fora', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', array[v_c2], v_from, v_to)),
    'camp_arquivada', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', array[v_ca], v_from, v_to)),
    'nenhum', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', '{}', v_from, v_to)),
    'nenhum_nulo', pg_temp.err(format('select manywolf.wa_client_report_create(%L, null, null, %L, %L)', v_w, v_from, v_to)),
    'grupos_51', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, v_g51, '{}', v_from, v_to)),
    'campanhas_21', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', v_c21, v_from, v_to)),
    'rascunho', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', array[v_c, v_cd], v_from, v_to)),
    'em_andamento', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', array[v_cr], v_from, v_to)),
    'cancelada_sem_envio', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', array[v_cn], v_from, v_to)),
    'periodo_invertido', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, array[v_g1], '{}', v_to, v_from - 1)),
    'periodo_93', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, array[v_g1], '{}', v_to - 92, v_to)),
    'periodo_nulo', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, null, %L)', v_w, array[v_g1], '{}', v_to)),
    'dias_0', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L, 0)', v_w, array[v_g1], '{}', v_from, v_to)),
    'dias_91', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L, 91)', v_w, array[v_g1], '{}', v_from, v_to)),
    'lista_fora', pg_temp.err(format('select manywolf.wa_client_reports_list(%L)', v_w2)));
  reset role;
  foreach v_txt in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w and m.user_id = v_u;
    set local role authenticated;
    v_e := v_e || jsonb_build_object(
      v_txt, pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, array[v_g1], '{}', v_from, v_to)),
      v_txt || '_grupo_fora', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, array[v_g3], '{}', v_from, v_to)),
      v_txt || '_nenhum', pg_temp.err(format('select manywolf.wa_client_report_create(%L, %L, %L, %L, %L)', v_w, '{}', '{}', v_from, v_to)),
      v_txt || '_lista', jsonb_typeof(manywolf.wa_client_reports_list(v_w)));
    reset role;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  if v_e is distinct from jsonb_build_object(
      'ws_fora', 'P0002 Workspace não encontrado.', 'ws_nulo', 'P0002 Workspace não encontrado.',
      'grupo_fora', 'P0002 Grupo não encontrado.', 'grupo_nulo', 'P0002 Grupo não encontrado.',
      'camp_fora', 'P0002 Campanha não encontrada.', 'camp_arquivada', 'P0002 Campanha não encontrada.',
      'nenhum', '22023 Escolha pelo menos um grupo ou uma campanha.',
      'nenhum_nulo', '22023 Escolha pelo menos um grupo ou uma campanha.',
      'grupos_51', '22023 Escolha até 50 grupos.', 'campanhas_21', '22023 Escolha até 20 campanhas.',
      'rascunho', '22023 Só entram campanhas concluídas, ou canceladas depois de enviar alguma mensagem.',
      'em_andamento', '22023 Só entram campanhas concluídas, ou canceladas depois de enviar alguma mensagem.',
      'cancelada_sem_envio', '22023 Só entram campanhas concluídas, ou canceladas depois de enviar alguma mensagem.',
      'periodo_invertido', '22023 Escolha um período de 1 a 92 dias.',
      'periodo_93', '22023 Escolha um período de 1 a 92 dias.', 'periodo_nulo', '22023 Escolha um período de 1 a 92 dias.',
      'dias_0', '22023 Escolha de 1 a 90 dias.', 'dias_91', '22023 Escolha de 1 a 90 dias.',
      'lista_fora', 'P0002 Workspace não encontrado.',
      'viewer', '42501 Só admin e editor podem gerar o link para o cliente.',
      'viewer_grupo_fora', 'P0002 Grupo não encontrado.',
      'viewer_nenhum', '42501 Só admin e editor podem gerar o link para o cliente.', 'viewer_lista', 'array',
      'agent', '42501 Só admin e editor podem gerar o link para o cliente.',
      'agent_grupo_fora', 'P0002 Grupo não encontrado.',
      'agent_nenhum', '42501 Só admin e editor podem gerar o link para o cliente.', 'agent_lista', 'array')
     or exists (select 1 from manywolf.wa_results_links l where l.workspace_id in (v_w, v_w2)) then
    raise exception 'FALHOU 1: recusas %', v_e;
  end if;

  -- 2) token, hash, repetidos e a lista
  set local role authenticated;
  v_r := manywolf.wa_client_report_create(v_w, array[v_g1, v_g2, v_g1], array[v_c, v_cc], v_from, v_to);
  v_r2 := manywolf.wa_client_report_create(v_w, array[v_g1], '{}', v_from, v_from, 7);
  v_b22 := manywolf.wa_results_link_create(v_c);
  v_list := manywolf.wa_client_reports_list(v_w);
  v_out := manywolf.wa_results_links_list(v_c);
  reset role;
  if v_r->>'token' !~ '^([A-Za-z0-9_-]{43}|[A-Za-z0-9]{12})$' or v_r2->>'token' !~ '^([A-Za-z0-9_-]{43}|[A-Za-z0-9]{12})$' or v_r->>'token' = v_r2->>'token'
     or (select array_agg(k order by k) from jsonb_object_keys(v_r) k) is distinct from array['expires_at', 'id', 'token']
       and (select array_agg(k order by k) from jsonb_object_keys(v_r) k) is distinct from array['caminho', 'expires_at', 'id', 'token']
     or (select l.token_hash from manywolf.wa_results_links l where l.id = (v_r->>'id')::uuid)
        is distinct from encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex')
     or exists (select 1 from manywolf.wa_results_links l
                where to_jsonb(l)::text like '%' || (v_r->>'token') || '%' or to_jsonb(l)::text like '%' || (v_r2->>'token') || '%')
     or (select row(l.kind, cardinality(l.report_group_ids), cardinality(l.report_campaign_ids), l.campaign_id is null)::text
         from manywolf.wa_results_links l where l.id = (v_r->>'id')::uuid) <> '(report,2,2,t)'
     or abs(extract(epoch from (v_r->>'expires_at')::timestamptz - (now() + interval '30 days'))) > 5
     or abs(extract(epoch from (v_r2->>'expires_at')::timestamptz - (now() + interval '7 days'))) > 5
     or jsonb_array_length(v_list) <> 2
     or v_list::text like '%' || (v_r->>'token') || '%'
     or v_list::text like '%' || encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex') || '%'
     or exists (select 1 from jsonb_array_elements(v_list) x where x ? 'token' or x ? 'token_hash' or x ? 'created_by')
     or (select x from jsonb_array_elements(v_list) x where x->>'id' = v_r->>'id') - 'id' - 'created_at' - 'expires_at'
        is distinct from jsonb_build_object('revoked_at', null, 'status', 'ativo', 'de', v_from, 'ate', v_to,
          'grupos', '["Turma 1", "Turma 2"]'::jsonb, 'campanhas', '["Cancelada com envio", "Lançamento Nov"]'::jsonb)
     or jsonb_array_length(v_out) <> 1 or v_out->0->>'id' <> v_b22->>'id' then
    raise exception 'FALHOU 2: token, hash, repetidos ou listas % %', v_list, v_out;
  end if;

  -- 3) a abertura do relatório
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex'));
  v_out := v_open->'resultado';
  v_txt := v_out::text;
  set local role authenticated;
  v_s1 := manywolf.wa_group_results_summary(v_w, v_from, v_to, v_g1);
  v_s2 := manywolf.wa_group_results_summary(v_w, v_from, v_to, v_g2);
  reset role;
  v_core := manywolf.wa_group_results_core(v_w, array[v_g1, v_g2], v_from::timestamp at time zone c_tz,
    (v_to + 1)::timestamp at time zone c_tz);
  -- B22d: o relatório virou painel (o detalhe no b22d_client_dashboard): as chaves novas, os números de cada grupo iguais
  -- aos da tela (B17) no mesmo período, o total pelo núcleo com os grupos juntos, as 2 campanhas pelo nome; nenhuma
  -- mensagem
  if v_open->>'status' <> 'ok'
     or (select array_agg(k order by k) from jsonb_object_keys(v_out) k)
        is distinct from array['campanhas', 'fuso', 'grupos', 'periodo', 'tipo', 'total', 'vence_em']
     or v_out->>'tipo' <> 'relatorio' or v_out->>'fuso' <> c_tz
     or v_out->'periodo' is distinct from jsonb_build_object('de', to_char(v_from, 'YYYY-MM-DD'), 'ate', to_char(v_to, 'YYYY-MM-DD'))
     or v_out->>'vence_em' <> to_char((v_r->>'expires_at')::timestamptz at time zone c_tz, 'YYYY-MM-DD"T"HH24:MI')
     or (select array_agg(x->>'nome' order by x->>'nome') from jsonb_array_elements(v_out->'grupos') x)
        is distinct from array['Turma 1', 'Turma 2']
     or (select bool_or((g->>'entradas')::int <> (s->>'entradas')::int or (g->>'saidas')::int <> (s->>'saidas')::int
           or g->'tempo_medio_segundos' is distinct from s->'tempo_medio_segundos'
           or (g->>'no_grupo_hoje')::int <> (s->>'ainda_no_grupo')::int + (s->>'ja_estavam')::int)
         from (values (v_out->'grupos'->0, v_s1), (v_out->'grupos'->1, v_s2)) v(g, s))
     or (v_out->'total'->>'entradas')::int <> (v_core->>'entradas')::int
     or (v_out->'total'->>'entradas')::int <> (v_s1->>'entradas')::int + (v_s2->>'entradas')::int
     or (v_out->'total'->>'no_grupo_hoje')::int <> (v_core->>'ainda_no_grupo')::int + (v_core->>'ja_estavam')::int
     or (select array_agg(x->>'nome' order by x->>'nome') from jsonb_array_elements(v_out->'campanhas') x)
        is distinct from array['Cancelada com envio', 'Lançamento Nov']
     or v_txt like '%etapas%' or v_txt like '%Veja a oferta%' or v_txt like '%Aviso%' then
    raise exception 'FALHOU 3a: chaves ou números % % %', v_out, v_s1, v_s2;
  end if;
  if v_txt like '%' || c_phone || '%' or v_txt like '%' || c_pphone || '%' or v_txt like '%' || c_name || '%'
     or v_txt like '%' || c_mail || '%' or v_txt like '%' || c_invite || '%' or v_txt like '%@g.us%'
     or v_txt like '%@s.whatsapp.net%' or v_txt like '%@lid%' or v_txt like '%' || v_u::text || '%'
     or v_txt like '%' || v_tag || '%' or v_txt ~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
     or v_txt ~* 'wa\.me|whatsapp\.com|vendas|receita|pendente|mensagens|pessoas_que_interagiram' then
    raise exception 'FALHOU 3b: dado proibido no relatório';
  end if;

  -- 4) o link da B22 (B22e: o mesmo painel, só com a campanha; o detalhe no b22e_campaign_link_dashboard)
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_b22->>'token', 'UTF8')), 'hex'));
  if (select array_agg(k order by k) from jsonb_object_keys(v_open->'resultado') k)
       is distinct from array['campanhas', 'fuso', 'grupos', 'periodo', 'tipo', 'total', 'vence_em']
     or v_open#>>'{resultado,tipo}' <> 'relatorio' or v_open#>'{resultado,grupos}' <> '[]'::jsonb
     or jsonb_array_length(v_open#>'{resultado,campanhas}') <> 1
     or v_open#>>'{resultado,campanhas,0,nome}' <> 'Lançamento Nov'
     or v_open::text like '%etapas%' or v_open::text like '%Veja a oferta%' or v_open::text like '%vendas%' then
    raise exception 'FALHOU 4: link da B22 fora do painel %', v_open;
  end if;

  -- 5) limite: 60 por minuto no relatório (a abertura do item 3 já contou)
  for i in 2 .. 60 loop
    v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex'));
  end loop;
  v_e := jsonb_build_object('60', v_open->>'status',
    '61', manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex'))->>'status');
  if v_e is distinct from '{"60": "ok", "61": "limite"}'::jsonb then
    raise exception 'FALHOU 5: limite %', v_e;
  end if;
  delete from manywolf.wa_results_link_hits h where h.link_id = (v_r->>'id')::uuid;

  -- 6) desligar, vencer, inexistente; campanha arquivada e grupo apagado saem
  update manywolf.wa_group_campaigns c set archived_at = now() where c.id = v_cc;
  delete from manywolf.wa_groups g where g.id = v_g2;
  v_out := manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex'))->'resultado';
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  v_e := jsonb_build_object('desligar_viewer', pg_temp.err(format('select manywolf.wa_results_link_revoke(%L)', v_r->>'id')));
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  perform manywolf.wa_results_link_revoke((v_r->>'id')::uuid);
  reset role;
  update manywolf.wa_results_links l set created_at = now() - interval '8 days', expires_at = now() - interval '1 second'
  where l.id = (v_r2->>'id')::uuid;
  set local role authenticated;
  v_list := manywolf.wa_client_reports_list(v_w);
  reset role;
  v_e := v_e || jsonb_build_object(
    'desligado', manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex')),
    'vencido', manywolf.wa_results_link_open(encode(sha256(convert_to(v_r2->>'token', 'UTF8')), 'hex')),
    'inexistente', manywolf.wa_results_link_open(repeat('0', 64)),
    'lista', (select jsonb_object_agg(x->>'id', x->>'status') from jsonb_array_elements(v_list) x));
  if v_e is distinct from jsonb_build_object('desligar_viewer', '42501 Só admin e editor podem desligar o link de resultados.',
       'desligado', null, 'vencido', null, 'inexistente', null,
       'lista', jsonb_build_object(v_r->>'id', 'desligado', v_r2->>'id', 'vencido'))
     or jsonb_array_length(v_out->'campanhas') <> 1 or v_out->'campanhas'->0->>'nome' <> 'Lançamento Nov'
     or jsonb_array_length(v_out->'grupos') <> 1 or v_out->'grupos'->0->>'nome' <> 'Turma 1' then
    raise exception 'FALHOU 6: fora do ar ou exclusões % %', v_e, v_out;
  end if;

  -- 7) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_client_report_create', 'wa_client_reports_list',
        'wa_client_report_view', 'wa_client_report_numbers', 'wa_results_campaign_view', 'wa_results_link_open')) <> 6
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_client_report_create', 'wa_client_reports_list',
                  'wa_client_report_view', 'wa_results_campaign_view', 'wa_results_link_open')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or has_function_privilege('authenticated', 'manywolf.wa_results_campaign_view(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_results_campaign_view(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_client_report_view(uuid, uuid[], uuid[], date, date)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_client_report_view(uuid, uuid[], uuid[], date, date)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_client_report_numbers(jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_link_open(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_results_link_open(text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wa_results_link_open(text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_client_report_create(uuid, uuid[], uuid[], date, date, integer)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_client_report_create(uuid, uuid[], uuid[], date, date, integer)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_client_report_create(uuid, uuid[], uuid[], date, date, integer)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_client_reports_list(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_client_reports_list(uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_results_links', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_results_links', 'select') then
    raise exception 'FALHOU 7: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B22b: P0002 antes de 42501 antes de 22023 (workspace, grupo e campanha de fora, nenhum, 50 grupos, 20 campanhas, só concluídas ou canceladas com envio, período, validade); token de 43 uma vez e só o sha256; repetidos uma vez; listas sem token; grupos iguais à B17 no período, total pelo núcleo, campanha igual à B22; sem iscas nem vendas; link da B22 no mesmo painel (B22e); limite; desligar, vencido e inexistente fora; arquivada e grupo apagado saem; privilégios (rollback proposital)';
end
$$;
