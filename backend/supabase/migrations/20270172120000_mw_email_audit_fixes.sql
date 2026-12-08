begin;

-- E-mail: correções da auditoria de 15/11 (revisor [C]; ok do tech lead e da dona). Banco:
-- (3) B31: email_campaign_exclusions_set sobe a revisão e devolve a nova (a tela velha leva o PT409); delete_tag trava
--     (for update) as campanhas que usam a tag antes de conferir e mexer nelas.
-- (5) B32: email_campaign_stats conta os cliques por link pelos destinatários da campanha (índice
--     email_events_recipient_idx), não pela email_events inteira; abertos e cliques só de quem foi entregue; o %40 do
--     link vira @ antes (a redact_contact da resposta pública acha o e-mail). email_campaign_link_create desliga o link
--     anterior da mesma campanha (como na B22) e o índice único email_campaign_id com revoked_at nulo garante 1 vivo.
-- (7) B23: email_send_release e email_send_revoke sem grant para service_role (o script da Wolf usa a Management API).
-- (8) B23: o envio de teste segue a regra da campanha: no released, workspace liberado e sem pausa por reputação; no
--     test, só o workspace de prova; os prepare do teste dizem o motivo.
-- (9) B23c: reputação nas últimas 24 h (mínimo de 50 enviados nelas) e reavaliada quando chega devolução definitiva
--     ou reclamação (email_event_apply).
-- (13) B30: 3 recusas seguidas de lotes de 1 pausam a campanha (pause_reason 'rejected', aviso), com os 3 de volta à
--     fila sem motivo (erro da campanha, não do destinatário); a limpeza das variáveis leva os lotes split e os
--     skipped_*.
-- As 11 funções: create or replace com o corpo de hoje (md5 com CRLF trocado por LF) e só os trechos "auditoria 15/11";
-- mesma assinatura, atributos e grants.

-- a) guarda: a correção já no banco recusa; as 11 funções numa versão, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_indexes i where i.schemaname = 'manywolf'
             and i.indexname = 'wa_results_links_email_one_live_idx') then
    raise exception 'A correção da auditoria do e-mail de 15/11 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('email_send_allowed', 'ad5bd07f828346d3097f5adecc3b2ee4'),
      ('email_campaign_test_prepare', '663b4cd0b1db94f3b25d38af11d8531c'),
      ('email_test_template_prepare', '3bd869a605b1ec074ac01cd27d3636ee'),
      ('email_reputation_trip', 'a3d8b6b649d9c3a73da7de90260e767f'),
      ('email_event_apply', '6385eaa5bf5300a67b122d2154ee73da'),
      ('email_campaign_exclusions_set', '0ed6cf5872bf6aee20f1856527955ef5'),
      ('delete_tag', 'acd0705856bd42649372590d902500dc'),
      ('email_campaign_stats', '38c2a33bbd11b146c3805c0e6c57627e'),
      ('email_campaign_link_create', 'f1008086411607635f641f3abab9db3b'),
      ('email_campaign_batch_rejected', '57ebb1bf5a5f2b9e4575cbf962c40981'),
      ('email_variables_cleanup', '766443359632f720c98245a6034a4644') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) item 13: a pausa por recusas seguidas
alter table manywolf.email_campaigns
  drop constraint email_campaigns_pause_check,
  add constraint email_campaigns_pause_check check (
    (status = 'paused') = (pause_reason is not null)
    and (pause_reason is null
         or pause_reason in ('manual', 'domain_unverified', 'quota', 'not_released', 'reputation', 'rejected')));

-- item 5: 1 link vivo por campanha de e-mail (os mais velhos que estiverem vivos são desligados antes)
update manywolf.wa_results_links l set revoked_at = now()
where l.kind = 'email' and l.revoked_at is null
  and exists (select 1 from manywolf.wa_results_links n
              where n.kind = 'email' and n.revoked_at is null and n.email_campaign_id = l.email_campaign_id
                and (n.created_at, n.id) > (l.created_at, l.id));
