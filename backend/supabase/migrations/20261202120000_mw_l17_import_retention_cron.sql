begin;

-- L.17 + L.18: cron diário mw-contact-retention às 04:41 UTC (01:41 em Recife), depois do deploy da Edge
-- mw-contact-retention e da 20261130120000. Mesmo padrão do mw-email-worker e do mw-email-sender: segredo do Vault no
-- header, nunca no comando; timeout de 55 s (a Edge trabalha no orçamento de 45 s).

-- guarda: a 20261130120000 está no banco; só olha jobs com o nome mw-contact-retention ou que citam a Edge (o resto do
-- cron.job não é lido)
do $$
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due') then
    raise exception 'A retenção da importação (20261130120000) não está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from cron.job c
             where c.jobname = 'mw-contact-retention' or c.command ilike '%/functions/v1/mw-contact-retention%') then
    raise exception 'O cron do mw-contact-retention já existe; nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
end
$$;

select cron.schedule('mw-contact-retention', '41 4 * * *', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-contact-retention',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
$$);

commit;
