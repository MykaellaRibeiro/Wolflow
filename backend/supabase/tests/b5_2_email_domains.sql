-- Domínio de envio pelo Resend (B5.2, entrega 1): email_domain_reserve (viewer, agent e editor 42501; não membro,
-- workspace nulo e inexistente P0002; nomes recusados 22023; nome normalizado; 'creating' repetido volta igual;
-- limite de 1; nome de outro workspace com a mensagem genérica), email_domain_access, RLS e colunas do viewer, sem
-- escrita direta, RPCs de service recusadas para authenticated, attach só de 'creating', begin_verify com a janela
-- de 60 s, mark_verify com 72 h, set_status guardando o primeiro verified_at, limite de records, enqueue com expire
-- (nunca verificado, 8 dias), check diário (verified, 8 dias), reconcile ('creating', 2 h) e check de 15 min, sem
-- duplicar ao rodar 2 vezes, email_domain_delete (removed, released, expired com 1 aviso), matriz de privilégios,
-- versões, nenhum cron da B5.2 e claim_jobs filtrando por kind.
-- B5.2b: partially_failed no bucket de 15 min dentro das 72 h e no diário depois; job done do bucket anterior não
-- impede o do atual, com a chave exata; TLD xn-- terminado em hífen recusado (reserva e check) e em letra aceito;
-- índice parcial de jobs; comparações anuláveis com is distinct from, is not true e is not false.
-- B5.2c: email_domain_claim_create (first, busy, retry, gone), coluna provider_call_at fora do select de authenticated.
-- Não chama claim_jobs, que pegaria jobs reais do banco compartilhado (mesma regra de b2_8b_run_owner.sql:4): confere
-- a definição em vigor e a lista de kinds do mw-job-worker. A garantia de que o mw-email-worker só pega
-- email_domain_check fica no teste Deno da entrega 3.
-- B5.2d (entrega 3): not_started novo ganha o job verify; corpo da enqueue da B5.2d; o único cron da B5.2 é o
-- mw-email-worker (conferido em b5_2d_email_worker.sql).
-- O usuário é um que já existe em auth.users: admin de w3 e, em w1, o papel de cada seção. Nada chama o Resend.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid; v_w4 uuid; v_w5 uuid; v_w6 uuid; v_w7 uuid;
  v_d1 uuid; v_da uuid; v_db uuid; v_dc uuid; v_dw2 uuid; v_de uuid; v_df uuid;
  v_k15 text;
  v_kday text;
  v_dom manywolf.email_domains;
  v_claim text;
  v_at timestamptz;
  v_row record;
  v_role text;
  v_priv text;
  v_name text;
  v_sql text;
  v_err text;
  v_n int;
  v_kinds text[] := array['worker_ping', 'process_event', 'run_flow', 'ig_token_refresh', 'ig_media_sync',
    'send_manual_message', 'ig_profile_fetch', 'wa_process_event'];
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.workspaces (name) values (v_tag || '_w5') returning id into v_w5;
  insert into manywolf.workspaces (name) values (v_tag || '_w6') returning id into v_w6;
  insert into manywolf.workspaces (name) values (v_tag || '_w7') returning id into v_w7;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer'), (v_w3, v_user, 'admin');
  -- desde a B3e (20270107120000), <tag>.wolfgestao.com só para o workspace autorizado
  if to_regclass('manywolf.email_domain_root_grants') is not null then
    insert into manywolf.email_domain_root_grants (workspace_id, root) values (v_w1, 'wolfgestao.com');
  end if;
  -- domínio de outro workspace, do qual o usuário não é membro
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w2, 'outro-' || v_tag || '.com.br', v_tag || '-rs-w2', 'not_started')
  returning id into v_dw2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) viewer, agent e editor de w1: 42501 no reserve e no access
  foreach v_role in array array['viewer', 'agent', 'editor'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    begin
      perform manywolf.email_domain_reserve(v_w1, v_tag || '.wolfgestao.com');
      raise exception 'FALHOU 1: % reservou', v_role;
    exception when insufficient_privilege then null;
    end;
    begin
      perform manywolf.email_domain_access(v_w1);
      raise exception 'FALHOU 1: % passou no access', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  if exists (select 1 from manywolf.email_domains d where d.workspace_id = v_w1) then
    raise exception 'FALHOU 1: linha criada sem admin';
  end if;

  -- 2) admin de w1: workspace de que não é membro, nulo e inexistente dão P0002
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin
    perform manywolf.email_domain_reserve(v_w2, 'novo-' || v_tag || '.com.br');
    raise exception 'FALHOU 2: reservou em outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.email_domain_reserve(null, 'novo-' || v_tag || '.com.br');
    raise exception 'FALHOU 2: workspace nulo';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.email_domain_reserve(gen_random_uuid(), 'novo-' || v_tag || '.com.br');
    raise exception 'FALHOU 2: workspace inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.email_domain_access(v_w2);
    raise exception 'FALHOU 2: access em outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  if manywolf.email_domain_access(v_w1) is distinct from v_w1 then raise exception 'FALHOU 2: access do admin'; end if;

  -- 3) nomes recusados com 22023: IP, sem ponto, Resend, sufixos reservados, unicode, rótulo de 64,
  -- rótulo vazio, hífen na ponta, TLD numérico, TLD punycode terminado em hífen (B5.2b), vazio, nulo e mais de 253
  -- (a raiz wolfgestao.com é aceita desde a B3c: b3c_allow_wolfgestao_domain.sql)
  foreach v_name in array array['192.168.0.1', 'localhost', 'intranet',
      'resend.com', 'mail.resend.com', 'x.resend.dev', 'resend.dev', 'news.cliente.local', 'a.test', 'b.localhost',
      'c.example', 'd.invalid', 'e.internal', '1.in-addr.arpa', 'notícias.cliente.com.br', repeat('a', 64) || '.com.br',
      'cliente..com.br', '-x.cliente.com.br', 'x-.cliente.com.br', 'news.cliente.123', 'a.xn--abc-', 'news.xn--abc-',
      'a b.com.br', '', ' ', repeat('a.', 127) || 'com', null]::text[] loop
    begin
      perform manywolf.email_domain_reserve(v_w1, v_name);
      raise exception 'FALHOU 3: nome % aceito', coalesce(v_name, 'nulo');
    exception when sqlstate '22023' then null;
    end;
  end loop;
  if exists (select 1 from manywolf.email_domains d where d.workspace_id = v_w1) then
    raise exception 'FALHOU 3: linha criada com nome recusado';
  end if;

  -- 4) admin reserva: nome normalizado, 'creating'; repetir volta a mesma linha; limite de 1; nome de outro
  -- workspace com a mensagem genérica
  select * into v_row from manywolf.email_domain_reserve(v_w1, '  ' || upper(v_tag) || '.WolfGestao.com. ');
  if v_row.id is null or v_row.name is distinct from v_tag || '.wolfgestao.com'
     or v_row.status is distinct from 'creating' or v_row.resend_domain_id is not null then
    raise exception 'FALHOU 4: reserva %', v_row;
  end if;
  v_d1 := v_row.id;
  select * into v_row from manywolf.email_domain_reserve(v_w1, v_tag || '.wolfgestao.com');
  if v_row.id is distinct from v_d1 then raise exception 'FALHOU 4: repetição criou outra linha %', v_row; end if;
  v_err := null;
  begin
    perform manywolf.email_domain_reserve(v_w1, 'segundo-' || v_tag || '.com.br');
    raise exception 'FALHOU 4: segundo domínio no workspace';
  exception when sqlstate '22023' then v_err := sqlerrm;
  end;
  if v_err is distinct from 'Este workspace já tem um domínio de envio. Remova o atual para cadastrar outro.' then
    raise exception 'FALHOU 4: mensagem do limite %', v_err;
  end if;
  v_err := null;
  begin
    perform manywolf.email_domain_reserve(v_w3, 'outro-' || v_tag || '.com.br');
    raise exception 'FALHOU 4: nome de outro workspace';
  exception when sqlstate '22023' then v_err := sqlerrm;
  end;
  if v_err is distinct from 'Este domínio não está disponível.' then
    raise exception 'FALHOU 4: mensagem do nome ocupado %', v_err;
  end if;
  reset role;
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_dom.workspace_id is distinct from v_w1 or v_dom.created_by is distinct from v_user
     or v_dom.region is distinct from 'sa-east-1' or v_dom.records is distinct from '[]'::jsonb
     or v_dom.verified_at is not null
     or (select count(*) from manywolf.email_domains d where d.workspace_id in (v_w1, v_w3)) <> 1 then
    raise exception 'FALHOU 4: linha reservada';
  end if;

  -- 5) viewer de w1 lê só o próprio domínio e as colunas do contrato; sem escrita; RPCs de service recusadas; anon nada
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  if (select count(d.id) from manywolf.email_domains d where d.workspace_id in (v_w1, v_w2)) <> 1
     or (select d.name from manywolf.email_domains d where d.workspace_id = v_w1)
          is distinct from v_tag || '.wolfgestao.com' then
    raise exception 'FALHOU 5: leitura do viewer';
  end if;
  foreach v_sql in array array[
      format('select d.resend_domain_id from manywolf.email_domains d where d.id = %L', v_d1),
      format('select d.created_by from manywolf.email_domains d where d.id = %L', v_d1),
      format('insert into manywolf.email_domains (workspace_id, name) values (%L, %L)', v_w1, 'x-' || v_tag || '.com.br'),
      format('update manywolf.email_domains set status = %L where id = %L', 'verified', v_d1),
      format('delete from manywolf.email_domains where id = %L', v_d1),
      format('select manywolf.email_domain_attach(%L, %L, %L, %L)', v_d1, 'x', 'verified', '[]'),
      format('select manywolf.email_domain_set_status(%L, %L, null, null)', v_d1, 'verified'),
      format('select manywolf.email_domain_begin_verify(%L)', v_d1),
      format('select manywolf.email_domain_mark_verify(%L)', v_d1),
      format('select manywolf.email_domain_delete(%L, %L)', v_d1, 'removed'),
      'select manywolf.enqueue_email_domain_checks()'] loop
    begin
      execute v_sql;
      raise exception 'FALHOU 5: authenticated executou %', v_sql;
    exception when insufficient_privilege then null;
    end;
  end loop;
  reset role;
  set local role anon;
  begin
    select count(d.id) into v_n from manywolf.email_domains d;
    raise exception 'FALHOU 5: anon leu email_domains';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.email_domain_reserve(v_w1, 'anon-' || v_tag || '.com.br');
    raise exception 'FALHOU 5: anon reservou';
  exception when insufficient_privilege then null;
  end;
  reset role;

  -- 6) RPCs de service: attach só de 'creating'; begin_verify com a janela de 60 s; mark_verify; set_status
  begin
    perform manywolf.email_domain_attach(v_d1, v_tag || '-rs1', 'creating', '[]'::jsonb);
    raise exception 'FALHOU 6: attach com creating';
  exception when sqlstate '22023' then null;
  end;
  if manywolf.email_domain_attach(v_d1, v_tag || '-rs1', 'not_started',
       '[{"record":"SPF","type":"MX"},{"record":"SPF","type":"TXT"},{"record":"DKIM","type":"TXT"}]'::jsonb) is not true
     or manywolf.email_domain_attach(v_d1, v_tag || '-rs2', 'not_started', '[]'::jsonb) is not false then
    raise exception 'FALHOU 6: attach e repetição';
  end if;
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_dom.status is distinct from 'not_started' or v_dom.resend_domain_id is distinct from v_tag || '-rs1'
     or jsonb_array_length(v_dom.records) is distinct from 3 or v_dom.verified_at is not null
     or v_dom.last_checked_at is distinct from now() or v_dom.updated_at is distinct from now() then
    raise exception 'FALHOU 6: linha depois do attach';
  end if;
  select * into v_row from manywolf.email_domain_begin_verify(v_d1);
  if v_row.call_provider is not true or v_row.status is distinct from 'not_started' then
    raise exception 'FALHOU 6: 1º verify %', v_row;
  end if;
  select * into v_row from manywolf.email_domain_begin_verify(v_d1);
  if v_row.call_provider is not false or v_row.status is distinct from 'not_started' then
    raise exception 'FALHOU 6: 2º verify %', v_row;
  end if;
  if (select d.verify_requested_at from manywolf.email_domains d where d.id = v_d1) is distinct from now() then
    raise exception 'FALHOU 6: verify_requested_at';
  end if;
  -- fora da janela chama de novo
  update manywolf.email_domains d set verify_requested_at = now() - interval '61 seconds' where d.id = v_d1;
  select * into v_row from manywolf.email_domain_begin_verify(v_d1);
  if v_row.call_provider is not true then raise exception 'FALHOU 6: verify depois de 60 s %', v_row; end if;
  begin
    perform manywolf.email_domain_begin_verify(gen_random_uuid());
    raise exception 'FALHOU 6: verify de domínio inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  -- chamada e leitura em comandos separados: a leitura no mesmo SELECT usa o snapshot de antes do UPDATE da função
  if manywolf.email_domain_mark_verify(v_d1) is not true then raise exception 'FALHOU 6: mark_verify devolveu false'; end if;
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_dom.status is distinct from 'pending' or v_dom.check_until is distinct from now() + interval '72 hours' then
    raise exception 'FALHOU 6: mark_verify esperado pending e %, obtido % e %', now() + interval '72 hours',
      v_dom.status, v_dom.check_until;
  end if;
  begin
    perform manywolf.email_domain_set_status(v_d1, 'creating', null, null);
    raise exception 'FALHOU 6: set_status com creating';
  exception when sqlstate '22023' then null;
  end;
  if manywolf.email_domain_set_status(v_d1, 'verified', null, null) is not true then
    raise exception 'FALHOU 6: set_status verified devolveu false';
  end if;
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_dom.verified_at is distinct from now() or jsonb_array_length(v_dom.records) is distinct from 3 then
    raise exception 'FALHOU 6: set_status verified esperado verified_at % e 3 registros, obtido % e %', now(),
      v_dom.verified_at, jsonb_array_length(v_dom.records);
  end if;
  update manywolf.email_domains d set verified_at = now() - interval '1 day' where d.id = v_d1;
  if manywolf.email_domain_set_status(v_d1, 'temporary_failure', '[]'::jsonb, 'dns') is not true then
    raise exception 'FALHOU 6: set_status temporary_failure devolveu false';
  end if;
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_dom.status is distinct from 'temporary_failure' or v_dom.verified_at is distinct from now() - interval '1 day'
     or v_dom.records is distinct from '[]'::jsonb or v_dom.last_error is distinct from 'dns'
     or v_dom.last_checked_at is distinct from now() then
    raise exception 'FALHOU 6: set_status trocou o primeiro verified_at';
  end if;
  begin
    perform manywolf.email_domain_set_status(v_d1, 'pending', (select jsonb_agg(g) from generate_series(1, 21) g), null);
    raise exception 'FALHOU 6: 21 registros aceitos';
  exception when check_violation then null;
  end;

  -- 7) enqueue: expire (nunca verificado, 8 dias), check diário (verified, 8 dias), reconcile ('creating', 2 h),
  -- check de 15 min (temporary_failure dentro das 72 h); not_started novo com verify (B5.2d); 2 execuções, 1 job por
  -- domínio.
  -- B5.2b: partially_failed dentro das 72 h no bucket de 15 min e vencido no diário; job done do bucket anterior não
  -- impede o do bucket atual, com a chave exata (15 min e diário)
  v_k15 := to_char(date_bin('15 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI');
  v_kday := to_char(date_bin('1 day', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, created_at)
  values (v_w3, 'a-' || v_tag || '.com.br', v_tag || '-rsa', 'not_started', now() - interval '8 days')
  returning id into v_da;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at, created_at)
  values (v_w4, 'b-' || v_tag || '.com.br', v_tag || '-rsb', 'verified', now() - interval '8 days', now() - interval '8 days')
  returning id into v_db;
  insert into manywolf.email_domains (workspace_id, name, status, created_at)
  values (v_w5, 'c-' || v_tag || '.com.br', 'creating', now() - interval '2 hours')
  returning id into v_dc;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, check_until)
  values (v_w6, 'e-' || v_tag || '.com.br', v_tag || '-rse', 'partially_failed', now() + interval '1 hour')
  returning id into v_de;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, check_until)
  values (v_w7, 'f-' || v_tag || '.com.br', v_tag || '-rsf', 'partially_failed', now() - interval '1 hour')
  returning id into v_df;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status)
  values (v_w1, 'email_domain_check', jsonb_build_object('email_domain_id', v_d1, 'action', 'check'),
          'email_domain_check:' || v_d1 || ':' || to_char(date_bin('15 minutes', now() at time zone 'UTC',
            timestamp '2000-01-01') - interval '15 minutes', 'YYYY-MM-DD"T"HH24:MI'), 'done'),
         (v_w4, 'email_domain_check', jsonb_build_object('email_domain_id', v_db, 'action', 'check'),
          'email_domain_check:' || v_db || ':' || to_char(date_bin('1 day', now() at time zone 'UTC',
            timestamp '2000-01-01') - interval '1 day', 'YYYY-MM-DD'), 'done');
  -- o retorno conta também domínios reais do banco: só limite inferior e não nulo
  v_n := manywolf.enqueue_email_domain_checks();
  if v_n is null or v_n < 7 then raise exception 'FALHOU 7: 1º enqueue esperado ao menos 7, obtido %', v_n; end if;
  if manywolf.enqueue_email_domain_checks() is null then raise exception 'FALHOU 7: 2º enqueue devolveu nulo'; end if;
  if (select count(*) from manywolf.jobs j
      where j.kind = 'email_domain_check' and j.status = 'pending'
        and j.payload->>'email_domain_id' in (v_d1::text, v_da::text, v_db::text, v_dc::text, v_dw2::text, v_de::text,
          v_df::text)) <> 7
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload->>'email_domain_id' in (v_d1::text, v_db::text)) <> 4 then
    raise exception 'FALHOU 7: jobs duplicados ou faltando';
  end if;
  if (select count(*) from manywolf.jobs j
      where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_da, 'action', 'expire')
        and j.workspace_id = v_w3 and j.status = 'pending'
        and j.dedupe_key = 'email_domain_check:' || v_da || ':' || v_k15) <> 1
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_db, 'action', 'check')
           and j.workspace_id = v_w4 and j.status = 'pending'
           and j.dedupe_key = 'email_domain_check:' || v_db || ':' || v_kday) <> 1
     or exists (select 1 from manywolf.jobs j
                where j.kind = 'email_domain_check' and j.payload->>'email_domain_id' = v_db::text
                  and j.payload->>'action' = 'expire')
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_dc, 'action', 'reconcile')
           and j.workspace_id = v_w5 and j.status = 'pending'
           and j.dedupe_key = 'email_domain_check:' || v_dc || ':' || v_k15) <> 1
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_d1, 'action', 'check')
           and j.workspace_id = v_w1 and j.status = 'pending'
           and j.dedupe_key = 'email_domain_check:' || v_d1 || ':' || v_k15) <> 1
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_de, 'action', 'check')
           and j.workspace_id = v_w6 and j.status = 'pending'
           and j.dedupe_key = 'email_domain_check:' || v_de || ':' || v_k15) <> 1
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_df, 'action', 'check')
           and j.workspace_id = v_w7 and j.status = 'pending'
           and j.dedupe_key = 'email_domain_check:' || v_df || ':' || v_kday) <> 1
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_dw2, 'action', 'verify')
           and j.workspace_id = v_w2 and j.status = 'pending'
           and j.dedupe_key = 'email_domain_check:' || v_dw2 || ':' || v_k15) <> 1 then
    raise exception 'FALHOU 7: ação, workspace ou bucket dos jobs';
  end if;
  begin
    perform manywolf.email_domain_begin_verify(v_dc);
    raise exception 'FALHOU 7: verify de creating';
  exception when sqlstate '22023' then null;
  end;

  -- 8) delete: motivo inválido 22023; expired e released só nas condições; expired avisa 1 vez; removed idempotente
  begin
    perform manywolf.email_domain_delete(v_d1, 'outro');
    raise exception 'FALHOU 8: motivo inválido aceito';
  exception when sqlstate '22023' then null;
  end;
  if manywolf.email_domain_delete(v_db, 'expired') is not false or manywolf.email_domain_delete(v_db, 'released') is not false
     or manywolf.email_domain_delete(v_da, 'released') is not false
     or manywolf.email_domain_delete(v_d1, 'expired') is not false then
    raise exception 'FALHOU 8: removeu fora da condição';
  end if;
  if manywolf.email_domain_delete(v_da, 'expired') is not true then raise exception 'FALHOU 8: expired devolveu false'; end if;
  if manywolf.email_domain_delete(v_da, 'expired') is not false then
    raise exception 'FALHOU 8: expired repetido devolveu true';
  end if;
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w3 and n.kind = 'email_domain_expired' and n.user_id is null
    and n.body like '%a-' || v_tag || '.com.br%';
  if exists (select 1 from manywolf.email_domains d where d.id = v_da) or v_n <> 1 then
    raise exception 'FALHOU 8: expired esperado sem linha e 1 aviso, obtido linha % e % avisos',
      exists (select 1 from manywolf.email_domains d where d.id = v_da), v_n;
  end if;
  if manywolf.email_domain_delete(v_dc, 'released') is not true then
    raise exception 'FALHOU 8: released devolveu false';
  end if;
  if manywolf.email_domain_delete(v_d1, 'removed') is not true then raise exception 'FALHOU 8: removed devolveu false'; end if;
  if manywolf.email_domain_delete(v_d1, 'removed') is not false then
    raise exception 'FALHOU 8: removed repetido devolveu true';
  end if;
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id in (v_w1, v_w4, v_w5) and n.kind = 'email_domain_expired';
  if exists (select 1 from manywolf.email_domains d where d.id in (v_dc, v_d1))
     or not exists (select 1 from manywolf.email_domains d where d.id = v_db) or v_n <> 0 then
    raise exception 'FALHOU 8: released e removed esperado só % restando e 0 avisos, obtido % e % avisos', v_db,
      (select array_agg(d.id) from manywolf.email_domains d where d.id in (v_dc, v_d1, v_db)), v_n;
  end if;

  -- 9) matriz de privilégios da tabela, colunas, funções e versões
  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    foreach v_priv in array array['insert', 'update', 'delete', 'truncate', 'trigger', 'references'] loop
      if has_table_privilege(v_role, 'manywolf.email_domains', v_priv) then
        raise exception 'FALHOU 9: % com % na tabela', v_role, v_priv;
      end if;
    end loop;
    foreach v_priv in array array['insert', 'update', 'references'] loop
      if has_any_column_privilege(v_role, 'manywolf.email_domains', v_priv) then
        raise exception 'FALHOU 9: % com % em coluna', v_role, v_priv;
      end if;
    end loop;
  end loop;
  if not has_table_privilege('service_role', 'manywolf.email_domains', 'select')
     or has_table_privilege('anon', 'manywolf.email_domains', 'select')
     or has_any_column_privilege('anon', 'manywolf.email_domains', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'resend_domain_id', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'created_by', 'select') then
    raise exception 'FALHOU 9: select da tabela';
  end if;
  foreach v_name in array array['id', 'workspace_id', 'name', 'status', 'records', 'region', 'verify_requested_at',
      'check_until', 'last_checked_at', 'verified_at', 'last_error', 'created_at', 'updated_at'] loop
    if not has_column_privilege('authenticated', 'manywolf.email_domains', v_name, 'select') then
      raise exception 'FALHOU 9: coluna % sem select', v_name;
    end if;
  end loop;
  foreach v_name in array array['manywolf.email_domain_access(uuid)', 'manywolf.email_domain_reserve(uuid, text)'] loop
    if not has_function_privilege('authenticated', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute') then
      raise exception 'FALHOU 9: permissão de %', v_name;
    end if;
  end loop;
  foreach v_name in array array['manywolf.email_domain_attach(uuid, text, text, jsonb)',
      'manywolf.email_domain_set_status(uuid, text, jsonb, text)', 'manywolf.email_domain_begin_verify(uuid)',
      'manywolf.email_domain_mark_verify(uuid)', 'manywolf.email_domain_delete(uuid, text)',
      'manywolf.enqueue_email_domain_checks()'] loop
    if has_function_privilege('authenticated', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute')
       or not has_function_privilege('service_role', v_name, 'execute') then
      raise exception 'FALHOU 9: permissão de %', v_name;
    end if;
  end loop;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_domain_access', 'email_domain_reserve', 'email_domain_attach',
      'email_domain_set_status', 'email_domain_begin_verify', 'email_domain_mark_verify', 'email_domain_delete',
      'enqueue_email_domain_checks')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 8 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('email_domain_access', 'email_domain_reserve', 'email_domain_attach',
                      'email_domain_set_status', 'email_domain_begin_verify', 'email_domain_mark_verify',
                      'email_domain_delete', 'enqueue_email_domain_checks')) <> 8 then
    raise exception 'FALHOU 9: versões';
  end if;
  -- B5.2b: corpo do reserve (desde a B3e, 20270107120000, com a raiz wolfgestao.com só para o autorizado; desde a B23c,
  -- 20270152120000, com as 2 raízes protegidas) e, desde a B5.2d, o
  -- da enqueue (md5 com CRLF convertido em LF), check do nome com o
  -- TLD novo, índice parcial de jobs abertos de email_domain_check e nenhum índice de enqueue em email_domains
  if (select md5(replace(p.prosrc, E'\r\n', E'\n')) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve')
        not in ('dba85a37c861d8bf8b903027faf1719a', 'cceddc71a7f934a20f85ee4128b1a911')
     or (select md5(replace(p.prosrc, E'\r\n', E'\n')) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'enqueue_email_domain_checks')
          is distinct from '3c3094ae83eb9d267afc44313aa0c1a8'
     or not exists (select 1 from pg_constraint c
                    where c.conrelid = 'manywolf.email_domains'::regclass and c.conname = 'email_domains_name_check'
                      and position('xn--[a-z0-9-]{0,58}[a-z0-9])$' in pg_get_constraintdef(c.oid)) > 0)
     or not exists (select 1 from pg_indexes i
                    where i.schemaname = 'manywolf' and i.tablename = 'jobs' and i.indexname = 'jobs_email_domain_open_idx'
                      and i.indexdef like '%(payload ->> ''email_domain_id''::text)%'
                      and i.indexdef like '%WHERE%kind = ''email_domain_check''::text%'
                      and i.indexdef like '%''pending''::text, ''running''::text%')
     or exists (select 1 from pg_indexes i
                where i.schemaname = 'manywolf' and i.indexname = 'email_domains_enqueue_idx') then
    raise exception 'FALHOU 9: corpos, check do nome ou índices da B5.2b';
  end if;

  -- 10) nenhum cron de e-mail além dos do desenho: mw-email-worker (B5.2d; formato em b5_2d_email_worker.sql),
  -- mw-email-sender (B5.4b; formato em b5_4b_email_sender_cron.sql) e mw-email-variables-cleanup (B5.4b3; formato em
  -- b5_4b3_email_variables_cleanup.sql) e mw-email-retention (B3; formato em b3_email_events.sql) e mw-email-figma (B4;
  -- formato em b4_figma_import.sql)
  if exists (select 1 from cron.job c
             where c.jobname like 'mw-%' and c.jobname not in ('mw-email-worker', 'mw-email-sender', 'mw-email-variables-cleanup',
                                                                       'mw-email-retention', 'mw-email-figma')
               and (c.jobname ilike 'mw-email%' or c.command ilike '%email_domain%' or c.command ilike '%mw-email-worker%'
                    or c.command ilike '%mw-email-sender%')) then
    raise exception 'FALHOU 10: cron de e-mail além do mw-email-worker e do mw-email-sender';
  end if;

  -- 11) claim_jobs filtra por kind, há uma versão só, e email_domain_check não está nos kinds do mw-job-worker
  -- (cópia de supabase/functions/mw-job-worker/handlers.ts:61-68)
  if pg_get_functiondef('manywolf.claim_jobs(text[], int, int)'::regprocedure) not like '%j.kind = any (p_kinds)%'
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'claim_jobs') <> 1
     or 'email_domain_check' = any (v_kinds) then
    raise exception 'FALHOU 11: claim_jobs pegaria email_domain_check pelo mw-job-worker';
  end if;

  -- 12) B5.2b: TLD punycode terminado em hífen recusado pela check da tabela (23514; w1 sem domínio desde a seção 8);
  -- terminado em letra aceito pela reserva (admin de w3, sem domínio desde a seção 8) e pela check
  begin
    insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
    values (v_w1, 'x.xn--abc-', v_tag || '-rsx', 'not_started');
    raise exception 'FALHOU 12: check aceitou x.xn--abc-';
  exception when check_violation then null;
  end;
  set local role authenticated;
  select * into v_row from manywolf.email_domain_reserve(v_w3, 'p-' || v_tag || '.xn--p1ai');
  reset role;
  if v_row.id is null or v_row.name is distinct from 'p-' || v_tag || '.xn--p1ai'
     or v_row.status is distinct from 'creating' or v_row.resend_domain_id is not null
     or not exists (select 1 from manywolf.email_domains d
                    where d.id = v_row.id and d.workspace_id = v_w3 and d.name = 'p-' || v_tag || '.xn--p1ai') then
    raise exception 'FALHOU 12: reserva com TLD punycode %', v_row;
  end if;

  -- 13) B5.2c: email_domain_claim_create na reserva da seção 12 (w3, 'creating'): first, busy, retry depois de 30 s,
  -- busy de novo; gone depois do attach e para id inexistente; nulo 22023; coluna fora do select de authenticated;
  -- só service_role executa; uma versão
  v_claim := manywolf.email_domain_claim_create(v_row.id);
  select d.provider_call_at into v_at from manywolf.email_domains d where d.id = v_row.id;
  if v_claim is distinct from 'first' or v_at is null then
    raise exception 'FALHOU 13: 1º claim não foi first com a hora gravada (%, %)', v_claim, v_at;
  end if;
  v_claim := manywolf.email_domain_claim_create(v_row.id);
  if v_claim is distinct from 'busy' then
    raise exception 'FALHOU 13: 2º claim dentro de 30 s não foi busy (%)', v_claim;
  end if;
  update manywolf.email_domains d set provider_call_at = now() - interval '31 seconds' where d.id = v_row.id;
  v_claim := manywolf.email_domain_claim_create(v_row.id);
  select d.provider_call_at into v_at from manywolf.email_domains d where d.id = v_row.id;
  if v_claim is distinct from 'retry' or v_at is distinct from now() then
    raise exception 'FALHOU 13: claim depois de 30 s não foi retry com a hora nova (%, %)', v_claim, v_at;
  end if;
  v_claim := manywolf.email_domain_claim_create(v_row.id);
  if v_claim is distinct from 'busy' then
    raise exception 'FALHOU 13: claim logo depois do retry não foi busy (%)', v_claim;
  end if;
  if manywolf.email_domain_attach(v_row.id, v_tag || '-rs-claim', 'not_started', '[]'::jsonb) is not true then
    raise exception 'FALHOU 13: attach da reserva não gravou';
  end if;
  v_claim := manywolf.email_domain_claim_create(v_row.id);
  if v_claim is distinct from 'gone' then
    raise exception 'FALHOU 13: claim de linha vinculada não foi gone (%)', v_claim;
  end if;
  v_claim := manywolf.email_domain_claim_create(gen_random_uuid());
  if v_claim is distinct from 'gone' then
    raise exception 'FALHOU 13: claim de id inexistente não foi gone (%)', v_claim;
  end if;
  begin
    perform manywolf.email_domain_claim_create(null);
    raise exception 'FALHOU 13: claim nulo aceito';
  exception when invalid_parameter_value then null;
  end;
  if has_column_privilege('authenticated', 'manywolf.email_domains', 'provider_call_at', 'select')
     or has_function_privilege('authenticated', 'manywolf.email_domain_claim_create(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_domain_claim_create(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_domain_claim_create(uuid)', 'execute')
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_domain_claim_create'
           and p.prosecdef and p.proconfig = array['search_path=""']) <> 1
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_domain_claim_create') <> 1 then
    raise exception 'FALHOU 13: permissões, coluna ou versões do claim';
  end if;

  raise exception 'OK: email_domain_reserve com viewer, agent e editor 42501, não membro, nulo e inexistente P0002, 27 nomes recusados 22023, nome normalizado, creating repetido igual, limite de 1 e nome de outro workspace com a mensagem genérica; email_domain_access; RLS do viewer, colunas escondidas, sem escrita direta, RPCs de service recusadas, anon recusado; attach só de creating, begin_verify com janela de 60 s, mark_verify com 72 h, set_status com o primeiro verified_at e limite de registros; enqueue com expire, check diário, reconcile, check de 15 min e verify do not_started novo (B5.2d) sem duplicar; delete com removed, released e expired com 1 aviso; matriz de privilégios, colunas, funções e versões; nenhum cron da B5.2 além do mw-email-worker; claim_jobs por kind sem email_domain_check no mw-job-worker; B5.2b: partially_failed no bucket de 15 min e no diário, bucket anterior done sem bloquear o atual com chave exata, TLD xn-- com hífen no fim recusado e com letra aceito, corpos novos e índice parcial de jobs; B5.2c: claim first, busy, retry depois de 30 s e busy, gone vinculado e inexistente, nulo 22023, coluna escondida, permissões e versão passaram (rollback proposital)';
end
$$;
