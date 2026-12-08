begin;

-- Limpeza do histórico dos crons do WolFlow (B3.21b, achado do Codex na B3.21): cron.job_run_details ganha uma linha
-- por execução e não é limpo (só o mw-job-worker-fast grava 8.640 por dia). Cron diário mw-cron-history-cleanup às
-- 03:17 UTC chama cleanup_mw_cron_history, que apaga as linhas com mais de 7 dias SÓ dos jobs cujo jobname começa com
-- "mw-" (pelo jobid desses jobs); as dos outros crons do projeto (WolfOS) nunca entram. Direto no banco, sem HTTP.
-- a) guarda: a função e o cron ainda não existem; só olha o nome do cron novo, o resto do cron.job não é lido
-- b) função security definer, search_path vazio, execute só do dono (o cron roda como ele)
-- c) cron diário

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'cleanup_mw_cron_history') then
    raise exception 'A função cleanup_mw_cron_history já existe; nada foi aplicado.';
  end if;
  if exists (select 1 from cron.job c where c.jobname = 'mw-cron-history-cleanup') then
    raise exception 'O cron mw-cron-history-cleanup já existe; nada foi aplicado.';
  end if;
end
$$;

-- b) linhas de mais de 7 dias dos jobs mw-; sem end_time (execução que não terminou), vale o start_time
create function manywolf.cleanup_mw_cron_history()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  delete from cron.job_run_details d
  using cron.job j
  where d.jobid = j.jobid and j.jobname like 'mw-%'
    and coalesce(d.end_time, d.start_time) < now() - interval '7 days';
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

revoke execute on function manywolf.cleanup_mw_cron_history() from public, anon, authenticated, service_role;

-- c) todo dia às 03:17 UTC
select cron.schedule('mw-cron-history-cleanup', '17 3 * * *', $$select manywolf.cleanup_mw_cron_history()$$);

commit;
