-- Envio da venda ao Meta (B20b, 20270130120000). Antes dela: PENDENTE. Depois:
-- a) configuração: meta_capi_get (todo papel; nunca o token) e meta_capi_set (só admin): P0002 (de fora), 42501
--    (editor), 22023 (pixel, token, código de teste, ligar sem token, ligar sem o aceite); o token no Vault
--    mw_meta_capi_<workspace>; o aceite com quem e quando, que não se desfaz;
-- b) a venda que chega a paid grava o envio e o job meta_capi na mesma transação (nova paga, pending que vira paid);
--    o reembolso não grava nada; venda que nasce reembolsada ou pendente que vira reembolso não vai; sem dado, mais de 7 dias, desligado e sem aceite
--    ficam skipped sem job; o payload do job só com a venda;
-- c) worker: meta_capi_prepare (dono pelo claim_token; send com o token e o evento; desligado no meio = skipped);
--    meta_capi_finish sent, retry (backoff; esgotado = failed), failed, paused (190: token_invalido, job estacionado sem
--    contar a tentativa; outro job do workspace também estaciona; token novo solta); paused e failed na mesma rodada,
--    nas duas ordens: fica o código do 190; 22023 no código fora do formato;
-- d) meta_capi_resend: P0002, 42501 (agent), 22023 (não failed); failed volta à fila com o mesmo job;
-- e) sales_list com o estado do envio; isolamento entre workspaces;
-- f) versões, atributos, privilégios e o cron mw-meta-capi.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo. Os jobs do teste vão a
-- running por update direto (nunca pela claim_jobs, que pegaria jobs de verdade do banco).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid;
  v_s1 uuid; v_s2 uuid; v_s3 uuid;
  v_e jsonb := '{}';
  v_got jsonb; v_g2 jsonb; v_r jsonb;
  v_token text := 'EAAtoken' || md5(random()::text) || md5(random()::text);
  v_token2 text := 'EAAnovo' || md5(random()::text) || md5(random()::text);
  v_paid uuid; v_pend uuid; v_refd uuid; v_nodata uuid; v_fbp uuid; v_old uuid; v_off uuid; v_noack uuid;
  v_a uuid; v_b uuid; v_c uuid; v_d uuid; v_f uuid;
  v_ct uuid;
  v_job record;
  v_job2 record;
  v_i int;
  v_ret text;
  v_t0 timestamptz := date_trunc('minute', now()) - interval '1 hour';
