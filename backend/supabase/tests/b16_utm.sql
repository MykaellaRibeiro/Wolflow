-- UTM automática (B16, 20270122120000). Antes dela: PENDENTE. Depois:
-- a) utm_apply: link com utm_* (qualquer caixa) não muda; só http/https; entra no fim da query e antes do #; acima de
--    2048 sai o original; nunca em /functions/v1/ (mw-link, descadastro da Edge); pula wa.me, chat.whatsapp.com,
--    api.whatsapp.com, os encurtadores (bit.ly, tinyurl.com, linktr.ee e outros) e os hosts pedidos (domínio de
--    rastreio); sem utm, nada muda; utm_slug sem acento, minúsculo, com hífen;
-- b) utm_settings_get (membro) e utm_settings_set (só admin): sem linha = padrões; P0002, 42501, 22023; isolamento;
-- c) campaign_utm_set (admin e editor) nas 3: P0002 (de fora), 42501 (agent), 22023 (chave ou valor inválido, e-mail já
--    agendado "A UTM desta campanha ficou congelada no agendamento."), null volta ao padrão;
-- d) WhatsApp: register_wa_links grava o link como escrito em target_url e o destino com UTM em redirect_url (campanha
--    pelo nome em slug; avulso disparo-AAAA-MM-DD no fuso do workspace; posição em utm_content); repetir devolve o mesmo
--    código e o mesmo destino; link com utm_, workspace com a UTM desligada e campanha desligada não ganham redirect;
--    open_wa_link devolve o redirect; o target_url (chave do ranking da B14b) fica igual;
-- e) e-mail: o agendamento congela a UTM resolvida no snapshot (com o domínio de rastreio em skip_hosts) e o payload do
--    lote a devolve; mudar o padrão depois não muda o snapshot;
-- f) utm_preview (membro): o link como vai sair; e-mail agendado pelo snapshot; P0002 e 22023;
-- g) versões, atributos e privilégios; utm_apply, utm_slug e utm_resolve só internas.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_q constant text := 'utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=c&utm_content=link-1';
  v_u uuid;
  v_w1 uuid; v_w2 uuid; v_wa1 uuid; v_wa2 uuid; v_g1 uuid; v_g2 uuid;
  v_camp uuid; v_b uuid; v_b2 uuid; v_bav uuid; v_bx uuid; v_s uuid; v_sav uuid; v_sx uuid; v_s2 uuid;
  v_t1 uuid := gen_random_uuid(); v_t2 uuid := gen_random_uuid(); v_t3 uuid := gen_random_uuid();
  v_t4 uuid := gen_random_uuid();
  v_sid bigint; v_savid bigint; v_sxid bigint; v_s2id bigint;
  v_d uuid; v_tpl uuid; c_email uuid; c_sched uuid;
  v_codes text[]; v_again text[];
  v_e jsonb := '{}';
  v_got jsonb;
  v_txt text;
  v_rule text := '22023 Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.';
  v_utm jsonb := '{"source": "whatsapp", "medium": "grupo-vip", "campaign": "c"}';
