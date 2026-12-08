-- utm_id com o código curto da campanha (B16b, 20270128120000). Antes dela: PENDENTE. Depois:
-- a) utm_apply: com o id na UTM, &utm_id=<id> depois do utm_content e antes do #; link com utm_id (ou outro utm_*) não
--    muda; o acréscimo conta no teto de 2048 (passou, sai o original); sem id, como na B16;
-- b) os 3 tipos: campanha do WhatsApp w-<8 do id>, disparo avulso d-<8 do id do disparo>, campanha de e-mail e-<8 do
--    id>; congelado no redirect_url (repetir devolve o mesmo) e no snapshot (o payload do lote devolve o mesmo, 2 vezes);
-- c) uma linha antiga gravada na campanha com "id" não troca o código; a campaign_utm_set recusa a chave id (22023);
-- d) campaign_utm_set devolve a UTM com o código; a prévia da campanha mostra o utm_id; a padrão do workspace, não;
-- e) utm_id_resolve (só service_role): achado nos 3 tipos; de outro workspace, código de campanha no d-, formato
--    inválido: nao_encontrado; 2 campanhas do mesmo workspace com o mesmo código: ambiguo;
-- f) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_hex text := substr(md5(random()::text), 1, 8);
  v_utm jsonb := '{"source": "whatsapp", "medium": "grupo-vip", "campaign": "c", "id": "w-1a2b3c4d"}';
  c_q constant text := 'utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=c&utm_content=link-1';
  v_u uuid;
  v_w1 uuid; v_w2 uuid; v_wa1 uuid; v_wa2 uuid; v_g1 uuid; v_g2 uuid;
  v_camp uuid; v_b uuid; v_bav uuid; v_b2 uuid; v_dup1 uuid; v_dup2 uuid;
  v_t1 uuid := gen_random_uuid(); v_t2 uuid := gen_random_uuid(); v_t3 uuid := gen_random_uuid();
  v_sid bigint; v_savid bigint; v_s2id bigint;
  v_d uuid; v_tpl uuid; c_email uuid;
  v_codes text[]; v_again text[];
  v_e jsonb := '{}';
  v_got jsonb;
  v_long text := 'https://loja.com.br/' || repeat('a', 1940);
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'utm_id_resolve') then
    raise exception 'PENDENTE: utm_id ainda não aplicado (antes da 20270128120000)';
  end if;
  -- B23c (12/11): a trava no ar pode estar released (a Wolf foi ligada em 12/11) e o agendamento do teste não tem
  -- liberação; o teste fecha a trava dentro da própria transação (o raise final desfaz)
  perform manywolf.email_send_gate_set('closed');

  -- a) utm_apply com o id
  v_got := jsonb_build_object(
    'simples', manywolf.utm_apply('https://loja.com.br/a', v_utm, 1),
    'hash', manywolf.utm_apply('https://loja.com.br/p?x=1#preco', v_utm, 2),
    'tem_utm_id', manywolf.utm_apply('https://loja.com.br/a?utm_id=meu', v_utm, 1),
    'tem_utm_id_caixa', manywolf.utm_apply('https://loja.com.br/a?x=1&UTM_ID=meu', v_utm, 1),
    'tem_outro_utm', manywolf.utm_apply('https://loja.com.br/a?utm_source=ig', v_utm, 1),
    'teto_sem_id', manywolf.utm_apply(v_long, v_utm - 'id', 1),
    'teto_com_id', manywolf.utm_apply(v_long, v_utm, 1),
    'sem_id', manywolf.utm_apply('https://loja.com.br/a', v_utm - 'id', 1));
  if v_got is distinct from jsonb_build_object(
      'simples', 'https://loja.com.br/a?' || c_q || '&utm_id=w-1a2b3c4d',
      'hash', 'https://loja.com.br/p?x=1&' || replace(c_q, 'link-1', 'link-2') || '&utm_id=w-1a2b3c4d#preco',
      'tem_utm_id', 'https://loja.com.br/a?utm_id=meu',
      'tem_utm_id_caixa', 'https://loja.com.br/a?x=1&UTM_ID=meu',
      'tem_outro_utm', 'https://loja.com.br/a?utm_source=ig',
      'teto_sem_id', v_long || '?' || c_q,
      'teto_com_id', v_long,
      'sem_id', 'https://loja.com.br/a?' || c_q) then
    raise exception 'FALHOU a: utm_apply com o id %', v_got;
  end if;

  -- montagem: w1 com o usuário admin (campanha com etapa ligada ao disparo v_b, avulso v_bav, e-mail), w2 sem ele
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Recife') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000031', now(), now()) returning id into v_wa1;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000032', now(), now()) returning id into v_wa2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_wa2, v_tag || '2@g.us', 'G2', true) returning id into v_g2;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w1, v_wa1, 'Black Friday VIP', array[v_g1]) returning id into v_camp;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, '5581900000031', 'sending', now(), 'Veja', 1) returning id into v_b;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_w1, v_camp, now(), 'text', 'Veja', v_b);
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, '5581900000031', 'sending', '2026-11-03 01:30:00+00', 'Veja', 1) returning id into v_bav;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w2, v_wa2, '5581900000032', 'sending', now(), 'Veja', 1) returning id into v_b2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_b, v_g1, 'text', 1, 'sending', v_t1, now()) returning id into v_sid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_bav, v_g1, 'text', 1, 'sending', v_t2, now()) returning id into v_savid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w2, v_b2, v_g2, 'text', 1, 'sending', v_t3, now()) returning id into v_s2id;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at, tracking_subdomain)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now(), 'links') returning id into v_d;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>oi</p>', '<p>oi</p>', 'oi', v_u, v_u) returning id into v_tpl;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values (v_w1, 'Loja 1', 'Rua A, 1');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Lançamento Nov', v_tpl, 'Promo')
  returning id into c_email;

  -- c) linhas antigas com "id" gravadas direto na campanha (sem a campaign_utm_set): o código não muda
  update manywolf.wa_group_campaigns c set utm = '{"id": "w-ffffffff"}' where c.id = v_camp;
  update manywolf.email_campaigns c set utm = '{"id": "e-ffffffff"}' where c.id = c_email;

  -- b) os 3 tipos, congelados
  v_codes := manywolf.register_wa_links(v_sid, v_t1, array['https://loja.com.br/oferta#preco']);
  v_again := manywolf.register_wa_links(v_sid, v_t1, array['https://loja.com.br/oferta#preco']);
  update manywolf.wa_group_campaigns c set name = 'Outro nome' where c.id = v_camp;
  if v_again is distinct from v_codes
     or manywolf.open_wa_link(v_codes[1], false) is distinct from
       'https://loja.com.br/oferta?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=black-friday-vip&utm_content=link-1'
       || '&utm_id=w-' || left(v_camp::text, 8) || '#preco' then
    raise exception 'FALHOU b1: campanha do WhatsApp %', manywolf.open_wa_link(v_codes[1], false);
  end if;
  v_codes := manywolf.register_wa_links(v_savid, v_t2, array['https://loja.com.br/a']);
  v_again := manywolf.register_wa_links(v_s2id, v_t3, array['https://loja.com.br/a']);
  if (select l.redirect_url from manywolf.wa_tracked_links l where l.code = v_codes[1]) is distinct from
       'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=disparo-2026-11-02&utm_content=link-1'
       || '&utm_id=d-' || left(v_bav::text, 8)
     or (select l.redirect_url from manywolf.wa_tracked_links l where l.code = v_again[1]) not like
       '%&utm_id=d-' || left(v_b2::text, 8) then
    raise exception 'FALHOU b2: avulso %', (select jsonb_agg(l.redirect_url) from manywolf.wa_tracked_links l
      where l.code in (v_codes[1], v_again[1]));
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.email_campaign_schedule(c_email, 1, (now() + interval '1 hour')::timestamp, 'America/Recife');
  reset role;
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key)
  values (c_email, 1, v_w1, 'mw-camp-' || c_email::text || '-1');
  if (select s.utm->>'id' from manywolf.email_campaign_snapshots s where s.campaign_id = c_email)
       is distinct from 'e-' || left(c_email::text, 8)
     or manywolf.email_campaign_batch_payload(c_email, 1, 'claimed')->'utm'
       is distinct from manywolf.email_campaign_batch_payload(c_email, 1, 'retry')->'utm'
     or manywolf.email_campaign_batch_payload(c_email, 1, 'retry') #>> '{utm,id}' is distinct from 'e-' || left(c_email::text, 8)
  then
    raise exception 'FALHOU b3: e-mail %', (select s.utm from manywolf.email_campaign_snapshots s where s.campaign_id = c_email);
  end if;

  -- c) a campaign_utm_set recusa a chave id; d) e devolve a UTM com o código; a prévia mostra o utm_id. Os envios
  -- voltam a pending durante as chamadas (B16c, 20270164120000: com envio em sending, sent ou unknown a troca é recusada)
  update manywolf.wa_group_broadcast_sends set status = 'pending' where id in (v_sid, v_savid);
  set local role authenticated;
  begin perform manywolf.campaign_utm_set('wa_campaign', v_camp, '{"id": "w-00000000"}'); v_e := '{"id": "ok"}';
  exception when others then v_e := jsonb_build_object('id', sqlstate || ' ' || sqlerrm); end;
  -- a prévia é STABLE: vem num comando separado, depois da gravação
  v_got := jsonb_build_object(
    'set_wa', manywolf.campaign_utm_set('wa_campaign', v_camp, '{"campaign": "bf-2026"}') #>> '{utm,id}',
    'set_avulso', manywolf.campaign_utm_set('wa_broadcast', v_bav, null) #>> '{utm,id}');
  v_got := v_got || jsonb_build_object(
    'prev_wa', manywolf.utm_preview(v_w1, 'wa_campaign', v_camp, 'https://loja.com.br/a'),
    'prev_avulso', manywolf.utm_preview(v_w1, 'wa_broadcast', v_bav, 'https://loja.com.br/a'),
    'prev_email', manywolf.utm_preview(v_w1, 'email_campaign', c_email, 'https://loja.com.br/a'),
    'prev_padrao', manywolf.utm_preview(v_w1, 'whatsapp', null, 'https://loja.com.br/a'));
  reset role;
  update manywolf.wa_group_broadcast_sends set status = 'sending' where id in (v_sid, v_savid);
  if v_e is distinct from '{"id": "22023 Configuração de UTM inválida."}'::jsonb
     or v_got is distinct from jsonb_build_object(
       'set_wa', 'w-' || left(v_camp::text, 8),
       'set_avulso', 'd-' || left(v_bav::text, 8),
       'prev_wa', 'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=bf-2026&utm_content=link-1'
         || '&utm_id=w-' || left(v_camp::text, 8),
       'prev_avulso', 'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=disparo-2026-11-02'
         || '&utm_content=link-1&utm_id=d-' || left(v_bav::text, 8),
       'prev_email', 'https://loja.com.br/a?utm_source=wolflow&utm_medium=email&utm_campaign=lancamento-nov'
         || '&utm_content=link-1&utm_id=e-' || left(c_email::text, 8),
       'prev_padrao', 'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=nome-da-campanha'
         || '&utm_content=link-1') then
    raise exception 'FALHOU c/d: campaign_utm_set ou prévia % %', v_e, v_got;
  end if;

  -- e) utm_id_resolve: achado nos 3; outro workspace; d- de disparo de campanha; formato; ambíguo
  insert into manywolf.wa_group_campaigns (id, workspace_id, wa_account_id, name, group_ids)
  values ((v_hex || '-0000-4000-8000-000000000001')::uuid, v_w1, v_wa1, 'Dup 1', array[v_g1]) returning id into v_dup1;
  insert into manywolf.wa_group_campaigns (id, workspace_id, wa_account_id, name, group_ids)
  values ((v_hex || '-0000-4000-8000-000000000002')::uuid, v_w1, v_wa1, 'Dup 2', array[v_g1]) returning id into v_dup2;
  v_got := jsonb_build_object(
    'wa', manywolf.utm_id_resolve(v_w1, 'w-' || left(v_camp::text, 8)),
    'avulso', manywolf.utm_id_resolve(v_w1, 'd-' || left(v_bav::text, 8)),
    'email', manywolf.utm_id_resolve(v_w1, 'e-' || left(c_email::text, 8)),
    'fora', manywolf.utm_id_resolve(v_w2, 'w-' || left(v_camp::text, 8)),
    'avulso_fora', manywolf.utm_id_resolve(v_w1, 'd-' || left(v_b2::text, 8)),
    'disparo_de_campanha', manywolf.utm_id_resolve(v_w1, 'd-' || left(v_b::text, 8)),
    'tipo_errado', manywolf.utm_id_resolve(v_w1, 'e-' || left(v_camp::text, 8)),
    'formato', manywolf.utm_id_resolve(v_w1, 'W-' || upper(left(v_camp::text, 8))),
    'nulo', manywolf.utm_id_resolve(v_w1, null),
    'ambiguo', manywolf.utm_id_resolve(v_w1, 'w-' || v_hex));
  if v_got is distinct from jsonb_build_object(
      'wa', jsonb_build_object('status', 'achado', 'kind', 'wa_campaign', 'id', v_camp),
      'avulso', jsonb_build_object('status', 'achado', 'kind', 'wa_broadcast', 'id', v_bav),
      'email', jsonb_build_object('status', 'achado', 'kind', 'email_campaign', 'id', c_email),
      'fora', '{"status": "nao_encontrado"}'::jsonb,
      'avulso_fora', '{"status": "nao_encontrado"}'::jsonb,
      'disparo_de_campanha', '{"status": "nao_encontrado"}'::jsonb,
      'tipo_errado', '{"status": "nao_encontrado"}'::jsonb,
      'formato', '{"status": "nao_encontrado"}'::jsonb,
      'nulo', '{"status": "nao_encontrado"}'::jsonb,
      'ambiguo', '{"status": "ambiguo"}'::jsonb) then
    raise exception 'FALHOU e: utm_id_resolve %', v_got;
  end if;

  -- f) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('utm_apply', 'utm_with_id', 'utm_wa_for_broadcast',
        'email_campaign_schedule', 'campaign_utm_set', 'utm_preview', 'utm_id_resolve')) <> 7
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('utm_wa_for_broadcast', 'email_campaign_schedule',
                  'campaign_utm_set', 'utm_preview', 'utm_id_resolve')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or has_function_privilege('authenticated', 'manywolf.utm_id_resolve(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.utm_id_resolve(uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.utm_id_resolve(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.utm_with_id(jsonb, text, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.utm_apply(text, jsonb, integer)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.campaign_utm_set(text, uuid, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.utm_preview(uuid, text, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.utm_preview(uuid, text, uuid, text)', 'execute') then
    raise exception 'FALHOU f: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B16b: utm_id depois do utm_content e antes do #, link com utm_id intacto, teto de 2048 com o acréscimo; campanha do WhatsApp w-, avulso d- e e-mail e- congelados (redirect e snapshot, repetição igual); linha antiga com id não troca o código e a campaign_utm_set recusa a chave; prévia com o utm_id (a padrão sem); utm_id_resolve achado, outro workspace, formato e ambíguo; versões e privilégios (rollback proposital)';
end
$$;