create unique index wa_results_links_email_one_live_idx on manywolf.wa_results_links (email_campaign_id)
  where kind = 'email' and revoked_at is null;


-- c) item 8: a regra do envio de teste igual à da campanha
CREATE OR REPLACE FUNCTION manywolf.email_send_allowed(p_workspace_id uuid, p_test boolean)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_gate text;
  v_rel manywolf.email_send_releases;
begin
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  if v_gate is null or v_gate = 'closed' then
    return 'gate_closed';
  end if;
  -- auditoria 15/11 (B23): o envio de teste (p_test) segue a mesma regra da campanha: no test, só o workspace de
  -- prova; no released, liberado e sem pausa por reputação
  if v_gate = 'test' then
    return case when exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id
                             and w.name like 'mw-prova-email-%') then 'ok' else 'gate_test_refused' end;
  end if;
  select * into v_rel from manywolf.email_send_releases r where r.workspace_id = p_workspace_id;
  if not found or v_rel.revoked_at is not null then
    return 'not_released';
  end if;
  if v_rel.reputation_paused_at is not null then
    return 'reputation';
  end if;
  return 'ok';
end
$function$;

-- d) item 8: o teste da campanha com o motivo da recusa
CREATE OR REPLACE FUNCTION manywolf.email_campaign_test_prepare(p_user_id uuid, p_campaign_id uuid, p_member_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_role text;
  v_gate text;
  v_allowed text;
  v_ws_name text;
  v_tpl manywolf.email_templates;
  v_snap manywolf.email_campaign_snapshots;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_html text;
  v_text text;
  v_subject text;
  v_preheader text;
  v_from_name text;
  v_from_local text;
  v_reply text;
  v_address text;
  v_reason text;
  v_name text;
  v_used int;
  v_id uuid;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id;
  if not found then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_row.workspace_id and m.user_id = p_user_id;
  if v_role is null then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;

  -- gate (B23): envio de teste com a trava diferente de closed, liberado ou não; no test, os membros em @resend.dev
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_row.workspace_id;
  -- auditoria 15/11 (B23): o teste exige o workspace liberado e sem pausa por reputação, em qualquer modo da trava
  v_allowed := manywolf.email_send_allowed(v_row.workspace_id, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- membros: de 1 a 5, distintos, todos do workspace e com e-mail de login
  if p_member_ids is null or cardinality(p_member_ids) not between 1 and 5
     or exists (select 1 from unnest(p_member_ids) x(id) where x.id is null)
     or (select count(distinct x.id) from unnest(p_member_ids) x(id)) <> cardinality(p_member_ids)
     or (select count(*) from manywolf.memberships m join auth.users u on u.id = m.user_id
         where m.workspace_id = v_row.workspace_id and m.user_id = any (p_member_ids)
           and u.email is not null and btrim(u.email) <> '') <> cardinality(p_member_ids) then
    raise exception 'Escolha de 1 a 5 membros do workspace.' using errcode = '22023';
  end if;
  if v_gate = 'test' and exists (select 1 from auth.users u
                                 where u.id = any (p_member_ids) and lower(btrim(u.email)) not like '%@resend.dev') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  if v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
    raise exception 'Esta campanha não aceita mais envio de teste.' using errcode = '22023';
  end if;
  if v_row.status = 'draft' then
    -- rascunho: o modelo e os campos atuais
    select * into v_tpl from manywolf.email_templates t
    where t.id = v_row.template_id and t.workspace_id = v_row.workspace_id and t.deleted_at is null;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    if v_row.subject is null then
      raise exception 'Dados da campanha inválidos.' using errcode = '22023';
    end if;
    select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_row.workspace_id;
    if not found then
      raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
    end if;
    v_html := v_tpl.html;
    v_text := v_tpl.text;
    v_subject := v_row.subject;
    v_preheader := v_row.preheader;
    v_from_name := v_sender.from_name;
    v_from_local := v_row.from_local;
    v_reply := v_row.reply_to;
    v_address := v_sender.company_address;
    v_reason := v_sender.footer_reason;
    v_name := v_ws_name;
    select * into v_domain from manywolf.email_domains d where d.workspace_id = v_row.workspace_id;
  else
    -- agendada, em andamento ou pausada: o congelado
    select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    v_html := v_snap.html;
    v_text := v_snap.text;
    v_subject := v_snap.subject;
    v_preheader := v_snap.preheader;
    v_from_name := v_snap.from_name;
    v_from_local := v_snap.from_local;
    v_reply := v_snap.reply_to;
    v_address := v_snap.company_address;
    v_reason := v_snap.footer_reason;
    v_name := coalesce(v_snap.workspace_name, v_ws_name);
    select * into v_domain from manywolf.email_domains d
    where d.id = v_snap.email_domain_id and d.workspace_id = v_row.workspace_id;
  end if;
  -- B3e: membro descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_row.workspace_id and u.id = any (p_member_ids)) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- teto por workspace, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_row.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_row.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + cardinality(p_member_ids) > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, campaign_id, requested_by, member_ids, recipients)
  values (v_row.workspace_id, v_row.id, p_user_id, p_member_ids, cardinality(p_member_ids))
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'campaign_id', v_row.id,
    'workspace_name', v_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'footer_reason', v_reason,
    'recipients', (select jsonb_agg(jsonb_build_object('user_id', x.id, 'email', lower(btrim(u.email)))
                                    order by x.ordinality)
                   from unnest(p_member_ids) with ordinality as x(id, ordinality)
                   join auth.users u on u.id = x.id));
