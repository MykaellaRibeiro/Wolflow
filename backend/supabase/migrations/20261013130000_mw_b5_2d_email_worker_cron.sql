begin;

-- B5.2 entrega 3 (B5.2d): cron do mw-email-worker a cada 5 min, depois do deploy da Edge. A Edge chama
-- enqueue_email_domain_checks no começo (a chave do bucket de 15 min e do diário não deixa duplicar) e processa os
-- email_domain_check. Mesmo padrão do mw-job-worker (20260924200440_mw_b1_8b_worker_cron.sql:3-10): segredo do Vault
-- no header, nunca no comando.

-- guarda: só olha jobs com o nome mw-email-worker ou que citam a Edge; o resto do cron.job não é lido
do $$
begin
  if exists (select 1 from cron.job c
             where c.jobname = 'mw-email-worker' or c.command ilike '%/functions/v1/mw-email-worker%') then
    raise exception 'O cron do mw-email-worker já existe; nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
end
$$;

select cron.schedule('mw-email-worker', '*/5 * * * *', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-worker',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
$$);

commit;
