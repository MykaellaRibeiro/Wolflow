-- Link da B22 por campanha no formato do painel (B22e, 20270163120000). Antes dela: PENDENTE. Depois:
-- 1) o link da campanha aberto pelo token (como a Edge, service_role): as chaves do relatório da B22d (tipo
--    'relatorio'), sem grupo avulso (grupos [] e total null), 1 campanha com as chaves do bloco; nenhuma mensagem
--    enviada (nem o texto, nem "etapas"), sem "vendas";
-- 2) os mesmos blocos da B22d: a resposta (sem vence_em) igual à wa_client_report_view só com a campanha, no período da
--    B22 em dias no fuso (do dia do 1º envio até hoje); os números conferidos à mão (entradas, saídas, série por dia,
--    tempo médio, no grupo hoje, nome e foto dos grupos, enquete com votantes únicos e votos por opção, cliques sem
--    robô por link sem query);
-- 3) nenhuma isca na resposta (telefone, e-mail, jid, nome e hash de quem votou, texto da mensagem, ids, utm);
-- 4) campanha sem envio: o período é só hoje, com os blocos zerados;
-- 5) o vencimento no fuso; versões, atributos e privilégios da wa_results_link_open (só o service_role).
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_tz constant text := 'America/Recife';
  c_phone constant text := '5581977770001';
  c_voter constant text := '5581966660009';
  c_vname constant text := 'Maria Votante';
  c_body constant text := 'Mensagem Isca Texto: compre agora';
  c_pic constant text := 'gp-' || md5('foto do grupo') || '.jpg';
  v_u uuid; v_w uuid; v_a uuid; v_g1 uuid; v_g2 uuid; v_g3 uuid; v_c uuid; v_c0 uuid;
  v_bt uuid; v_bp uuid; v_bo uuid;
  v_sp1 bigint; v_sp2 bigint; v_st1 bigint;
  v_d0 date := (now() at time zone c_tz)::date - 2;
  v_l jsonb; v_l0 jsonb; v_open jsonb; v_out jsonb; v_cp jsonb;
  v_txt text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_results_link_open' and p.prosrc like '%B22e:%') then
    raise exception 'PENDENTE: link por campanha no formato do painel ainda não aplicado (antes da 20270163120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.at(d date, hhmm text) returns timestamptz language sql as $f$
    select (d + hhmm::time) at time zone 'America/Recife'
  $f$;

  -- montagem: G1 (foto copiada, isca no nome) e G2 (sem foto) na campanha; G3 do mesmo workspace fora dela
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', c_tz) returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', c_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, picture_path, picture_key)
  values (v_w, v_a, v_tag || '1@g.us', 'Turma Isca (81) 99999-0000', true, c_pic, 'https://pps.whatsapp.net/v/t61/um.jpg')
  returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '2@g.us', 'Turma 2', true) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '3@g.us', 'Fora da campanha', true) returning id into v_g3;
  -- a campanha concluída: 1 texto com links (no dia 0) e 1 enquete com iscas (no dia 1)
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, created_by)
  values (v_w, v_a, 'Lançamento isca.teste@exemplo.com', array[v_g1, v_g2], 'done', v_u) returning id into v_c;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', pg_temp.at(v_d0, '10:00'), c_body, 2) returning id into v_bt;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, c_phone, 'done', pg_temp.at(v_d0 + 1, '12:00'), 'Qual sabor? fale isca.teste@exemplo.com',
    array['Chocolate', 'Morango (81) 3456-7890'], 2) returning id into v_bp;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id, status)
  values (v_w, v_c, pg_temp.at(v_d0, '10:00'), 'text', c_body, v_bt, 'sent');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, poll_question, poll_options,
    broadcast_id, status)
  values (v_w, v_c, pg_temp.at(v_d0 + 1, '12:00'), 'poll', 'Qual sabor? fale isca.teste@exemplo.com',
    array['Chocolate', 'Morango (81) 3456-7890'], v_bp, 'sent');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bt, v_g1, 'text', 1, 'sent', pg_temp.at(v_d0, '10:00')) returning id into v_st1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bt, v_g2, 'text', 2, 'sent', pg_temp.at(v_d0, '10:01'));
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bp, v_g1, 'poll', 1, 'sent', pg_temp.at(v_d0 + 1, '12:00'), v_tag || 'P1') returning id into v_sp1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bp, v_g2, 'poll', 2, 'sent', pg_temp.at(v_d0 + 1, '12:01'), v_tag || 'P2') returning id into v_sp2;
  -- os links do texto no G1: os cliques sem robô do período contam; robô e antes do 1º dia não; a query sai
  insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
  values (substr(md5(v_tag || 'l1'), 1, 10), v_w, v_bt, v_g1, v_st1, 1, 'https://loja.com.br/oferta?utm_source=x'),
         (substr(md5(v_tag || 'l2'), 1, 10), v_w, v_bt, v_g1, v_st1, 2, 'https://loja.com.br/contato/isca.teste@exemplo.com');
  insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
  values (v_w, substr(md5(v_tag || 'l1'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0, '11:00')), 2),
         (v_w, substr(md5(v_tag || 'l1'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0 + 1, '11:00')), 1),
         (v_w, substr(md5(v_tag || 'l1'), 1, 10), true, date_trunc('hour', pg_temp.at(v_d0 + 1, '11:00')), 5),
         (v_w, substr(md5(v_tag || 'l1'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0 - 1, '11:00')), 9),
         (v_w, substr(md5(v_tag || 'l2'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0 + 2, '08:00')), 1);
  -- uma enquete avulsa no G1 (fora da campanha: não entra)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, c_phone, 'done', pg_temp.at(v_d0 + 2, '09:00'), 'Vem na live?', array['Sim', 'Não'], 1)
  returning id into v_bo;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bo, v_g1, 'poll', 1, 'sent', pg_temp.at(v_d0 + 2, '09:00'), v_tag || 'P3');
  -- votos: a pessoa A nos 2 grupos (conta 1 vez entre os votantes), B no G1, C retirou no G2
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at,
    voter_jid, voter_phone, voter_name)
  values (v_w, v_sp1, v_bp, v_g1, repeat('a', 64), array['Chocolate'], now(), c_voter || '@s.whatsapp.net', c_voter, c_vname),
         (v_w, v_sp1, v_bp, v_g1, repeat('b', 64), array['Chocolate', 'Morango (81) 3456-7890'], now(), null, null, null),
         (v_w, v_sp2, v_bp, v_g2, repeat('a', 64), array['Chocolate'], now(), c_voter || '@s.whatsapp.net', c_voter, c_vname),
         (v_w, v_sp2, v_bp, v_g2, repeat('c', 64), '{}', now(), null, null, null);
  -- entradas e saídas: G1 entrou no dia 0 e no dia 1, 1 saiu no dia 1 (estadia de 1 dia); o número da conta entrou
  -- (fora); 1 antes do 1º dia (fora); G2 entrou no dia 2; G3 (fora da campanha) entrou no dia 1
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action, occurred_at)
  values (v_w, v_g1, null, c_voter || '@s.whatsapp.net', c_voter, 'add', pg_temp.at(v_d0, '09:00')),
         (v_w, v_g1, null, v_tag || 'x@lid', null, 'add', pg_temp.at(v_d0 + 1, '09:00')),
         (v_w, v_g1, null, c_voter || '@s.whatsapp.net', c_voter, 'remove', pg_temp.at(v_d0 + 1, '09:00')),
         (v_w, v_g1, null, c_phone || '@s.whatsapp.net', c_phone, 'add', pg_temp.at(v_d0 + 1, '10:00')),
         (v_w, v_g1, null, v_tag || 'old@lid', null, 'add', pg_temp.at(v_d0 - 3, '09:00')),
         (v_w, v_g2, null, v_tag || 'y@lid', null, 'add', pg_temp.at(v_d0 + 2, '11:00')),
         (v_w, v_g3, null, v_tag || 'z@lid', null, 'add', pg_temp.at(v_d0 + 1, '11:00'));
  -- no grupo hoje: G1 2 (1 que entrou e 1 que já estava), G2 1; quem saiu e o número da conta ficam fora
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, name, changed_at, changed_pos,
    is_base, left_at)
  values (v_w, v_g1, v_tag || 'x@lid', null, null, now(), 1, false, null),
         (v_w, v_g1, v_tag || 'base@lid', null, null, now(), 1, true, null),
         (v_w, v_g1, c_voter || '@s.whatsapp.net', c_voter, c_vname, now(), 1, false, now()),
         (v_w, v_g1, c_phone || '@s.whatsapp.net', c_phone, null, now(), 1, true, null),
         (v_w, v_g2, v_tag || 'y@lid', null, null, now(), 1, false, null),
         (v_w, v_g3, v_tag || 'z@lid', null, null, now(), 1, false, null);
  -- uma 2ª campanha concluída sem envio nenhum
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, created_by)
  values (v_w, v_a, 'Sem envio', array[v_g2], 'done', v_u) returning id into v_c0;

  -- os links da B22, pelo editor; abertos pelo token como a Edge
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_l := manywolf.wa_results_link_create(v_c, 7);
  v_l0 := manywolf.wa_results_link_create(v_c0);
  reset role;
  set local role service_role;
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_l->>'token', 'UTF8')), 'hex'));
  reset role;
  v_out := v_open->'resultado';
  v_cp := v_out#>'{campanhas,0}';
  v_txt := v_out::text;

  -- 1) as chaves do painel; nenhuma mensagem; sem vendas
  if v_open->>'status' is distinct from 'ok'
     or (select array_agg(k order by k) from jsonb_object_keys(v_out) k)
        is distinct from array['campanhas', 'fuso', 'grupos', 'periodo', 'tipo', 'total', 'vence_em']
     or v_out->>'tipo' <> 'relatorio' or v_out->>'fuso' <> c_tz
     or v_out->'grupos' <> '[]'::jsonb or v_out->'total' <> 'null'::jsonb
     or jsonb_array_length(v_out->'campanhas') <> 1
     or (select array_agg(k order by k) from jsonb_object_keys(v_cp) k)
        is distinct from array['cliques', 'enquetes', 'entradas', 'grupos', 'no_grupo_hoje', 'nome', 'por_dia', 'saidas',
          'tempo_medio_segundos']
     or v_txt like '%' || c_body || '%' or v_txt like '%Mensagem Isca%' or v_txt like '%compre agora%'
     or v_txt like '%etapas%' or v_txt like '%texto%' or v_txt like '%vendas%' or v_txt like '%receita%' then
    raise exception 'FALHOU 1: chaves, mensagem ou vendas %', left(v_txt, 600);
  end if;

  -- 2) os mesmos blocos da B22d: igual ao relatório só com a campanha, do dia do 1º envio até hoje; os números à mão
  if v_out - 'vence_em' is distinct from manywolf.wa_client_report_view(v_w, '{}'::uuid[], array[v_c], v_d0, v_d0 + 2)
     or v_out->'periodo' is distinct from jsonb_build_object('de', to_char(v_d0, 'YYYY-MM-DD'),
       'ate', to_char(v_d0 + 2, 'YYYY-MM-DD'))
     or v_cp->>'nome' <> 'Lançamento [oculto]'
     or v_cp->'grupos' is distinct from jsonb_build_array(jsonb_build_object('nome', 'Turma 2', 'foto_path', null),
       jsonb_build_object('nome', 'Turma Isca [oculto]', 'foto_path', c_pic))
     or (v_cp->>'entradas')::int <> 3 or (v_cp->>'saidas')::int <> 1
     or (v_cp->>'tempo_medio_segundos')::int <> 86400 or (v_cp->>'no_grupo_hoje')::int <> 3
     or v_cp->'por_dia' is distinct from jsonb_build_array(
       jsonb_build_object('dia', to_char(v_d0, 'YYYY-MM-DD'), 'entradas', 1, 'saidas', 0),
       jsonb_build_object('dia', to_char(v_d0 + 1, 'YYYY-MM-DD'), 'entradas', 1, 'saidas', 1),
       jsonb_build_object('dia', to_char(v_d0 + 2, 'YYYY-MM-DD'), 'entradas', 1, 'saidas', 0))
     or v_cp->'enquetes' is distinct from '[{"pergunta": "Qual sabor? fale [oculto]", "votantes": 2, "opcoes": [{"opcao":
       "Chocolate", "votos": 3}, {"opcao": "Morango [oculto]", "votos": 1}]}]'::jsonb
     or v_cp->'cliques' is distinct from '{"total": 4, "links": [{"link": "loja.com.br/oferta", "cliques": 3},
       {"link": "loja.com.br/contato/[oculto]", "cliques": 1}], "nota": null}'::jsonb then
    raise exception 'FALHOU 2: blocos diferentes do painel %', left(v_txt, 900);
  end if;

  -- 3) nenhuma isca
  if v_txt like '%' || c_phone || '%' or v_txt like '%' || c_voter || '%' or v_txt like '%' || c_vname || '%'
     or v_txt like '%isca.teste%' or v_txt like '%99999%' or v_txt like '%3456%' or v_txt like '%@g.us%'
     or v_txt like '%@s.whatsapp.net%' or v_txt like '%@lid%' or v_txt like '%aaaaaaaa%' or v_txt like '%bbbbbbbb%'
     or v_txt like '%' || v_tag || '%' or v_txt like '%pps.whatsapp%' or v_txt like '%utm%'
     or v_txt like '%Fora da campanha%' or v_txt like '%Vem na live%'
     or v_txt ~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' then
    raise exception 'FALHOU 3: isca no link da campanha';
  end if;

  -- 4) campanha sem envio: só hoje, blocos zerados
  set local role service_role;
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_l0->>'token', 'UTF8')), 'hex'));
  reset role;
  v_out := v_open->'resultado';
  if v_open->>'status' is distinct from 'ok'
     or v_out->'periodo' is distinct from jsonb_build_object('de', to_char(v_d0 + 2, 'YYYY-MM-DD'),
       'ate', to_char(v_d0 + 2, 'YYYY-MM-DD'))
     or v_out#>'{campanhas,0,nome}' <> '"Sem envio"'::jsonb
     or v_out#>'{campanhas,0,enquetes}' <> '[]'::jsonb
     or v_out#>'{campanhas,0,cliques}' <> '{"total": 0, "links": [], "nota": null}'::jsonb then
    raise exception 'FALHOU 4: campanha sem envio %', left(v_out::text, 600);
  end if;

  -- 5) o vencimento no fuso; versões, atributos e privilégios
  if v_out->>'vence_em' <> to_char((v_l0->>'expires_at')::timestamptz at time zone c_tz, 'YYYY-MM-DD"T"HH24:MI')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'wa_results_link_open') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_results_link_open' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or has_function_privilege('anon', 'manywolf.wa_results_link_open(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_link_open(text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wa_results_link_open(text)', 'execute') then
    raise exception 'FALHOU 5: vencimento, versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B22e: o link da campanha no formato do painel (tipo relatorio, sem grupo avulso, 1 campanha), sem mensagem nem vendas; igual ao relatório só com a campanha, do dia do 1º envio até hoje, com os números conferidos (entradas, saídas, série, tempo médio, no grupo hoje, nome e foto, enquete com votantes únicos, cliques sem robô); sem iscas; sem envio, só hoje; vencimento no fuso; privilégios (rollback proposital)';
end
$$;