end
$function$;

-- e) item 8: o teste do modelo com o motivo da recusa
CREATE OR REPLACE FUNCTION manywolf.email_test_template_prepare(p_user_id uuid, p_template_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_tpl manywolf.email_templates;
  v_role text;
  v_gate text;
  v_allowed text;
  v_ws_name text;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_email text;
  v_used int;
  v_id uuid;
begin
  select * into v_tpl from manywolf.email_templates t where t.id = p_template_id and t.deleted_at is null;
  if not found then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_tpl.workspace_id and m.user_id = p_user_id;
  if v_role is null then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;

  -- gate (B23): envio de teste com a trava diferente de closed, liberado ou não (o destino é o próprio login)
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_tpl.workspace_id;
  -- auditoria 15/11 (B23): o teste exige o workspace liberado e sem pausa por reputação, em qualquer modo da trava
  v_allowed := manywolf.email_send_allowed(v_tpl.workspace_id, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_tpl.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
  end if;
  -- B3e: quem clicou e está descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_tpl.workspace_id and u.id = p_user_id) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  select * into v_domain from manywolf.email_domains d where d.workspace_id = v_tpl.workspace_id;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- o destino: só o e-mail de login de quem clicou
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if v_email is null or v_email = '' then
    raise exception 'email_test_template_prepare: usuário sem e-mail de login' using errcode = '22023';
  end if;

  -- teto por workspace, o mesmo do teste de campanha, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_tpl.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_tpl.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + 1 > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, template_id, requested_by, member_ids, recipients)
  values (v_tpl.workspace_id, v_tpl.id, p_user_id, array[p_user_id], 1)
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'template_id', v_tpl.id,
    'workspace_name', v_ws_name,
    'from', jsonb_build_object('name', v_sender.from_name, 'local', 'contato', 'domain', v_domain.name),
    'reply_to', null,
    'subject', '[Teste] ' || v_tpl.name,
    'preheader', null,
    'html', v_tpl.html,
    'text', v_tpl.text,
    'company_address', v_sender.company_address,
    'footer_reason', v_sender.footer_reason,
    'recipients', jsonb_build_array(jsonb_build_object('user_id', p_user_id, 'email', v_email)));
end
$function$;

