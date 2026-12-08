-- Relatório do cliente como painel (B22d, 20270161120000). Antes dela: PENDENTE. Depois:
-- 1) o relatório aberto pelo token (como a Edge, service_role): só as chaves do painel; nenhuma mensagem enviada (nem o
--    texto, nem "etapas"); o nome do grupo e da campanha sem contato e a foto (foto_path) do grupo;
-- 2) por grupo: entradas e saídas do núcleo da B17, a série por dia com todos os dias do período e a soma igual ao total
--    (fora o número da própria conta), o tempo médio, quem está no grupo hoje; as enquetes enviadas ao grupo no período
--    (a avulsa entra, a de antes do período não), com a pergunta e as opções sem contato, os votantes únicos e os votos
--    por opção; os cliques sem robô no período por link (domínio e caminho, sem query, sem contato) e o total; com link
--    direto (B11g), 0 e a nota "links diretos, sem contagem";
-- 3) o total dos grupos e a campanha (a lista dos grupos com nome e foto; os blocos somados; só as enquetes dela, com a
--    mesma pessoa em 2 grupos contada 1 vez entre os votantes);
-- 4) nenhuma isca na resposta (telefone, e-mail, jid, hash de quem votou, nome de quem votou, ids);
-- 5) a foto: enqueue_wa_group_pictures põe um job wa_group_picture só para o grupo cuja foto mudou (de novo, nenhum);
--    set_wa_group_picture grava e devolve o objeto anterior, limpa, recusa foto sem chave (22023), grupo de fora (P0002)
--    e nome fora do formato; o bucket mw-group-pictures é privado;
-- 6) versões, atributos e privilégios.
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
  v_u uuid; v_w uuid; v_w2 uuid; v_a uuid; v_g1 uuid; v_g2 uuid; v_g3 uuid; v_c uuid; v_c2 uuid;
  v_bt uuid; v_bp uuid; v_bo uuid; v_bx uuid; v_bd uuid;
  v_sp1 bigint; v_sp2 bigint; v_so bigint; v_st1 bigint;
  v_d0 date := (now() at time zone c_tz)::date - 2;
  v_r jsonb; v_open jsonb; v_out jsonb; v_g jsonb; v_t jsonb; v_cp jsonb; v_e jsonb := '{}';
  v_txt text;
  v_n int;
  v_core jsonb;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'wa_groups'
                 and column_name = 'picture_path') then
    raise exception 'PENDENTE: relatório do cliente como painel ainda não aplicado (antes da 20270161120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.code(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
    return null;
  exception when others then
    return sqlstate;
  end
  $f$;
  create function pg_temp.at(d date, hhmm text) returns timestamptz language sql as $f$
    select (d + hhmm::time) at time zone 'America/Recife'
  $f$;

  -- montagem: 2 grupos (G1 com foto copiada e isca no nome; G2 sem foto e com foto nova na Evolution), 1 de outro workspace
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', c_tz) returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', c_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, picture_url,
    picture_path, picture_key)
  values (v_w, v_a, v_tag || '1@g.us', 'Turma Isca (81) 99999-0000', true,
    'https://pps.whatsapp.net/v/t61/um.jpg?oh=1&oe=2', c_pic, 'https://pps.whatsapp.net/v/t61/um.jpg')
  returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, picture_url)
  values (v_w, v_a, v_tag || '2@g.us', 'Turma 2', true, 'https://pps.whatsapp.net/v/t61/dois.jpg?oh=3')
  returning id into v_g2;
  -- a campanha concluída nos 2 grupos: 1 texto e 1 enquete com iscas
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
  -- os links rastreados do texto no G1: cliques sem robô no período contam; robô e antes do período não; a query sai
  insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
  values (substr(md5(v_tag || 'l1'), 1, 10), v_w, v_bt, v_g1, v_st1, 1, 'https://loja.com.br/oferta?utm_source=x'),
         (substr(md5(v_tag || 'l2'), 1, 10), v_w, v_bt, v_g1, v_st1, 2, 'https://loja.com.br/contato/isca.teste@exemplo.com');
  insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
  values (v_w, substr(md5(v_tag || 'l1'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0, '11:00')), 2),
         (v_w, substr(md5(v_tag || 'l1'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0 + 1, '11:00')), 1),
         (v_w, substr(md5(v_tag || 'l1'), 1, 10), true, date_trunc('hour', pg_temp.at(v_d0 + 1, '11:00')), 5),
         (v_w, substr(md5(v_tag || 'l1'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0 - 1, '11:00')), 9),
         (v_w, substr(md5(v_tag || 'l2'), 1, 10), false, date_trunc('hour', pg_temp.at(v_d0 + 2, '08:00')), 1);
  -- uma 2ª campanha só com link direto (B11g: sem linha em wa_tracked_links) no G2
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, created_by)
  values (v_w, v_a, 'Ofertas diretas', array[v_g2], 'done', v_u) returning id into v_c2;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, c_phone, 'done', pg_temp.at(v_d0 + 1, '15:00'), 'Veja: https://loja.com.br/direto?utm_id=w-1', 1)
  returning id into v_bd;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id, status)
  values (v_w, v_c2, pg_temp.at(v_d0 + 1, '15:00'), 'text', 'Veja: https://loja.com.br/direto', v_bd, 'sent');
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
  values (v_w, v_bd, v_g2, 'text', 1, 'sent', pg_temp.at(v_d0 + 1, '15:00'));
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bp, v_g1, 'poll', 1, 'sent', pg_temp.at(v_d0 + 1, '12:00'), v_tag || 'P1') returning id into v_sp1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bp, v_g2, 'poll', 2, 'sent', pg_temp.at(v_d0 + 1, '12:01'), v_tag || 'P2') returning id into v_sp2;
  -- uma enquete avulsa no G1 no período (entra no grupo, não na campanha) e uma de antes do período (não entra)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, c_phone, 'done', pg_temp.at(v_d0 + 2, '09:00'), 'Vem na live?', array['Sim', 'Não'], 1)
  returning id into v_bo;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bo, v_g1, 'poll', 1, 'sent', pg_temp.at(v_d0 + 2, '09:00'), v_tag || 'P3') returning id into v_so;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, c_phone, 'done', pg_temp.at(v_d0 - 5, '09:00'), 'Enquete velha?', array['A', 'B'], 1)
  returning id into v_bx;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_bx, v_g1, 'poll', 1, 'sent', pg_temp.at(v_d0 - 5, '09:00'), v_tag || 'P4');
  -- votos: a pessoa A nos 2 grupos (conta 1 vez entre os votantes da campanha), B no G1, C retirou no G2
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at,
    voter_jid, voter_phone, voter_name)
  values (v_w, v_sp1, v_bp, v_g1, repeat('a', 64), array['Chocolate'], now(), c_voter || '@s.whatsapp.net', c_voter, c_vname),
         (v_w, v_sp1, v_bp, v_g1, repeat('b', 64), array['Chocolate', 'Morango (81) 3456-7890'], now(), null, null, null),
         (v_w, v_sp2, v_bp, v_g2, repeat('a', 64), array['Chocolate'], now(), c_voter || '@s.whatsapp.net', c_voter, c_vname),
         (v_w, v_sp2, v_bp, v_g2, repeat('c', 64), '{}', now(), null, null, null),
         (v_w, v_so, v_bo, v_g1, repeat('b', 64), array['Sim'], now(), null, null, null);
  -- entradas e saídas: G1 entrou no dia 0 e no dia 1, 1 saiu no dia 1 (estadia de 1 dia); o número da conta entrou (fora);
  -- 1 antes do período (fora); G2 entrou no dia 2
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action, occurred_at)
  values (v_w, v_g1, null, c_voter || '@s.whatsapp.net', c_voter, 'add', pg_temp.at(v_d0, '09:00')),
         (v_w, v_g1, null, v_tag || 'x@lid', null, 'add', pg_temp.at(v_d0 + 1, '09:00')),
         (v_w, v_g1, null, c_voter || '@s.whatsapp.net', c_voter, 'remove', pg_temp.at(v_d0 + 1, '09:00')),
         (v_w, v_g1, null, c_phone || '@s.whatsapp.net', c_phone, 'add', pg_temp.at(v_d0 + 1, '10:00')),
         (v_w, v_g1, null, v_tag || 'old@lid', null, 'add', pg_temp.at(v_d0 - 3, '09:00')),
         (v_w, v_g2, null, v_tag || 'y@lid', null, 'add', pg_temp.at(v_d0 + 2, '11:00'));
  -- quem está no grupo hoje: G1 2 (1 que entrou e 1 que já estava), G2 1; quem saiu e o número da conta ficam fora
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, name, changed_at, changed_pos,
    is_base, left_at)
  values (v_w, v_g1, v_tag || 'x@lid', null, null, now(), 1, false, null),
         (v_w, v_g1, v_tag || 'base@lid', null, null, now(), 1, true, null),
         (v_w, v_g1, c_voter || '@s.whatsapp.net', c_voter, c_vname, now(), 1, false, now()),
         (v_w, v_g1, c_phone || '@s.whatsapp.net', c_phone, null, now(), 1, true, null),
         (v_w, v_g2, v_tag || 'y@lid', null, null, now(), 1, false, null);

  -- o relatório (G1, G2 e a campanha), aberto pelo token como a Edge
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_client_report_create(v_w, array[v_g1, v_g2], array[v_c, v_c2], v_d0, v_d0 + 2);
  reset role;
  set local role service_role;
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex'));
  reset role;
  v_out := v_open->'resultado';
  v_txt := v_out::text;

  -- 1) chaves, nenhuma mensagem, nome sem contato, foto
  if v_open->>'status' <> 'ok'
     or (select array_agg(k order by k) from jsonb_object_keys(v_out) k)
        is distinct from array['campanhas', 'fuso', 'grupos', 'periodo', 'tipo', 'total', 'vence_em']
     or exists (select 1 from jsonb_array_elements(v_out->'grupos') g
                where (select array_agg(k order by k) from jsonb_object_keys(g) k) is distinct from
                  array['cliques', 'enquetes', 'entradas', 'foto_path', 'no_grupo_hoje', 'nome', 'por_dia', 'saidas',
                    'tempo_medio_segundos'])
     or v_txt like '%' || c_body || '%' or v_txt like '%Mensagem Isca%' or v_txt like '%etapas%' or v_txt like '%texto%'
     or (select array_agg(g->>'nome' order by g->>'nome') from jsonb_array_elements(v_out->'grupos') g)
        is distinct from array['Turma 2', 'Turma Isca [oculto]']
     or v_out#>>'{grupos,1,foto_path}' is distinct from c_pic or v_out#>'{grupos,0,foto_path}' <> 'null'::jsonb then
    raise exception 'FALHOU 1: chaves, mensagem, nome ou foto %', left(v_txt, 600);
  end if;

  -- 2) o G1: núcleo da B17, série por dia, hoje no grupo, enquetes do período
  v_g := v_out#>'{grupos,1}';
  v_core := manywolf.wa_group_results_core(v_w, array[v_g1], v_d0::timestamp at time zone c_tz,
    (v_d0 + 3)::timestamp at time zone c_tz);
  if (v_g->>'entradas')::int <> 2 or (v_g->>'saidas')::int <> 1
     or (v_g->>'entradas')::int <> (v_core->>'entradas')::int or (v_g->>'saidas')::int <> (v_core->>'saidas')::int
     or v_g->'tempo_medio_segundos' is distinct from v_core->'tempo_medio_segundos'
     or (v_g->>'tempo_medio_segundos')::int <> 86400 or (v_g->>'no_grupo_hoje')::int <> 2
     or v_g->'por_dia' is distinct from jsonb_build_array(
       jsonb_build_object('dia', to_char(v_d0, 'YYYY-MM-DD'), 'entradas', 1, 'saidas', 0),
       jsonb_build_object('dia', to_char(v_d0 + 1, 'YYYY-MM-DD'), 'entradas', 1, 'saidas', 1),
       jsonb_build_object('dia', to_char(v_d0 + 2, 'YYYY-MM-DD'), 'entradas', 0, 'saidas', 0))
     or v_g->'enquetes' is distinct from '[{"pergunta": "Qual sabor? fale [oculto]", "votantes": 2, "opcoes": [{"opcao":
       "Chocolate", "votos": 2}, {"opcao": "Morango [oculto]", "votos": 1}]}, {"pergunta": "Vem na live?", "votantes": 1,
       "opcoes": [{"opcao": "Sim", "votos": 1}, {"opcao": "Não", "votos": 0}]}]'::jsonb
     or v_g->'cliques' is distinct from '{"total": 4, "links": [{"link": "loja.com.br/oferta", "cliques": 3},
       {"link": "loja.com.br/contato/[oculto]", "cliques": 1}], "nota": null}'::jsonb
     or v_out#>'{grupos,0,cliques}' is distinct from '{"total": 0, "links": [], "nota": "links diretos, sem contagem"}'::jsonb then
    raise exception 'FALHOU 2: grupo % %', v_g, v_core;
  end if;

  -- 3) o total e a campanha
  v_t := v_out->'total';
  v_cp := v_out#>'{campanhas,0}';
  if (v_t->>'entradas')::int <> 3 or (v_t->>'saidas')::int <> 1 or (v_t->>'no_grupo_hoje')::int <> 3
     or (select sum((d->>'entradas')::int) from jsonb_array_elements(v_t->'por_dia') d) <> 3
     or jsonb_array_length(v_t->'enquetes') <> 2
     or v_t#>'{enquetes,0}' is distinct from '{"pergunta": "Qual sabor? fale [oculto]", "votantes": 2, "opcoes": [{"opcao":
       "Chocolate", "votos": 3}, {"opcao": "Morango [oculto]", "votos": 1}]}'::jsonb
     or v_t->'cliques' is distinct from (v_g->'cliques') || '{"nota": "links diretos, sem contagem"}'::jsonb
     or jsonb_array_length(v_out->'campanhas') <> 2 or v_cp->>'nome' <> 'Lançamento [oculto]'
     or v_cp->'cliques' is distinct from v_g->'cliques'
     or v_out#>'{campanhas,1,nome}' <> '"Ofertas diretas"'::jsonb
     or v_out#>'{campanhas,1,cliques}' is distinct from '{"total": 0, "links": [], "nota": "links diretos, sem contagem"}'::jsonb
     or v_out#>'{campanhas,1,enquetes}' <> '[]'::jsonb
     or v_cp->'grupos' is distinct from jsonb_build_array(jsonb_build_object('nome', 'Turma 2', 'foto_path', null),
       jsonb_build_object('nome', 'Turma Isca [oculto]', 'foto_path', c_pic))
     or (v_cp - 'nome' - 'grupos') - 'enquetes' - 'cliques' is distinct from v_t - 'enquetes' - 'cliques'
     or v_cp->'enquetes' is distinct from jsonb_build_array(v_t#>'{enquetes,0}') then
    raise exception 'FALHOU 3: total ou campanha % %', v_t, v_cp;
  end if;

  -- 4) nenhuma isca
  if v_txt like '%' || c_phone || '%' or v_txt like '%' || c_voter || '%' or v_txt like '%' || c_vname || '%'
     or v_txt like '%isca.teste%' or v_txt like '%99999%' or v_txt like '%3456%' or v_txt like '%@g.us%'
     or v_txt like '%@s.whatsapp.net%' or v_txt like '%@lid%' or v_txt like '%aaaaaaaa%' or v_txt like '%bbbbbbbb%'
     or v_txt like '%' || v_tag || '%' or v_txt like '%pps.whatsapp%' or v_txt like '%utm%'
     or v_txt ~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' then
    raise exception 'FALHOU 4: isca no painel';
  end if;

  -- 5) a foto: o job só para o grupo cuja foto mudou; gravar, limpar e as recusas
  v_n := manywolf.enqueue_wa_group_pictures(v_a);
  v_e := jsonb_build_object('jobs', v_n, 'de_novo', manywolf.enqueue_wa_group_pictures(v_a),
    'payload', (select jsonb_agg(j.payload) from manywolf.jobs j where j.workspace_id = v_w and j.kind = 'wa_group_picture'));
  if v_e is distinct from jsonb_build_object('jobs', 1, 'de_novo', 0,
       'payload', jsonb_build_array(jsonb_build_object('wa_account_id', v_a, 'group_id', v_g2))) then
    raise exception 'FALHOU 5a: jobs da foto %', v_e;
  end if;
  v_e := jsonb_build_object(
    'grava', manywolf.set_wa_group_picture(v_g2, v_w, 'gp-' || md5('dois') || '.png', 'https://pps.whatsapp.net/v/t61/dois.jpg'),
    'troca', manywolf.set_wa_group_picture(v_g2, v_w, 'gp-' || md5('tres') || '.webp', 'https://pps.whatsapp.net/v/t61/tres.jpg'),
    'limpa', manywolf.set_wa_group_picture(v_g2, v_w, null, null),
    'sem_chave', pg_temp.code('select manywolf.set_wa_group_picture(''' || v_g2 || ''', ''' || v_w || ''', ''gp-' || md5('x') || '.jpg'', null)'),
    'de_fora', pg_temp.code('select manywolf.set_wa_group_picture(''' || v_g2 || ''', ''' || v_w2 || ''', null, null)'),
    'nome_ruim', pg_temp.code('select manywolf.set_wa_group_picture(''' || v_g2 || ''', ''' || v_w || ''', ''../x.jpg'', ''k'')'),
    'bucket', (select jsonb_build_object('publico', b.public, 'limite', b.file_size_limit) from storage.buckets b
               where b.id = 'mw-group-pictures'));
  if v_e is distinct from jsonb_build_object(
       'grava', jsonb_build_object('result', 'applied', 'old_path', null),
       'troca', jsonb_build_object('result', 'applied', 'old_path', 'gp-' || md5('dois') || '.png'),
       'limpa', jsonb_build_object('result', 'applied', 'old_path', 'gp-' || md5('tres') || '.webp'),
       'sem_chave', '22023', 'de_fora', 'P0002', 'nome_ruim', '23514',
       'bucket', jsonb_build_object('publico', false, 'limite', 1048576))
     or (select g.picture_path from manywolf.wa_groups g where g.id = v_g2) is not null then
    raise exception 'FALHOU 5b: gravar a foto %', v_e;
  end if;

  -- 6) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_client_report_view', 'wa_client_report_block',
        'wa_client_report_series', 'wa_client_report_polls', 'enqueue_wa_group_pictures', 'set_wa_group_picture',
        'wa_group_picture_key', 'wa_client_report_clicks')) <> 8
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_client_report_view', 'wa_client_report_block',
                  'wa_client_report_series', 'wa_client_report_polls', 'enqueue_wa_group_pictures', 'set_wa_group_picture')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or has_function_privilege('service_role', 'manywolf.wa_client_report_block(uuid, uuid[], date, date, uuid[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_client_report_series(uuid, uuid[], date, date)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_client_report_polls(uuid, uuid[], uuid[], timestamptz, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_client_report_view(uuid, uuid[], uuid[], date, date)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_client_report_clicks(uuid, uuid[], uuid[], timestamptz, timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.enqueue_wa_group_pictures(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.set_wa_group_picture(uuid, uuid, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.set_wa_group_picture(uuid, uuid, text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.enqueue_wa_group_pictures(uuid)', 'execute') then
    raise exception 'FALHOU 6: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B22d: painel sem mensagem (chaves, nome sem contato, foto); por grupo o núcleo da B17, a série por dia que soma o total, hoje no grupo, as enquetes do período com votantes únicos e votos por opção e os cliques sem robô por link (sem query) ou a nota do link direto; total e campanha somados, só as enquetes dela; sem iscas; o job da foto só no grupo que mudou, gravar, trocar, limpar e as recusas; bucket privado; privilégios (rollback proposital)';
end
$$;
