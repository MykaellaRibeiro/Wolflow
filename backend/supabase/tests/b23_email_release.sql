-- E-mail liberado por workspace (B23, 20270136120000). Antes dela: PENDENTE. Depois:
-- 1) a trava continua closed (a B23 não muda o valor); open deixou de existir (email_send_gate_set e o check recusam);
-- 2) email_send_allowed: closed para tudo (campanha e teste); test só a campanha do workspace mw-prova-email-% e o
--    envio de teste de qualquer um; released só o liberado e não revogado, sem pausa por reputação;
-- 3) email_send_release (P0002 workspace, 22023 usuário, teto e nota; teto inicial padrão 100 vira o teto de hoje; a
--    dobra segue a de hoje) e email_send_revoke (22023 usuário, P0002 sem liberação ativa);
-- 4) claim: closed e test como antes; released sem liberação pausa not_released e avisa; liberado pega o lote;
--    revogado no meio pausa not_released;
-- 5) reputação do dia no released: devolução de 4% não pausa e acima pausa (bounce); reclamação de 0,1% não pausa e
--    acima pausa (complaint); pausa a campanha com reputation, avisa e só volta com nova liberação;
-- 6) agendamento: closed agenda como antes; released sem liberação recusa com o texto; liberado agenda;
-- 7) envio de teste no test fora da prova e no released sem liberação, com domínio verificado; closed recusa; domínio
--    pendente recusa;
-- 8) email_send_status: P0002 de fora; freio, em_liberacao, liberado com teto e uso, reputacao;
-- 9) privilégios, versões e atributos.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_terms text;
  v_w1 uuid; v_w2 uuid; v_wp uuid; v_w3 uuid; v_w4 uuid; v_w5 uuid;
  v_t1 uuid; v_t3 uuid; v_t4 uuid; v_t5 uuid;
  v_d1 uuid; v_d3 uuid; v_d4 uuid;
  v_imp uuid;
  v_c1 uuid; v_ca uuid; v_cb uuid; v_c3 uuid; v_c4 uuid; v_cd uuid; v_cd2 uuid;
  v_e jsonb := '{}';
  v_got jsonb := '{}';
  v_r jsonb; v_r2 jsonb;
  v_rep record;
  v_ok text := '22023 O envio de e-mail deste workspace ainda está em liberação pela Wolf.';
  v_gate text := '22023 O envio de e-mails está desligado no momento.';
  -- auditoria 15/11 (20270172120000): o envio de teste segue a regra da campanha e liberar e revogar ficam sem grant
  -- para service_role; o teste vale antes e depois dela
  v_audit boolean := exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                             where n.nspname = 'manywolf' and p.proname = 'email_send_allowed'
                               and p.prosrc like '%auditoria 15/11%');
  v_local timestamp := (now() at time zone 'America/Recife') + interval '2 hours';