-- f) item 9: reputação nas últimas 24 h
CREATE OR REPLACE FUNCTION manywolf.email_reputation_trip(p_workspace_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  c_min_sent constant int := 50;
  v_start timestamptz;
  v_sent int;
  v_bounced int;
  v_complained int;
  v_reason text;
begin
  -- auditoria 15/11 (B23c): as últimas 24 h, não o dia do fuso
  v_start := now() - interval '24 hours';
  select count(*) filter (where r.status in ('sent', 'bounced', 'complained')),
         count(*) filter (where r.status = 'bounced'),
         count(*) filter (where r.status = 'complained')
    into v_sent, v_bounced, v_complained
  from manywolf.email_campaign_recipients r
  where r.workspace_id = p_workspace_id and r.claimed_at >= v_start;
  -- B23c: abaixo de 50 enviados nas 24 h, 1 devolução ou reclamação não pausa o workspace
  if v_sent < c_min_sent then
    return null;
  end if;
  v_reason := case when v_bounced * 100 > 4 * v_sent then 'bounce'
                   when v_complained * 1000 > v_sent then 'complaint' end;
  if v_reason is not null then
    update manywolf.email_send_releases r
    set reputation_paused_at = now(), reputation_reason = v_reason, updated_at = now()
    where r.workspace_id = p_workspace_id and r.reputation_paused_at is null;
  end if;
  return v_reason;
end
$function$;

-- g) item 9: devolução e reclamação reavaliam a reputação
CREATE OR REPLACE FUNCTION manywolf.email_event_apply(p_recipient_id uuid, p_svix_id text, p_type text, p_occurred_at timestamp with time zone, p_bounce_type text, p_link_url text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_rec manywolf.email_campaign_recipients;
  v_event bigint;
begin
  select * into v_rec from manywolf.email_campaign_recipients r where r.id = p_recipient_id for update;
  if not found then
    return false;
  end if;
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, bounce_type,
    link_url)
  values (v_rec.workspace_id, v_rec.campaign_id, v_rec.id, p_type, p_occurred_at, p_svix_id,
          case when p_type = 'bounced' then p_bounce_type end, case when p_type = 'clicked' then p_link_url end)
  on conflict on constraint email_events_svix_key do nothing
  returning id into v_event;
  if v_event is null then
    return false;
  end if;

  if p_type = 'delivered' then
    update manywolf.email_campaign_recipients r
    set delivered_at = coalesce(r.delivered_at, p_occurred_at), updated_at = now()
    where r.id = v_rec.id;
  elsif p_type = 'opened' then
    update manywolf.email_campaign_recipients r
    set opened_at = coalesce(r.opened_at, p_occurred_at), open_count = r.open_count + 1, updated_at = now()
    where r.id = v_rec.id;
  elsif p_type = 'clicked' then
    update manywolf.email_campaign_recipients r
    set clicked_at = coalesce(r.clicked_at, p_occurred_at), click_count = r.click_count + 1, updated_at = now()
    where r.id = v_rec.id;
  elsif p_type = 'bounced' and lower(coalesce(p_bounce_type, '')) = 'permanent' then
    update manywolf.email_campaign_recipients r
    set status = 'bounced', updated_at = now()
    where r.id = v_rec.id and r.status in ('sent', 'unknown');
    insert into manywolf.email_suppressions (workspace_id, email, reason)
    values (v_rec.workspace_id, v_rec.email, 'bounced')
    on conflict on constraint email_suppressions_pkey do nothing;
  elsif p_type = 'complained' then
    update manywolf.email_campaign_recipients r
    set status = 'complained', updated_at = now()
    where r.id = v_rec.id and r.status in ('sent', 'unknown', 'bounced');
    insert into manywolf.email_suppressions (workspace_id, email, reason)
    values (v_rec.workspace_id, v_rec.email, 'complaint')
    on conflict on constraint email_suppressions_pkey do nothing;
  elsif p_type = 'suppressed' then
    insert into manywolf.email_suppressions (workspace_id, email, reason)
    values (v_rec.workspace_id, v_rec.email, 'bounced')
    on conflict on constraint email_suppressions_pkey do nothing;
  end if;
  -- auditoria 15/11 (B23c): devolução definitiva ou reclamação reavalia a reputação na hora (a pausa vale no próximo lote)
  if p_type = 'complained' or (p_type = 'bounced' and lower(coalesce(p_bounce_type, '')) = 'permanent') then
    perform manywolf.email_reputation_trip(v_rec.workspace_id);
  end if;
  return true;
