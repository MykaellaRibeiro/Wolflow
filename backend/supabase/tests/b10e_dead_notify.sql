-- Aviso no sino quando run_flow ou send_manual_message vira dead (B10e, 20261227120000). Antes dela: PENDENTE. Depois:
-- o gatilho jobs_send_dead_notify (AFTER UPDATE OF status, com o filtro no WHEN: só a transição para dead e só esses 2
-- kinds) avisa os admins do workspace, 1 linha por admin com user_id, tipo send_failed e o texto da notification_text;
-- 1 aviso enquanto não for lido, renovado a cada 24 h (o padrão do notify_workspace). Dead pela finish_job e pela
-- recuperação da claim_jobs avisam; outros kinds, dead para dead e workspace sem admin não avisam. A função do gatilho
-- só para o dono. Como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_text text := 'Há mensagens que não conseguimos enviar. Veja em Configurações › Falhas.';
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_j1 bigint; v_j2 bigint; v_j3 bigint; v_j4 bigint; v_j5 bigint; v_j6 bigint;
  v_tok uuid := gen_random_uuid();
  v_n int;
  v_e jsonb := '{}'::jsonb;
  v_def text;
begin
  if not exists (
    select 1 from pg_catalog.pg_trigger t
    where t.tgrelid = 'manywolf.jobs'::regclass and t.tgname = 'jobs_send_dead_notify' and not t.tgisinternal
  ) then
    raise exception 'PENDENTE: aviso de envio em dead ainda não aplicado (antes da 20261227120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- w: o usuário é admin; w2: o usuário é editor (sem admin)
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin'), (v_w2, v_user, 'editor');
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'run_flow', '{}'::jsonb, v_tag || '_j1', 'running', 1, 5, v_tok, now())
  returning id into v_j1;
  -- preso em running na 5ª tentativa: a recuperação da claim_jobs vira dead
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'send_manual_message', '{}'::jsonb, v_tag || '_j2', 'running', 5, 5, gen_random_uuid(),
          now() - interval '11 minutes')
  returning id into v_j2;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts)
  values (v_w, 'run_flow', '{}'::jsonb, v_tag || '_j3', 'pending', 5, 5) returning id into v_j3;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts)
  values (v_w, 'ig_token_refresh', '{}'::jsonb, v_tag || '_j4', 'pending', 5, 5) returning id into v_j4;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts)
  values (v_w2, 'run_flow', '{}'::jsonb, v_tag || '_j5', 'pending', 5, 5) returning id into v_j5;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts)
  values (v_w, 'email_domain_check', '{}'::jsonb, v_tag || '_j6', 'pending', 5, 5) returning id into v_j6;

  -- 1) dead pela finish_job: 1 aviso para o admin, com user_id, tipo e texto
  perform manywolf.finish_job(v_j1, v_tok, false, 'x', false);
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w and n.user_id = v_user and n.kind = 'send_failed' and n.body = v_text and n.read_at is null;
  v_e := v_e || jsonb_build_object('finish_job', v_n);

  -- 2) dead pela recuperação da claim_jobs (kind que ninguém pega): não lido ainda, sem 2º aviso
  perform manywolf.claim_jobs(array['mwteste_nenhum'], 1, 1);
  v_e := v_e || jsonb_build_object('claim_jobs_status', (select j.status from manywolf.jobs j where j.id = v_j2),
    'claim_jobs_avisos', (select count(*) from manywolf.notifications n where n.workspace_id = v_w and n.kind = 'send_failed'));

  -- 3) lido: o próximo dead avisa de novo
  update manywolf.notifications set read_at = now() where workspace_id = v_w and kind = 'send_failed';
  update manywolf.jobs set status = 'dead' where id = v_j3;
  v_e := v_e || jsonb_build_object('depois_de_lido',
    (select count(*) from manywolf.notifications n where n.workspace_id = v_w and n.kind = 'send_failed'));

  -- 4) dead para dead, outros kinds e workspace sem admin: nada
  update manywolf.notifications set read_at = now() where workspace_id = v_w and kind = 'send_failed';
  update manywolf.jobs set status = 'dead', last_error = 'de novo' where id = v_j3;
  update manywolf.jobs set status = 'dead' where id in (v_j4, v_j6);
  update manywolf.jobs set status = 'dead' where id = v_j5;
  v_e := v_e || jsonb_build_object('sem_aviso_novo',
    (select count(*) from manywolf.notifications n where n.workspace_id = v_w and n.read_at is null),
    'w2', (select count(*) from manywolf.notifications n where n.workspace_id = v_w2));

  if v_e is distinct from jsonb_build_object('finish_job', 1, 'claim_jobs_status', 'dead', 'claim_jobs_avisos', 1,
      'depois_de_lido', 2, 'sem_aviso_novo', 0, 'w2', 0) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 5) o filtro está no WHEN do gatilho; texto na notification_text; função do gatilho só para o dono
  select pg_catalog.pg_get_triggerdef(t.oid) into v_def from pg_catalog.pg_trigger t
  where t.tgrelid = 'manywolf.jobs'::regclass and t.tgname = 'jobs_send_dead_notify';
  if v_def not like '%AFTER UPDATE OF status ON manywolf.jobs%'
     or v_def not like '%WHEN%''dead''%''run_flow''%''send_manual_message''%'
     or manywolf.notification_text('send_failed') is distinct from v_text
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'jobs_send_dead_notify' and p.prosecdef
           and p.proconfig = array['search_path=""']
           and not has_function_privilege('authenticated', p.oid, 'execute')
           and not has_function_privilege('service_role', p.oid, 'execute')
           and not has_function_privilege('anon', p.oid, 'execute'))
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('jobs_send_dead_notify', 'notification_text')) <> 2 then
    raise exception 'FALHOU 2: gatilho, texto ou privilégios (%)', v_def;
  end if;

  raise exception 'OK: B10e: run_flow e send_manual_message em dead (finish_job e claim_jobs) avisam o admin com send_failed e o texto fixo, 1 aviso enquanto não lido; dead para dead, outros kinds e workspace sem admin não avisam; WHEN no gatilho, texto e privilégios passaram (rollback proposital)';
end
$$;
