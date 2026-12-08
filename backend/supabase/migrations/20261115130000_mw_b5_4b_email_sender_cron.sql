begin;

-- B5.4b: cron do mw-email-sender a cada 1 min, depois do deploy da Edge e de 2 chamadas manuais (como na B5.2d,
-- 20261013130000). Mesmo padrão do mw-email-worker: segredo do Vault no header, nunca no comando; timeout de 55 s
-- (a Edge trabalha no orçamento de 45 s e segura o lease de 60 s).

-- guarda: a 20261115120000 está no banco; só olha jobs com o nome mw-email-sender ou que citam a Edge (o resto do
-- cron.job não é lido)
do $$
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_sender_lease') then
    raise exception 'O lease do mw-email-sender (20261115120000) não está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from cron.job c
             where c.jobname = 'mw-email-sender' or c.command ilike '%/functions/v1/mw-email-sender%') then
    raise exception 'O cron do mw-email-sender já existe; nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
end
$$;

select cron.schedule('mw-email-sender', '* * * * *', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-sender',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
$$);

commit;
