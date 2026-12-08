-- E-mail: correções da auditoria de 15/11 (20270172120000). Antes dela: PENDENTE. Depois:
-- 1) item 8: o envio de teste segue a regra da campanha (released: liberado e sem pausa; test: só a prova); o
--    prepare do modelo recusa com o motivo;
-- 2) item 9: reputação nas últimas 24 h (23 h atrás conta; 25 h atrás não) e reavaliada na devolução definitiva e na
--    reclamação (email_event_apply);
-- 3) item 3: tirar contatos sobe a revisão e devolve a nova; o agendamento com a revisão de antes leva PT409;
-- 4) item 5: abertos e cliques só de entregues; cliques por link só dos entregues; %40 vira @ e a resposta pública
--    oculta; o link novo desliga o anterior (o desligado não abre);
-- 5) item 7: liberar e revogar sem execute para service_role, authenticated e anon;
-- 6) item 13: 3 recusas seguidas de lotes de 1 pausam a campanha (rejected, aviso) e os 3 voltam para a fila sem
--    motivo; com um enviado no meio, não pausa; a limpeza das variáveis leva os skipped_* e o lote split;
-- 7) versões e atributos.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_terms text; v_imp uuid;
  v_w uuid; v_wp uuid; v_wr uuid; v_wo uuid; v_wb uuid; v_wc uuid;
  v_d uuid; v_t uuid; v_tp uuid; v_c uuid; v_c2 uuid; v_cs uuid; v_cdraft uuid;
  v_r jsonb; v_r2 jsonb; v_got jsonb := '{}'; v_e jsonb := '{}'; v_n int; v_rev int; v_rec uuid[]; v_ids uuid[];
  v_sha text := repeat('a', 64);
  v_i int;
