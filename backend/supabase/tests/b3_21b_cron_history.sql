-- Limpeza do histórico dos crons do WolFlow (B3.21b). Antes da 20261017120000: nada a conferir. Depois: cron diário
-- mw-cron-history-cleanup chamando a função, uma versão, security definer, sem execute para anon, authenticated e
-- service_role; numa transação desfeita, linhas antigas (8 dias) e novas (1 dia) em cron.job_run_details de um job
-- mw- (o mw-job-worker) e de um job que não é mw- (criado aqui e desfeito no fim): só as antigas do mw- somem.
-- Do cron.job, só lê o mw-job-worker e o mw-cron-history-cleanup.
do $$
declare
  v_mw bigint;
  v_other bigint;
  v_old_mw bigint;
  v_new_mw bigint;
  v_old_other bigint;
  v_new_other bigint;
  v_left text;
  v_code text;
  v_n int;
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'cleanup_mw_cron_history') then
    raise exception 'PENDENTE: limpeza do histórico do cron ainda não aplicada (antes da 20261017120000)';
  end if;

  -- 1) cron, versão, atributos e privilégios
  if (select count(*) from cron.job c
      where c.jobname = 'mw-cron-history-cleanup' and c.schedule = '17 3 * * *' and c.active
        and c.command = 'select manywolf.cleanup_mw_cron_history()') <> 1 then
    raise exception 'FALHOU 1: cron mw-cron-history-cleanup diferente do esperado';
  end if;
  if (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'cleanup_mw_cron_history' and p.prosecdef
        and p.proconfig = array['search_path=""']) <> 1 then
    raise exception 'FALHOU 1: versões ou atributos da função';
  end if;
  select string_agg(r || '=' || has_function_privilege(r, 'manywolf.cleanup_mw_cron_history()', 'execute'), ', ' order by r)
    into v_code
  from unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'anon=false, authenticated=false, service_role=false' then
    raise exception 'FALHOU 1: grants %', v_code;
  end if;

  -- 2) só as linhas antigas dos jobs mw- somem
  select c.jobid into v_mw from cron.job c where c.jobname = 'mw-job-worker';
  if v_mw is null then raise exception 'FALHOU preparo: cron mw-job-worker não encontrado'; end if;
  v_other := cron.schedule('teste-b3-21b-nao-mw', '0 0 1 1 *', 'select 1');
  -- runid explícito, acima de todos os reais: o postgres não usa a sequência runid_seq do pg_cron
  select coalesce(max(d.runid), 0) + 1000000 into v_old_mw from cron.job_run_details d;
  v_new_mw := v_old_mw + 1;
  v_old_other := v_old_mw + 2;
  v_new_other := v_old_mw + 3;
  insert into cron.job_run_details (jobid, runid, command, status, start_time, end_time) values
    (v_mw, v_old_mw, 'teste b3_21b', 'succeeded', now() - interval '8 days', now() - interval '8 days'),
    (v_mw, v_new_mw, 'teste b3_21b', 'succeeded', now() - interval '1 day', now() - interval '1 day'),
    (v_other, v_old_other, 'teste b3_21b', 'succeeded', now() - interval '8 days', now() - interval '8 days'),
    (v_other, v_new_other, 'teste b3_21b', 'succeeded', now() - interval '1 day', now() - interval '1 day');

  perform manywolf.cleanup_mw_cron_history();

  select string_agg(x.nome, ',' order by x.nome) into v_left
  from (values ('mw_antiga', v_old_mw), ('mw_nova', v_new_mw), ('outro_antiga', v_old_other), ('outro_nova', v_new_other))
    x(nome, runid)
  where exists (select 1 from cron.job_run_details d where d.runid = x.runid);
  if v_left is distinct from 'mw_nova,outro_antiga,outro_nova' then
    raise exception 'FALHOU 2: ficaram %', v_left;
  end if;

  -- 3) B3.21c: a 2ª limpeza não acha nada (retorno 0) e os mesmos 3 registros continuam
  v_n := manywolf.cleanup_mw_cron_history();
  select string_agg(x.nome, ',' order by x.nome) into v_left
  from (values ('mw_antiga', v_old_mw), ('mw_nova', v_new_mw), ('outro_antiga', v_old_other), ('outro_nova', v_new_other))
    x(nome, runid)
  where exists (select 1 from cron.job_run_details d where d.runid = x.runid);
  if v_n is distinct from 0 or v_left is distinct from 'mw_nova,outro_antiga,outro_nova' then
    raise exception 'FALHOU 3: 2ª limpeza devolveu % e ficaram %', v_n, v_left;
  end if;

  raise exception 'OK: cron diário mw-cron-history-cleanup chamando a função, uma versão security definer sem execute para anon, authenticated e service_role, e a limpeza apaga só as linhas de mais de 7 dias dos jobs mw- (a nova do mw- e as do job que não é mw- ficaram); a 2ª limpeza devolve 0 e os mesmos 3 registros continuam (rollback proposital)';
end
$$;
