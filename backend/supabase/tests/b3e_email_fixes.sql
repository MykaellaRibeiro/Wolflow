-- Correções do Codex na B3 + B3c (B3e, 20270107120000). Antes dela: PENDENTE. Depois:
-- 1) wolfgestao.com e os subdomínios só para o workspace autorizado (email_domain_root_grants): o outro, do mesmo admin,
--    recebe "Este domínio não está disponível." sem linha; o autorizado reserva um subdomínio; domínio comum e as
--    recusas de sempre (resend.com) seguem iguais; a semente tem o workspace dono da linha wolfgestao.com (se houver);
-- 2) evento antes do resend_email_id: "ignored" e guardado como pendente (nada em email_events); o replay é duplicate;
--    o resultado do lote grava o id e aplica o pendente na mesma transação, uma vez só (bounce Permanent na lista de
--    bloqueio, delivered com horário); webhook_events vira processed; aplicar de novo não muda nada; evento novo depois
--    vai direto;
-- 3) a retenção apaga o pendente de mais de 7 dias e mantém o de 6;
-- 4) teste de campanha e teste de modelo recusam o membro descadastrado (22023, texto exato), sem reservar, depois do
--    endereço e antes do domínio; sem a linha na lista de bloqueio, os 2 passam;
-- 5) privilégios, RLS e versões. Tudo como postgres (dono) numa transação desfeita no fim; as RPCs que dependem do
--    auth.uid com o usuário do teste.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_email text;
  v_wa uuid; v_wb uuid; v_w1 uuid; v_wp uuid; v_wn uuid;
  v_c1 uuid; v_cp uuid; v_tp uuid;
  k1 uuid; k2 uuid;
  r0 uuid; r1 uuid;
  v_t0 timestamptz := now() - interval '10 minutes';
  v_sha text := repeat('a', 64);
  v_r jsonb := '{}'::jsonb;
  v_e jsonb := '{}'::jsonb;
  v_x jsonb;
  v_n int; v_n2 int;
  v_row record;
  v_na text := '22023 Este domínio não está disponível.';
  v_sup text := '22023 Este e-mail descadastrou e não recebe envios deste workspace.';
  v_addr text := '22023 Cadastre o endereço da empresa antes de enviar o teste.';