end
$function$;

-- h) item 3: tirar contatos sobe a revisão
CREATE OR REPLACE FUNCTION manywolf.email_campaign_exclusions_set(p_campaign_id uuid, p_revision integer, p_contact_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_n int;
  v_rev int;
begin
  v_row := manywolf.email_campaign_for_user(p_campaign_id, true);
  if v_row.status <> 'draft' then
    raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = 'PT409';
  end if;
  if p_revision is distinct from v_row.revision then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  if coalesce(cardinality(p_contact_ids), 0) > 50000 then
    raise exception 'Tire até 50.000 contatos.' using errcode = '22023';
  end if;
  delete from manywolf.email_campaign_exclusions e
  where e.campaign_id = v_row.id and e.contact_id <> all (coalesce(p_contact_ids, '{}'));
  insert into manywolf.email_campaign_exclusions (campaign_id, workspace_id, contact_id, created_by)
  select v_row.id, v_row.workspace_id, c.id, auth.uid()
  from manywolf.contacts c
  where c.workspace_id = v_row.workspace_id and c.id = any (coalesce(p_contact_ids, '{}'))
  on conflict (campaign_id, contact_id) do nothing;
  select count(*) into v_n from manywolf.email_campaign_exclusions e where e.campaign_id = v_row.id;
  -- auditoria 15/11 (B31): a revisão sobe; a tela com a revisão de antes leva o PT409
  update manywolf.email_campaigns c
  set revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = v_row.id
  returning c.revision into v_rev;
  return jsonb_build_object('excluidos', v_n, 'revision', v_rev);
end
$function$;

-- i) item 3: apagar tag trava as campanhas que a usam
CREATE OR REPLACE FUNCTION manywolf.delete_tag(p_tag_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_workspace_id uuid;
  v_flow_name text;
  v_campaign_name text;
begin
  select t.workspace_id into v_workspace_id
  from manywolf.tags t
  where t.id = p_tag_id
  for update;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite editar tags.' using errcode = '42501';
  end if;

  select f.name into v_flow_name
  from manywolf.flows f
  where f.workspace_id = v_workspace_id
    and ((f.status <> 'archived'
          and (manywolf.flow_graph_uses_tag(f.draft_graph, p_tag_id)
               or exists (select 1 from manywolf.flow_versions v
                          where v.id = f.active_version_id and v.workspace_id = f.workspace_id
                            and manywolf.flow_graph_uses_tag(v.graph, p_tag_id))))
         or exists (select 1 from manywolf.flow_runs r
                    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
                    where v.flow_id = f.id and r.workspace_id = f.workspace_id
                      and r.status in ('running', 'waiting_input', 'waiting_delay')
                      and manywolf.flow_graph_uses_tag(v.graph, p_tag_id)))
  order by f.name, f.id
  limit 1;
  if found then
    raise exception 'Esta tag é usada no fluxo "%". Tire a tag do fluxo antes de apagar.', v_flow_name
      using errcode = '22023';
  end if;

  -- B31: campanha de e-mail agendada, enviando ou pausada segura a tag; o rascunho perde a tag. Auditoria 15/11: as
  -- campanhas que usam a tag ficam travadas até o fim (o agendamento no meio espera)
  perform 1 from manywolf.email_campaigns c
  where c.workspace_id = v_workspace_id and (p_tag_id = any (c.tag_any) or p_tag_id = any (c.tag_none))
  order by c.id
  for update;
  select c.name into v_campaign_name
  from manywolf.email_campaigns c
  where c.workspace_id = v_workspace_id and c.status in ('scheduled', 'sending', 'paused')
    and (p_tag_id = any (c.tag_any) or p_tag_id = any (c.tag_none))
  order by c.scheduled_at, c.name, c.id
  limit 1;
  if found then
    raise exception 'Esta tag está na campanha "%", que está agendada ou em envio. Espere o envio terminar ou cancele a campanha antes de apagar.',
      v_campaign_name using errcode = '22023';
  end if;
  update manywolf.email_campaigns c
  set tag_any = array_remove(c.tag_any, p_tag_id), tag_none = array_remove(c.tag_none, p_tag_id),
      revision = c.revision + 1, updated_at = now()
  where c.workspace_id = v_workspace_id and c.status = 'draft'
    and (p_tag_id = any (c.tag_any) or p_tag_id = any (c.tag_none));

  delete from manywolf.tags t
  where t.id = p_tag_id and t.workspace_id = v_workspace_id;
  return p_tag_id;
end
$function$;

-- j) item 5: cliques pelos destinatários entregues; abertos e cliques só de entregues; %40
CREATE OR REPLACE FUNCTION manywolf.email_campaign_stats(p_campaign_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select jsonb_build_object(
      'enviados', x.enviados, 'entregues', x.entregues,
      'taxa_entrega', case when x.enviados > 0 then round(100.0 * x.entregues / x.enviados, 1) end,
      'abertos', x.abertos,
      'taxa_abertura', case when x.entregues > 0 then round(100.0 * x.abertos / x.entregues, 1) end,
      'cliques', x.cliques,
      'taxa_clique', case when x.entregues > 0 then round(100.0 * x.cliques / x.entregues, 1) end,
      'descadastros', x.descadastros, 'devolucoes', x.devolucoes, 'spam', x.spam,
      'links', coalesce((
        select jsonb_agg(jsonb_build_object('link', l.link, 'cliques', l.n) order by l.n desc, l.link)
        -- auditoria 15/11: pelos destinatários entregues da campanha (índice de recipient_id), sem varrer os eventos;
        -- o %40 vira @ antes (a redact_contact da resposta pública acha o e-mail)
        from (select d.link, count(*)::int as n
              from manywolf.email_campaign_recipients r
              join manywolf.email_events e on e.recipient_id = r.id and e.type = 'clicked'
              cross join lateral (
                select regexp_replace(
                         lower(substring(e.link_url from '^[Hh][Tt][Tt][Pp][Ss]?://(?:[^/?#@]*@)?([^/?#:]+)'))
                         || coalesce(substring(e.link_url from '^[A-Za-z]+://[^/?#]+(/[^?#]*)'), ''),
                         '%40', '@', 'gi') as link) d
              where r.campaign_id = p_campaign_id and r.delivered_at is not null and d.link is not null
              group by d.link) l), '[]'::jsonb))
  from (select count(*) filter (where r.sent_at is not null)::int as enviados,
               count(*) filter (where r.delivered_at is not null)::int as entregues,
               -- auditoria 15/11: abertos e cliques só de quem foi entregue
               count(*) filter (where r.opened_at is not null and r.delivered_at is not null)::int as abertos,
               count(*) filter (where r.clicked_at is not null and r.delivered_at is not null)::int as cliques,
               count(*) filter (where r.unsubscribed_at is not null)::int as descadastros,
               count(*) filter (where r.status = 'bounced')::int as devolucoes,
               count(*) filter (where r.status = 'complained')::int as spam
        from manywolf.email_campaign_recipients r where r.campaign_id = p_campaign_id) x
$function$;

-- k) item 5: o link novo desliga o anterior
CREATE OR REPLACE FUNCTION manywolf.email_campaign_link_create(p_campaign_id uuid, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_token text;
  v_bytes bytea := ''::bytea;
  v_u bytea;
  v_id uuid;
  v_expires timestamptz;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerar o link para o cliente.' using errcode = '42501';
  end if;
  if v_row.started_at is null then
    raise exception 'O link fica disponível depois que a campanha começar a sair.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Escolha de 1 a 90 dias.' using errcode = '22023';
  end if;
  -- o token como o da B22b: 32 bytes aleatórios em base64url sem "=" (43 caracteres), dos 14 bytes aleatórios de 3
  -- gen_random_uuid
  for i in 1 .. 3 loop
    v_u := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
    v_bytes := v_bytes || substring(v_u from 1 for 6) || substring(v_u from 8 for 1) || substring(v_u from 10 for 7);
  end loop;
  v_token := rtrim(translate(encode(substring(v_bytes from 1 for 32), 'base64'), '+/', '-_'), '=');
  v_expires := now() + make_interval(days => p_days);
  -- auditoria 15/11 (B32): como na B22, o link novo desliga o anterior da mesma campanha
  update manywolf.wa_results_links l set revoked_at = now()
  where l.kind = 'email' and l.email_campaign_id = v_row.id and l.revoked_at is null;
  insert into manywolf.wa_results_links (workspace_id, kind, email_campaign_id, token_hash, expires_at, created_by)
  values (v_row.workspace_id, 'email', v_row.id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), v_expires,
    auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires);