begin
  if not exists (select 1 from information_schema.tables where table_schema = 'manywolf' and table_name = 'workspace_utm') then
    raise exception 'PENDENTE: UTM automática ainda não aplicada (antes da 20270122120000)';
  end if;
  -- B23c (12/11): a trava no ar pode estar released (a Wolf foi ligada em 12/11) e o agendamento do teste não tem
  -- liberação; o teste fecha a trava dentro da própria transação (o raise final desfaz)
  perform manywolf.email_send_gate_set('closed');

  -- a) regras do utm_apply e do utm_slug
  v_got := jsonb_build_object(
    'simples', manywolf.utm_apply('https://loja.com.br/oferta', v_utm, 1),
    'query', manywolf.utm_apply('https://loja.com.br/p?cor=azul&cor=verde', v_utm, 1),
    'query_aberta', manywolf.utm_apply('https://loja.com.br/p?', v_utm, 1),
    'hash', manywolf.utm_apply('https://loja.com.br/p?x=1#preco?y=2', v_utm, 1),
    'posicao', manywolf.utm_apply('http://loja.com.br', v_utm, 3),
    'tem_utm', manywolf.utm_apply('https://loja.com.br/?UTM_Source=ig', v_utm, 1),
    'tem_utm_hash', manywolf.utm_apply('https://loja.com.br/#utm_campaign=x', v_utm, 1),
    'mailto', manywolf.utm_apply('mailto:a@loja.com.br', v_utm, 1),
    'ftp', manywolf.utm_apply('ftp://loja.com.br/a', v_utm, 1),
    'longo', manywolf.utm_apply('https://loja.com.br/' || repeat('a', 2000), v_utm, 1),
    'funcoes', manywolf.utm_apply('https://abc.supabase.co/functions/v1/mw-link/AbCdEfGhIj', v_utm, 1),
    'wa_me', manywolf.utm_apply('https://wa.me/5581999999999', v_utm, 1),
    'chat', manywolf.utm_apply('https://chat.whatsapp.com/AbC', v_utm, 1),
    'api', manywolf.utm_apply('https://api.whatsapp.com/send?phone=1', v_utm, 1),
    'bitly', manywolf.utm_apply('https://bit.ly/xyz', v_utm, 1),
    'bitly_www', manywolf.utm_apply('https://www.bit.ly/xyz', v_utm, 1),
    'tinyurl', manywolf.utm_apply('https://tinyurl.com/xyz', v_utm, 1),
    'linktree', manywolf.utm_apply('https://linktr.ee/loja', v_utm, 1),
    'parecido', manywolf.utm_apply('https://notbit.ly/a', v_utm, 1),
    'rastreio', manywolf.utm_apply('https://links.loja.com.br/a',
      v_utm || '{"skip_hosts": ["links.loja.com.br"]}', 1),
    'conteudo', manywolf.utm_apply('https://loja.com.br', v_utm || '{"content": "banner"}', 1),
    'sem_utm', manywolf.utm_apply('https://loja.com.br/a', null, 1),
    'slug', manywolf.utm_slug('  Black Friday VIP! Lançamento ção  '),
    'slug_vazio', manywolf.utm_slug('!!!'));
  if v_got is distinct from jsonb_build_object(
      'simples', 'https://loja.com.br/oferta?' || c_q,
      'query', 'https://loja.com.br/p?cor=azul&cor=verde&' || c_q,
      'query_aberta', 'https://loja.com.br/p?' || c_q,
      'hash', 'https://loja.com.br/p?x=1&' || c_q || '#preco?y=2',
      'posicao', 'http://loja.com.br?' || replace(c_q, 'link-1', 'link-3'),
      'tem_utm', 'https://loja.com.br/?UTM_Source=ig',
      'tem_utm_hash', 'https://loja.com.br/#utm_campaign=x',
      'mailto', 'mailto:a@loja.com.br',
      'ftp', 'ftp://loja.com.br/a',
      'longo', 'https://loja.com.br/' || repeat('a', 2000),
      'funcoes', 'https://abc.supabase.co/functions/v1/mw-link/AbCdEfGhIj',
      'wa_me', 'https://wa.me/5581999999999',
      'chat', 'https://chat.whatsapp.com/AbC',
      'api', 'https://api.whatsapp.com/send?phone=1',
      'bitly', 'https://bit.ly/xyz',
      'bitly_www', 'https://www.bit.ly/xyz',
      'tinyurl', 'https://tinyurl.com/xyz',
      'linktree', 'https://linktr.ee/loja',
      'parecido', 'https://notbit.ly/a?' || c_q,
      'rastreio', 'https://links.loja.com.br/a',
      'conteudo', 'https://loja.com.br?' || replace(c_q, 'link-1', 'banner'),
      'sem_utm', 'https://loja.com.br/a',
      'slug', 'black-friday-vip-lancamento-cao',
      'slug_vazio', 'sem-nome') then
    raise exception 'FALHOU a: regras %', v_got;
  end if;

  -- montagem: w1 com o usuário admin, w2 sem ele; conta, 2 grupos, campanha "Black Friday VIP" com etapa ligada ao
  -- disparo v_b; disparo avulso v_bav; envios em sending com token
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Recife') returning id into v_w1;
  -- w2 fica no fuso padrão (America/Recife)
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000001', now(), now()) returning id into v_wa1;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000002', now(), now()) returning id into v_wa2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_wa2, v_tag || '2@g.us', 'G2', true) returning id into v_g2;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w1, v_wa1, 'Black Friday VIP', array[v_g1]) returning id into v_camp;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, '5581900000001', 'sending', now(), 'Veja', 1) returning id into v_b;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_w1, v_camp, now(), 'text', 'Veja', v_b);
  -- avulso agendado para 03/11 01:30 UTC = 02/11 22:30 em Recife (o dia vem do fuso do workspace)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, '5581900000001', 'sending', '2026-11-03 01:30:00+00', 'Veja', 1) returning id into v_bav;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, '5581900000001', 'sending', now(), 'Veja', 1) returning id into v_bx;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w2, v_wa2, '5581900000002', 'sending', now(), 'Veja', 1) returning id into v_b2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_b, v_g1, 'text', 1, 'sending', v_t1, now()) returning id into v_sid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_bav, v_g1, 'text', 1, 'sending', v_t2, now()) returning id into v_savid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_bx, v_g1, 'text', 1, 'sending', v_t3, now()) returning id into v_sxid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w2, v_b2, v_g2, 'text', 1, 'sending', v_t4, now()) returning id into v_s2id;

  -- b) configurações: sem linha = padrões; admin grava; de fora P0002; inválido 22023; editor 42501; isolamento
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_got := manywolf.utm_settings_get(v_w1);
  begin perform manywolf.utm_settings_get(v_w2); v_e := v_e || '{"get_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('get_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.utm_settings_set(v_w2, '{"enabled": false}'); v_e := v_e || '{"set_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('set_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.utm_settings_set(v_w1, '{"whatsapp": {"source": "Whats App"}}'); v_e := v_e || '{"set_ruim": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('set_ruim', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.utm_settings_set(v_w1, '{"sms": {"source": "x"}}'); v_e := v_e || '{"set_chave": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('set_chave', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_got is distinct from '{"enabled": true, "whatsapp": {"source": "whatsapp", "medium": "grupo-vip"},
       "email": {"source": "wolflow", "medium": "email"}, "instagram": {"source": "instagram", "medium": "dm"}}'::jsonb
     or v_e is distinct from jsonb_build_object('get_fora', 'P0002 Workspace não encontrado.',
       'set_fora', 'P0002 Workspace não encontrado.', 'set_ruim', v_rule,
       'set_chave', '22023 Configuração de UTM inválida.') then
    raise exception 'FALHOU b: padrões ou recusas % %', v_got, v_e;
  end if;
  v_e := '{}';
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_u;
  set local role authenticated;
  begin perform manywolf.utm_settings_set(v_w1, '{"enabled": false}'); v_e := v_e || '{"editor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('editor', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_u;
  if v_e is distinct from '{"editor": "42501 Só o admin do workspace pode mudar a UTM automática."}'::jsonb
     or exists (select 1 from manywolf.workspace_utm x where x.workspace_id in (v_w1, v_w2)) then
    raise exception 'FALHOU b2: editor ou gravou na recusa %', v_e;
  end if;
  set local role authenticated;
  v_got := manywolf.utm_settings_set(v_w1, '{"email": {"medium": "newsletter"}}');
  reset role;
  if v_got->'email' is distinct from '{"source": "wolflow", "medium": "newsletter"}'::jsonb
     or v_got->'whatsapp' is distinct from '{"source": "whatsapp", "medium": "grupo-vip"}'::jsonb
     or (select count(*) from manywolf.workspace_utm x where x.workspace_id = v_w2) <> 0 then
    raise exception 'FALHOU b3: gravar só o que veio, sem tocar o w2 %', v_got;
  end if;

  -- d) WhatsApp: campanha, avulso no fuso, repetição, link com utm e o open
  v_codes := manywolf.register_wa_links(v_sid, v_t1, array['https://loja.com.br/oferta#preco', 'https://loja.com.br/?utm_source=x']);
  v_again := manywolf.register_wa_links(v_sid, v_t1, array['https://loja.com.br/oferta#preco', 'https://loja.com.br/?utm_source=x']);
  if v_again is distinct from v_codes
     or (select jsonb_agg(jsonb_build_array(l.position, l.target_url, l.redirect_url) order by l.position)
         from manywolf.wa_tracked_links l where l.send_id = v_sid) is distinct from jsonb_build_array(
       jsonb_build_array(1, 'https://loja.com.br/oferta#preco',
         'https://loja.com.br/oferta?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=black-friday-vip&utm_content=link-1&utm_id=w-' || left(v_camp::text, 8) || '#preco'),
       jsonb_build_array(2, 'https://loja.com.br/?utm_source=x', null))
     or manywolf.open_wa_link(v_codes[1], false)
        is distinct from 'https://loja.com.br/oferta?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=black-friday-vip&utm_content=link-1&utm_id=w-' || left(v_camp::text, 8) || '#preco'
     or manywolf.open_wa_link(v_codes[2], false) is distinct from 'https://loja.com.br/?utm_source=x' then
    raise exception 'FALHOU d1: campanha, repetição ou open %', (select jsonb_agg(to_jsonb(l)) from manywolf.wa_tracked_links l
      where l.send_id = v_sid);
  end if;
  v_codes := manywolf.register_wa_links(v_savid, v_t2, array['https://loja.com.br/a']);
  if (select l.redirect_url from manywolf.wa_tracked_links l where l.code = v_codes[1]) is distinct from
     'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=disparo-2026-11-02&utm_content=link-1&utm_id=d-' || left(v_bav::text, 8) then
    raise exception 'FALHOU d2: avulso no fuso do workspace %', (select l.redirect_url from manywolf.wa_tracked_links l
      where l.code = v_codes[1]);
  end if;

  -- c) campaign_utm_set: o avulso v_bx desligado; a campanha com campaign e content trocados; recusas. Os envios
  -- voltam a pending durante as chamadas (B16c, 20270164120000: com envio em sending, sent ou unknown a troca é
  -- recusada; a recusa é provada no b16c_utm_frozen)
  update manywolf.wa_group_broadcast_sends set status = 'pending' where id in (v_sid, v_savid, v_sxid);
  set local role authenticated;
  v_got := manywolf.campaign_utm_set('wa_broadcast', v_bx, '{"enabled": false}');
  perform manywolf.campaign_utm_set('wa_campaign', v_camp, '{"campaign": "bf-2026", "content": "botao"}');
  begin perform manywolf.campaign_utm_set('wa_campaign', gen_random_uuid(), null); v_e := '{"inexistente": "ok"}';
  exception when others then v_e := jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.campaign_utm_set('wa_broadcast', v_b2, null); v_e := v_e || '{"de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('de_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.campaign_utm_set('sms', v_camp, null); v_e := v_e || '{"tipo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tipo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.campaign_utm_set('wa_campaign', v_camp, '{"cor": "azul"}'); v_e := v_e || '{"chave": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('chave', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.campaign_utm_set('wa_campaign', v_camp, '{"campaign": "Black Friday"}'); v_e := v_e || '{"valor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('valor', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'agent' where workspace_id = v_w1 and user_id = v_u;
  set local role authenticated;
  begin perform manywolf.campaign_utm_set('wa_campaign', v_camp, null); v_e := v_e || '{"agent": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_u;
  update manywolf.wa_group_broadcast_sends set status = 'sending' where id in (v_sid, v_savid, v_sxid);
  if v_got is distinct from '{"override": {"enabled": false}, "utm": null}'::jsonb
     or v_e is distinct from jsonb_build_object('inexistente', 'P0002 Campanha não encontrada.',
       'de_fora', 'P0002 Campanha não encontrada.', 'tipo', 'P0002 Campanha não encontrada.',
       'chave', '22023 Configuração de UTM inválida.', 'valor', v_rule,
       'agent', '42501 Só admin e editor podem mudar a UTM da campanha.')
     or (select c.utm from manywolf.wa_group_campaigns c where c.id = v_camp)
        is distinct from '{"campaign": "bf-2026", "content": "botao"}'::jsonb then
    raise exception 'FALHOU c: campaign_utm_set % %', v_got, v_e;
  end if;
  v_codes := manywolf.register_wa_links(v_sxid, v_t3, array['https://loja.com.br/a']);
  v_again := manywolf.register_wa_links(v_s2id, v_t4, array['https://loja.com.br/a']);
  if (select l.redirect_url from manywolf.wa_tracked_links l where l.code = v_codes[1]) is not null
     or (select l.redirect_url from manywolf.wa_tracked_links l where l.code = v_again[1])
        is distinct from 'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=disparo-'
          || to_char(now() at time zone 'America/Recife', 'YYYY-MM-DD') || '&utm_content=link-1&utm_id=d-' || left(v_b2::text, 8)
     or (select count(distinct l.target_url) from manywolf.wa_tracked_links l where l.code in (v_codes[1], v_again[1])) <> 1 then
    raise exception 'FALHOU d3: avulso desligado, outro workspace no padrão, mesmo target_url (ranking) %',
      (select jsonb_agg(jsonb_build_array(l.workspace_id = v_w2, l.target_url, l.redirect_url)) from manywolf.wa_tracked_links l
       where l.code in (v_codes[1], v_again[1]));
  end if;

  -- e) e-mail: agendar congela a UTM resolvida (padrão do w1 com o medium trocado, nome da campanha em slug, domínio
  -- de rastreio em skip_hosts); campanha agendada recusa campaign_utm_set; mudar o padrão depois não muda o snapshot
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at, tracking_subdomain)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now(), 'links') returning id into v_d;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>oi</p>', '<p>oi</p>', 'oi', v_u, v_u) returning id into v_tpl;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values (v_w1, 'Loja 1', 'Rua A, 1');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Lançamento Nov', v_tpl, 'Promo')
  returning id into c_email;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Sem UTM', v_tpl, 'Promo')
  returning id into c_sched;
  set local role authenticated;
  perform manywolf.campaign_utm_set('email_campaign', c_sched, '{"enabled": false}');
  perform manywolf.email_campaign_schedule(c_email, 1, (now() + interval '1 hour')::timestamp, 'America/Recife');
  perform manywolf.email_campaign_schedule(c_sched, 1, (now() + interval '1 hour')::timestamp, 'America/Recife');
  begin perform manywolf.campaign_utm_set('email_campaign', c_email, null); v_e := '{"agendada": "ok"}';
  exception when others then v_e := jsonb_build_object('agendada', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.utm_settings_set(v_w1, '{"email": {"source": "outro"}}');
  reset role;
  if (select s.utm from manywolf.email_campaign_snapshots s where s.campaign_id = c_email) is distinct from jsonb_build_object(
       'source', 'wolflow', 'medium', 'newsletter', 'campaign', 'lancamento-nov', 'content', null,
       'skip_hosts', jsonb_build_array('links.a-' || v_tag || '.com.br'), 'id', 'e-' || left(c_email::text, 8))
     or (select s.utm from manywolf.email_campaign_snapshots s where s.campaign_id = c_sched) is not null
     or v_e is distinct from '{"agendada": "22023 A UTM desta campanha ficou congelada no agendamento."}'::jsonb then
    raise exception 'FALHOU e: snapshot congelado % %', (select jsonb_agg(jsonb_build_array(s.campaign_id = c_email, s.utm))
      from manywolf.email_campaign_snapshots s where s.campaign_id in (c_email, c_sched)), v_e;
  end if;
  -- o payload do lote devolve a UTM congelada (lote montado à mão, como o claim faria)
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key)
  values (c_email, 1, v_w1, 'mw-camp-' || c_email::text || '-1');
  if manywolf.email_campaign_batch_payload(c_email, 1, 'claimed')->'utm' is distinct from
     (select s.utm from manywolf.email_campaign_snapshots s where s.campaign_id = c_email) then
    raise exception 'FALHOU e2: o payload do lote sem a UTM do snapshot';
  end if;

  -- f) prévia: campanha do WhatsApp (override), avulso desligado, e-mail agendado pelo snapshot, padrão do workspace;
  -- recusas
  v_e := '{}';
  set local role authenticated;
  v_got := jsonb_build_object(
    'campanha', manywolf.utm_preview(v_w1, 'wa_campaign', v_camp, 'https://loja.com.br/a'),
    'desligado', manywolf.utm_preview(v_w1, 'wa_broadcast', v_bx, 'https://loja.com.br/a'),
    'email', manywolf.utm_preview(v_w1, 'email_campaign', c_email, 'https://loja.com.br/a'),
    'padrao_email', manywolf.utm_preview(v_w1, 'email', null, 'https://loja.com.br/a'));
  begin perform manywolf.utm_preview(v_w2, 'whatsapp', null, 'https://loja.com.br/a'); v_e := v_e || '{"fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.utm_preview(v_w1, 'wa_campaign', v_camp, 'loja.com.br'); v_e := v_e || '{"url": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('url', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_got is distinct from jsonb_build_object(
       'campanha', 'https://loja.com.br/a?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=bf-2026&utm_content=botao&utm_id=w-' || left(v_camp::text, 8),
       'desligado', 'https://loja.com.br/a',
       'email', 'https://loja.com.br/a?utm_source=wolflow&utm_medium=newsletter&utm_campaign=lancamento-nov&utm_content=link-1&utm_id=e-' || left(c_email::text, 8),
       'padrao_email', 'https://loja.com.br/a?utm_source=outro&utm_medium=newsletter&utm_campaign=nome-da-campanha&utm_content=link-1')
     or v_e is distinct from jsonb_build_object('fora', 'P0002 Workspace não encontrado.',
       'url', '22023 Informe um link que comece com http:// ou https://.') then
    raise exception 'FALHOU f: prévia % %', v_got, v_e;
  end if;

  -- g) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('register_wa_links', 'open_wa_link', 'email_campaign_schedule',
        'email_campaign_batch_payload', 'utm_apply', 'utm_slug', 'utm_resolve', 'utm_settings_get', 'utm_settings_set',
        'campaign_utm_set', 'utm_preview')) <> 11
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('utm_settings_get', 'utm_settings_set', 'campaign_utm_set',
                  'utm_preview', 'register_wa_links', 'open_wa_link', 'email_campaign_schedule', 'utm_resolve')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or has_function_privilege('authenticated', 'manywolf.utm_apply(text, jsonb, integer)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.utm_slug(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.utm_resolve(uuid, text, jsonb, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.utm_settings_get(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.utm_settings_set(uuid, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.campaign_utm_set(text, uuid, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.utm_preview(uuid, text, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.utm_settings_get(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.register_wa_links(bigint, uuid, text[])', 'execute')
     or not has_table_privilege('authenticated', 'manywolf.workspace_utm', 'select')
     or has_table_privilege('authenticated', 'manywolf.workspace_utm', 'update')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'utm', 'select')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_campaigns', 'utm', 'select')
     or not has_column_privilege('authenticated', 'manywolf.email_campaigns', 'utm', 'select')
     or has_table_privilege('authenticated', 'manywolf.wa_tracked_links', 'select') then
    raise exception 'FALHOU g: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B16: utm_apply (utm_ em qualquer caixa, só http/https, antes do #, 2048, /functions/v1/, hosts pulados, rastreio); configurações por workspace (admin) com isolamento; UTM por campanha (admin e editor) e e-mail agendado congelado; WhatsApp com redirect_url, target_url igual e repetição estável; e-mail congelado no snapshot e no payload; prévia; versões e privilégios (rollback proposital)';
end
$$;
