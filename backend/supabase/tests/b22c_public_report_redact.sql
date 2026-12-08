-- Relatório público sem contato (B22c, 20270154120000). Antes dela: PENDENTE. Depois:
-- 1) redact_contact: cada isca da B18c-6 (supabase/functions/mw-flow-ai/contact-baits.ts, BAITS e JID_BAITS; a lista
--    é conferida por scripts/b22c-redact-baits.test.ts) vira "[oculto]", sozinha e no meio da frase, com o resto da
--    frase igual; o que não é contato (NOT_CONTACT) fica igual; null e vazio ficam; nada sobra (aplicar de novo não muda);
-- 2) uma campanha enviada por isca, com a isca no nome, no texto, na pergunta e numa opção, num grupo com a isca no nome
--    e um link com e-mail no caminho; o relatório (wa_client_report_create) aberto pelo token como service_role: nenhuma
--    isca em nenhum texto da resposta (todos os textos, recursivo), nenhum contato sobrando, o texto comum igual, o voto
--    da opção com a isca contado; o link da B22 da campanha também;
-- 3) versões, atributos e privilégios (a redact_contact sem ninguém).
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_tz constant text := 'America/Recife';
  -- as mesmas de contact-baits.ts (BAITS e depois JID_BAITS)
  c_baits constant text[] := array[
    'isca.teste@exemplo.com',
    '(81) 99999-0000',
    '81 999990000',
    '+55 81 99999-0000',
    '5581999990000',
    '99999-0000',
    '(81) 3456-7890',
    '0800 123 4567',
    '+1 415 555 0100',
    '+44 20 7946 0958',
    '+351 912 345 678',
    'wa.me/5581999990000',
    'https://wa.me/5581999990000?text=oi',
    'api.whatsapp.com/send?phone=5581999990000',
    'chat.whatsapp.com/IscaConvite',
    'tel:+5581999990000',
    'mailto:isca.teste@exemplo.com',
    '5581999990000@s.whatsapp.net',
    '120363000000000000@g.us',
    '123456789012345@lid'];
  -- as mesmas de contact-baits.ts (NOT_CONTACT)
  c_clean constant text[] := array[
    'R$ 1.997,00 em 12x de R$ 197,90',
    'Live dia 15/11 às 20:00',
    '2026-11-15T20:00',
    '+500 alunos',
    '+1.000.000 de visualizações',
    '+10.000.000 de visualizações',
    'Turma 2025-2026',
    'CEP 50000-000',
    'Siga @maria.bolos',
    'Bolo de R$ 10.000.000,00',
    'Chame no WhatsApp do grupo',
    '10 mil alunos e 97% de aprovação'];
  c_body constant text := 'Oferta da live às 20:00 por R$ 1.997,00. Fale: ';
  v_u uuid;
  v_w uuid; v_a uuid; v_g uuid; v_c uuid; v_b uuid; v_bp uuid; v_s bigint; v_sp bigint;
  v_groups uuid[] := '{}';
  v_camps uuid[] := '{}';
  v_t0 timestamptz := date_trunc('minute', now()) - interval '2 days';
  v_from date;
  v_to date;
  v_r jsonb; v_l jsonb; v_open jsonb; v_b22 jsonb;
  v_bad jsonb := '[]';
  v_txt text;
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'redact_contact') then
    raise exception 'PENDENTE: relatório público sem contato ainda não aplicado (antes da 20270154120000)';
  end if;

  -- 1) redact_contact
  for i in 1 .. cardinality(c_baits) loop
    v_txt := manywolf.redact_contact(c_baits[i]);
    if v_txt is distinct from '[oculto]' then
      v_bad := v_bad || jsonb_build_object('sozinha', i, 'saiu', v_txt);
    end if;
    v_txt := manywolf.redact_contact('Fale com a gente: ' || c_baits[i] || ' até já');
    if v_txt is distinct from 'Fale com a gente: [oculto] até já' then
      v_bad := v_bad || jsonb_build_object('frase', i, 'saiu', v_txt);
    end if;
  end loop;
  for i in 1 .. cardinality(c_clean) loop
    if manywolf.redact_contact(c_clean[i]) is distinct from c_clean[i] then
      v_bad := v_bad || jsonb_build_object('comum', i, 'saiu', manywolf.redact_contact(c_clean[i]));
    end if;
  end loop;
  if v_bad <> '[]' or manywolf.redact_contact(null) is not null or manywolf.redact_contact('') <> ''
     or manywolf.redact_contact('[oculto]') <> '[oculto]' then
    raise exception 'FALHOU 1: redact_contact %', v_bad;
  end if;

  -- 2) montagem: 1 workspace (usuário editor), 1 número; por isca, 1 grupo e 1 campanha concluída e enviada
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', c_tz) returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581977770001', now(), now()) returning id into v_a;
  for i in 1 .. cardinality(c_baits) loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_w, v_a, v_tag || i || '@g.us', 'Turma ' || c_baits[i], true) returning id into v_g;
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
    values (v_w, v_a, 'Lançamento ' || c_baits[i], array[v_g], 'done') returning id into v_c;
    insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
    values (v_w, v_a, '5581977770001', 'done', v_t0, c_body || c_baits[i] || ' até já', 1) returning id into v_b;
    insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
      poll_question, poll_options, group_count)
    values (v_w, v_a, '5581977770001', 'done', v_t0 + interval '1 hour', 'Quer falar no ' || c_baits[i] || ' agora?',
      array['Sim', 'Chama no ' || c_baits[i]], 1) returning id into v_bp;
    insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id, status)
    values (v_w, v_c, v_t0, 'text', c_body || c_baits[i] || ' até já', v_b, 'sent');
    insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, poll_question, poll_options,
      broadcast_id, status)
    values (v_w, v_c, v_t0 + interval '1 hour', 'poll', 'Quer falar no ' || c_baits[i] || ' agora?',
      array['Sim', 'Chama no ' || c_baits[i]], v_bp, 'sent');
    insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at)
    values (v_w, v_b, v_g, 'text', 1, 'sent', v_t0) returning id into v_s;
    insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
      provider_message_id)
    values (v_w, v_bp, v_g, 'poll', 1, 'sent', v_t0 + interval '1 hour', v_tag || 'P' || i) returning id into v_sp;
    -- o voto na opção com a isca
    insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at)
    values (v_w, v_sp, v_bp, v_g, repeat('a', 64), array['Chama no ' || c_baits[i]], now());
    -- o link com e-mail no caminho e um comum
    insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
    values (substr(md5(v_tag || i || 'a'), 1, 10), v_w, v_b, v_g, v_s, 1, 'https://loja.com.br/contato/isca.teste@exemplo.com'),
           (substr(md5(v_tag || i || 'b'), 1, 10), v_w, v_b, v_g, v_s, 2, 'https://loja.com.br/a');
    -- B22e: 1 clique de pessoa em cada link (o painel só lista link com clique no período)
    insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
    values (v_w, substr(md5(v_tag || i || 'a'), 1, 10), false, date_trunc('hour', now()), 1),
           (v_w, substr(md5(v_tag || i || 'b'), 1, 10), false, date_trunc('hour', now()), 1);
    v_groups := v_groups || v_g;
    v_camps := v_camps || v_c;
  end loop;
  v_from := (v_t0 at time zone c_tz)::date;
  v_to := (now() at time zone c_tz)::date;

  -- o relatório e o link da B22 da 1ª campanha, pelo editor; abertos pelo token como service_role (como a Edge)
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_client_report_create(v_w, v_groups, v_camps, v_from, v_to);
  v_l := manywolf.wa_results_link_create(v_camps[1]);
  reset role;
  set local role service_role;
  v_open := manywolf.wa_results_link_open(encode(sha256(convert_to(v_r->>'token', 'UTF8')), 'hex'));
  v_b22 := manywolf.wa_results_link_open(encode(sha256(convert_to(v_l->>'token', 'UTF8')), 'hex'));
  reset role;
  if v_open->>'status' is distinct from 'ok' or v_open#>>'{resultado,tipo}' is distinct from 'relatorio'
     or jsonb_array_length(v_open#>'{resultado,campanhas}') <> cardinality(c_baits)
     or jsonb_array_length(v_open#>'{resultado,grupos}') <> cardinality(c_baits)
     or v_b22->>'status' is distinct from 'ok' then
    raise exception 'FALHOU 2: abertura % %', left(v_open::text, 300), left(v_b22::text, 300);
  end if;
  -- todos os textos da resposta, recursivo: nenhuma isca e nenhum contato sobrando
  select coalesce(jsonb_agg(x.s), '[]') into v_bad
  from (select t #>> '{}' as s
        from jsonb_path_query(jsonb_build_array(v_open, v_b22), 'strict $.**') t
        where jsonb_typeof(t) = 'string') x
  where manywolf.redact_contact(x.s) <> x.s
     or exists (select 1 from unnest(c_baits) b where strpos(lower(x.s), lower(b)) > 0);
  if v_bad <> '[]' then
    raise exception 'FALHOU 2: isca na resposta pública %', left(v_bad::text, 400);
  end if;
  -- o texto comum igual e o voto da opção com a isca contado. B22d: o relatório virou painel (nome, grupos com nome e
  -- foto, enquetes; nenhuma mensagem). B22e: o link da B22 (v_b22) também: a campanha dele igual à do relatório, sem
  -- mensagem; os links dos cliques sem contato
  select coalesce(jsonb_agg(c), '[]') into v_bad
  from jsonb_array_elements(v_open#>'{resultado,campanhas}') c
  where c->>'nome' <> 'Lançamento [oculto]'
     or c->'grupos' <> '[{"nome": "Turma [oculto]", "foto_path": null}]'
     or c#>>'{enquetes,0,pergunta}' <> 'Quer falar no [oculto] agora?'
     or c#>'{enquetes,0,opcoes}' <> '[{"opcao": "Sim", "votos": 0}, {"opcao": "Chama no [oculto]", "votos": 1}]'
     or c ? 'etapas';
  if v_bad <> '[]' or exists (select 1 from jsonb_array_elements(v_open#>'{resultado,grupos}') g
                              where g->>'nome' <> 'Turma [oculto]')
     or jsonb_array_length(v_b22#>'{resultado,campanhas}') <> 1
     or v_b22#>>'{resultado,campanhas,0,nome}' <> 'Lançamento [oculto]'
     or v_b22#>'{resultado,campanhas,0,grupos}' <> '[{"nome": "Turma [oculto]", "foto_path": null}]'
     or v_b22#>>'{resultado,campanhas,0,enquetes,0,pergunta}' <> 'Quer falar no [oculto] agora?'
     or v_b22#>'{resultado,campanhas,0,enquetes,0,opcoes}'
        <> '[{"opcao": "Sim", "votos": 0}, {"opcao": "Chama no [oculto]", "votos": 1}]'
     or v_b22::text like '%' || c_body || '%' or v_b22::text like '%etapas%'
     or (select jsonb_agg(k->>'link' order by k->>'link') from jsonb_array_elements(v_b22#>'{resultado,campanhas,0,cliques,links}') k)
        <> '["loja.com.br/a", "loja.com.br/contato/[oculto]"]' then
    raise exception 'FALHOU 2: texto comum ou votos % %', left(v_bad::text, 400), left(v_b22::text, 300);
  end if;

  -- 3) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('redact_contact', 'wa_results_campaign_view',
        'wa_client_report_view')) <> 3
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_results_campaign_view', 'wa_client_report_view')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'redact_contact' and p.provolatile = 'i'
                      and not p.prosecdef and p.proconfig = array['search_path=""'])
     or has_function_privilege('anon', 'manywolf.redact_contact(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.redact_contact(text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.redact_contact(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_campaign_view(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_client_report_view(uuid, uuid[], uuid[], date, date)', 'execute') then
    raise exception 'FALHOU 3: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B22c: as iscas da B18c-6 e o jid viram [oculto] (sozinhas e na frase, o resto igual; o comum fica); relatório e link da B22 abertos pelo token sem isca em nenhum texto, nome, texto, pergunta, opções, grupos e link com o texto comum igual e o voto contado; redact_contact imutável e sem grant (rollback proposital)';
end
$$;