begin
  if to_regclass('manywolf.email_events_pending') is null or to_regclass('manywolf.email_domain_root_grants') is null then
    raise exception 'PENDENTE: correções da B3 + B3c ainda não aplicadas (antes da 20270107120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null and btrim(u.email) <> '' order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: precisa de 1 usuário com e-mail em auth.users'; end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = v_u;

  -- 0) semente: o workspace dono da linha wolfgestao.com (se houver) é o autorizado
  if (select count(*) from manywolf.email_domains d where d.name = 'wolfgestao.com')
     <> (select count(*) from manywolf.email_domain_root_grants g join manywolf.email_domains d
         on d.workspace_id = g.workspace_id and d.name = 'wolfgestao.com' where g.root = 'wolfgestao.com') then
    raise exception 'FALHOU 0: a semente não tem o workspace dono da linha wolfgestao.com';
  end if;

  -- 1) 2 workspaces do mesmo admin: só o autorizado reserva subdomínio do wolfgestao.com
  insert into manywolf.workspaces (name) values (v_tag || '_wa') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_wb') returning id into v_wb;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wa, v_u, 'admin'), (v_wb, v_u, 'admin');
  insert into manywolf.email_domain_root_grants (workspace_id, root) values (v_wa, 'wolfgestao.com');
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  begin perform manywolf.email_domain_reserve(v_wb, 'wolfgestao.com'); v_e := v_e || '{"raiz": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('raiz', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_reserve(v_wb, 'mail.wolfgestao.com'); v_e := v_e || '{"sub": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sub', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_reserve(v_wb, 'News.' || v_tag || '.WolfGestao.com.'); v_e := v_e || '{"sub2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sub2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_reserve(v_wb, 'resend.com'); v_e := v_e || '{"resend": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('resend', sqlstate); end;
  if v_e is distinct from jsonb_build_object('raiz', v_na, 'sub', v_na, 'sub2', v_na, 'resend', '22023')
     or exists (select 1 from manywolf.email_domains d where d.workspace_id = v_wb) then
    raise exception 'FALHOU 1: workspace sem autorização reservou ou a mensagem mudou %', v_e;
  end if;
  -- o autorizado reserva um subdomínio; o não autorizado segue com domínio comum
  select r.name into v_row from manywolf.email_domain_reserve(v_wa, 'm' || v_tag || '.wolfgestao.com') r;
  if v_row.name is distinct from 'm' || v_tag || '.wolfgestao.com'
     or (select count(*) from manywolf.email_domain_reserve(v_wb, v_tag || '.com.br')) <> 1 then
    raise exception 'FALHOU 1b: o autorizado não reservou ou o domínio comum foi recusado';
  end if;

  -- 2) evento antes do resend_email_id: pendente; o resultado do lote aplica uma vez só
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w1, 'B3e', 'Assunto') returning id into v_c1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Um', 'um-' || v_tag || '@x.com') returning id into k1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Dois', 'dois-' || v_tag || '@x.com') returning id into k2;
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key)
  values (v_c1, 1, v_w1, 'mw-camp-' || v_c1 || '-1');
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    unsubscribe_token_hash)
  select v_c1, v_w1, k, e, 'sending', 1, p, encode(sha256(convert_to(v_tag || p, 'UTF8')), 'hex')
  from (values (k1, 'um-' || v_tag || '@x.com', 0), (k2, 'dois-' || v_tag || '@x.com', 1)) v(k, e, p);
  select r.id into r0 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.position = 0;
  select r.id into r1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.position = 1;

  v_r := jsonb_build_object(
    'bounce', manywolf.email_event_ingest('msg_' || v_tag || '_b', 'bounced', v_tag || '-rs0', v_t0, 'Permanent', null),
    'deliv', manywolf.email_event_ingest('msg_' || v_tag || '_d', 'delivered', v_tag || '-rs1', v_t0 + interval '1 minute', null, null),
    'open', manywolf.email_event_ingest('msg_' || v_tag || '_o', 'opened', v_tag || '-rs1', v_t0 + interval '2 minutes', null, null),
    'replay', manywolf.email_event_ingest('msg_' || v_tag || '_b', 'bounced', v_tag || '-rs0', v_t0, 'Permanent', null));
  select count(*) into v_n from manywolf.email_events_pending p where p.resend_email_id like v_tag || '-rs%';
  if v_r is distinct from '{"bounce": "ignored", "deliv": "ignored", "open": "ignored", "replay": "duplicate"}'::jsonb
     or v_n <> 3 or exists (select 1 from manywolf.email_events e where e.svix_id like 'msg_' || v_tag || '%') then
    raise exception 'FALHOU 2: antes do id % pendentes %', v_r, v_n;
  end if;

  v_x := manywolf.email_campaign_batch_result(v_c1, 1, 'mw-camp-' || v_c1 || '-1', v_sha, 'sent',
    jsonb_build_array(v_tag || '-rs0', v_tag || '-rs1'), null);
  select count(*) into v_n from manywolf.email_events e where e.svix_id like 'msg_' || v_tag || '%';
  select count(*) into v_n2 from manywolf.email_events_pending p where p.resend_email_id like v_tag || '-rs%';
  if v_x ->> 'applied' <> 'true' or v_n <> 3 or v_n2 <> 0
     or (select r.status from manywolf.email_campaign_recipients r where r.id = r0) <> 'bounced'
     or not exists (select 1 from manywolf.email_suppressions s
                    where s.workspace_id = v_w1 and s.email = 'um-' || v_tag || '@x.com' and s.reason = 'bounced')
     or (select r.delivered_at from manywolf.email_campaign_recipients r where r.id = r1) <> v_t0 + interval '1 minute'
     or (select r.open_count from manywolf.email_campaign_recipients r where r.id = r1) <> 1
     or (select count(*) from manywolf.webhook_events w
         where w.provider = 'resend' and w.event_id like 'msg_' || v_tag || '%' and w.status = 'processed') <> 3 then
    raise exception 'FALHOU 2b: pendente não aplicado no resultado do lote (% eventos, % pendentes) %', v_n, v_n2, v_x;
  end if;
  -- aplicar de novo e o replay não mudam nada; evento novo vai direto
  perform manywolf.email_events_apply_pending(v_c1, 1);
  v_r := jsonb_build_object(
    'replay', manywolf.email_event_ingest('msg_' || v_tag || '_o', 'opened', v_tag || '-rs1', v_t0 + interval '2 minutes', null, null),
    'novo', manywolf.email_event_ingest('msg_' || v_tag || '_o2', 'opened', v_tag || '-rs1', v_t0 + interval '3 minutes', null, null));
  if v_r is distinct from '{"replay": "duplicate", "novo": "applied"}'::jsonb
     or (select r.open_count from manywolf.email_campaign_recipients r where r.id = r1) <> 2
     or (select count(*) from manywolf.email_events e where e.svix_id like 'msg_' || v_tag || '%') <> 4 then
    raise exception 'FALHOU 2c: aplicado 2 vezes ou replay duplicou %', v_r;
  end if;

  -- 3) retenção: pendente de 8 dias sai, o de 6 fica
  insert into manywolf.email_events_pending (svix_id, type, resend_email_id, occurred_at, received_at) values
    ('msg_' || v_tag || '_v8', 'delivered', v_tag || '-velho8', now() - interval '8 days', now() - interval '8 days'),
    ('msg_' || v_tag || '_v6', 'delivered', v_tag || '-velho6', now() - interval '6 days', now() - interval '6 days');
  v_x := manywolf.email_events_retention();
  if exists (select 1 from manywolf.email_events_pending p where p.svix_id = 'msg_' || v_tag || '_v8')
     or not exists (select 1 from manywolf.email_events_pending p where p.svix_id = 'msg_' || v_tag || '_v6')
     or (v_x ->> 'pendentes')::int < 1 then
    raise exception 'FALHOU 3: retenção dos pendentes %', v_x;
  end if;

  -- 4) envio de teste: membro descadastrado recusado depois do endereço e antes do domínio, sem reservar
  insert into manywolf.workspaces (name) values ('mw-prova-email-' || v_tag) returning id into v_wp;
  insert into manywolf.workspaces (name) values ('mw-prova-email-n' || v_tag) returning id into v_wn;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wp, v_u, 'admin'), (v_wn, v_u, 'admin');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_wp, 'p-' || v_tag || '.com.br', v_tag || '-rsp', 'verified', now());
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values (v_wp, 'Loja P', 'Rua P, 6');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wp, 'Prova', 'html', '<p>p</p>', '<p>p</p>', 'p', v_u, v_u) returning id into v_tp;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_wp, 'Teste', v_tp, 'Promo')
  returning id into v_cp;
  -- B23 (20270136120000): o open deixou de existir; com ela, released (sem ela, open como antes)
  perform manywolf.email_send_gate_set(case when to_regclass('manywolf.email_send_releases') is null then 'open'
    else 'released' end);
  -- auditoria 15/11 (20270172120000): o envio de teste exige o workspace liberado; libera os do teste (com a B23 e
  -- sem a correção, liberar não muda nada aqui)
  if to_regclass('manywolf.email_send_releases') is not null then
    perform manywolf.email_send_release(w.id, v_u) from manywolf.workspaces w
    where w.name like '%' || v_tag || '%' and not exists (
      select 1 from manywolf.email_send_releases r where r.workspace_id = w.id and r.revoked_at is null);
  end if;
  -- sem a linha na lista de bloqueio os dois passam (a lista é imutável: a linha entra depois)
  v_x := manywolf.email_campaign_test_prepare(v_u, v_cp, array[v_u]);
  v_x := v_x || jsonb_build_object('modelo', manywolf.email_test_template_prepare(v_u, v_tp) ->> 'test_id');
  if (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_wp) <> 2 then
    raise exception 'FALHOU 4b: sem a linha na lista de bloqueio, o teste não passou';
  end if;
  insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_wp, v_email, 'unsubscribed'),
    (v_wn, v_email, 'unsubscribed');
  v_e := '{}'::jsonb;
  begin perform manywolf.email_campaign_test_prepare(v_u, v_cp, array[v_u]); v_e := v_e || '{"campanha": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('campanha', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_tp); v_e := v_e || '{"modelo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('modelo', sqlstate || ' ' || sqlerrm); end;
  -- sem endereço da empresa: o erro do endereço vem antes
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wn, 'N', 'html', '<p>n</p>', '<p>n</p>', 'n', v_u, v_u) returning id into v_tp;
  begin perform manywolf.email_test_template_prepare(v_u, v_tp); v_e := v_e || '{"ordem": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ordem', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('campanha', v_sup, 'modelo', v_sup, 'ordem', v_addr)
     or (select count(*) from manywolf.email_test_sends t where t.workspace_id in (v_wp, v_wn)) <> 2 then
    raise exception 'FALHOU 4: teste para descadastrado %', v_e;
  end if;

  -- 5) privilégios, RLS e versões
  if has_any_column_privilege('authenticated', 'manywolf.email_domain_root_grants', 'select')
     or has_any_column_privilege('anon', 'manywolf.email_domain_root_grants', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_domain_root_grants', 'insert')
     or has_any_column_privilege('authenticated', 'manywolf.email_events_pending', 'select')
     or has_any_column_privilege('anon', 'manywolf.email_events_pending', 'select')
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.email_domain_root_grants'::regclass)
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.email_events_pending'::regclass)
     or has_function_privilege('service_role', 'manywolf.email_events_apply_pending(uuid, int)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_events_apply_pending(uuid, int)', 'execute')
     or has_function_privilege('service_role',
          'manywolf.email_event_apply(uuid, text, text, timestamptz, text, text)', 'execute')
     or not has_function_privilege('service_role',
          'manywolf.email_event_ingest(text, text, text, timestamptz, text, text)', 'execute')
     or has_function_privilege('authenticated',
          'manywolf.email_event_ingest(text, text, text, timestamptz, text, text)', 'execute')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
           and p.proname in ('email_domain_reserve', 'email_event_ingest', 'email_event_apply', 'email_events_apply_pending',
                             'email_events_retention', 'email_campaign_batch_result', 'email_campaign_test_prepare',
                             'email_test_template_prepare')) <> 8
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('email_domain_reserve', 'email_event_ingest', 'email_event_apply', 'email_events_apply_pending',
                             'email_events_retention', 'email_campaign_batch_result', 'email_campaign_test_prepare',
                             'email_test_template_prepare')) <> 8 then
    raise exception 'FALHOU 5: privilégios, RLS, versões ou atributos';
  end if;

  raise exception 'OK: B3e: wolfgestao.com e subdomínios só para o workspace autorizado (o outro recebe a mensagem genérica, sem linha); semente pelo dono da linha; evento antes do id fica pendente, o resultado do lote aplica uma vez só (bounce na lista de bloqueio), replay sem duplicar; retenção dos pendentes em 7 dias; teste de campanha e de modelo recusam o descadastrado depois do endereço, sem reservar; privilégios, RLS e versões (rollback proposital)';
end
$$;
