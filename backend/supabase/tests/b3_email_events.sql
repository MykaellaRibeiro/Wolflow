-- Eventos do Resend, relatório e retenção (B3 do e-mail, 20261210120000). Antes dela: PENDENTE. Depois: ingestão
-- idempotente pelo svix_id (o mesmo evento 2 vezes = 1 linha em email_events e 1 em webhook_events); delivered,
-- opened e clicked (1º horário e contador; link com query recusado); bounce Transient só registra, Permanent vai para
-- bounced e para a lista de bloqueio; complained para complained e lista ('complaint'); suppressed para a lista
-- ('bounced'); id do Resend desconhecido ignorado (webhook_events ignored, nada em email_events); entradas inválidas
-- 22023; relatório lido por viewer com os totais certos e a lista paginada por cursor; outro workspace e campanha de
-- outro workspace recusados (P0002); limite fora de 1..200 22023; retenção apaga só o vencido (email_events de mais de
-- 90 dias, webhook_events do Resend de mais de 30 dias; o de outro provedor fica); privilégios e o cron. Tudo como
-- postgres (dono) numa transação desfeita no fim, menos o relatório, como authenticated. Cada chamada guarda o
-- resultado numa variável; a leitura vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid; v_other uuid;
  v_w1 uuid; v_w2 uuid; v_c1 uuid; v_c2 uuid;
  k1 uuid; k2 uuid; k3 uuid; k4 uuid;
  r1 uuid; r2 uuid; r3 uuid; r4 uuid;
  v_t0 timestamptz := now() - interval '1 hour';
  v_r jsonb; v_rep jsonb; v_page jsonb; v_page2 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_n int; v_n2 int; v_n3 int;
  v_ret jsonb;
  v_old bigint; v_new bigint; v_wold bigint; v_wnew bigint; v_wother bigint;
  v_row record;
  v_s text; v_st text;
  v_nf text := 'P0002 Campanha não encontrada.';
