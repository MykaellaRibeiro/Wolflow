-- Link de resultados para o cliente (B22, 20270132120000). Antes dela: PENDENTE. Depois:
-- 1) papéis: viewer e agent 42501 ao gerar e desligar (leem a lista); de fora e inexistente P0002; campanha fora de
--    done 22023; dias fora de 1 a 90 22023; admin e editor geram;
-- 2) token: 43 caracteres base64url (B39, 20270177120000: ou o código de 12 base62), devolvido 1 vez; só o sha256 guardado (nenhuma coluna tem o token); a lista nunca
--    traz o token nem o hash; gerar outro desliga o anterior (no máximo 1 não desligado por campanha);
-- 3) abertura (B22e: o painel da B22d, só com a campanha; o detalhe no b22e_campaign_link_dashboard): as chaves do
--    painel, sem mensagem e sem "vendas"; nenhuma isca (nome, telefone, e-mail, jid, convite, query de link, número
--    usado, created_by, ids); links do WhatsApp fora; cliques só de pessoa, por domínio e caminho; votos iguais aos do
--    wa_group_campaign_report; entradas, saídas, tempo médio e no grupo hoje iguais aos da wa_group_results_summary; o
--    período começa no dia do 1º envio;
-- 4) limite: acima de 60 aberturas por minuto, {"status": "limite"}; o contador não guarda dado de quem abriu;
-- 5) inexistente, vencido, desligado e de campanha arquivada: null (a Edge responde o mesmo 404); campanha apagada
--    apaga o link; a lista mostra vencido e desligado;
-- 6) B17: a pública chama o núcleo; versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_phone constant text := '5581977770001';
  -- o telefone de quem entrou e votou (o do próprio número fica fora das contas da B17)
  c_pphone constant text := '5581966660009';
  c_name constant text := 'Maria Isca';
  c_mail constant text := 'isca@exemplo.com';
  c_invite constant text := 'ConviteIsca123456';
  v_u uuid;
  v_w uuid; v_w2 uuid; v_a uuid; v_a2 uuid; v_g1 uuid; v_g2 uuid; v_g3 uuid; v_g4 uuid;
  v_c uuid; v_draft uuid; v_c2 uuid;
  v_bt uuid; v_bi uuid; v_bp uuid;
  v_st bigint; v_sp bigint;
  v_t0 timestamptz := date_trunc('minute', now()) - interval '2 days';
  v_e jsonb := '{}';
  v_res jsonb;
  v_res2 jsonb;
  v_open jsonb;
  v_out jsonb;
  v_txt text;
  v_rep jsonb;
  v_sum jsonb;
  v_sum2 jsonb;
  i int;