begin
  if to_regclass('manywolf.email_send_releases') is null then
    raise exception 'PENDENTE: liberação do e-mail por workspace ainda não aplicada (antes da 20270136120000)';
  end if;

  -- 1) open não existe mais. B23c (12/11): a trava no ar pode estar released (a Wolf foi ligada em 12/11); o teste
  --    fecha a trava aqui, dentro da própria transação (o raise final desfaz), e não confere mais o valor do banco
  perform manywolf.email_send_gate_set('closed');
  begin perform manywolf.email_send_gate_set('open');
  exception when others then v_e := v_e || jsonb_build_object('set_open', sqlstate || ' ' || sqlerrm); end;
  begin update manywolf.email_send_gate g set mode = 'open' where g.id;
  exception when others then v_e := v_e || jsonb_build_object('check_open', sqlstate); end;
  if v_e is distinct from jsonb_build_object('set_open', '22023 email_send_gate_set: modo inválido',
       'check_open', '23514') then
    raise exception 'FALHOU 1: open %', v_e;
  end if;

  -- montagem: w1 (cliente; o usuário é admin), w2 (de fora), wp (prova), w3 e w4 (reputação), w5 (domínio pendente)
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário com e-mail em auth.users para o teste'; end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms from manywolf.consent_terms t
  where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values ('mw-prova-email-' || v_tag) returning id into v_wp;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.workspaces (name) values (v_tag || '_w5') returning id into v_w5;
  insert into manywolf.memberships (workspace_id, user_id, role)
  values (v_w1, v_u, 'admin'), (v_w3, v_u, 'admin'), (v_w5, v_u, 'admin');
  -- w2 tem membro, mas não o usuário do teste (o estado de w2 tem de recusar mesmo assim)
  insert into manywolf.memberships (workspace_id, user_id, role)
  select v_w2, u.id, 'admin' from auth.users u where u.id <> v_u order by u.created_at limit 1;
  if not exists (select 1 from manywolf.memberships m where m.workspace_id = v_w2) then
    raise exception 'FALHOU: o teste precisa de 2 usuários em auth.users';
  end if;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w3, 'c-' || v_tag || '.com.br', v_tag || '-rs3', 'verified', now()) returning id into v_d3;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w4, 'd-' || v_tag || '.com.br', v_tag || '-rs4', 'verified', now()) returning id into v_d4;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w5, 'e-' || v_tag || '.com.br', v_tag || '-rs5', 'pending');
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address)
  values (v_w1, 'Loja', 'Rua 1, 10'), (v_w3, 'Loja', 'Rua 3, 30'), (v_w4, 'Loja', 'Rua 4, 40'), (v_w5, 'Loja', 'Rua 5, 50');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'B23', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_t1;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w3, 'B23', 'html', '<p>c</p>', '<p>c</p>', 'c', v_u, v_u) returning id into v_t3;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w4, 'B23', 'html', '<p>d</p>', '<p>d</p>', 'd', v_u, v_u) returning id into v_t4;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w5, 'B23', 'html', '<p>e</p>', '<p>e</p>', 'e', v_u, v_u) returning id into v_t5;
  -- 3 contatos com consentimento em w1 (um por campanha de claim)
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w1, v_u, 'b23.csv', repeat('a', 64), 100, 3, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_u, now(), 'v1', v_terms, 3) returning id into v_imp;
  with c as (
    insert into manywolf.contacts (workspace_id, name, email)
    select v_w1, 'C' || g, 'b23c' || g || '@x.com' from generate_series(1, 3) g returning id, email)
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_w1, c.id, v_imp, 'Formulário do site', v_u, now(), 'v1', v_terms, c.email from c;

  -- 2) a regra única
  v_got := jsonb_build_object('closed', manywolf.email_send_allowed(v_w1, false) || '/'
    || manywolf.email_send_allowed(v_w1, true));
  perform manywolf.email_send_gate_set('test');
  v_got := v_got || jsonb_build_object('test', manywolf.email_send_allowed(v_w1, false) || '/'
    || manywolf.email_send_allowed(v_wp, false) || '/' || manywolf.email_send_allowed(v_w1, true));
  perform manywolf.email_send_gate_set('released');
  v_got := v_got || jsonb_build_object('released_sem', manywolf.email_send_allowed(v_w1, false) || '/'
    || manywolf.email_send_allowed(v_wp, false) || '/' || manywolf.email_send_allowed(v_w1, true));
  if v_got is distinct from jsonb_build_object('closed', 'gate_closed/gate_closed',
       'test', case when v_audit then 'gate_test_refused/ok/gate_test_refused' else 'gate_test_refused/ok/ok' end,
       'released_sem', case when v_audit then 'not_released/not_released/not_released'
                            else 'not_released/not_released/ok' end) then
    raise exception 'FALHOU 2: regra %', v_got;
  end if;

  -- 3) liberar e revogar
  v_e := '{}';
  begin perform manywolf.email_send_release(v_w2, null);
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_release(gen_random_uuid(), v_u);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_release(v_w1, gen_random_uuid());
  exception when others then v_e := v_e || jsonb_build_object('usuario', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_release(v_w1, v_u, 0);
  exception when others then v_e := v_e || jsonb_build_object('teto_0', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_release(v_w1, v_u, 50001);
  exception when others then v_e := v_e || jsonb_build_object('teto_alto', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_release(v_w1, v_u, 100, 'linha' || chr(10) || 'quebrada');
  exception when others then v_e := v_e || jsonb_build_object('nota', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_revoke(v_w1, v_u);
  exception when others then v_e := v_e || jsonb_build_object('revoga_sem', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object(
       'nulo', '22023 Usuário de quem libera inválido.',
       'fora', 'P0002 Workspace não encontrado.',
       'usuario', '22023 Usuário de quem libera inválido.',
       'teto_0', '22023 O teto inicial vai de 1 a 50.000.',
       'teto_alto', '22023 O teto inicial vai de 1 a 50.000.',
       'nota', '22023 Nota inválida.',
       'revoga_sem', 'P0002 Workspace sem liberação ativa.')
     or exists (select 1 from manywolf.email_send_releases r where r.workspace_id = v_w1) then
    raise exception 'FALHOU 3: recusas %', v_e;
  end if;
  v_r := manywolf.email_send_release(v_w1, v_u);
  v_got := jsonb_build_object('padrao', v_r ->> 'initial_cap',
    'cota', (select q.daily_cap || '/' || (q.cap_day = (now() at time zone 'America/Recife')::date)
             from manywolf.email_send_quota q where q.workspace_id = v_w1),
    'quem', (select r.released_by = v_u and r.released_at is not null and r.revoked_at is null
             from manywolf.email_send_releases r where r.workspace_id = v_w1),
    'allowed', manywolf.email_send_allowed(v_w1, false));
  v_r := manywolf.email_send_release(v_w1, v_u, 300, '  Wolf  ');
  v_got := v_got || jsonb_build_object('teto_300', (select q.cap from manywolf.email_daily_quota(v_w1) q),
    'nota', (select r.note from manywolf.email_send_releases r where r.workspace_id = v_w1));
  v_e := '{}';
  begin perform manywolf.email_send_revoke(v_w1, null);
  exception when others then v_e := v_e || jsonb_build_object('revoga_nulo', sqlstate || ' ' || sqlerrm); end;
  v_r := manywolf.email_send_revoke(v_w1, v_u);
  v_got := v_got || jsonb_build_object('revogado', manywolf.email_send_allowed(v_w1, false),
    'revogado_por', (select r.revoked_by = v_u and r.revoked_at is not null
                     from manywolf.email_send_releases r where r.workspace_id = v_w1));
  begin perform manywolf.email_send_revoke(v_w1, v_u);
  exception when others then v_e := v_e || jsonb_build_object('revoga_2', sqlstate || ' ' || sqlerrm); end;
  if v_got is distinct from jsonb_build_object('padrao', '100', 'cota', '100/true', 'quem', true, 'allowed', 'ok',
       'teto_300', 300, 'nota', 'Wolf', 'revogado', 'not_released', 'revogado_por', true)
     or v_e is distinct from jsonb_build_object('revoga_nulo', '22023 Usuário de quem revoga inválido.',
       'revoga_2', 'P0002 Workspace sem liberação ativa.') then
    raise exception 'FALHOU 3: liberar e revogar % %', v_got, v_e;
  end if;
  -- a dobra continua a de hoje: ontem com entrega e sem devolução, o teto dobra no 1º uso do dia
  update manywolf.email_send_quota q set cap_day = cap_day - 1 where q.workspace_id = v_w1;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_w1, 'Ontem', v_t1, 'Assunto', 'sending', now() - interval '1 day', now() - interval '1 day')
  returning id into v_cd;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, claimed_at, sent_at, delivered_at)
  select v_cd, v_w1, c.id, c.email, 'sent', 1, row_number() over (order by c.id) - 1, md5(c.id::text) || md5(v_tag),
    now() - interval '1 day', now() - interval '1 day', now() - interval '1 day'
  from manywolf.contacts c where c.workspace_id = v_w1;
  if (select q.cap from manywolf.email_daily_quota(v_w1) q) <> 600 then
    raise exception 'FALHOU 3: a dobra não seguiu a de hoje';
  end if;
  delete from manywolf.email_campaigns c where c.id = v_cd;

  -- 4) claim (w1 revogado, trava released)
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w1, 'Claim', v_t1, 'Assunto', 'scheduled', now() - interval '1 minute') returning id into v_c1;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c1, v_w1, v_t1, '<p>a</p>', 'a', '{}', 'Assunto', 'Loja', 'contato', 'Rua 1, 10', v_d1);
  v_r := manywolf.email_campaign_start(v_c1);
  perform manywolf.email_send_gate_set('closed');
  v_got := jsonb_build_object('closed', manywolf.email_campaign_claim_batch(v_c1));
  perform manywolf.email_send_gate_set('test');
  v_got := v_got || jsonb_build_object('test', manywolf.email_campaign_claim_batch(v_c1),
    'status_test', (select c.status from manywolf.email_campaigns c where c.id = v_c1));
  perform manywolf.email_send_gate_set('released');
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  v_got := v_got || jsonb_build_object('sem_liberacao', v_r,
    'pausa', (select c.status || ':' || c.pause_reason from manywolf.email_campaigns c where c.id = v_c1),
    'aviso', (select count(*) from manywolf.notifications n where n.workspace_id = v_w1
              and n.kind = 'email_campaign_paused_not_released'));
  perform manywolf.email_send_release(v_w1, v_u);
  update manywolf.email_campaigns c set status = 'sending', pause_reason = null, paused_at = null where c.id = v_c1;
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  v_got := v_got || jsonb_build_object('liberado', v_r ->> 'status');
  perform manywolf.email_send_revoke(v_w1, v_u);
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  v_got := v_got || jsonb_build_object('revogado_no_meio', v_r,
    'pausa_2', (select c.status || ':' || c.pause_reason from manywolf.email_campaigns c where c.id = v_c1));
  if v_got is distinct from jsonb_build_object(
       'closed', '{"status": "gate_closed"}'::jsonb,
       'test', '{"status": "gate_test_refused"}'::jsonb, 'status_test', 'sending',
       'sem_liberacao', '{"status": "paused", "reason": "not_released"}'::jsonb, 'pausa', 'paused:not_released',
       'aviso', 1, 'liberado', 'claimed',
       'revogado_no_meio', '{"status": "paused", "reason": "not_released"}'::jsonb, 'pausa_2', 'paused:not_released') then
    raise exception 'FALHOU 4: claim %', v_got;
  end if;

  -- 5) reputação do dia (released): w3 com 50 enviados hoje (2 devoluções = 4%, não pausa; 3 = 6%, pausa; 50 é o
  --    volume mínimo da B23c, então vale antes e depois dela); w4 com
  --    1.000 enviados (1 reclamação = 0,1%, não pausa; com 999, pausa)
  perform manywolf.email_send_release(v_w3, v_u);
  perform manywolf.email_send_release(v_w4, v_u);
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_w3, 'Rep', v_t3, 'Assunto', 'sending', now(), now()) returning id into v_c3;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c3, v_w3, v_t3, '<p>c</p>', 'c', '{}', 'Assunto', 'Loja', 'contato', 'Rua 3, 30', v_d3);
  with c as (insert into manywolf.contacts (workspace_id, name, email)
             select v_w3, 'R' || g, 'b23r' || g || '@x.com' from generate_series(1, 50) g returning id, email)
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, claimed_at, sent_at)
  select v_c3, v_w3, c.id, c.email, 'sent', 1, row_number() over (order by c.id) - 1, md5(c.id::text) || md5(v_tag),
    now(), now() from c;
  update manywolf.email_campaign_recipients r set status = 'bounced'
  where r.id in (select x.id from manywolf.email_campaign_recipients x where x.campaign_id = v_c3 order by x.id limit 2);
  v_r := manywolf.email_campaign_claim_batch(v_c3);
  v_got := jsonb_build_object('bounce_4', v_r ->> 'status',
    'bounce_4_status', (select c.status from manywolf.email_campaigns c where c.id = v_c3));
  update manywolf.email_campaigns c set status = 'sending', pause_reason = null, paused_at = null, finished_at = null
  where c.id = v_c3;
  update manywolf.email_campaign_recipients r set status = 'bounced'
  where r.id = (select x.id from manywolf.email_campaign_recipients x where x.campaign_id = v_c3 and x.status = 'sent'
                order by x.id limit 1);
  v_r := manywolf.email_campaign_claim_batch(v_c3);
  v_got := v_got || jsonb_build_object('bounce_8', v_r,
    'pausa_3', (select c.status || ':' || c.pause_reason from manywolf.email_campaigns c where c.id = v_c3),
    'rep_3', (select r.reputation_reason || ':' || (r.reputation_paused_at is not null)
              from manywolf.email_send_releases r where r.workspace_id = v_w3),
    'aviso_3', (select count(*) from manywolf.notifications n where n.workspace_id = v_w3
                and n.kind = 'email_campaign_paused_reputation'),
    'allowed_3', manywolf.email_send_allowed(v_w3, false));
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_w4, 'Rep', v_t4, 'Assunto', 'sending', now(), now()) returning id into v_c4;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c4, v_w4, v_t4, '<p>d</p>', 'd', '{}', 'Assunto', 'Loja', 'contato', 'Rua 4, 40', v_d4);
  with c as (insert into manywolf.contacts (workspace_id, name, email)
             select v_w4, 'Q' || g, 'b23q' || g || '@x.com' from generate_series(1, 1000) g returning id, email)
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, claimed_at, sent_at)
  select v_c4, v_w4, c.id, c.email, 'sent', 1, row_number() over (order by c.id) - 1, md5(c.id::text) || md5(v_tag),
    now(), now() from c;
  update manywolf.email_campaign_recipients r set status = 'complained'
  where r.id = (select x.id from manywolf.email_campaign_recipients x where x.campaign_id = v_c4 order by x.id limit 1);
  -- 0,1%: não pausa pela reputação (a pausa que vem é a do teto: 1.000 já saíram e o teto é 100)
  v_got := v_got || jsonb_build_object('complaint_01', manywolf.email_campaign_claim_batch(v_c4));
  update manywolf.email_campaigns c set status = 'sending', pause_reason = null, paused_at = null where c.id = v_c4;
  delete from manywolf.email_campaign_recipients r
  where r.id = (select x.id from manywolf.email_campaign_recipients x where x.campaign_id = v_c4 and x.status = 'sent'
                order by x.id limit 1);
  v_r := manywolf.email_campaign_claim_batch(v_c4);
  v_got := v_got || jsonb_build_object('complaint_acima', v_r,
    'rep_4', (select r.reputation_reason from manywolf.email_send_releases r where r.workspace_id = v_w4));
  -- só volta pela Wolf: liberar de novo limpa a pausa por reputação
  perform manywolf.email_send_release(v_w3, v_u);
  v_got := v_got || jsonb_build_object('de_novo_3', manywolf.email_send_allowed(v_w3, false),
    'rep_limpa', (select r.reputation_paused_at is null and r.reputation_reason is null
                  from manywolf.email_send_releases r where r.workspace_id = v_w3));
  if v_got is distinct from jsonb_build_object('bounce_4', 'empty', 'bounce_4_status', 'sending',
       'bounce_8', '{"status": "paused", "reason": "reputation"}'::jsonb, 'pausa_3', 'paused:reputation',
       'rep_3', 'bounce:true', 'aviso_3', 1, 'allowed_3', 'reputation',
       'complaint_01', '{"status": "paused", "reason": "quota", "daily_cap": 100}'::jsonb,
       'complaint_acima', '{"status": "paused", "reason": "reputation"}'::jsonb, 'rep_4', 'complaint',
       'de_novo_3', 'ok', 'rep_limpa', true) then
    raise exception 'FALHOU 5: reputação %', v_got;
  end if;

  -- 6) agendamento (como admin de w1; w1 revogado)
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Agenda A', v_t1, 'A')
  returning id into v_ca;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Agenda B', v_t1, 'B')
  returning id into v_cb;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Agenda C', v_t1, 'C')
  returning id into v_cd2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  v_e := '{}';
  perform manywolf.email_send_gate_set('closed');
  set local role authenticated;
  v_r := manywolf.email_campaign_schedule(v_ca, 1, v_local, 'America/Recife');
  reset role;
  perform manywolf.email_send_gate_set('released');
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_cb, 1, v_local, 'America/Recife');
  exception when others then v_e := v_e || jsonb_build_object('sem_liberacao', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform manywolf.email_send_release(v_w1, v_u);
  set local role authenticated;
  v_r2 := manywolf.email_campaign_schedule(v_cd2, 1, v_local, 'America/Recife');
  reset role;
  if v_r ->> 'revision' <> '2' or v_r2 ->> 'revision' <> '2'
     or v_e is distinct from jsonb_build_object('sem_liberacao', v_ok)
     or (select c.status from manywolf.email_campaigns c where c.id = v_cb) <> 'draft' then
    raise exception 'FALHOU 6: agendamento % % %', v_r, v_r2, v_e;
  end if;

  -- 7) envio de teste: test fora da prova e released sem liberação passam com o domínio verificado; closed recusa;
  --    domínio pendente recusa
  perform manywolf.email_send_revoke(v_w1, v_u);
  v_e := '{}';
  perform manywolf.email_send_gate_set('closed');
  begin perform manywolf.email_test_template_prepare(v_u, v_t1);
  exception when others then v_e := v_e || jsonb_build_object('closed', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, v_cb, array[v_u]);
  exception when others then v_e := v_e || jsonb_build_object('closed_campanha', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_gate_set('test');
  begin v_got := jsonb_build_object('test', manywolf.email_test_template_prepare(v_u, v_t1) ? 'test_id');
  exception when others then v_got := jsonb_build_object('test', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_t5);
  exception when others then v_e := v_e || jsonb_build_object('pendente', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_gate_set('released');
  begin v_got := v_got || jsonb_build_object('released', manywolf.email_test_template_prepare(v_u, v_t1) ? 'test_id');
  exception when others then v_got := v_got || jsonb_build_object('released', sqlstate || ' ' || sqlerrm); end;
  begin v_got := v_got || jsonb_build_object('released_campanha',
                  manywolf.email_campaign_test_prepare(v_u, v_cb, array[v_u]) ? 'test_id');
  exception when others then v_got := v_got || jsonb_build_object('released_campanha', sqlstate || ' ' || sqlerrm); end;
  v_got := v_got || jsonb_build_object('allowed', manywolf.email_send_allowed(v_w1, false));
  if v_got is distinct from (case when v_audit then jsonb_build_object('test', v_gate, 'released', v_ok,
                               'released_campanha', v_ok, 'allowed', 'not_released')
       else '{"test": true, "released": true, "released_campanha": true, "allowed": "not_released"}'::jsonb end)
     or v_e is distinct from jsonb_build_object('closed', v_gate, 'closed_campanha', v_gate,
       'pendente', case when v_audit then v_gate else '22023 O domínio de envio precisa estar verificado.' end) then
    raise exception 'FALHOU 7: envio de teste % %', v_got, v_e;
  end if;
  -- auditoria 15/11: liberado passa; com a pausa por reputação, recusa com o motivo; revogado de novo para o passo 8
  if v_audit then
    perform manywolf.email_send_release(v_w1, v_u);
    v_got := jsonb_build_object('liberado', manywolf.email_test_template_prepare(v_u, v_t1) ? 'test_id');
    update manywolf.email_send_releases r set reputation_paused_at = now(), reputation_reason = 'bounce'
    where r.workspace_id = v_w1;
    begin perform manywolf.email_test_template_prepare(v_u, v_t1);
    exception when others then v_got := v_got || jsonb_build_object('reputacao', sqlstate || ' ' || sqlerrm); end;
    perform manywolf.email_send_revoke(v_w1, v_u);
    if v_got is distinct from jsonb_build_object('liberado', true, 'reputacao',
         '22023 O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.') then
      raise exception 'FALHOU 7: teste liberado e pausado %', v_got;
    end if;
  end if;

  -- 8) estado para o front (w1 revogado; w3 liberado de novo; w2 de fora)
  v_e := '{}';
  perform manywolf.email_send_gate_set('closed');
  set local role authenticated;
  begin perform manywolf.email_send_status(v_w2);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_send_status(null);
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate || ' ' || sqlerrm); end;
  v_got := jsonb_build_object('freio', manywolf.email_send_status(v_w1));
  reset role;
  perform manywolf.email_send_gate_set('released');
  set local role authenticated;
  v_got := v_got || jsonb_build_object('em_liberacao', manywolf.email_send_status(v_w1),
    'liberado', manywolf.email_send_status(v_w3));
  reset role;
  update manywolf.email_send_releases r set reputation_paused_at = now(), reputation_reason = 'bounce'
  where r.workspace_id = v_w3;
  set local role authenticated;
  v_got := v_got || jsonb_build_object('reputacao', manywolf.email_send_status(v_w3));
  reset role;
  if v_e is distinct from jsonb_build_object('fora', 'P0002 Workspace não encontrado.',
       'nulo', 'P0002 Workspace não encontrado.')
     or v_got is distinct from jsonb_build_object(
       'freio', '{"liberado": false, "teto_hoje": null, "usado_hoje": null, "motivo": "freio"}'::jsonb,
       'em_liberacao', '{"liberado": false, "teto_hoje": null, "usado_hoje": null, "motivo": "em_liberacao"}'::jsonb,
       'liberado', '{"liberado": true, "teto_hoje": 100, "usado_hoje": 50, "motivo": null}'::jsonb,
       'reputacao', '{"liberado": false, "teto_hoje": 100, "usado_hoje": 50, "motivo": "reputacao"}'::jsonb) then
    raise exception 'FALHOU 8: estado % %', v_got, v_e;
  end if;

  -- 9) privilégios, versões e atributos
  if has_function_privilege('service_role', 'manywolf.email_send_release(uuid, uuid, integer, text)', 'execute')
       is distinct from not v_audit
     or has_function_privilege('service_role', 'manywolf.email_send_revoke(uuid, uuid)', 'execute') is distinct from not v_audit
     or has_function_privilege('authenticated', 'manywolf.email_send_release(uuid, uuid, integer, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_send_release(uuid, uuid, integer, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_send_revoke(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_send_status(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_send_status(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_send_status(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_send_allowed(uuid, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_send_allowed(uuid, boolean)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_reputation_trip(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_reputation_trip(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_send_gate_set(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_send_gate_set(text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_campaign_claim_batch(uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.email_send_releases', 'select')
     or has_table_privilege('service_role', 'manywolf.email_send_releases', 'select')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('email_send_allowed', 'email_reputation_trip',
           'email_send_release', 'email_send_revoke', 'email_send_status', 'email_send_gate_set',
           'email_campaign_claim_batch', 'email_campaign_test_prepare', 'email_test_template_prepare',
           'email_campaign_schedule')) <> 10
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_send_release', 'email_send_revoke',
                  'email_send_status', 'email_send_gate_set', 'email_campaign_claim_batch',
                  'email_campaign_test_prepare', 'email_test_template_prepare', 'email_campaign_schedule')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_send_allowed', 'email_reputation_trip')
                  and (p.prosecdef or p.proconfig is distinct from array['search_path=""'])) then
    raise exception 'FALHOU 9: privilégios, versões ou atributos';
  end if;

  raise exception 'OK: B23: a trava continua closed e o open não existe mais; regra única (closed para tudo; test só a campanha da prova e o teste de qualquer um; released só o liberado, não revogado e sem pausa por reputação); liberar com teto inicial 100 (ou o dado) como o teto de hoje e a dobra de hoje, revogar; claim pausa not_released e avisa, liberado pega o lote, revogado no meio pausa; reputação do dia acima de 4%% de devolução ou 0,1%% de reclamação pausa com reputation e só volta com nova liberação; agendamento sem liberação recusado no released; envio de teste com domínio verificado sem liberação; estado para o front; privilégios, versões e atributos (rollback proposital)';
end
$$;
