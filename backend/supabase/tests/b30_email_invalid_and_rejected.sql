-- E-mail inválido e lote recusado (B30, 20270169120000). Antes dela: PENDENTE. Depois:
-- 1) email_is_reserved: example.com/.net/.org, .test, .invalid, .example, .localhost (e subdomínios) sim; gmail.com,
--    examples.com, mytest.com, example.com.br e nulo não;
-- 2) agendamento: a estimativa conta os reservados em "invalidos" (fora de "elegiveis"); a contagem da tag (B28) não
--    conta os reservados; a email_campaign_start grava os reservados como skipped_invalid, sem lote;
-- 3) claim: destinatário na fila com domínio reservado (campanha agendada antes da B30) vira skipped_invalid e não
--    entra no lote;
-- 4) email_campaign_batch_rejected sem apontados: o lote fica split, ninguém failed, todos de volta à fila um a um
--    (send_alone, sem lote, fora do teto do dia); repetir não muda nada; entrada inválida 22023; chave errada P0002;
-- 5) o claim seguinte manda 1 por lote; recusado o lote de 1, ele fica failed com error_code validation_error e o lote
--    failed; o próximo de 1 sai (sent);
-- 6) com apontados (posição 1 de 3): só ele failed; os 2 voltam juntos (sem send_alone) e saem no próximo lote; a
--    recusa num lote já enviado não muda ninguém (applied false); a campanha termina com o lote split;
-- 7) relatório: motivo "E-mail inválido" e "Recusado pelo provedor"; null nos enviados; contagens da campanha;
-- 8) versões, atributos e privilégios (a recusa só service_role; email_is_reserved imutável).
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_terms text; v_w uuid; v_d uuid; v_t uuid; v_imp uuid; v_tg uuid;
  v_c1 uuid; v_c2 uuid; v_bad3 uuid;
  v_r jsonb; v_got jsonb := '{}'; v_e jsonb := '{}'; v_n int; v_used int;
  v_sha text := repeat('a', 64);
  v_ids uuid[];
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_campaign_batch_rejected') then
    raise exception 'PENDENTE: e-mail inválido e lote recusado ainda não aplicados (antes da 20270169120000)';
  end if;

  -- 1) a regra do domínio reservado
  select jsonb_object_agg(x.e, manywolf.email_is_reserved(x.e)) into v_got
  from unnest(array['a@example.com', 'a@sub.example.org', 'a@example.net', 'a@x.test', 'a@foo.invalid',
                    'a@x.example', 'a@foo.localhost', 'a@localhost', 'a@gmail.com', 'a@examples.com', 'a@mytest.com',
                    'a@example.com.br', 'a@test.com', 'a@notexample.com', 'a@foo.mytest']) x(e);
  if v_got is distinct from '{"a@example.com": true, "a@sub.example.org": true, "a@example.net": true,
       "a@x.test": true, "a@foo.invalid": true, "a@x.example": true, "a@foo.localhost": true, "a@localhost": true,
       "a@gmail.com": false, "a@examples.com": false, "a@mytest.com": false, "a@example.com.br": false,
       "a@test.com": false, "a@notexample.com": false, "a@foo.mytest": false}'::jsonb or manywolf.email_is_reserved(null) is distinct from false then
    raise exception 'FALHOU 1: reservado %', v_got;
  end if;

  -- montagem: workspace liberado, domínio verificado, 5 contatos com consentimento (3 bons, 2 reservados) na tag
  perform manywolf.email_send_gate_set('released');
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário com e-mail em auth.users para o teste'; end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms from manywolf.consent_terms t
  where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  perform manywolf.email_send_release(v_w, v_u);
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w, 'a-' || v_tag || '.com.br', v_tag || '-rs', 'verified', now()) returning id into v_d;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address)
  values (v_w, 'Loja', 'Rua 1, 10');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w, 'B30', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_t;
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w, v_u, 'b30.csv', repeat('a', 64), 100, 6, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_u, now(), 'v1', v_terms, 6) returning id into v_imp;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lista-b30') returning id into v_tg;
  with c as (
    insert into manywolf.contacts (workspace_id, name, email)
    select v_w, 'C' || x.n, x.e
    from unnest(array['ok1@x.com', 'ok2@y.com.br', 'ok3@gmail.com', 'bad1@example.com', 'bad2@sub.example.org'])
      with ordinality x(e, n)
    returning id, email),
  t as (insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) select v_w, c.id, v_tg from c)
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_w, c.id, v_imp, 'Formulário do site', v_u, now(), 'v1', v_terms, c.email from c;

  -- 2) estimativa, contagem da tag e agendamento
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_got := jsonb_build_object('estimativa', manywolf.email_campaign_estimate(v_w, array[v_tg], null),
    'tag', (select x -> 'contatos' from jsonb_array_elements(manywolf.email_audience_tags(v_w)) x
            where x ->> 'id' = v_tg::text));
  reset role;
  if v_got is distinct from jsonb_build_object('estimativa', '{"elegiveis": 3, "sem_consentimento": 0, "bloqueados": 0,
       "a_revisar": 0, "invalidos": 2}'::jsonb, 'tag', 3) then
    raise exception 'FALHOU 2: estimativa %', v_got;
  end if;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, tag_any)
  values (v_w, 'Teste', v_t, 'Assunto', 'scheduled', now() - interval '1 minute', array[v_tg]) returning id into v_c1;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c1, v_w, v_t, '<p>a</p>', 'a', '{}', 'Assunto', 'Loja', 'contato', 'Rua 1, 10', v_d);
  v_r := manywolf.email_campaign_start(v_c1);
  select jsonb_object_agg(split_part(r.email, '@', 1), r.status || ':' || coalesce(r.batch_no::text, '-')) into v_got
  from manywolf.email_campaign_recipients r where r.campaign_id = v_c1;
  if v_r ->> 'queued' <> '3' or v_got is distinct from '{"ok1": "queued:-", "ok2": "queued:-", "ok3": "queued:-",
       "bad1": "skipped_invalid:-", "bad2": "skipped_invalid:-"}'::jsonb
     or (select c.skipped_count from manywolf.email_campaigns c where c.id = v_c1) <> 2 then
    raise exception 'FALHOU 2: agendamento % %', v_r, v_got;
  end if;

  -- 3) reservado já na fila (de antes da B30) sai no claim como skipped_invalid
  insert into manywolf.contacts (workspace_id, name, email) values (v_w, 'C6', 'bad3@foo.test') returning id into v_bad3;
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  values (v_w, v_bad3, v_imp, 'Formulário do site', v_u, now(), 'v1', v_terms, 'bad3@foo.test');
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status,
    unsubscribe_token_hash)
  values (v_c1, v_w, v_bad3, 'bad3@foo.test', 'queued', md5(v_bad3::text) || md5(v_tag));
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  select to_jsonb(r.status) into v_got from manywolf.email_campaign_recipients r where r.contact_id = v_bad3;
  if v_r ->> 'status' <> 'claimed' or jsonb_array_length(v_r -> 'recipients') <> 3
     or v_got #>> '{}' <> 'skipped_invalid'
     or exists (select 1 from jsonb_array_elements(v_r -> 'recipients') x where x ->> 'email' like '%@foo.test') then
    raise exception 'FALHOU 3: claim % %', v_r ->> 'status', v_got;
  end if;

  -- 4) recusa sem apontados: todos de volta, um a um
  v_e := '{}';
  begin perform manywolf.email_campaign_batch_rejected(v_c1, 1, v_r ->> 'idempotency_key', 'x', null);
  exception when others then v_e := v_e || jsonb_build_object('sha', sqlstate); end;
  begin perform manywolf.email_campaign_batch_rejected(v_c1, 1, 'outra', v_sha, null);
  exception when others then v_e := v_e || jsonb_build_object('chave', sqlstate); end;
  begin perform manywolf.email_campaign_batch_rejected(v_c1, 1, v_r ->> 'idempotency_key', v_sha, array[100]);
  exception when others then v_e := v_e || jsonb_build_object('posicao', sqlstate); end;
  if v_e is distinct from '{"sha": "22023", "chave": "P0002", "posicao": "22023"}'::jsonb then
    raise exception 'FALHOU 4: entrada %', v_e;
  end if;
  v_used := (select q.used_today from manywolf.email_daily_quota(v_w) q);
  v_r := manywolf.email_campaign_batch_rejected(v_c1, 1, v_r ->> 'idempotency_key', v_sha, null);
  v_got := jsonb_build_object('r', v_r,
    'fila', (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.status = 'queued'
             and r.send_alone and r.batch_no is null and r.position is null and r.claimed_at is null
             and r.error_code is null),
    'lote', (select b.state || ':' || b.last_error_code from manywolf.email_campaign_batches b
             where b.campaign_id = v_c1 and b.batch_no = 1),
    'teto', v_used - (select q.used_today from manywolf.email_daily_quota(v_w) q),
    'de_novo', manywolf.email_campaign_batch_rejected(v_c1, 1, 'mw-camp-' || v_c1 || '-1', v_sha, null));
  begin perform manywolf.email_campaign_batch_rejected(v_c1, 1, 'mw-camp-' || v_c1 || '-1', repeat('b', 64), null);
  exception when others then v_got := v_got || jsonb_build_object('outro_corpo', sqlstate); end;
  if v_got is distinct from jsonb_build_object(
       'r', '{"applied": true, "state": "split", "failed": 0, "requeued": 3}'::jsonb, 'fila', 3,
       'lote', 'split:validation_error', 'teto', 3, 'de_novo', '{"applied": false, "state": "split"}'::jsonb,
       'outro_corpo', '22023') then
    raise exception 'FALHOU 4: recusa %', v_got;
  end if;

  -- 5) um a um: o 1º recusado fica failed; o 2º sai
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  if v_r ->> 'status' <> 'claimed' or jsonb_array_length(v_r -> 'recipients') <> 1 or (v_r ->> 'batch_no')::int <> 2 then
    raise exception 'FALHOU 5: 1º um a um %', v_r ->> 'status';
  end if;
  v_ids := array[(v_r -> 'recipients' -> 0 ->> 'id')::uuid];
  v_r := manywolf.email_campaign_batch_rejected(v_c1, 2, v_r ->> 'idempotency_key', v_sha, null);
  v_got := jsonb_build_object('r', v_r,
    'quem', (select r.status || ':' || r.error_code from manywolf.email_campaign_recipients r where r.id = v_ids[1]),
    'lote', (select b.state from manywolf.email_campaign_batches b where b.campaign_id = v_c1 and b.batch_no = 2),
    'falhas', (select c.failed_count from manywolf.email_campaigns c where c.id = v_c1));
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  if v_got is distinct from jsonb_build_object('r', '{"applied": true, "state": "failed", "failed": 1, "requeued": 0}'::jsonb,
       'quem', 'failed:validation_error', 'lote', 'failed', 'falhas', 1)
     or jsonb_array_length(v_r -> 'recipients') <> 1 or v_r -> 'recipients' -> 0 ->> 'id' = v_ids[1]::text then
    raise exception 'FALHOU 5: lote de 1 % %', v_got, v_r ->> 'status';
  end if;
  perform manywolf.email_campaign_batch_result(v_c1, 3, v_r ->> 'idempotency_key', v_sha, 'sent',
    jsonb_build_array('re_' || v_tag || '_1'), null);
  if (select r.status from manywolf.email_campaign_recipients r where r.id = (v_r -> 'recipients' -> 0 ->> 'id')::uuid)
     <> 'sent' then
    raise exception 'FALHOU 5: o 2º não saiu';
  end if;

  -- 6) com apontado (posição 1 de 3)
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, tag_any)
  values (v_w, 'Teste 2', v_t, 'Assunto', 'scheduled', now() - interval '1 minute', array[v_tg]) returning id into v_c2;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c2, v_w, v_t, '<p>a</p>', 'a', '{}', 'Assunto', 'Loja', 'contato', 'Rua 1, 10', v_d);
  perform manywolf.email_campaign_start(v_c2);
  v_r := manywolf.email_campaign_claim_batch(v_c2);
  v_ids := array[(v_r -> 'recipients' -> 1 ->> 'id')::uuid];
  v_r := manywolf.email_campaign_batch_rejected(v_c2, 1, v_r ->> 'idempotency_key', v_sha, array[1]);
  v_got := jsonb_build_object('r', v_r,
    'apontado', (select r.status || ':' || r.error_code from manywolf.email_campaign_recipients r where r.id = v_ids[1]),
    'juntos', (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id = v_c2
               and r.status = 'queued' and not r.send_alone));
  v_r := manywolf.email_campaign_claim_batch(v_c2);
  if v_got is distinct from jsonb_build_object('r', '{"applied": true, "state": "split", "failed": 1, "requeued": 2}'::jsonb,
       'apontado', 'failed:validation_error', 'juntos', 2) or jsonb_array_length(v_r -> 'recipients') <> 2 then
    raise exception 'FALHOU 6: apontado % %', v_got, v_r ->> 'status';
  end if;
  perform manywolf.email_campaign_batch_result(v_c2, 2, v_r ->> 'idempotency_key', v_sha, 'sent',
    jsonb_build_array('re_' || v_tag || '_2', 're_' || v_tag || '_3'), null);
  v_got := jsonb_build_object('enviado', manywolf.email_campaign_batch_rejected(v_c2, 2, v_r ->> 'idempotency_key', v_sha,
      array[0]));
  v_got := v_got || jsonb_build_object(
    'sent', (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id = v_c2 and r.status = 'sent'),
    'fim', manywolf.email_campaign_claim_batch(v_c2));
  v_got := v_got || jsonb_build_object('finish', manywolf.email_campaign_finish(v_c2) -> 'finished');
  if v_got is distinct from jsonb_build_object('enviado', '{"applied": false, "state": "sent"}'::jsonb, 'sent', 2,
       'fim', '{"status": "empty"}'::jsonb, 'finish', true) then
    raise exception 'FALHOU 6: já enviado %', v_got;
  end if;

  -- 7) relatório e contagens
  set local role authenticated;
  v_r := manywolf.email_campaign_report(v_w, v_c1, 100, null);
  reset role;
  select jsonb_object_agg(split_part(x ->> 'email', '@', 1), coalesce(x ->> 'motivo', '-')) into v_got
  from jsonb_array_elements(v_r -> 'contatos') x where x ->> 'status' in ('skipped_invalid', 'failed', 'sent');
  if v_got is distinct from jsonb_build_object('bad1', 'E-mail inválido', 'bad2', 'E-mail inválido',
       'bad3', 'E-mail inválido', split_part((select r.email from manywolf.email_campaign_recipients r
                                              where r.campaign_id = v_c1 and r.status = 'failed'), '@', 1),
       'Recusado pelo provedor',
       split_part((select r.email from manywolf.email_campaign_recipients r
                   where r.campaign_id = v_c1 and r.status = 'sent'), '@', 1), '-')
     or (select c.skipped_count || '/' || c.failed_count || '/' || c.sent_count from manywolf.email_campaigns c
         where c.id = v_c1) <> '3/1/1' then
    raise exception 'FALHOU 7: relatório %', v_got;
  end if;

  -- 8) versões, atributos e privilégios
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_campaign_audience', 'email_campaign_estimate',
    'email_campaign_claim_batch', 'email_campaign_report', 'email_campaign_batch_rejected')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 5 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('email_campaign_audience', 'email_campaign_estimate',
                    'email_campaign_claim_batch', 'email_campaign_report', 'email_campaign_batch_rejected',
                    'email_is_reserved')) <> 6
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_is_reserved' and p.provolatile = 'i'
                      and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 8: versões ou atributos: %', v_n;
  end if;
  if not has_function_privilege('service_role', 'manywolf.email_campaign_batch_rejected(uuid, int, text, text, int[])',
         'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_batch_rejected(uuid, int, text, text, int[])',
         'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_batch_rejected(uuid, int, text, text, int[])', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_report(uuid, uuid, int, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_estimate(uuid, uuid[], uuid[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_claim_batch(uuid)', 'execute') then
    raise exception 'FALHOU 8: privilégios';
  end if;

  raise exception 'OK: B30: domínio reservado como inválido; estimativa e tag sem eles; agendamento e claim com skipped_invalid; lote recusado sem apontados volta um a um e com apontado só ele falha; quem já saiu não muda; motivo no relatório; versões e privilégios (rollback proposital)';
end
$$;