begin
  if to_regclass('manywolf.email_events') is null then
    raise exception 'PENDENTE: eventos do Resend e relatório da campanha ainda não aplicados (antes da 20261210120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  select u.id into v_other from auth.users u where u.id <> v_user order by u.created_at limit 1;
  if v_user is null or v_other is null then raise exception 'FALHOU: precisa de 2 usuários em auth.users'; end if;

  -- 0) montagem, como postgres: w1 (o usuário é viewer) com campanha e 4 destinatários enviados; w2 (o outro é admin)
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer'), (v_w2, v_other, 'admin');
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w1, 'B3 c1', 'Assunto') returning id into v_c1;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w2, 'B3 c2', 'Assunto') returning id into v_c2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Um', 'um-' || v_tag || '@x.com') returning id into k1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Dois', 'dois-' || v_tag || '@x.com') returning id into k2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Tres', 'tres-' || v_tag || '@x.com') returning id into k3;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Quatro', 'quatro-' || v_tag || '@x.com') returning id into k4;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    resend_email_id, unsubscribe_token_hash, sent_at)
  select v_c1, v_w1, k, e, 'sent', 1, p, v_tag || '-rs' || p, encode(sha256(convert_to(v_tag || p, 'UTF8')), 'hex'), v_t0
  from (values (k1, 'um-' || v_tag || '@x.com', 0), (k2, 'dois-' || v_tag || '@x.com', 1),
               (k3, 'tres-' || v_tag || '@x.com', 2), (k4, 'quatro-' || v_tag || '@x.com', 3)) v(k, e, p);
  select r.id into r1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.position = 0;
  select r.id into r2 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.position = 1;
  select r.id into r3 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.position = 2;
  select r.id into r4 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.position = 3;

  -- 1) idempotência: o mesmo delivered 2 vezes = applied e duplicate, 1 linha em cada tabela
  v_r := jsonb_build_object('d1', manywolf.email_event_ingest('msg_' || v_tag || '_1', 'delivered', v_tag || '-rs0', v_t0 + interval '1 minute', null, null));
  v_r := v_r || jsonb_build_object('d2', manywolf.email_event_ingest('msg_' || v_tag || '_1', 'delivered', v_tag || '-rs0', v_t0 + interval '2 minutes', null, null));
  select count(*) into v_n from manywolf.email_events e where e.svix_id = 'msg_' || v_tag || '_1';
  select count(*) into v_n2 from manywolf.webhook_events w where w.provider = 'resend' and w.event_id = 'msg_' || v_tag || '_1';
  select r.delivered_at into v_row from manywolf.email_campaign_recipients r where r.id = r1;
  if v_r is distinct from '{"d1": "applied", "d2": "duplicate"}'::jsonb or v_n <> 1 or v_n2 <> 1
     or v_row.delivered_at <> v_t0 + interval '1 minute' then
    raise exception 'FALHOU 1: idempotência % eventos % webhooks %', v_r, v_n, v_n2;
  end if;

  -- 2) opened 2 vezes (1º horário e contador 2) e clicked com link sem query; link com query recusado
  v_r := jsonb_build_object('o1', manywolf.email_event_ingest('msg_' || v_tag || '_2', 'opened', v_tag || '-rs0', v_t0 + interval '3 minutes', null, null),
    'o2', manywolf.email_event_ingest('msg_' || v_tag || '_3', 'opened', v_tag || '-rs0', v_t0 + interval '4 minutes', null, null),
    'c1', manywolf.email_event_ingest('msg_' || v_tag || '_4', 'clicked', v_tag || '-rs0', v_t0 + interval '5 minutes', null, 'https://wolfaceleradora.com/oferta'));
  begin perform manywolf.email_event_ingest('msg_' || v_tag || '_4b', 'clicked', v_tag || '-rs0', now(), null, 'https://x.com/a?token=abc');
    v_e := v_e || '{"link_query": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('link_query', sqlstate); end;
  select r.opened_at, r.open_count, r.clicked_at, r.click_count into v_row from manywolf.email_campaign_recipients r where r.id = r1;
  if v_r is distinct from '{"o1": "applied", "o2": "applied", "c1": "applied"}'::jsonb
     or v_row.opened_at <> v_t0 + interval '3 minutes' or v_row.open_count <> 2
     or v_row.clicked_at <> v_t0 + interval '5 minutes' or v_row.click_count <> 1
     or v_e is distinct from '{"link_query": "22023"}'::jsonb then
    raise exception 'FALHOU 2: aberturas e cliques % % %', v_r, v_e, row_to_json(v_row);
  end if;

  -- 3) bounce Transient só registra; Permanent → bounced e lista; complained → complained e lista; suppressed → lista
  v_r := jsonb_build_object('t', manywolf.email_event_ingest('msg_' || v_tag || '_5', 'bounced', v_tag || '-rs1', now(), 'Transient', null));
  select count(*) into v_n from manywolf.email_suppressions s where s.workspace_id = v_w1;
  select r.status into v_row from manywolf.email_campaign_recipients r where r.id = r2;
  if v_r is distinct from '{"t": "applied"}'::jsonb or v_n <> 0 or v_row.status <> 'sent' then
    raise exception 'FALHOU 3: bounce Transient % lista % status %', v_r, v_n, v_row.status;
  end if;
  v_r := jsonb_build_object('p', manywolf.email_event_ingest('msg_' || v_tag || '_6', 'bounced', v_tag || '-rs1', now(), 'Permanent', null),
    'q', manywolf.email_event_ingest('msg_' || v_tag || '_7', 'complained', v_tag || '-rs2', now(), null, null),
    's', manywolf.email_event_ingest('msg_' || v_tag || '_8', 'suppressed', v_tag || '-rs3', now(), null, null));
  select string_agg(s.email || '=' || s.reason, ',' order by s.email) into v_s
  from manywolf.email_suppressions s where s.workspace_id = v_w1;
  select string_agg(r.status, ',' order by r.position) into v_st from manywolf.email_campaign_recipients r where r.campaign_id = v_c1;
  if v_r is distinct from '{"p": "applied", "q": "applied", "s": "applied"}'::jsonb
     or v_s is distinct from ('dois-' || v_tag || '@x.com=bounced,quatro-' || v_tag || '@x.com=bounced,tres-' || v_tag || '@x.com=complaint')
     or v_st is distinct from 'sent,bounced,complained,sent' then
    raise exception 'FALHOU 3: bounce, reclamação e suppressed % % %', v_r, v_s, v_st;
  end if;

  -- 4) id do Resend desconhecido: ignored (webhook_events ignored; nada em email_events); entradas inválidas 22023
  v_r := jsonb_build_object('u', manywolf.email_event_ingest('msg_' || v_tag || '_9', 'delivered', 'nao-existe-' || v_tag, now(), null, null));
  select count(*) into v_n from manywolf.email_events e where e.svix_id = 'msg_' || v_tag || '_9';
  select count(*) into v_n2 from manywolf.webhook_events w where w.provider = 'resend' and w.event_id = 'msg_' || v_tag || '_9'
    and w.status = 'ignored';
  v_e := '{}'::jsonb;
  begin perform manywolf.email_event_ingest('msg_' || v_tag || '_10', 'sent', v_tag || '-rs0', now(), null, null);
    v_e := v_e || '{"tipo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tipo', sqlstate); end;
  begin perform manywolf.email_event_ingest('msg com espaço', 'delivered', v_tag || '-rs0', now(), null, null);
    v_e := v_e || '{"svix": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('svix', sqlstate); end;
  begin perform manywolf.email_event_ingest('msg_' || v_tag || '_11', 'delivered', v_tag || '-rs0', null, null, null);
    v_e := v_e || '{"data": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('data', sqlstate); end;
  if v_r is distinct from '{"u": "ignored"}'::jsonb or v_n <> 0 or v_n2 <> 1
     or v_e is distinct from '{"tipo": "22023", "svix": "22023", "data": "22023"}'::jsonb then
    raise exception 'FALHOU 4: desconhecido e inválidos % % % %', v_r, v_n, v_n2, v_e;
  end if;

  -- 5) relatório lido pelo viewer: totais e lista paginada por cursor
  update manywolf.email_campaign_recipients set unsubscribed_at = now() where id = r4;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_rep := manywolf.email_campaign_report(v_w1, v_c1, 100, null);
  v_page := manywolf.email_campaign_report(v_w1, v_c1, 2, null);
  v_page2 := manywolf.email_campaign_report(v_w1, v_c1, 2, ((v_page ->> 'proximo'))::uuid);
  v_e := '{}'::jsonb;
  begin perform manywolf.email_campaign_report(v_w1, v_c1, 0, null); v_e := v_e || '{"zero": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('zero', sqlstate); end;
  begin perform manywolf.email_campaign_report(v_w1, v_c1, 201, null); v_e := v_e || '{"acima": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('acima', sqlstate); end;
  begin perform manywolf.email_campaign_report(v_w1, v_c2, 100, null); v_e := v_e || '{"campanha_de_outro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('campanha_de_outro', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_other, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_report(v_w1, v_c1, 100, null); v_e := v_e || '{"outro_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_workspace', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_report(v_w2, v_c1, 100, null); v_e := v_e || '{"campanha_por_outro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('campanha_por_outro', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_rep -> 'totais' is distinct from '{"enviados": 4, "entregues": 1, "aberturas": 1, "cliques": 1, "bounces": 1,
       "descadastros": 1}'::jsonb
     or jsonb_array_length(v_rep -> 'contatos') <> 4 or v_rep -> 'proximo' <> 'null'::jsonb
     or (v_rep -> 'contatos' -> 0 ->> 'id') is null
     or jsonb_array_length(v_page -> 'contatos') <> 2 or v_page ->> 'proximo' is null
     or jsonb_array_length(v_page2 -> 'contatos') <> 2 or v_page2 -> 'proximo' <> 'null'::jsonb
     or (v_page -> 'contatos' -> 1 ->> 'id') >= (v_page2 -> 'contatos' -> 0 ->> 'id')
     or v_e is distinct from jsonb_build_object('zero', '22023', 'acima', '22023', 'campanha_de_outro', v_nf,
          'outro_workspace', v_nf, 'campanha_por_outro', v_nf) then
    raise exception 'FALHOU 5: relatório % % % %', v_rep -> 'totais', v_page -> 'proximo', v_page2 -> 'proximo', v_e;
  end if;

  -- 6) retenção: só o vencido sai
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, created_at)
  values (v_w1, v_c1, r1, 'opened', now(), 'msg_' || v_tag || '_old', now() - interval '91 days') returning id into v_old;
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, created_at)
  values (v_w1, v_c1, r1, 'opened', now(), 'msg_' || v_tag || '_new', now() - interval '89 days') returning id into v_new;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('resend', 'msg_' || v_tag || '_wold', '{}', now() - interval '31 days') returning id into v_wold;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('resend', 'msg_' || v_tag || '_wnew', '{}', now() - interval '29 days') returning id into v_wnew;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('instagram', 'msg_' || v_tag || '_ig', '{}', now() - interval '60 days') returning id into v_wother;
  v_ret := manywolf.email_events_retention();
  select count(*) into v_n from manywolf.email_events e where e.id in (v_old, v_new);
  select count(*) into v_n2 from manywolf.webhook_events w where w.id in (v_wold, v_wnew, v_wother);
  select count(*) into v_n3 from manywolf.email_events e where e.id = v_new;
  if v_n <> 1 or v_n3 <> 1 or v_n2 <> 2 or exists (select 1 from manywolf.webhook_events w where w.id = v_wold)
     or (v_ret ->> 'eventos')::int < 1 or (v_ret ->> 'webhooks')::int < 1 then
    raise exception 'FALHOU 6: retenção % eventos % webhooks %', v_ret, v_n, v_n2;
  end if;

  -- 7) privilégios, tabela fora do front, uma versão de cada, cron ativo
  if has_function_privilege('authenticated', 'manywolf.email_event_ingest(text, text, text, timestamptz, text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_event_ingest(text, text, text, timestamptz, text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_event_ingest(text, text, text, timestamptz, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_events_retention()', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_report(uuid, uuid, int, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_report(uuid, uuid, int, uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.email_events', 'select')
     or has_table_privilege('service_role', 'manywolf.email_events', 'select')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
           and p.proname in ('email_event_ingest', 'email_campaign_report', 'email_events_retention')) <> 3
     or (select count(*) from cron.job c where c.jobname = 'mw-email-retention' and c.active
           and c.command like '%email_events_retention()%') <> 1 then
    raise exception 'FALHOU 7: privilégios, versões ou cron';
  end if;

  raise exception 'OK: B3 e-mail: ingestão idempotente pelo svix_id (2 entregas = 1 linha), delivered, opened e clicked com 1º horário e contador, link com query recusado, bounce Transient só registra, Permanent, complained e suppressed na lista de bloqueio, id desconhecido ignorado, entradas inválidas 22023; relatório do viewer com os totais certos e cursor, outro workspace e campanha de outro recusados, limite fora de 1..200 22023; retenção só do vencido; privilégios, versões e cron passaram (rollback proposital)';
end
$$;
