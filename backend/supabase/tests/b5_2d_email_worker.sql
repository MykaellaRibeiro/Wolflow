-- Verificador do domínio de envio (B5.2 entrega 3, B5.2d): email_domain_apply_check (applied, stale quando um verify
-- começou depois da leitura, gone para creating e inexistente, 22023; avisos verified, unverified e failed só na
-- transição, verified_at só na primeira vez), email_domain_mark_missing (last_error e 1 aviso, stale, gone),
-- enqueue com a ação verify para not_started (só a 15 min, nunca para creating nem para o not_started que expira,
-- sem duplicar), job_failure_text do email_domain_check sem mudar os outros kinds, permissões e versões, e o cron
-- mw-email-worker: nenhum antes da 20261013130000, ou só ele, a cada 5 min, com o segredo lido do Vault.
-- Chamada e leitura sempre em comandos separados (a leitura no mesmo comando vê o estado de antes). Nada chama o
-- Resend nem o claim_jobs.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid; v_w3 uuid; v_w4 uuid; v_w5 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid; v_d4 uuid; v_d5 uuid;
  v_seen timestamptz := now() - interval '10 minutes';
  v_recs jsonb := '[{"record": "DKIM", "name": "resend._domainkey", "type": "TXT", "ttl": "Auto", "status": "verified",
    "value": "p=abc"}]'::jsonb;
  v_dom manywolf.email_domains;
  v_res text;
  v_k15 text;
  v_n int;
  v_name text;
  v_cron text;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.workspaces (name) values (v_tag || '_w5') returning id into v_w5;
  -- d1 pending depois de um verify; d2 pending; d3 'creating'; d4 not_started novo; d5 not_started de 8 dias
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verify_requested_at, check_until)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'pending', v_seen, now() + interval '71 hours')
  returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verify_requested_at, check_until)
  values (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'pending', v_seen, now() + interval '71 hours')
  returning id into v_d2;
  insert into manywolf.email_domains (workspace_id, name, status)
  values (v_w3, 'c-' || v_tag || '.com.br', 'creating')
  returning id into v_d3;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w4, 'd-' || v_tag || '.com.br', v_tag || '-rs4', 'not_started')
  returning id into v_d4;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, created_at)
  values (v_w5, 'e-' || v_tag || '.com.br', v_tag || '-rs5', 'not_started', now() - interval '8 days')
  returning id into v_d5;

  -- 1) apply_check: stale com outro verify_requested_at, sem mudar nada
  v_res := manywolf.email_domain_apply_check(v_d1, v_seen + interval '1 second', 'failed', v_recs);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_res is distinct from 'stale' or v_dom.status <> 'pending' or v_dom.last_checked_at is not null then
    raise exception 'FALHOU 1: stale esperado sem mudança, obtido % e %', v_res, v_dom.status;
  end if;
  v_res := manywolf.email_domain_apply_check(v_d1, null, 'failed', v_recs);
  if v_res is distinct from 'stale' then raise exception 'FALHOU 1: seen nulo com verify pedido não foi stale (%)', v_res; end if;

  -- 2) pending → verified: applied, registros, verified_at, 1 aviso; de novo verified: sem aviso novo
  v_res := manywolf.email_domain_apply_check(v_d1, v_seen, 'verified', v_recs);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_res is distinct from 'applied' or v_dom.status <> 'verified' or v_dom.records is distinct from v_recs
     or v_dom.verified_at is distinct from now() or v_dom.last_checked_at is distinct from now()
     or v_dom.last_error is not null then
    raise exception 'FALHOU 2: verified esperado applied com registros e verified_at, obtido % e %', v_res, v_dom;
  end if;
  v_res := manywolf.email_domain_apply_check(v_d1, v_seen, 'verified', v_recs);
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w1 and n.kind = 'email_domain_verified' and n.user_id is null
    and n.body = 'O domínio de envio a-' || v_tag || '.com.br foi verificado. As campanhas de e-mail já podem usar '
      || 'este domínio.';
  if v_res is distinct from 'applied' or v_n <> 1 then
    raise exception 'FALHOU 2: verified repetido esperado applied e 1 aviso, obtido % e %', v_res, v_n;
  end if;

  -- 3) verified → temporary_failure: 1 aviso unverified, verified_at mantido; → failed: 1 aviso failed
  update manywolf.email_domains d set verified_at = now() - interval '1 day' where d.id = v_d1;
  v_res := manywolf.email_domain_apply_check(v_d1, v_seen, 'temporary_failure', '[]'::jsonb);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w1 and n.kind = 'email_domain_unverified'
    and n.body = 'O domínio de envio a-' || v_tag || '.com.br deixou de estar verificado no provedor. Confira os '
      || 'registros DNS e clique em Verificar.';
  if v_res is distinct from 'applied' or v_dom.status <> 'temporary_failure' or v_n <> 1
     or v_dom.verified_at is distinct from now() - interval '1 day' then
    raise exception 'FALHOU 3: unverified esperado applied, 1 aviso e verified_at antigo, obtido %, % e %', v_res, v_n,
      v_dom.verified_at;
  end if;
  v_res := manywolf.email_domain_apply_check(v_d1, v_seen, 'failed', '[]'::jsonb);
  select count(*) into v_n from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'email_domain_failed';
  if v_res is distinct from 'applied' or v_n <> 1 then
    raise exception 'FALHOU 3: failed depois de temporary_failure esperado 1 aviso, obtido % e %', v_res, v_n;
  end if;

  -- 4) pending → failed: 1 aviso failed com o texto; failed de novo: sem aviso novo; sem aviso de outro kind
  v_res := manywolf.email_domain_apply_check(v_d2, v_seen, 'failed', '[]'::jsonb);
  v_res := v_res || ',' || manywolf.email_domain_apply_check(v_d2, v_seen, 'failed', '[]'::jsonb);
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w2 and n.kind = 'email_domain_failed'
    and n.body = 'Não conseguimos verificar o domínio de envio b-' || v_tag || '.com.br. Confira os registros DNS e '
      || 'clique em Verificar.';
  if v_res is distinct from 'applied,applied' or v_n <> 1
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w2) <> 1 then
    raise exception 'FALHOU 4: failed esperado applied 2 vezes e 1 aviso, obtido % e %', v_res, v_n;
  end if;

  -- 5) apply_check gone para creating e inexistente; 22023 para status creating, fora da lista, nulo e registros nulos
  if manywolf.email_domain_apply_check(v_d3, null, 'pending', '[]'::jsonb) is distinct from 'gone'
     or manywolf.email_domain_apply_check(gen_random_uuid(), null, 'pending', '[]'::jsonb) is distinct from 'gone' then
    raise exception 'FALHOU 5: gone';
  end if;
  foreach v_name in array array['creating', 'outro', null]::text[] loop
    begin
      perform manywolf.email_domain_apply_check(v_d2, v_seen, v_name, '[]'::jsonb);
      raise exception 'FALHOU 5: status % aceito', coalesce(v_name, 'nulo');
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform manywolf.email_domain_apply_check(v_d2, v_seen, 'pending', null);
    raise exception 'FALHOU 5: registros nulos aceitos';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.email_domain_apply_check(null, v_seen, 'pending', '[]'::jsonb);
    raise exception 'FALHOU 5: id nulo aceito';
  exception when invalid_parameter_value then null;
  end;

  -- 6) mark_missing: applied com last_error e 1 aviso; de novo sem aviso novo; stale; gone; nulo 22023
  v_res := manywolf.email_domain_mark_missing(v_d2, v_seen);
  v_res := v_res || ',' || manywolf.email_domain_mark_missing(v_d2, v_seen);
  select * into v_dom from manywolf.email_domains d where d.id = v_d2;
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w2 and n.kind = 'email_domain_missing'
    and n.body = 'O domínio de envio b-' || v_tag || '.com.br não existe mais no provedor. Remova e cadastre de novo.';
  if v_res is distinct from 'applied,applied' or v_n <> 1 or v_dom.status <> 'failed'
     or v_dom.last_error is distinct from 'O domínio não existe mais no provedor.' then
    raise exception 'FALHOU 6: missing esperado applied 2 vezes, 1 aviso e last_error, obtido %, % e %', v_res, v_n,
      v_dom.last_error;
  end if;
  if manywolf.email_domain_mark_missing(v_d2, v_seen + interval '1 second') is distinct from 'stale'
     or manywolf.email_domain_mark_missing(v_d3, null) is distinct from 'gone'
     or manywolf.email_domain_mark_missing(gen_random_uuid(), null) is distinct from 'gone' then
    raise exception 'FALHOU 6: stale ou gone do missing';
  end if;
  begin
    perform manywolf.email_domain_mark_missing(null, null);
    raise exception 'FALHOU 6: id nulo aceito';
  exception when invalid_parameter_value then null;
  end;
  -- o apply_check seguinte limpa o last_error
  v_res := manywolf.email_domain_apply_check(v_d2, v_seen, 'failed', '[]'::jsonb);
  if (select d.last_error from manywolf.email_domains d where d.id = v_d2) is not null then
    raise exception 'FALHOU 6: apply_check não limpou o last_error';
  end if;

  -- 7) enqueue: verify para o not_started novo (bucket de 15 min), expire para o de 8 dias, nada para creating de
  -- menos de 1 h nem para failed (d1 e d2 terminaram em failed); 2 execuções, 1 job por domínio. O retorno conta também
  -- domínios reais: só não nulo
  v_k15 := to_char(date_bin('15 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI');
  if manywolf.enqueue_email_domain_checks() is null then raise exception 'FALHOU 7: 1º enqueue nulo'; end if;
  if manywolf.enqueue_email_domain_checks() is null then raise exception 'FALHOU 7: 2º enqueue nulo'; end if;
  if (select count(*) from manywolf.jobs j
      where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_d4, 'action', 'verify')
        and j.workspace_id = v_w4 and j.status = 'pending'
        and j.dedupe_key = 'email_domain_check:' || v_d4 || ':' || v_k15) <> 1
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check' and j.payload = jsonb_build_object('email_domain_id', v_d5, 'action', 'expire')
           and j.workspace_id = v_w5) <> 1
     or exists (select 1 from manywolf.jobs j
                where j.kind = 'email_domain_check' and j.payload->>'action' = 'verify'
                  and j.payload->>'email_domain_id' in (v_d1::text, v_d2::text, v_d3::text, v_d5::text))
     or (select count(*) from manywolf.jobs j
         where j.kind = 'email_domain_check'
           and j.payload->>'email_domain_id' in (v_d1::text, v_d2::text, v_d3::text, v_d4::text, v_d5::text)) <> 2 then
    raise exception 'FALHOU 7: ação, bucket ou duplicação dos jobs';
  end if;

  -- 8) job_failure_text: email_domain_check com o texto novo (qualquer last_error); outros kinds iguais à B1.11b
  if manywolf.job_failure_text('email_domain_check', null) is distinct from
       'A conferência automática do domínio de envio falhou. Abra a tela do domínio e clique em Verificar.'
     or manywolf.job_failure_text('email_domain_check', 'tentativas esgotadas: worker não finalizou') is distinct from
       'A conferência automática do domínio de envio falhou. Abra a tela do domínio e clique em Verificar.'
     or manywolf.job_failure_text('run_flow', null) is distinct from
       'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.'
     or manywolf.job_failure_text('ig_media_sync', 'tentativas esgotadas: worker não finalizou') is distinct from
       'O processamento travou e as tentativas acabaram.'
     or manywolf.job_failure_text('ig_token_refresh', null) is distinct from 'Não foi possível renovar o acesso ao Instagram.'
     or manywolf.job_failure_text('outro', null) is distinct from 'A tarefa falhou.' then
    raise exception 'FALHOU 8: job_failure_text';
  end if;

  -- 9) permissões e versões
  foreach v_name in array array['manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb, bigint)',
      'manywolf.email_domain_mark_missing(uuid, timestamptz)', 'manywolf.enqueue_email_domain_checks()'] loop
    if has_function_privilege('authenticated', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute')
       or not has_function_privilege('service_role', v_name, 'execute') then
      raise exception 'FALHOU 9: permissão de %', v_name;
    end if;
  end loop;
  if has_function_privilege('anon', 'manywolf.job_failure_text(text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.job_failure_text(text, text)', 'execute') then
    raise exception 'FALHOU 9: permissão de job_failure_text';
  end if;
  if (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('email_domain_apply_check', 'email_domain_mark_missing')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 2
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('email_domain_apply_check', 'email_domain_mark_missing', 'enqueue_email_domain_checks',
             'job_failure_text')) <> 4 then
    raise exception 'FALHOU 9: versões';
  end if;

  -- 10) cron: nenhum antes da 20261013130000; depois, só o mw-email-worker, ativo, a cada 5 min, chamando a Edge com o
  -- segredo lido do Vault (nunca literal no comando)
  select count(*) into v_n from cron.job c
  where c.jobname = 'mw-email-worker' or c.command ilike '%mw-email-worker%' or c.command ilike '%email_domain%';
  if v_n = 0 then
    v_cron := 'nenhum cron ainda';
  elsif v_n = 1 and exists (
      select 1 from cron.job c
      where c.jobname = 'mw-email-worker' and c.schedule = '*/5 * * * *' and c.active
        and position('https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-worker' in c.command) > 0
        and position('''x-mw-cron-secret''' in c.command) > 0
        and position('vault.decrypted_secrets where name = ''mw_cron_secret''' in c.command) > 0) then
    v_cron := 'cron mw-email-worker a cada 5 min com o segredo do Vault';
  else
    raise exception 'FALHOU 10: cron do mw-email-worker diferente do esperado (% jobs)', v_n;
  end if;

  raise exception 'OK: B5.2d: apply_check stale com outro verify e com seen nulo, verified com registros, verified_at e 1 aviso, repetido sem aviso, unverified com verified_at mantido, failed com 1 aviso, gone para creating e inexistente, 22023; mark_missing com last_error e 1 aviso, stale, gone, 22023, last_error limpo pelo apply_check; enqueue com verify para not_started novo no bucket de 15 min, expire para o de 8 dias, sem duplicar; job_failure_text do email_domain_check e dos outros kinds; permissões e versões; %', v_cron;
end
$$;
