-- Variáveis congeladas e lote pelo tamanho (B5.4b2, 20261116120000). Antes dela: PENDENTE. Depois: o claim grava as
-- variáveis do contato no destinatário na 1ª montagem do lote; contato editado entre 2 tentativas não muda o payload
-- (o mesmo payload_sha256 é aceito); modelo pequeno dá lote de 100 como antes; modelo grande dá lote menor, cortado
-- pelo teto de 25 MB (com o próximo ele passaria); um e-mail sozinho acima do teto sai num lote só dele (failed só
-- ele, os outros seguem); lote antigo sem variáveis é congelado na repetição; uma versão, SECURITY DEFINER e
-- search_path vazio; a auxiliar sem grant. Gate aberto só dentro da transação (desfeita no fim). Cada chamada guarda o
-- resultado numa variável; a leitura vem no comando seguinte. Tudo como postgres (as RPCs são internas).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_pre text := substr(md5(random()::text), 1, 8);
  v_ws uuid; v_dom uuid; v_imp uuid; v_terms_sha text; v_f_plano uuid; v_f_big uuid;
  c_e1 uuid; c_e2 uuid; c_m1 uuid; c_m2 uuid; c_m3 uuid; c_l uuid;
  v_ce uuid; v_cs uuid; v_cb uuid; v_cm uuid; v_cl uuid;
  v_p1 jsonb; v_p2 jsonb; v_r jsonb; v_r2 jsonb; v_r3 jsonb;
  v_vars jsonb;
  v_n int; v_sum bigint; v_next bigint;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_recipient_variables') then
    raise exception 'PENDENTE: variáveis congeladas e lote pelo tamanho ainda não aplicados (antes da 20261116120000)';
  end if;

  -- 0) montagem: workspace com domínio verificado, importação com consentimento, campos plano e big, gate aberto
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms_sha from manywolf.consent_terms t
  where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_ws') returning id into v_ws;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_ws, 'v-' || v_tag || '.com.br', v_tag || '-rs', 'verified', now()) returning id into v_dom;
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_ws, gen_random_uuid(), 'b5_4b2.csv', repeat('a', 64), 100, 120, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', gen_random_uuid(), now(), 'v1', v_terms_sha, 120) returning id into v_imp;
  insert into manywolf.custom_fields (workspace_id, key, label) values (v_ws, 'plano', 'Plano') returning id into v_f_plano;
  insert into manywolf.custom_fields (workspace_id, key, label) values (v_ws, 'big', 'Grande') returning id into v_f_big;
  insert into manywolf.contacts (workspace_id, name, first_name, email) values (v_ws, 'Ana Souza', 'Ana', 'e1@x.com')
    returning id into c_e1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_ws, 'Bia Lima', 'e2@x.com') returning id into c_e2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_ws, 'M1', 'm1@x.com') returning id into c_m1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_ws, 'M2', 'm2@x.com') returning id into c_m2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_ws, 'M3', 'm3@x.com') returning id into c_m3;
  insert into manywolf.contacts (workspace_id, name, first_name, email) values (v_ws, 'Lia', 'Lia', 'l1@x.com')
    returning id into c_l;
  insert into manywolf.contacts (workspace_id, name, email)
  select v_ws, 'G' || g, 'g' || g || '@x.com' from generate_series(1, 101) g;
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_ws, c.id, v_imp, 'Formulário do site', gen_random_uuid(), now(), 'v1', v_terms_sha, c.email
  from manywolf.contacts c where c.workspace_id = v_ws;
  insert into manywolf.contact_field_values (workspace_id, contact_id, field_id, value) values
    (v_ws, c_e1, v_f_plano, '"ouro"'), (v_ws, c_m2, v_f_big, to_jsonb(repeat('x', 25000001)));
  -- B23 (20270136120000): o open deixou de existir; com ela, released (sem ela, open como antes)
  perform manywolf.email_send_gate_set(case when to_regclass('manywolf.email_send_releases') is null then 'open'
    else 'released' end);
  if to_regclass('manywolf.email_send_releases') is not null then
    execute 'insert into manywolf.email_send_releases (workspace_id) select w.id from manywolf.workspaces w '
      || 'where w.name like $1 on conflict do nothing' using '%' || v_tag || '%';
  end if;

  -- 1) contato editado entre 2 tentativas: o retry devolve o mesmo payload (fora status e attempts) e o mesmo sha vale
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_ws, 'Edita', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_ce;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_ce, v_ws, gen_random_uuid(), '<p>Oi {{first_name}} {{custom.plano}}</p>', 'Oi', array['first_name', 'custom.plano'],
    'Assunto', 'Loja', 'contato', 'Rua A, 1', v_dom);
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_ce, v_ws, c_e1, 'e1@x.com', encode(sha256(convert_to(v_tag || 'e1', 'UTF8')), 'hex')),
         (v_ce, v_ws, c_e2, 'e2@x.com', encode(sha256(convert_to(v_tag || 'e2', 'UTF8')), 'hex'));
  v_p1 := manywolf.email_campaign_claim_batch(v_ce);
  v_r := manywolf.email_campaign_batch_result(v_ce, 1, 'mw-camp-' || v_ce::text || '-1', repeat('a', 64), 'transient',
    null, 'timeout');
  update manywolf.contacts set first_name = 'Outra', name = 'Outra Pessoa' where id = c_e1;
  update manywolf.contact_field_values set value = '"prata"' where contact_id = c_e1 and field_id = v_f_plano;
  update manywolf.email_campaign_batches set next_attempt_at = now() - interval '1 second'
  where campaign_id = v_ce and batch_no = 1;
  v_p2 := manywolf.email_campaign_claim_batch(v_ce);
  v_r2 := manywolf.email_campaign_batch_result(v_ce, 1, 'mw-camp-' || v_ce::text || '-1', repeat('a', 64), 'sent',
    '["re_1", "re_2"]', null);
  select r.variables into v_vars from manywolf.email_campaign_recipients r where r.campaign_id = v_ce and r.contact_id = c_e1;
  if v_p1->>'status' <> 'claimed' or v_p2->>'status' <> 'retry'
     or (v_p1 - array['status', 'attempts']) is distinct from (v_p2 - array['status', 'attempts'])
     or jsonb_array_length(v_p2->'recipients') <> 2
     or v_vars is distinct from '{"first_name": "Ana", "name": "Ana Souza", "custom": {"plano": {"type": "text", "value": "ouro"}}}'::jsonb
     or (select r->>'first_name' from jsonb_array_elements(v_p2->'recipients') r where r->>'email' = 'e1@x.com') <> 'Ana'
     or (select r->'custom' from jsonb_array_elements(v_p2->'recipients') r where r->>'email' = 'e1@x.com')
        is distinct from '{"plano": {"type": "text", "value": "ouro"}}'::jsonb
     or v_r is distinct from '{"applied": true, "state": "retry"}'::jsonb
     or v_r2 is distinct from '{"applied": true, "state": "sent"}'::jsonb then
    raise exception 'FALHOU 1: contato editado % % %', v_p2, v_r, v_r2;
  end if;

  -- 2) modelo pequeno: lote de 100 como antes; o 101º fica na fila
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_ws, 'Pequena', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_cs;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_cs, v_ws, gen_random_uuid(), '<p>Oi</p>', 'Oi', '{}', 'Assunto', 'Loja', 'contato', 'Rua A, 1', v_dom);
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  select v_cs, v_ws, c.id, c.email, encode(sha256(convert_to(v_tag || 's' || c.email, 'UTF8')), 'hex')
  from manywolf.contacts c where c.workspace_id = v_ws and c.name like 'G%';
  v_r := manywolf.email_campaign_claim_batch(v_cs);
  select count(*) into v_n from manywolf.email_campaign_recipients r
  where r.campaign_id = v_cs and r.batch_no = 1 and r.status = 'sending' and r.variables is not null;
  if v_r->>'status' <> 'claimed' or jsonb_array_length(v_r->'recipients') <> 100 or v_n <> 100
     or (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id = v_cs and r.status = 'queued') <> 1 then
    raise exception 'FALHOU 2: modelo pequeno (% no lote, % gravados)', jsonb_array_length(v_r->'recipients'), v_n;
  end if;

  -- 3) modelo de 1 MB: lote menor que 100, o maior que cabe em 25 MB (com o próximo da fila passaria)
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_ws, 'Grande', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_cb;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_cb, v_ws, gen_random_uuid(), '<p>' || repeat('x', 1000000) || '</p>', 'x', '{}', 'Assunto', 'Loja', 'contato',
    'Rua A, 1', v_dom);
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  select v_cb, v_ws, c.id, c.email, encode(sha256(convert_to(v_tag || 'b' || c.email, 'UTF8')), 'hex')
  from manywolf.contacts c where c.workspace_id = v_ws and c.name like 'G%';
  v_r := manywolf.email_campaign_claim_batch(v_cb);
  select count(*), sum(octet_length(s.html) + octet_length(s.text) + 4000 + octet_length(r.variables::text))
  into v_n, v_sum
  from manywolf.email_campaign_recipients r join manywolf.email_campaign_snapshots s on s.campaign_id = r.campaign_id
  where r.campaign_id = v_cb and r.batch_no = 1;
  select octet_length(s.html) + octet_length(s.text) + 4000
         + octet_length(manywolf.email_recipient_variables(r.contact_id, r.workspace_id, s.variables)::text)
  into v_next
  from manywolf.email_campaign_recipients r join manywolf.email_campaign_snapshots s on s.campaign_id = r.campaign_id
  where r.campaign_id = v_cb and r.status = 'queued' order by r.id limit 1;
  if v_r->>'status' <> 'claimed' or jsonb_array_length(v_r->'recipients') <> v_n or v_n < 1 or v_n >= 100
     or v_sum > 25000000 or v_sum + v_next <= 25000000 then
    raise exception 'FALHOU 3: modelo grande (% no lote, % bytes, próximo %)', v_n, v_sum, v_next;
  end if;

  -- 4) um e-mail sozinho acima do teto (custom.big de 25 MB em M2): M1 sai num lote, M2 num lote só dele (failed só
  -- ele, como a Edge faz com lote_grande) e M3 no seguinte. Ids com o mesmo prefixo fixam a ordem da fila
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_ws, 'Mista', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_cm;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_cm, v_ws, gen_random_uuid(), '<p>{{custom.big}}</p>', 'x', array['custom.big'], 'Assunto', 'Loja', 'contato',
    'Rua A, 1', v_dom);
  insert into manywolf.email_campaign_recipients (id, campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values ((v_pre || '-0000-4000-8000-000000000001')::uuid, v_cm, v_ws, c_m1, 'm1@x.com',
          encode(sha256(convert_to(v_tag || 'm1', 'UTF8')), 'hex')),
         ((v_pre || '-0000-4000-8000-000000000002')::uuid, v_cm, v_ws, c_m2, 'm2@x.com',
          encode(sha256(convert_to(v_tag || 'm2', 'UTF8')), 'hex')),
         ((v_pre || '-0000-4000-8000-000000000003')::uuid, v_cm, v_ws, c_m3, 'm3@x.com',
          encode(sha256(convert_to(v_tag || 'm3', 'UTF8')), 'hex'));
  v_r := manywolf.email_campaign_claim_batch(v_cm);
  v_r2 := manywolf.email_campaign_batch_result(v_cm, 1, 'mw-camp-' || v_cm::text || '-1', repeat('a', 64), 'sent',
    '["re_m1"]', null);
  v_r3 := manywolf.email_campaign_claim_batch(v_cm);
  if v_r->>'status' <> 'claimed' or jsonb_array_length(v_r->'recipients') <> 1 or v_r->'recipients'->0->>'email' <> 'm1@x.com'
     or v_r3->>'status' <> 'claimed' or jsonb_array_length(v_r3->'recipients') <> 1
     or v_r3->'recipients'->0->>'email' <> 'm2@x.com'
     or octet_length(v_r3->'recipients'->0->'custom'->'big'->>'value') <> 25000001 then
    raise exception 'FALHOU 4: lotes de M1 e M2 (% e % no lote)', jsonb_array_length(v_r->'recipients'),
      jsonb_array_length(v_r3->'recipients');
  end if;
  v_r := manywolf.email_campaign_batch_result(v_cm, 2, 'mw-camp-' || v_cm::text || '-2', repeat('b', 64), 'failed', null,
    'lote_grande');
  v_r2 := manywolf.email_campaign_claim_batch(v_cm);
  if v_r is distinct from '{"applied": true, "state": "failed"}'::jsonb
     or v_r2->>'status' <> 'claimed' or jsonb_array_length(v_r2->'recipients') <> 1
     or v_r2->'recipients'->0->>'email' <> 'm3@x.com'
     or (select jsonb_object_agg(r.email, r.status) from manywolf.email_campaign_recipients r where r.campaign_id = v_cm)
        is distinct from '{"m1@x.com": "sent", "m2@x.com": "failed", "m3@x.com": "sending"}'::jsonb then
    raise exception 'FALHOU 4: failed só M2 % %', v_r, v_r2;
  end if;

  -- 5) lote montado antes da B5.4b2 (sem variáveis): a repetição congela e usa o contato daquele momento
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_ws, 'Antiga', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_cl;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_cl, v_ws, gen_random_uuid(), '<p>{{first_name}}</p>', 'x', array['first_name'], 'Assunto', 'Loja', 'contato',
    'Rua A, 1', v_dom);
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key, state, attempts,
    next_attempt_at)
  values (v_cl, 1, v_ws, 'mw-camp-' || v_cl::text || '-1', 'retry', 1, now() - interval '1 second');
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no, position,
    unsubscribe_token_hash, claimed_at)
  values (v_cl, v_ws, c_l, 'l1@x.com', 'sending', 1, 0, encode(sha256(convert_to(v_tag || 'l1', 'UTF8')), 'hex'), now());
  v_r := manywolf.email_campaign_claim_batch(v_cl);
  if v_r->>'status' <> 'retry' or v_r->'recipients'->0->>'first_name' <> 'Lia'
     or (select r.variables from manywolf.email_campaign_recipients r where r.campaign_id = v_cl)
        is distinct from '{"first_name": "Lia", "name": "Lia", "custom": {}}'::jsonb then
    raise exception 'FALHOU 5: lote antigo %', v_r;
  end if;

  -- 6) uma versão de cada, SECURITY DEFINER, search_path vazio; a auxiliar sem grant; o check da coluna
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('email_campaign_claim_batch', 'email_campaign_batch_payload', 'email_recipient_variables')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 3
     or has_function_privilege('service_role', 'manywolf.email_recipient_variables(uuid, uuid, text[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_recipient_variables(uuid, uuid, text[])', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_campaign_claim_batch(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_claim_batch(uuid)', 'execute')
     or not exists (select 1 from pg_catalog.pg_constraint c
                    where c.conname = 'email_campaign_recipients_variables_check') then
    raise exception 'FALHOU 6: versões, atributos ou grants (%)', v_n;
  end if;

  raise exception 'OK: B5.4b2: contato editado entre 2 tentativas com o mesmo payload e o mesmo sha aceito; modelo pequeno com lote de 100; modelo de 1 MB com lote menor, o maior que cabe em 25 MB; e-mail sozinho acima do teto num lote só dele (failed só ele, os outros seguem); lote antigo congelado na repetição; uma versão de cada, SECURITY DEFINER e search_path vazio; auxiliar sem grant (rollback proposital)';
end
$$;
