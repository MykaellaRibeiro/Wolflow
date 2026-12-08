begin;

-- Cron rápido do mw-job-worker (B3.21, atraso em segundos): a cada 10 s (pg_cron 1.6.4 aceita segundos, decisão
-- 009.3) chama a Edge com ?mode=fast, que só converte as esperas vencidas em job (sweep_due_flow_runs) e processa a
-- fila. As outras varreduras (sweep_orphan_webhook_events, fail_orphan_manual_messages, enqueue_ig_profile_fetch)
-- ficam só no cron de 1 min, que não muda (20260924200440_mw_b1_8b_worker_cron.sql:3-10). Atraso de 10 s sai entre 10
-- e cerca de 23 s. Aplicar DEPOIS do deploy do mw-job-worker que entende o ?mode=fast (antes dele, cada chamada de 10 s
-- seria uma invocação completa). Mesmo padrão do cron de 1 min: segredo do Vault no header, nunca no comando.

-- guarda: só olha jobs com o nome mw-job-worker ou mw-job-worker-fast, ou que citam o modo rápido; o resto do
-- cron.job não é lido
do $$
begin
  if (select count(*) from cron.job c
      where c.jobname = 'mw-job-worker' and c.schedule = '* * * * *' and c.active
        and position('https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker''' in c.command) > 0) <> 1 then
    raise exception 'O cron mw-job-worker não está a cada 1 min como na 20260924200440; nada foi aplicado.';
  end if;
  if exists (select 1 from cron.job c
             where c.jobname = 'mw-job-worker-fast' or c.command ilike '%/functions/v1/mw-job-worker?mode=fast%') then
    raise exception 'O cron rápido do mw-job-worker já existe; nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
end
$$;

select cron.schedule('mw-job-worker-fast', '10 seconds', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker?mode=fast',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
$$);

commit;