begin
  if not exists (select 1 from information_schema.tables where table_schema = 'manywolf'
                 and table_name = 'meta_capi_settings') then
    raise exception 'PENDENTE: envio ao Meta ainda não aplicado (antes da 20270130120000)';
  end if;

  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u, 'admin'), (v_w3, v_u, 'admin');

  -- a) configuração como admin
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_got := manywolf.meta_capi_get(v_w1);
  begin perform manywolf.meta_capi_get(v_w2);
  exception when others then v_e := v_e || jsonb_build_object('get_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_set(v_w2, '1234567890', null, false, null, false);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_set(v_w1, '12a45', null, false, null, false);
  exception when others then v_e := v_e || jsonb_build_object('pixel', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_set(v_w1, '1234567890', 'curto demais', false, null, false);
  exception when others then v_e := v_e || jsonb_build_object('token', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_set(v_w1, '1234567890', null, false, 'TEST 1', false);
  exception when others then v_e := v_e || jsonb_build_object('codigo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_set(v_w1, '1234567890', null, true, null, true);
  exception when others then v_e := v_e || jsonb_build_object('sem_token', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_set(v_w1, '1234567890', v_token, true, null, false);
  exception when others then v_e := v_e || jsonb_build_object('sem_aceite', sqlstate || ' ' || sqlerrm); end;
  -- salvo sem ligar (sem token e sem aceite): o w3 fica "sem_aceite"
  v_g2 := manywolf.meta_capi_set(v_w3, ' 1234567890 ', null, false, '', false);
  v_r := manywolf.meta_capi_set(v_w1, '1234567890', ' ' || v_token || ' ', true, 'TEST12345', true);
  reset role;
  if v_got is distinct from jsonb_build_object('configurado', false, 'pixel_id', null, 'token_definido', false,
       'enabled', false, 'test_event_code', null, 'legal_ack_at', null, 'legal_ack_by', null, 'status', 'ok',
       'last_error_code', null, 'last_error_at', null, 'last_ok_at', null)
     or v_e is distinct from jsonb_build_object(
       'get_fora', 'P0002 Workspace não encontrado.',
       'fora', 'P0002 Workspace não encontrado.',
       'pixel', '22023 Informe o ID do conjunto de dados (só números).',
       'token', '22023 Token inválido. Gere o token no Gerenciador de Eventos e cole de novo.',
       'codigo', '22023 Código de teste inválido.',
       'sem_token', '22023 Para ligar, informe o token.',
       'sem_aceite', '22023 Para ligar, confirme a base legal.')
     or v_g2 ->> 'pixel_id' <> '1234567890' or (v_g2 ->> 'token_definido')::boolean or (v_g2 ->> 'enabled')::boolean
     or v_g2 -> 'test_event_code' <> 'null'::jsonb or v_g2 -> 'legal_ack_at' <> 'null'::jsonb
     or not (v_r ->> 'enabled')::boolean or not (v_r ->> 'token_definido')::boolean or v_r ->> 'status' <> 'ok'
     or v_r ->> 'test_event_code' <> 'TEST12345' or v_r ->> 'legal_ack_by' <> v_u::text or v_r -> 'legal_ack_at' = 'null'::jsonb
     or v_r::text like '%' || v_token || '%' or v_r ? 'token' or v_r ? 'token_vault_id'
     -- o valor pela vault.decrypted_secrets (no Supabase, vault.secrets.secret é o cifrado), como a meta_capi_prepare
     or (select v.decrypted_secret from vault.decrypted_secrets v where v.name = 'mw_meta_capi_' || v_w1)
       is distinct from v_token
     or (select count(*) from vault.secrets v where v.name like 'mw_meta_capi_' || v_w3 || '%') <> 0 then
    raise exception 'FALHOU a: configuração % % % %', v_got, v_e, v_g2, v_r - 'legal_ack_at';
  end if;
  -- o editor não configura; o viewer lê (sem o token); o aceite não se desfaz
  v_e := '{}';
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_u;
  set local role authenticated;
  begin perform manywolf.meta_capi_set(v_w1, '1234567890', null, false, null, false);
  exception when others then v_e := v_e || jsonb_build_object('editor', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_u;
  set local role authenticated;
  v_got := manywolf.meta_capi_get(v_w1);
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_u;
  set local role authenticated;
  v_g2 := manywolf.meta_capi_set(v_w1, '1234567890', null, true, 'TEST12345', false);
  reset role;
  if v_e is distinct from jsonb_build_object('editor', '42501 Só o admin do workspace pode configurar o Meta.')
     or v_got ->> 'pixel_id' <> '1234567890' or v_got::text like '%' || v_token || '%'
     or not (v_g2 ->> 'enabled')::boolean or v_g2 ->> 'legal_ack_at' is distinct from v_r ->> 'legal_ack_at'
     or (select count(*) from vault.secrets v where v.name = 'mw_meta_capi_' || v_w1) <> 1 then
    raise exception 'FALHOU a2: papéis ou aceite % %', v_e, v_g2 - 'legal_ack_at';
  end if;

  -- b) a venda que chega a paid
  insert into manywolf.sales_sources (workspace_id, name) values (v_w1, 'Fonte 1') returning id into v_s1;
  insert into manywolf.sales_sources (workspace_id, name) values (v_w2, 'Fonte 2') returning id into v_s2;
  insert into manywolf.sales_sources (workspace_id, name) values (v_w3, 'Fonte 3') returning id into v_s3;
  v_paid := (manywolf.sales_ingest(v_s1, 'e1', 'P-1', 'paid', 19790, 'BRL', v_t0, 'paga+' || v_tag || '@example.com',
    '+5581987654321', 'Cliente', '{"source": "wolflow"}', '{"fbc": "fb.1.1700000000.abc", "ip": "203.0.113.9"}')
    ->> 'sale_id')::uuid;
  perform manywolf.sales_ingest(v_s1, 'e2', 'P-1', 'refunded', 19790, 'BRL', v_t0 + interval '5 minutes',
    null, null, null, null, null);
  v_pend := (manywolf.sales_ingest(v_s1, 'e3', 'P-2', 'pending', 5000, 'USD', v_t0, 'pend+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  v_got := jsonb_build_object('pendente', (select count(*) from manywolf.meta_capi_sends m where m.sale_id = v_pend));
  perform manywolf.sales_ingest(v_s1, 'e4', 'P-2', 'paid', 5000, 'USD', v_t0 + interval '2 minutes',
    null, null, null, null, null);
  v_refd := (manywolf.sales_ingest(v_s1, 'e5', 'P-3', 'refunded', 100, 'BRL', v_t0, 'refd+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  -- pendente que vira reembolso sem passar por paid: nada
  v_c := (manywolf.sales_ingest(v_s1, 'e11', 'P-9', 'pending', 100, 'BRL', v_t0, 'c+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  perform manywolf.sales_ingest(v_s1, 'e12', 'P-9', 'refunded', 100, 'BRL', v_t0 + interval '1 minute',
    null, null, null, null, null);
  v_nodata := (manywolf.sales_ingest(v_s1, 'e6', 'P-4', 'paid', 100, 'BRL', v_t0, null, null, null, null,
    '{"ip": "203.0.113.9"}') ->> 'sale_id')::uuid;
  v_fbp := (manywolf.sales_ingest(v_s1, 'e7', 'P-5', 'paid', 100, 'BRL', v_t0, null, null, null, null,
    '{"fbp": "fb.1.1700000000.123"}') ->> 'sale_id')::uuid;
  v_old := (manywolf.sales_ingest(v_s1, 'e8', 'P-6', 'paid', 100, 'BRL', now() - interval '8 days',
    'velha+' || v_tag || '@example.com', null, null, null, null) ->> 'sale_id')::uuid;
  v_off := (manywolf.sales_ingest(v_s2, 'e1', 'P-1', 'paid', 100, 'BRL', v_t0, 'w2+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  v_noack := (manywolf.sales_ingest(v_s3, 'e1', 'P-1', 'paid', 100, 'BRL', v_t0, 'w3+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  v_got := v_got || (select jsonb_object_agg(x.k, coalesce(m.status || coalesce(':' || m.skip_reason, ''), '-')
      || '/' || (select count(*) from manywolf.jobs j where j.kind = 'meta_capi'
                   and j.dedupe_key = 'meta_capi:' || x.id::text))
    from (values ('paga', v_paid), ('pendente_paga', v_pend), ('nasce_reembolso', v_refd),
                 ('pendente_reembolso', v_c), ('sem_dado', v_nodata),
                 ('so_fbp', v_fbp), ('velha', v_old), ('desligado', v_off), ('sem_aceite', v_noack)) x(k, id)
    left join manywolf.meta_capi_sends m on m.sale_id = x.id);
  if v_got is distinct from jsonb_build_object('pendente', 0, 'paga', 'pending/1', 'pendente_paga', 'pending/1',
       'nasce_reembolso', '-/0', 'pendente_reembolso', '-/0', 'sem_dado', 'skipped:sem_dado/0', 'so_fbp', 'pending/1',
       'velha', 'skipped:mais_de_7_dias/0', 'desligado', 'skipped:desligado/0', 'sem_aceite', 'skipped:sem_aceite/0')
     or (select j.payload from manywolf.jobs j where j.dedupe_key = 'meta_capi:' || v_paid)
       is distinct from jsonb_build_object('sale_id', v_paid)
     or (select j.workspace_id from manywolf.jobs j where j.dedupe_key = 'meta_capi:' || v_paid) <> v_w1
     or (select m.event_id from manywolf.meta_capi_sends m where m.sale_id = v_paid) <> v_paid::text then
    raise exception 'FALHOU b: enfileiramento %', v_got;
  end if;

  -- c) worker: send, sent
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
    locked_at = now() where j.dedupe_key = 'meta_capi:' || v_paid returning j.id, j.claim_token into v_job;
  v_got := manywolf.meta_capi_prepare(v_job.id, gen_random_uuid());
  v_r := manywolf.meta_capi_prepare(v_job.id, v_job.claim_token);
  if v_got is distinct from '{"action": "not_owner"}'::jsonb
     or v_r ->> 'action' <> 'send' or v_r ->> 'pixel_id' <> '1234567890' or v_r ->> 'token' <> v_token
     or v_r ->> 'test_event_code' <> 'TEST12345'
     or (v_r -> 'event') - 'event_time' - 'contact_id' is distinct from jsonb_build_object('event_id', v_paid::text,
       'email', 'paga+' || v_tag || '@example.com', 'phone', '+5581987654321', 'fbc', 'fb.1.1700000000.abc',
       'fbp', null, 'ip', '203.0.113.9', 'user_agent', null, 'page_url', null, 'amount_minor', 19790,
       'currency', 'BRL', 'order_id', 'P-1')
     or (v_r -> 'event' ->> 'event_time')::timestamptz <> v_t0
     or (v_r -> 'event' ->> 'contact_id')::uuid is distinct from (select s.contact_id from manywolf.sales s where s.id = v_paid)
     or (select m.attempts from manywolf.meta_capi_sends m where m.sale_id = v_paid) <> 1 then
    raise exception 'FALHOU c1: prepare % %', v_got, v_r - 'token';
  end if;
  v_ret := manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'sent', null, 'AbC_1-x');
  v_got := jsonb_build_object('sent', v_ret,
    'de_novo', manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'sent', null, 'AbC_1-x'));
  if v_got is distinct from '{"sent": "sent", "de_novo": "not_owner"}'::jsonb
     or (select j.status from manywolf.jobs j where j.id = v_job.id) <> 'done'
     or not exists (select 1 from manywolf.meta_capi_sends m where m.sale_id = v_paid and m.status = 'sent'
                    and m.sent_at is not null and m.fbtrace_id = 'AbC_1-x' and m.last_error_code is null)
     or (select m.last_ok_at from manywolf.meta_capi_settings m where m.workspace_id = v_w1) is null then
    raise exception 'FALHOU c2: sent %', v_got;
  end if;

  -- retry (passageiro): o job volta com backoff; esgotado: failed. failed (permanente): dead na hora
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
    locked_at = now() where j.dedupe_key = 'meta_capi:' || v_pend returning j.id, j.claim_token into v_job;
  perform manywolf.meta_capi_prepare(v_job.id, v_job.claim_token);
  v_ret := manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'retry', 'meta:rate_limit:4:-:http_400', null);
  v_got := jsonb_build_object('retry', v_ret, 'job', (select j.status || ':' || (j.next_run_at > now())::text
    from manywolf.jobs j where j.id = v_job.id), 'envio', (select m.status || ':' || m.last_error_code
    from manywolf.meta_capi_sends m where m.sale_id = v_pend));
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.max_attempts,
    locked_at = now() where j.id = v_job.id returning j.id, j.claim_token into v_job;
  perform manywolf.meta_capi_prepare(v_job.id, v_job.claim_token);
  v_ret := manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'retry', 'http_503', null);
  v_got := v_got || jsonb_build_object('esgotado', v_ret,
    'job_esgotado', (select j.status from manywolf.jobs j where j.id = v_job.id),
    'envio_esgotado', (select m.status || ':' || m.last_error_code from manywolf.meta_capi_sends m where m.sale_id = v_pend));
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
    locked_at = now() where j.dedupe_key = 'meta_capi:' || v_fbp returning j.id, j.claim_token into v_job;
  perform manywolf.meta_capi_prepare(v_job.id, v_job.claim_token);
  v_ret := manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'failed', 'meta:invalid_param:100:-:http_400', null);
  v_got := v_got || jsonb_build_object('failed', v_ret,
    'job_failed', (select j.status from manywolf.jobs j where j.id = v_job.id),
    'envio_failed', (select m.status from manywolf.meta_capi_sends m where m.sale_id = v_fbp));
  v_e := '{}';
  begin perform manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'failed', 'Invalid OAuth token', null);
  exception when others then v_e := v_e || jsonb_build_object('codigo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'sent', 'http_500', null);
  exception when others then v_e := v_e || jsonb_build_object('sent_com_erro', sqlstate || ' ' || sqlerrm); end;
  if v_got is distinct from jsonb_build_object('retry', 'pending', 'job', 'pending:true',
       'envio', 'pending:meta:rate_limit:4:-:http_400', 'esgotado', 'failed', 'job_esgotado', 'dead',
       'envio_esgotado', 'failed:http_503', 'failed', 'failed', 'job_failed', 'dead', 'envio_failed', 'failed')
     or v_e is distinct from jsonb_build_object('codigo', '22023 Resultado inválido.',
       'sent_com_erro', '22023 Resultado inválido.')
     or (select j.last_error from manywolf.jobs j where j.id = v_job.id) <> 'meta_capi: meta:invalid_param:100:-:http_400'
     or (select m.last_error_code from manywolf.meta_capi_settings m where m.workspace_id = v_w1)
       <> 'meta:invalid_param:100:-:http_400' then
    raise exception 'FALHOU c3: retry e failed % %', v_got, v_e;
  end if;

  -- paused (190): token_invalido; o job estaciona sem contar a tentativa; outro job do workspace também; token novo solta
  v_a := (manywolf.sales_ingest(v_s1, 'e9', 'P-7', 'paid', 100, 'BRL', v_t0, 'a+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  v_b := (manywolf.sales_ingest(v_s1, 'e10', 'P-8', 'paid', 100, 'BRL', v_t0, 'b+' || v_tag || '@example.com',
    null, null, null, null) ->> 'sale_id')::uuid;
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
    locked_at = now() where j.dedupe_key = 'meta_capi:' || v_a returning j.id, j.claim_token into v_job;
  perform manywolf.meta_capi_prepare(v_job.id, v_job.claim_token);
  v_ret := manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'paused', 'meta:auth:190:-:http_400', null);
  v_got := jsonb_build_object('paused', v_ret,
    'job_a', (select j.status || ':' || j.attempts || ':' || (j.next_run_at = 'infinity'::timestamptz)::text
      from manywolf.jobs j where j.id = v_job.id),
    'envio_a', (select m.status || ':' || m.attempts || ':' || m.last_error_code
      from manywolf.meta_capi_sends m where m.sale_id = v_a),
    'config', (select m.status || ':' || m.last_error_code from manywolf.meta_capi_settings m where m.workspace_id = v_w1));
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
    locked_at = now() where j.dedupe_key = 'meta_capi:' || v_b returning j.id, j.claim_token into v_job;
  v_ret := manywolf.meta_capi_prepare(v_job.id, v_job.claim_token) ->> 'action';
  v_got := v_got || jsonb_build_object('prepare_b', v_ret,
    'job_b', (select j.status || ':' || j.attempts || ':' || (j.next_run_at = 'infinity'::timestamptz)::text
      from manywolf.jobs j where j.id = v_job.id));
  set local role authenticated;
  v_r := manywolf.meta_capi_set(v_w1, '1234567890', v_token2, true, 'TEST12345', false);
  reset role;
  if v_got is distinct from jsonb_build_object('paused', 'paused', 'job_a', 'pending:0:true',
       'envio_a', 'pending:0:meta:auth:190:-:http_400', 'config', 'token_invalido:meta:auth:190:-:http_400',
       'prepare_b', 'paused', 'job_b', 'pending:0:true')
     or v_r ->> 'status' <> 'ok' or v_r -> 'last_error_code' <> 'null'::jsonb
     or (select count(*) from manywolf.jobs j where j.dedupe_key in ('meta_capi:' || v_a, 'meta_capi:' || v_b)
         and j.status = 'pending' and j.next_run_at <= now()) <> 2
     or (select v.decrypted_secret from vault.decrypted_secrets v where v.name = 'mw_meta_capi_' || v_w1)
       is distinct from v_token2
     or (select count(*) from vault.secrets v where v.name = 'mw_meta_capi_' || v_w1) <> 1 then
    raise exception 'FALHOU c4: pausa % %', v_got, v_r - 'legal_ack_at';
  end if;

  -- c4b) mesma rodada, mesmo workspace (w3): paused (190) e failed nas duas ordens terminam em token_invalido com o
  -- código do 190 (o failed não o sobrescreve)
  set local role authenticated;
  perform manywolf.meta_capi_set(v_w3, '1234567890', v_token, true, null, true);
  reset role;
  v_got := '{}';
  for v_i in 1..2 loop
    v_d := (manywolf.sales_ingest(v_s3, 'r' || v_i || 'a', 'R-' || v_i || 'A', 'paid', 100, 'BRL', v_t0,
      'ra' || v_i || '+' || v_tag || '@example.com', null, null, null, null) ->> 'sale_id')::uuid;
    v_f := (manywolf.sales_ingest(v_s3, 'r' || v_i || 'b', 'R-' || v_i || 'B', 'paid', 100, 'BRL', v_t0,
      'rb' || v_i || '+' || v_tag || '@example.com', null, null, null, null) ->> 'sale_id')::uuid;
    update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
      locked_at = now() where j.dedupe_key = 'meta_capi:' || v_d returning j.id, j.claim_token into v_job;
    update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
      locked_at = now() where j.dedupe_key = 'meta_capi:' || v_f returning j.id, j.claim_token into v_job2;
    v_ret := (manywolf.meta_capi_prepare(v_job.id, v_job.claim_token) ->> 'action') || '/'
      || (manywolf.meta_capi_prepare(v_job2.id, v_job2.claim_token) ->> 'action');
    if v_i = 1 then
      v_ret := v_ret || ':' || manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'paused', 'meta:auth:190:-:http_400', null);
      v_ret := v_ret || '/' || manywolf.meta_capi_finish(v_job2.id, v_job2.claim_token, 'failed',
        'meta:invalid_param:100:-:http_400', null);
    else
      v_ret := v_ret || ':' || manywolf.meta_capi_finish(v_job2.id, v_job2.claim_token, 'failed',
        'meta:invalid_param:100:-:http_400', null);
      v_ret := v_ret || '/' || manywolf.meta_capi_finish(v_job.id, v_job.claim_token, 'paused', 'meta:auth:190:-:http_400', null);
    end if;
    v_got := v_got || jsonb_build_object('ordem_' || v_i, v_ret || ' ' || (select m.status || ':' || m.last_error_code
      from manywolf.meta_capi_settings m where m.workspace_id = v_w3));
    set local role authenticated;
    perform manywolf.meta_capi_set(v_w3, '1234567890', v_token2, true, null, false);
    reset role;
  end loop;
  if v_got is distinct from jsonb_build_object(
       'ordem_1', 'send/send:paused/failed token_invalido:meta:auth:190:-:http_400',
       'ordem_2', 'send/send:failed/paused token_invalido:meta:auth:190:-:http_400') then
    raise exception 'FALHOU c4b: paused e failed na mesma rodada %', v_got;
  end if;

  -- desligado no meio: o job pendente vira skipped desligado, sem chamar o Meta
  set local role authenticated;
  perform manywolf.meta_capi_set(v_w1, '1234567890', null, false, null, false);
  reset role;
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), attempts = j.attempts + 1,
    locked_at = now() where j.dedupe_key = 'meta_capi:' || v_a returning j.id, j.claim_token into v_job;
  v_got := manywolf.meta_capi_prepare(v_job.id, v_job.claim_token);
  if v_got is distinct from '{"action": "skipped", "reason": "desligado"}'::jsonb
     or (select j.status from manywolf.jobs j where j.id = v_job.id) <> 'done'
     or (select m.status || ':' || m.skip_reason from manywolf.meta_capi_sends m where m.sale_id = v_a)
       <> 'skipped:desligado' then
    raise exception 'FALHOU c5: desligado no meio %', v_got;
  end if;

  -- d) reenvio: P0002, 42501 (agent), 22023 (não failed); failed volta à fila com o mesmo job
  v_e := '{}';
  set local role authenticated;
  begin perform manywolf.meta_capi_resend(v_w1, v_off);
  exception when others then v_e := v_e || jsonb_build_object('outra_venda', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.meta_capi_resend(v_w1, v_paid);
  exception when others then v_e := v_e || jsonb_build_object('enviada', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w1 and m.user_id = v_u;
  set local role authenticated;
  begin perform manywolf.meta_capi_resend(v_w1, v_fbp);
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_u;
  set local role authenticated;
  v_r := manywolf.meta_capi_resend(v_w1, v_fbp);
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_u;
  if v_e is distinct from jsonb_build_object('outra_venda', 'P0002 Venda não encontrada.',
       'enviada', '22023 Este envio não pode ser repetido.', 'agent', '42501 Só admin e editor podem reenviar ao Meta.')
     or v_r is distinct from jsonb_build_object('sale_id', v_fbp, 'status', 'pending')
     or (select count(*) from manywolf.jobs j where j.dedupe_key = 'meta_capi:' || v_fbp and j.status = 'pending'
         and j.attempts = 0 and j.last_error is null and j.next_run_at <= now()) <> 1
     or (select m.status || ':' || m.attempts from manywolf.meta_capi_sends m where m.sale_id = v_fbp) <> 'pending:0' then
    raise exception 'FALHOU d: reenvio % %', v_e, v_r;
  end if;

  -- e) sales_list com o estado do envio; isolamento
  set local role authenticated;
  v_got := manywolf.sales_list(v_w1, (now() - interval '9 days')::date, now()::date, null, null, 100);
  v_e := '{}';
  begin perform manywolf.meta_capi_resend(v_w2, v_off);
  exception when others then v_e := v_e || jsonb_build_object('w2', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if (select x -> 'meta' from jsonb_array_elements(v_got -> 'items') x where x ->> 'id' = v_paid::text)
       - 'sent_at' is distinct from '{"status": "sent", "skip_reason": null, "last_error_code": null}'::jsonb
     or (select x -> 'meta' ->> 'sent_at' from jsonb_array_elements(v_got -> 'items') x where x ->> 'id' = v_paid::text) is null
     or (select x -> 'meta' from jsonb_array_elements(v_got -> 'items') x where x ->> 'id' = v_refd::text) <> 'null'::jsonb
     or (select x -> 'meta' ->> 'skip_reason' from jsonb_array_elements(v_got -> 'items') x
         where x ->> 'id' = v_old::text) <> 'mais_de_7_dias'
     or exists (select 1 from jsonb_array_elements(v_got -> 'items') x where x ->> 'id' = v_off::text)
     or jsonb_array_length(v_got -> 'items') <> 9
     or v_e is distinct from jsonb_build_object('w2', 'P0002 Workspace não encontrado.')
     or (select m.workspace_id from manywolf.meta_capi_sends m where m.sale_id = v_off) <> v_w2 then
    raise exception 'FALHOU e: lista ou isolamento % %', jsonb_array_length(v_got -> 'items'), v_e;
  end if;

  -- f) versões, atributos, privilégios e o cron
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('meta_capi_get', 'meta_capi_set', 'meta_capi_resend',
        'meta_capi_prepare', 'meta_capi_finish', 'meta_capi_enqueue', 'meta_capi_skip_reason', 'meta_capi_view',
        'meta_capi_park', 'meta_capi_job_sale', 'sales_ingest', 'sales_list')) <> 12
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('meta_capi_get', 'meta_capi_set', 'meta_capi_resend',
                  'meta_capi_prepare', 'meta_capi_finish', 'sales_ingest', 'sales_list')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('meta_capi_enqueue', 'meta_capi_skip_reason',
                  'meta_capi_view', 'meta_capi_park', 'meta_capi_job_sale')
                  and (p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('authenticated', 'manywolf.meta_capi_get(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.meta_capi_set(uuid, text, text, boolean, text, boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.meta_capi_resend(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.meta_capi_get(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.meta_capi_set(uuid, text, text, boolean, text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.meta_capi_prepare(bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.meta_capi_finish(bigint, uuid, text, text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.meta_capi_prepare(bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.meta_capi_finish(bigint, uuid, text, text, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.meta_capi_enqueue(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.meta_capi_enqueue(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.meta_capi_park(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.meta_capi_view(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz, text, text, text, jsonb, jsonb)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz, text, text, text, jsonb, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.sales_list(uuid, date, date, text, text, integer)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.meta_capi_settings', 'select')
     or has_table_privilege('service_role', 'manywolf.meta_capi_settings', 'select')
     or has_table_privilege('authenticated', 'manywolf.meta_capi_sends', 'select')
     or has_table_privilege('anon', 'manywolf.meta_capi_sends', 'select')
     or (select count(*) from cron.job j where j.jobname = 'mw-meta-capi' and j.schedule = '* * * * *'
         and j.command like '%/functions/v1/mw-meta-capi%' and j.command like '%mw_cron_secret%') <> 1 then
    raise exception 'FALHOU f: versões, atributos, privilégios ou cron';
  end if;

  raise exception 'OK: B20b: configuração só do admin com o token no Vault e o aceite registrado; a venda paga grava o envio e o job na mesma transação, o reembolso nada; sem dado, mais de 7 dias, desligado e sem aceite ficam skipped; worker pelo claim_token: send, sent, retry com backoff e esgotado, failed, pausa pelo 190 com os jobs estacionados e soltos pelo token novo, desligado no meio; reenvio só do failed; lista com o estado do envio; isolamento; versões, privilégios e cron (rollback proposital)';
end
$$;