begin
  if not exists (select 1 from information_schema.tables where table_schema = 'manywolf' and table_name = 'wa_results_links') then
    raise exception 'PENDENTE: link de resultados ainda não aplicado (antes da 20270132120000)';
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

  -- montagem: w (só os 2 grupos da campanha) com o usuário editor; w2 de fora
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', 'America/Recife') returning id into v_w;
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
  -- um grupo do mesmo workspace fora da campanha: o que acontece nele não entra no link
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '4@g.us', 'Fora da campanha', true) returning id into v_g4;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, created_by)
  values (v_w, v_a, 'Lançamento Nov', array[v_g1, v_g2], 'done', v_u) returning id into v_c;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w, v_a, 'Rascunho', array[v_g1]) returning id into v_draft;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w2, v_a2, 'De fora', array[v_g3], 'done') returning id into v_c2;
  -- etapas: texto (com links), imagem, enquete (enviadas), uma pendente e uma que falhou (não aparecem)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0, 'Veja', 2) returning id into v_bt;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0 + interval '1 hour', 'Foto', 2) returning id into v_bi;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, c_phone, 'done', v_t0 + interval '2 hours', 'Qual sabor?', array['Chocolate', 'Morango'], 2)
  returning id into v_bp;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, media_asset_id,
    broadcast_id, status)
  values (v_w, v_c, v_t0, 'text', 'Veja a oferta: https://loja.com.br/a', null, v_bt, 'sent'),
         (v_w, v_c, v_t0 + interval '1 hour', 'image', 'Foto do bolo', gen_random_uuid(), v_bi, 'partial');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, poll_question, poll_options,
    broadcast_id, status)
  values (v_w, v_c, v_t0 + interval '2 hours', 'poll', 'Qual sabor?', array['Chocolate', 'Morango'], v_bp, 'sent');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, status)
  values (v_w, v_c, now() + interval '1 day', 'text', 'Pendente ' || c_name, 'pending'),
         (v_w, v_c, v_t0 + interval '3 hours', 'text', 'Falhou ' || c_name, 'failed');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bt, v_g1, 'text', 1, 'sent', v_t0) returning id into v_st;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bt, v_g2, 'text', 2, 'sent', v_t0 + interval '1 minute'),
         (v_w, v_bi, v_g1, 'media', 1, 'sent', v_t0 + interval '1 hour');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bp, v_g1, 'poll', 1, 'sent', v_t0 + interval '2 hours', v_tag || 'P1')
  returning id into v_sp;
  -- links do texto: o da loja (2 escritas do mesmo destino), wa.me com o número, convite do grupo
  insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
  values (substr(md5(v_tag || '1'), 1, 10), v_w, v_bt, v_g1, v_st, 1, 'https://loja.com.br/a?email=' || c_mail || '#topo'),
         (substr(md5(v_tag || '2'), 1, 10), v_w, v_bt, v_g1, v_st, 2, 'https://LOJA.com.br/a?utm_source=x'),
         (substr(md5(v_tag || '3'), 1, 10), v_w, v_bt, v_g1, v_st, 3, 'https://wa.me/' || c_phone),
         (substr(md5(v_tag || '4'), 1, 10), v_w, v_bt, v_g1, v_st, 4, 'https://chat.whatsapp.com/' || c_invite);
  insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
  values (v_w, substr(md5(v_tag || '1'), 1, 10), false, manywolf.wa_link_bucket(now()), 3),
         (v_w, substr(md5(v_tag || '1'), 1, 10), true, manywolf.wa_link_bucket(now()), 5),
         (v_w, substr(md5(v_tag || '2'), 1, 10), false, manywolf.wa_link_bucket(now()), 1),
         (v_w, substr(md5(v_tag || '3'), 1, 10), false, manywolf.wa_link_bucket(now()), 7);
  -- votos com quem votou (nome, telefone, jid)
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at,
    voter_jid, voter_phone, voter_name)
  values (v_w, v_sp, v_bp, v_g1, repeat('a', 64), array['Chocolate'], now(), c_pphone || '@s.whatsapp.net', c_pphone, c_name),
         (v_w, v_sp, v_bp, v_g1, repeat('b', 64), array['Chocolate', 'Morango'], now(), v_tag || '@lid', null, c_name),
         (v_w, v_sp, v_bp, v_g1, repeat('c', 64), '{}', now(), null, null, null);
  -- entradas e saídas: uma antes do 1º envio (fora do período), uma estadia fechada e uma entrada no outro grupo
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, name, changed_at, changed_pos)
  values (v_w, v_g1, c_pphone || '@s.whatsapp.net', c_pphone, c_name, now(), 1);
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action, occurred_at)
  values (v_w, v_g1, null, v_tag || 'velho@s.whatsapp.net', null, 'add', v_t0 - interval '10 days'),
         (v_w, v_g1, null, c_pphone || '@s.whatsapp.net', c_pphone, 'add', v_t0 + interval '3 hours'),
         (v_w, v_g1, null, c_pphone || '@s.whatsapp.net', c_pphone, 'remove', v_t0 + interval '5 hours'),
         (v_w, v_g2, null, v_tag || 'b@lid', null, 'add', v_t0 + interval '6 hours'),
         (v_w, v_g4, null, v_tag || 'c@lid', null, 'add', v_t0 + interval '7 hours');

  -- 1) papéis e recusas
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  foreach v_txt in array array['viewer', 'agent'] loop
    reset role;
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w and m.user_id = v_u;
    set local role authenticated;
    v_e := v_e || jsonb_build_object(v_txt, pg_temp.err(format('select manywolf.wa_results_link_create(%L)', v_c)),
      v_txt || '_lista', jsonb_typeof(manywolf.wa_results_links_list(v_c)));
  end loop;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  v_e := v_e || jsonb_build_object(
    'fora', pg_temp.err(format('select manywolf.wa_results_link_create(%L)', v_c2)),
    'inexistente', pg_temp.err(format('select manywolf.wa_results_link_create(%L)', gen_random_uuid())),
    'rascunho', pg_temp.err(format('select manywolf.wa_results_link_create(%L)', v_draft)),
    'dias_0', pg_temp.err(format('select manywolf.wa_results_link_create(%L, 0)', v_c)),
    'dias_91', pg_temp.err(format('select manywolf.wa_results_link_create(%L, 91)', v_c)),
    'lista_fora', pg_temp.err(format('select manywolf.wa_results_links_list(%L)', v_c2)));
  reset role;
  if v_e is distinct from jsonb_build_object(
      'viewer', '42501 Só admin e editor podem gerar o link de resultados.', 'viewer_lista', 'array',
      'agent', '42501 Só admin e editor podem gerar o link de resultados.', 'agent_lista', 'array',
      'fora', 'P0002 Campanha não encontrada.', 'inexistente', 'P0002 Campanha não encontrada.',
      'rascunho', '22023 O link de resultados sai quando a campanha termina.',
      'dias_0', '22023 Escolha de 1 a 90 dias.', 'dias_91', '22023 Escolha de 1 a 90 dias.',
      'lista_fora', 'P0002 Campanha não encontrada.')
     or exists (select 1 from manywolf.wa_results_links l where l.workspace_id in (v_w, v_w2)) then
    raise exception 'FALHOU 1: papéis e recusas %', v_e;
  end if;

  -- 2) token: 1 vez, só o hash; a lista sem token; gerar outro desliga o anterior
  set local role authenticated;
  v_res := manywolf.wa_results_link_create(v_c);
  v_res2 := manywolf.wa_results_link_create(v_c, 7);
  v_out := manywolf.wa_results_links_list(v_c);
  reset role;
  if v_res->>'token' !~ '^([A-Za-z0-9_-]{43}|[A-Za-z0-9]{12})$' or v_res2->>'token' !~ '^([A-Za-z0-9_-]{43}|[A-Za-z0-9]{12})$'
     or v_res->>'token' = v_res2->>'token'
     or (select l.token_hash from manywolf.wa_results_links l where l.id = (v_res->>'id')::uuid)
        is distinct from encode(sha256(convert_to(v_res->>'token', 'UTF8')), 'hex')
     or exists (select 1 from manywolf.wa_results_links l
                where to_jsonb(l)::text like '%' || (v_res->>'token') || '%'
                   or to_jsonb(l)::text like '%' || (v_res2->>'token') || '%')
     or (select l.revoked_at from manywolf.wa_results_links l where l.id = (v_res->>'id')::uuid) is null
     or (select l.revoked_at from manywolf.wa_results_links l where l.id = (v_res2->>'id')::uuid) is not null
     or abs(extract(epoch from (v_res->>'expires_at')::timestamptz - (now() + interval '30 days'))) > 5
     or jsonb_array_length(v_out) <> 2
     or (select x->>'status' from jsonb_array_elements(v_out) x where x->>'id' = v_res2->>'id') <> 'ativo'
     or (select x->>'status' from jsonb_array_elements(v_out) x where x->>'id' = v_res->>'id') <> 'desligado'
     or v_out::text like '%' || (v_res2->>'token') || '%'
     or v_out::text like '%' || encode(sha256(convert_to(v_res2->>'token', 'UTF8')), 'hex') || '%'
     or exists (select 1 from jsonb_array_elements(v_out) x where x ? 'token' or x ? 'token_hash' or x ? 'created_by') then
    raise exception 'FALHOU 2: token, hash, lista ou o anterior desligado %', v_out;
  end if;
  if manywolf.wa_results_link_open(encode(sha256(convert_to(v_res->>'token', 'UTF8')), 'hex')) is not null then
    raise exception 'FALHOU 2b: o link anterior ainda abre';
  end if;

  -- 3) a abertura: chaves, iscas, números iguais aos da tela
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_res2->>'token', 'UTF8')), 'hex'));
  v_out := v_open->'resultado';
  v_txt := v_out::text;
  if v_open->>'status' <> 'ok'
     or (select array_agg(k order by k) from jsonb_object_keys(v_out) k)
        is distinct from array['campanhas', 'fuso', 'grupos', 'periodo', 'tipo', 'total', 'vence_em']
     or v_out->>'tipo' <> 'relatorio' or v_out->>'fuso' <> 'America/Recife'
     or v_out->'grupos' <> '[]'::jsonb or v_out->'total' <> 'null'::jsonb
     or jsonb_array_length(v_out->'campanhas') <> 1
     or v_out#>>'{campanhas,0,nome}' <> 'Lançamento Nov'
     or v_out#>'{campanhas,0,grupos}' is distinct from '[{"nome": "Turma 1", "foto_path": null},
       {"nome": "Turma 2", "foto_path": null}]'::jsonb
     or v_txt like '%Veja%' or v_txt like '%Foto%' or v_txt like '%etapas%' or v_txt like '%vendas%' then
    raise exception 'FALHOU 3a: chaves ou cabeçalho %', v_out;
  end if;
  if v_txt like '%' || c_phone || '%' or v_txt like '%' || c_pphone || '%' or v_txt like '%' || c_name || '%' or v_txt like '%' || c_mail || '%'
     or v_txt like '%' || c_invite || '%' or v_txt like '%@g.us%' or v_txt like '%@s.whatsapp.net%' or v_txt like '%@lid%'
     or v_txt like '%' || v_u::text || '%' or v_txt like '%' || v_tag || '%'
     or v_txt ~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
     or v_txt ~* 'wa\.me|whatsapp\.com' or v_txt like '%Pendente%' or v_txt like '%Falhou%' then
    raise exception 'FALHOU 3b: dado proibido na resposta';
  end if;
  if v_out#>'{campanhas,0,cliques}' is distinct from '{"total": 4, "links": [{"link": "loja.com.br/a", "cliques": 4}],
       "nota": null}'::jsonb then
    raise exception 'FALHOU 3c: cliques %', v_out#>'{campanhas,0,cliques}';
  end if;
  set local role authenticated;
  v_rep := (select x from jsonb_array_elements(manywolf.wa_group_campaign_report(v_c)->'steps') x where x->>'kind' = 'poll');
  v_sum := manywolf.wa_group_results_summary(v_w, (v_t0 at time zone 'America/Recife')::date,
    (now() at time zone 'America/Recife')::date, v_g1);
  v_sum2 := manywolf.wa_group_results_summary(v_w, (v_t0 at time zone 'America/Recife')::date,
    (now() at time zone 'America/Recife')::date, v_g2);
  reset role;
  if v_out#>'{campanhas,0,enquetes}' is distinct from '[{"pergunta": "Qual sabor?", "votantes": 2,
       "opcoes": [{"opcao": "Chocolate", "votos": 2}, {"opcao": "Morango", "votos": 1}]}]'::jsonb
     or (select jsonb_agg(jsonb_build_object('opcao', o->>'opcao', 'votos', (o->>'total')::int)) from jsonb_array_elements(v_rep->'votos') o)
        is distinct from v_out#>'{campanhas,0,enquetes,0,opcoes}'
     or (v_rep->>'votantes')::int <> (v_out#>>'{campanhas,0,enquetes,0,votantes}')::int
     or jsonb_build_object('entradas', v_out#>'{campanhas,0,entradas}', 'saidas', v_out#>'{campanhas,0,saidas}',
          'tempo_medio_segundos', v_out#>'{campanhas,0,tempo_medio_segundos}',
          'no_grupo_hoje', v_out#>'{campanhas,0,no_grupo_hoje}')
        is distinct from jsonb_build_object(
          'entradas', (v_sum->>'entradas')::int + (v_sum2->>'entradas')::int,
          'saidas', (v_sum->>'saidas')::int + (v_sum2->>'saidas')::int,
          -- só o G1 tem estadia fechada: o tempo médio dos 2 é o dele
          'tempo_medio_segundos', v_sum->'tempo_medio_segundos',
          'no_grupo_hoje', (v_sum->>'ainda_no_grupo')::int + (v_sum->>'ja_estavam')::int
            + (v_sum2->>'ainda_no_grupo')::int + (v_sum2->>'ja_estavam')::int)
     or jsonb_build_object('entradas', v_out#>'{campanhas,0,entradas}', 'saidas', v_out#>'{campanhas,0,saidas}',
          'tempo_medio_segundos', v_out#>'{campanhas,0,tempo_medio_segundos}')
        is distinct from '{"entradas": 2, "saidas": 1, "tempo_medio_segundos": 7200}'::jsonb
     or v_out->'periodo' is distinct from jsonb_build_object('de', to_char(v_t0 at time zone 'America/Recife', 'YYYY-MM-DD'),
          'ate', to_char(now() at time zone 'America/Recife', 'YYYY-MM-DD')) then
    raise exception 'FALHOU 3d: números diferentes dos da tela % % %', v_out#>'{campanhas,0}', v_sum, v_sum2;
  end if;

  -- 4) limite: 60 por minuto (a 1ª abertura acima já contou)
  for i in 2 .. 60 loop
    v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_res2->>'token', 'UTF8')), 'hex'));
  end loop;
  v_res := jsonb_build_object('60', v_open->>'status',
    '61', manywolf.wa_results_link_open(encode(sha256(convert_to(v_res2->>'token', 'UTF8')), 'hex'))->>'status');
  if v_res is distinct from '{"60": "ok", "61": "limite"}'::jsonb
     or (select array_agg(c.column_name::text order by c.column_name) from information_schema.columns c
         where c.table_schema = 'manywolf' and c.table_name = 'wa_results_link_hits')
        is distinct from array['hits', 'link_id', 'minute'] then
    raise exception 'FALHOU 4: limite %', v_res;
  end if;
  delete from manywolf.wa_results_link_hits h where h.link_id = (v_res2->>'id')::uuid;

  -- 5) inexistente, vencido, desligado, campanha arquivada e apagada
  update manywolf.wa_results_links l set created_at = now() - interval '31 days', expires_at = now() - interval '1 second'
  where l.id = (v_res2->>'id')::uuid;
  v_e := jsonb_build_object('inexistente', manywolf.wa_results_link_open(repeat('0', 64)),
    'formato', manywolf.wa_results_link_open('x'),
    'vencido', manywolf.wa_results_link_open(encode(sha256(convert_to(v_res2->>'token', 'UTF8')), 'hex')));
  set local role authenticated;
  v_out := manywolf.wa_results_links_list(v_c);
  v_res := manywolf.wa_results_link_create(v_c, 1);
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  v_e := v_e || jsonb_build_object('desligar_viewer', pg_temp.err(format('select manywolf.wa_results_link_revoke(%L)', v_res->>'id')),
    'desligar_inexistente', pg_temp.err(format('select manywolf.wa_results_link_revoke(%L)', gen_random_uuid())));
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  v_e := v_e || jsonb_build_object('antes_de_desligar',
    manywolf.wa_results_link_open(encode(sha256(convert_to(v_res->>'token', 'UTF8')), 'hex'))->>'status');
  set local role authenticated;
  perform manywolf.wa_results_link_revoke((v_res->>'id')::uuid);
  reset role;
  v_e := v_e || jsonb_build_object('desligado',
    manywolf.wa_results_link_open(encode(sha256(convert_to(v_res->>'token', 'UTF8')), 'hex')));
  set local role authenticated;
  v_res := manywolf.wa_results_link_create(v_c, 1);
  reset role;
  update manywolf.wa_group_campaigns c set archived_at = now() where c.id = v_c;
  v_e := v_e || jsonb_build_object('arquivada',
    manywolf.wa_results_link_open(encode(sha256(convert_to(v_res->>'token', 'UTF8')), 'hex')),
    'lista_arquivada', (select x->>'status' from jsonb_array_elements(manywolf.wa_results_links_list(v_c)) x
                        where x->>'id' = v_res->>'id'));
  if v_e is distinct from jsonb_build_object('inexistente', null, 'formato', null, 'vencido', null,
       'desligar_viewer', '42501 Só admin e editor podem desligar o link de resultados.',
       'desligar_inexistente', 'P0002 Link não encontrado.', 'antes_de_desligar', 'ok', 'desligado', null,
       'arquivada', null, 'lista_arquivada', 'desligado')
     or (select x->>'status' from jsonb_array_elements(v_out) x where x->>'id' = v_res2->>'id') <> 'vencido' then
    raise exception 'FALHOU 5: fora do ar % %', v_e, v_out;
  end if;
  delete from manywolf.wa_group_campaigns c where c.id = v_c;
  if exists (select 1 from manywolf.wa_results_links l where l.campaign_id = v_c) then
    raise exception 'FALHOU 5b: campanha apagada deixou o link';
  end if;

  -- 6) B17 pelo núcleo; versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_group_results_summary', 'wa_group_results_core',
        'wa_results_link_display', 'wa_results_link_create', 'wa_results_link_revoke', 'wa_results_links_list',
        'wa_results_link_open')) <> 7
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_group_results_summary', 'wa_group_results_core',
                  'wa_results_link_create', 'wa_results_link_revoke', 'wa_results_links_list', 'wa_results_link_open')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_results_summary'
                      and p.prosrc like '%manywolf.wa_group_results_core(p_workspace_id,%'
                      and p.prosrc like '%has_role(p_workspace_id%')
     or has_function_privilege('authenticated', 'manywolf.wa_group_results_core(uuid, uuid[], timestamptz, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_link_open(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_results_link_open(text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wa_results_link_open(text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_results_link_create(uuid, integer)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_results_link_create(uuid, integer)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_group_results_summary(uuid, date, date, uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_results_links', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_results_links', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_results_link_hits', 'select') then
    raise exception 'FALHOU 6: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B22: papéis (viewer e agent só leem a lista), token de 43 uma vez e só o sha256, gerar outro desliga o anterior; resposta no formato do painel (B22e), sem mensagem, vendas, nome, telefone, e-mail, jid, convite, query, número usado, created_by nem ids; WhatsApp fora; cliques de pessoa por domínio e caminho; votos e entradas iguais aos da tela; limite de 60 por minuto; inexistente, vencido, desligado e arquivada fora; apagada apaga; núcleo da B17; privilégios (rollback proposital)';
end
$$;
