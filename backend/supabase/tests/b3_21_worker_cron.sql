-- Atraso em segundos (B3.21): crons do mw-job-worker e comentário repetido durante a espera.
-- 1) o cron de 1 min igual ao da 20260924200440 (completo, sem ?mode); antes da 20261015120000 nenhum rápido; depois,
--    um só, mw-job-worker-fast a cada 10 s com ?mode=fast e o segredo lido do Vault. Só lê os jobs mw-job-worker*.
-- 2) comentário de novo no mesmo fluxo com o run em waiting_delay: already_served e o run segue esperando, com o mesmo
--    next_run_at; repetir o 1º comentário devolve o mesmo run.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_acc uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_c uuid;
  v_run uuid;
  v_job bigint;
  v_tok uuid;
  v_next timestamptz := now() + interval '10 seconds';
  v_r jsonb;
  v_n int;
  v_cron text;
begin
  -- 1) crons
  if (select count(*) from cron.job c
      where c.jobname = 'mw-job-worker' and c.schedule = '* * * * *' and c.active
        and position('https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker''' in c.command) > 0
        and position('vault.decrypted_secrets where name = ''mw_cron_secret''' in c.command) > 0) <> 1 then
    raise exception 'FALHOU 1: cron de 1 min do mw-job-worker diferente do esperado';
  end if;
  select count(*) into v_n from cron.job c
  where c.jobname = 'mw-job-worker-fast' or c.command ilike '%/functions/v1/mw-job-worker?mode=fast%';
  if v_n = 0 then
    v_cron := 'cron rápido ainda não aplicado';
  elsif v_n = 1 and exists (
      select 1 from cron.job c
      where c.jobname = 'mw-job-worker-fast' and c.schedule = '10 seconds' and c.active
        and position('https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker?mode=fast''' in c.command) > 0
        and position('''x-mw-cron-secret''' in c.command) > 0
        and position('vault.decrypted_secrets where name = ''mw_cron_secret''' in c.command) > 0) then
    v_cron := 'cron rápido a cada 10 s com ?mode=fast e o segredo do Vault';
  else
    raise exception 'FALHOU 1: cron rápido do mw-job-worker diferente do esperado (% jobs)', v_n;
  end if;

  -- 2) comentário repetido durante a espera de 10 s
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_ig') returning id into v_acc;
  insert into manywolf.flows (workspace_id, name, status) values (v_w, v_tag || ' F', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'espera', 'type', 'delay', 'data', jsonb_build_object('seconds', 10)),
      jsonb_build_object('id', 'msg', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v, 'ig_comment', v_acc, true)
  returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_c := manywolf.upsert_ig_contact(v_w, v_tag || '_k', 'k');

  v_run := (manywolf.start_flow_run(v_t, v_c, v_tag || '_cm1')->>'run_id')::uuid;
  -- dono do run (B2.8c), como no b3_19_comment_interrupts.sql
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
  values (v_w, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_dono:' || v_run, 'running', gen_random_uuid(), now())
  returning id, claim_token into v_job, v_tok;
  if v_run is null
     or not manywolf.acquire_run(v_run, v_job, v_tok)
     or not manywolf.advance_run(v_run, 'gatilho', 'completed', 'espera', 'running', null, null, null, v_job, v_tok)
     or not manywolf.advance_run(v_run, 'espera', 'entered', 'espera', 'waiting_delay', v_next, null, null, v_job, v_tok) then
    raise exception 'FALHOU preparo: run em waiting_delay';
  end if;

  v_r := manywolf.start_flow_run(v_t, v_c, v_tag || '_cm2');
  if v_r is distinct from jsonb_build_object('run_id', null, 'created', false, 'reason', 'already_served') then
    raise exception 'FALHOU 2: 2º comentário durante a espera deu %', v_r;
  end if;
  v_r := manywolf.start_flow_run(v_t, v_c, v_tag || '_cm1');
  if v_r is distinct from jsonb_build_object('run_id', v_run, 'created', false, 'reason', null) then
    raise exception 'FALHOU 2: repetir o 1º comentário deu %', v_r;
  end if;
  if (select r.status || ':' || r.current_node_id || ':' || (r.next_run_at = v_next) from manywolf.flow_runs r where r.id = v_run)
     is distinct from 'waiting_delay:espera:true' then
    raise exception 'FALHOU 2: o run saiu da espera';
  end if;
  select count(*) into v_n from manywolf.flow_runs r where r.contact_id = v_c;
  if v_n <> 1 then raise exception 'FALHOU 2: % runs do contato', v_n; end if;

  raise exception 'OK: % e o de 1 min igual; 2º comentário durante a espera de 10 s dá already_served, repetir o 1º devolve o mesmo run e o run segue em waiting_delay com o mesmo next_run_at (rollback proposital)', v_cron;
end
$$;