begin
  if not exists (select 1 from pg_catalog.pg_indexes i where i.schemaname = 'manywolf'
                 and i.indexname = 'wa_results_links_email_one_live_idx') then
    raise exception 'PENDENTE: correções da auditoria do e-mail de 15/11 ainda não aplicadas (antes da 20270172120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário com e-mail em auth.users para o teste'; end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms from manywolf.consent_terms t
  where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values ('mw-prova-email-' || v_tag) returning id into v_wp;
  insert into manywolf.workspaces (name) values (v_tag || '_wr') returning id into v_wr;
  insert into manywolf.workspaces (name) values (v_tag || '_wo') returning id into v_wo;
  insert into manywolf.workspaces (name) values (v_tag || '_wb') returning id into v_wb;
  insert into manywolf.workspaces (name) values (v_tag || '_wc') returning id into v_wc;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w, 'a-' || v_tag || '.com.br', v_tag || '-rs', 'verified', now()) returning id into v_d;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values (v_w, 'Loja', 'Rua 1, 10');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w, 'Aud', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_t;

  -- 1) item 8
  perform manywolf.email_send_gate_set('test');
  v_got := jsonb_build_object('test_fora', manywolf.email_send_allowed(v_w, true),
    'test_prova', manywolf.email_send_allowed(v_wp, true));
  perform manywolf.email_send_gate_set('released');
  v_got := v_got || jsonb_build_object('sem_liberacao', manywolf.email_send_allowed(v_w, true));
  begin perform manywolf.email_test_template_prepare(v_u, v_t);
  exception when others then v_got := v_got || jsonb_build_object('prepare', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_release(v_w, v_u);
  v_got := v_got || jsonb_build_object('liberado', manywolf.email_send_allowed(v_w, true),
    'prepare_liberado', manywolf.email_test_template_prepare(v_u, v_t) ? 'test_id');
  update manywolf.email_send_releases r set reputation_paused_at = now(), reputation_reason = 'bounce'
  where r.workspace_id = v_w;
  v_got := v_got || jsonb_build_object('pausado', manywolf.email_send_allowed(v_w, true));
  update manywolf.email_send_releases r set reputation_paused_at = null, reputation_reason = null
  where r.workspace_id = v_w;
  if v_got is distinct from jsonb_build_object('test_fora', 'gate_test_refused', 'test_prova', 'ok',
       'sem_liberacao', 'not_released',
       'prepare', '22023 O envio de e-mail deste workspace ainda está em liberação pela Wolf.',
       'liberado', 'ok', 'prepare_liberado', true, 'pausado', 'reputation') then
    raise exception 'FALHOU 1: teste %', v_got;
  end if;

  -- 2) item 9: wr com 50 enviados há 23 h (3 devolvidos: 6%); wo com 50 há 25 h (10 devolvidos); wb com 50 em 24 h (2
  -- devolvidos: 4%, no limite) e 1 devolução definitiva chegando; wc com 50 e 1 reclamação chegando
  perform manywolf.email_send_release(x, v_u) from unnest(array[v_wr, v_wo, v_wb, v_wc]) x;
  create function pg_temp.mw_fill(p_w uuid, p_u uuid, p_tag text, p_ago interval, p_bounced int) returns uuid[]
  language plpgsql as $f$
  declare v_c uuid; v_t uuid; v_ids uuid[];
  begin
    insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
    values (p_w, 'r', 'html', '<p>r</p>', '<p>r</p>', 'r', p_u, p_u) returning id into v_t;
    insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
    values (p_w, 'Rep', v_t, 'Oi', 'sending', now() - p_ago, now() - p_ago) returning id into v_c;
    with c as (
      insert into manywolf.contacts (workspace_id, name, email)
      select p_w, 'R' || g, 'r' || g || '-' || p_tag || '@x.com' from generate_series(1, 50) g returning id, email)
    insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
      position, unsubscribe_token_hash, claimed_at, sent_at)
    select v_c, p_w, c.id, c.email, case when row_number() over (order by c.email) <= p_bounced then 'bounced' else 'sent' end,
      1, row_number() over (order by c.email) - 1, md5(c.id::text) || md5(p_tag), now() - p_ago, now() - p_ago
    from c;
    select array_agg(r.id order by r.email desc) into v_ids from manywolf.email_campaign_recipients r
    where r.campaign_id = v_c and r.status = 'sent';
    return v_ids;
  end
  $f$;
  perform pg_temp.mw_fill(v_wr, v_u, v_tag || 'r', interval '23 hours', 3);
  perform pg_temp.mw_fill(v_wo, v_u, v_tag || 'o', interval '25 hours', 10);
  v_rec := pg_temp.mw_fill(v_wb, v_u, v_tag || 'b', interval '1 hour', 2);
  v_got := jsonb_build_object('23h', manywolf.email_reputation_trip(v_wr), '25h', manywolf.email_reputation_trip(v_wo),
    'no_limite', manywolf.email_reputation_trip(v_wb));
  perform manywolf.email_event_apply(v_rec[1], v_tag || '-b1', 'bounced', now(), 'Permanent', null);
  v_rec := pg_temp.mw_fill(v_wc, v_u, v_tag || 'c', interval '1 hour', 0);
  perform manywolf.email_event_apply(v_rec[1], v_tag || '-c1', 'complained', now(), null, null);
  v_got := v_got || jsonb_build_object(
    'evento_bounce', (select r.reputation_reason from manywolf.email_send_releases r where r.workspace_id = v_wb),
    'evento_spam', (select r.reputation_reason from manywolf.email_send_releases r where r.workspace_id = v_wc),
    'velho', (select r.reputation_paused_at is null from manywolf.email_send_releases r where r.workspace_id = v_wo));
  if v_got is distinct from jsonb_build_object('23h', 'bounce', '25h', null, 'no_limite', null,
       'evento_bounce', 'bounce', 'evento_spam', 'complaint', 'velho', true) then
    raise exception 'FALHOU 2: reputação %', v_got;
  end if;

  -- montagem dos contatos de w (4 com consentimento) para os itens 3 e 13
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w, v_u, 'aud.csv', repeat('a', 64), 100, 4, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_u, now(), 'v1', v_terms, 4) returning id into v_imp;
  with c as (
    insert into manywolf.contacts (workspace_id, name, email)
    select v_w, 'C' || g, 'c' || g || '@x.com' from generate_series(1, 4) g returning id, email)
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_w, c.id, v_imp, 'Formulário do site', v_u, now(), 'v1', v_terms, c.email from c;
  select array_agg(c.id order by c.email) into v_ids from manywolf.contacts c where c.workspace_id = v_w;

  -- 3) item 3
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status)
  values (v_w, 'Rascunho', v_t, 'Oi', 'draft') returning id into v_cdraft;
  select c.revision into v_rev from manywolf.email_campaigns c where c.id = v_cdraft;
  set local role authenticated;
  v_r := manywolf.email_campaign_exclusions_set(v_cdraft, v_rev, array[v_ids[1]]);
  begin perform manywolf.email_campaign_schedule(v_cdraft, v_rev, (now() + interval '1 day')::timestamp, 'UTC');
  exception when others then v_e := v_e || jsonb_build_object('velha', sqlstate); end;
  reset role;
  if v_r is distinct from jsonb_build_object('excluidos', 1, 'revision', v_rev + 1)
     or v_e is distinct from '{"velha": "PT409"}'::jsonb
     or (select c.revision from manywolf.email_campaigns c where c.id = v_cdraft) <> v_rev + 1 then
    raise exception 'FALHOU 3: revisão % %', v_r, v_e;
  end if;

  -- 4) item 5: r1 entregue, aberto e clicou (link com %40); r2 sem entrega, aberto e clicou
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_w, 'Painel', v_t, 'Oi', 'sending', now() - interval '1 hour', now() - interval '1 hour')
  returning id into v_cs;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, claimed_at, sent_at, delivered_at, opened_at, clicked_at)
  select v_cs, v_w, c.id, c.email, 'sent', 1, n - 1, md5(c.id::text) || md5(v_tag || 's'), now(), now(),
    case when n = 1 then now() end, now(), now()
  from (select c.*, row_number() over (order by c.email) as n from manywolf.contacts c
        where c.id in (v_ids[1], v_ids[2])) c;
  select array_agg(r.id order by r.email) into v_rec from manywolf.email_campaign_recipients r where r.campaign_id = v_cs;
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, link_url)
  values (v_w, v_cs, v_rec[1], 'clicked', now(), v_tag || '-k1', 'https://loja.com/u/ana%40isca.com'),
         (v_w, v_cs, v_rec[2], 'clicked', now(), v_tag || '-k2', 'https://sem-entrega.com/x');
  v_r := manywolf.email_campaign_stats(v_cs);
  set local role authenticated;
  v_r2 := manywolf.email_campaign_link_create(v_cs, 7);
  v_got := jsonb_build_object('segundo', manywolf.email_campaign_link_create(v_cs, 7));
  reset role;
  if v_r - array['enviados', 'entregues', 'taxa_entrega', 'descadastros', 'devolucoes', 'spam']
       is distinct from '{"abertos": 1, "taxa_abertura": 100.0, "cliques": 1, "taxa_clique": 100.0,
         "links": [{"link": "loja.com/u/ana@isca.com", "cliques": 1}]}'::jsonb
     or manywolf.wa_results_link_open(encode(sha256(convert_to(v_r2 ->> 'token', 'UTF8')), 'hex')) is not null
     or manywolf.wa_results_link_open(encode(sha256(convert_to(v_got -> 'segundo' ->> 'token', 'UTF8')), 'hex'))
          -> 'resultado' -> 'links' is distinct from '[{"link": "loja.com/u/[oculto]", "cliques": 1}]'::jsonb
     or (select count(*) from manywolf.wa_results_links l where l.email_campaign_id = v_cs and l.revoked_at is null) <> 1 then
    raise exception 'FALHOU 4: painel e link % %', v_r, v_got;
  end if;
  -- o índice: um 2º link vivo da mesma campanha não entra
  begin
    insert into manywolf.wa_results_links (workspace_id, kind, email_campaign_id, token_hash, expires_at)
    values (v_w, 'email', v_cs, repeat('f', 64), now() + interval '1 day');
    raise exception 'FALHOU 4: 2 links vivos da mesma campanha';
  exception when unique_violation then null;
  end;

  -- 5) item 7
  if has_function_privilege('service_role', 'manywolf.email_send_release(uuid, uuid, integer, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_send_revoke(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_send_release(uuid, uuid, integer, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_send_revoke(uuid, uuid)', 'execute') then
    raise exception 'FALHOU 5: privilégios de liberar e revogar';
  end if;

  -- 6) item 13: c (3 contatos) recusada sem apontados → um a um; os 3 lotes de 1 recusados → pausa
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w, 'Recusas', v_t, 'Oi', 'scheduled', now() - interval '1 minute') returning id into v_c;
  insert into manywolf.email_campaign_exclusions (campaign_id, workspace_id, contact_id) values (v_c, v_w, v_ids[4]);
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c, v_w, v_t, '<p>a</p>', 'a', '{}', 'Oi', 'Loja', 'contato', 'Rua 1, 10', v_d);
  perform manywolf.email_campaign_start(v_c);
  v_r := manywolf.email_campaign_claim_batch(v_c);
  perform manywolf.email_campaign_batch_rejected(v_c, 1, v_r ->> 'idempotency_key', v_sha, null);
  for v_i in 2 .. 4 loop
    v_r := manywolf.email_campaign_claim_batch(v_c);
    if (v_r ->> 'batch_no')::int is distinct from v_i then
      raise exception 'FALHOU 6: lote % %', v_i, v_r ->> 'status';
    end if;
    v_r2 := manywolf.email_campaign_batch_rejected(v_c, v_i, v_r ->> 'idempotency_key', v_sha, null);
  end loop;
  v_got := jsonb_build_object('r', v_r2,
    'campanha', (select c.status || ':' || c.pause_reason from manywolf.email_campaigns c where c.id = v_c),
    'fila', (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id = v_c and r.status = 'queued'
             and r.send_alone and r.error_code is null and r.batch_no is null),
    'lotes', (select string_agg(b.state, ',' order by b.batch_no) from manywolf.email_campaign_batches b
              where b.campaign_id = v_c),
    'aviso', (select count(*) from manywolf.notifications n where n.workspace_id = v_w
              and n.kind = 'email_campaign_paused_rejected'),
    'falhas', (select c.failed_count from manywolf.email_campaigns c where c.id = v_c));
  if v_got is distinct from jsonb_build_object(
       'r', '{"applied": true, "state": "split", "failed": 0, "requeued": 3, "paused": true}'::jsonb,
       'campanha', 'paused:rejected', 'fila', 3, 'lotes', 'split,split,split,split', 'aviso', 1, 'falhas', 0) then
    raise exception 'FALHOU 6: pausa %', v_got;
  end if;
  -- c2 (os 4): recusada, depois recusado, enviado, recusado, recusado: só 2 seguidos, não pausa
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w, 'Recusas 2', v_t, 'Oi', 'scheduled', now() - interval '1 minute') returning id into v_c2;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c2, v_w, v_t, '<p>a</p>', 'a', '{}', 'Oi', 'Loja', 'contato', 'Rua 1, 10', v_d);
  perform manywolf.email_campaign_start(v_c2);
  v_r := manywolf.email_campaign_claim_batch(v_c2);
  perform manywolf.email_campaign_batch_rejected(v_c2, 1, v_r ->> 'idempotency_key', v_sha, null);
  for v_i in 2 .. 5 loop
    v_r := manywolf.email_campaign_claim_batch(v_c2);
    if v_i = 3 then
      perform manywolf.email_campaign_batch_result(v_c2, v_i, v_r ->> 'idempotency_key', v_sha, 'sent',
        jsonb_build_array('re_' || v_tag || '_' || v_i), null);
    else
      v_r2 := manywolf.email_campaign_batch_rejected(v_c2, v_i, v_r ->> 'idempotency_key', v_sha, null);
    end if;
  end loop;
  if v_r2 is distinct from '{"applied": true, "state": "failed", "failed": 1, "requeued": 0}'::jsonb
     or (select c.status from manywolf.email_campaigns c where c.id = v_c2) <> 'sending' then
    raise exception 'FALHOU 6: pausou sem 3 seguidos %', v_r2;
  end if;
  -- limpeza: skipped com variáveis há 31 dias sai, há 29 fica; o failed do lote split velho sai
  update manywolf.email_campaign_recipients r set status = 'skipped_consent', batch_no = null, position = null,
    variables = '{"a": 1}', updated_at = now() - interval '31 days'
  where r.campaign_id = v_c and r.contact_id = v_ids[1];
  update manywolf.email_campaign_recipients r set status = 'skipped_suppressed', batch_no = null, position = null,
    variables = '{"a": 1}', updated_at = now() - interval '29 days'
  where r.campaign_id = v_c and r.contact_id = v_ids[2];
  update manywolf.email_campaign_batches b set updated_at = now() - interval '31 days'
  where b.campaign_id = v_c2 and b.batch_no = 1;
  update manywolf.email_campaign_recipients r set status = 'failed', batch_no = 1, position = 0, variables = '{"a": 1}'
  where r.campaign_id = v_c2 and r.contact_id = v_ids[4];
  perform manywolf.email_variables_cleanup();
  v_got := jsonb_build_object(
    's31', (select r.variables is null from manywolf.email_campaign_recipients r where r.campaign_id = v_c and r.contact_id = v_ids[1]),
    's29', (select r.variables is null from manywolf.email_campaign_recipients r where r.campaign_id = v_c and r.contact_id = v_ids[2]),
    'split', (select r.variables is null from manywolf.email_campaign_recipients r where r.campaign_id = v_c2 and r.contact_id = v_ids[4]));
  if v_got is distinct from '{"s31": true, "s29": false, "split": true}'::jsonb then
    raise exception 'FALHOU 6: limpeza %', v_got;
  end if;

  -- 7) versões e atributos
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_send_allowed', 'email_campaign_test_prepare',
    'email_test_template_prepare', 'email_reputation_trip', 'email_event_apply', 'email_campaign_exclusions_set',
    'delete_tag', 'email_campaign_stats', 'email_campaign_link_create', 'email_campaign_batch_rejected',
    'email_variables_cleanup') and p.proconfig = array['search_path=""'];
  if v_n <> 11 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'manywolf' and p.proname in ('email_send_allowed', 'email_campaign_test_prepare',
                     'email_test_template_prepare', 'email_reputation_trip', 'email_event_apply',
                     'email_campaign_exclusions_set', 'delete_tag', 'email_campaign_stats', 'email_campaign_link_create',
                     'email_campaign_batch_rejected', 'email_variables_cleanup')) <> 11
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_send_allowed', 'email_reputation_trip') and p.prosecdef) then
    raise exception 'FALHOU 7: versões ou atributos: %', v_n;
  end if;

  raise exception 'OK: auditoria do e-mail de 15/11: teste pela regra da campanha; reputação em 24 h e no evento; tirar contatos sobe a revisão; painel só de entregues, %%40 e 1 link vivo; liberar e revogar sem service_role; 3 recusas seguidas de lotes de 1 pausam; limpeza com skipped e split; versões (rollback proposital)';
end
$$;
