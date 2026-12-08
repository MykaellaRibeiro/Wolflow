begin;

-- Cron do worker de grupos do WhatsApp (B4.2d), a cada 1 min e depois do deploy da Edge. Mesmo padrão do
-- mw-email-worker: segredo lido do Vault dentro do comando, nunca gravado no cron.

-- guarda: só olha jobs com o nome mw-wa-worker ou que citam a Edge; o resto do cron.job não é lido
do $$
begin
  if exists (select 1 from cron.job c
             where c.jobname = 'mw-wa-worker' or c.command ilike '%/functions/v1/mw-wa-worker%') then
    raise exception 'O cron mw-wa-worker já existe; nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
end
$$;

select cron.schedule('mw-wa-worker', '* * * * *', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-wa-worker',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
$$);

commit;