end
$function$;

-- l) item 13: 3 recusas seguidas de lotes de 1 pausam a campanha
CREATE OR REPLACE FUNCTION manywolf.email_campaign_batch_rejected(p_campaign_id uuid, p_batch_no integer, p_idempotency_key text, p_payload_sha256 text, p_positions integer[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_batch manywolf.email_campaign_batches;
  v_n int;
  v_failed int;
  v_requeued int;
  v_state text;
  v_prev int[];
  v_name text;
  v_ws uuid;
begin
  if p_payload_sha256 is null or p_payload_sha256 !~ '^[0-9a-f]{64}$'
     or exists (select 1 from unnest(p_positions) x(p) where x.p is null or x.p not between 0 and 99) then
    raise exception 'email_campaign_batch_rejected: entrada inválida' using errcode = '22023';
  end if;
  select * into v_batch from manywolf.email_campaign_batches b
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no for update;
  if not found or v_batch.idempotency_key is distinct from p_idempotency_key then
    raise exception 'email_campaign_batch_rejected: lote não encontrado' using errcode = 'P0002';
  end if;
  if v_batch.payload_sha256 is not null and v_batch.payload_sha256 <> p_payload_sha256 then
    raise exception 'email_campaign_batch_rejected: o lote não pode mudar entre as tentativas' using errcode = '22023';
  end if;
  if v_batch.state <> 'sending' then
    return jsonb_build_object('applied', false, 'state', v_batch.state);
  end if;

  select count(*) into v_n from manywolf.email_campaign_recipients r
  where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
  -- auditoria 15/11 (B30): este lote de 1 e os 2 anteriores da campanha também recusados, cada um de 1 destinatário:
  -- erro da campanha (remetente, responder para, conteúdo), não do destinatário. Os 3 voltam para a fila (um a um, sem
  -- motivo), os 3 lotes ficam split e a campanha pausa (rejected) com aviso
  if v_n = 1 then
    select array_agg(x.batch_no) into v_prev
    from (select b.batch_no, b.state, b.last_error_code from manywolf.email_campaign_batches b
          where b.campaign_id = p_campaign_id and b.batch_no < p_batch_no
          order by b.batch_no desc limit 2) x
    where x.state = 'failed' and x.last_error_code = 'validation_error'
      and (select count(*) from manywolf.email_campaign_recipients r
           where r.campaign_id = p_campaign_id and r.batch_no = x.batch_no) = 1
      and exists (select 1 from manywolf.email_campaign_recipients r
                  where r.campaign_id = p_campaign_id and r.batch_no = x.batch_no and r.status = 'failed'
                    and r.error_code = 'validation_error');
    if coalesce(cardinality(v_prev), 0) = 2 then
      update manywolf.email_campaign_recipients r
      set status = 'queued', batch_no = null, position = null, claimed_at = null, error_code = null, send_alone = true,
          updated_at = now()
      where r.campaign_id = p_campaign_id
        and ((r.batch_no = p_batch_no and r.status = 'sending')
             or (r.batch_no = any (v_prev) and r.status = 'failed' and r.error_code = 'validation_error'));
      get diagnostics v_requeued = row_count;
      update manywolf.email_campaign_batches b
      set state = 'split', last_error_code = 'validation_error',
          payload_sha256 = case when b.batch_no = p_batch_no then p_payload_sha256 else b.payload_sha256 end,
          updated_at = now()
      where b.campaign_id = p_campaign_id and (b.batch_no = p_batch_no or b.batch_no = any (v_prev));
      update manywolf.email_campaigns c
      set status = 'paused', pause_reason = 'rejected', paused_at = now(), revision = c.revision + 1, updated_at = now()
      where c.id = p_campaign_id and c.status = 'sending'
      returning c.name, c.workspace_id into v_name, v_ws;
      if v_ws is not null then
        perform manywolf.notify_workspace(v_ws, 'email_campaign_paused_rejected',
          'A campanha ' || v_name || ' foi pausada: o provedor recusou 3 envios seguidos. Confira o remetente, o '
          || 'responder para e o conteúdo antes de retomar.');
      end if;
      perform manywolf.email_campaign_refresh_counts(p_campaign_id);
      return jsonb_build_object('applied', true, 'state', 'split', 'failed', 0, 'requeued', v_requeued,
        'paused', v_ws is not null);
    end if;
  end if;
  -- recusados: os apontados; lote de 1, ele mesmo
  update manywolf.email_campaign_recipients r
  set status = 'failed', error_code = 'validation_error', updated_at = now()
  where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending'
    and (v_n = 1 or r.position = any (coalesce(p_positions, '{}')));
  get diagnostics v_failed = row_count;
  -- os outros voltam para a fila, sem lote e fora do teto do dia (claimed_at nulo); sem apontados, um a um
  update manywolf.email_campaign_recipients r
  set status = 'queued', batch_no = null, position = null, claimed_at = null,
      send_alone = r.send_alone or v_failed = 0, updated_at = now()
  where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
  get diagnostics v_requeued = row_count;

  update manywolf.email_campaign_batches b
  set state = case when v_requeued > 0 then 'split' else 'failed' end, payload_sha256 = p_payload_sha256,
      last_error_code = 'validation_error', updated_at = now()
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no
  returning b.state into v_state;
  perform manywolf.email_campaign_refresh_counts(p_campaign_id);
  return jsonb_build_object('applied', true, 'state', v_state, 'failed', v_failed, 'requeued', v_requeued);
end
$function$;

-- m) item 13: limpeza das variáveis com split e skipped_*
CREATE OR REPLACE FUNCTION manywolf.email_variables_cleanup()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_n int;
  v_m int;
begin
  update manywolf.email_campaign_recipients r
  set variables = null, updated_at = now()
  from manywolf.email_campaign_batches b
  where b.campaign_id = r.campaign_id and b.batch_no = r.batch_no
    and b.state in ('sent', 'unknown', 'failed', 'split')
    and b.updated_at < now() - interval '30 days'
    and r.variables is not null
    and r.status in ('sent', 'unknown', 'failed', 'bounced', 'complained');
  get diagnostics v_n = row_count;
  -- auditoria 15/11 (B30): o pulado com variáveis (voltou de um lote dividido e foi pulado no claim), 30 dias depois
  update manywolf.email_campaign_recipients r
  set variables = null, updated_at = now()
  where r.variables is not null and r.status like 'skipped%' and r.updated_at < now() - interval '30 days';
  get diagnostics v_m = row_count;
  return v_n + v_m;
end
$function$;

-- n) item 7: liberar e revogar só pelo dono (a Management API); nenhum papel da API executa
revoke execute on function manywolf.email_send_release(uuid, uuid, int, text), manywolf.email_send_revoke(uuid, uuid)
  from public, anon, authenticated, service_role;

commit;
