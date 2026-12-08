begin;

-- B5.4b3: variáveis do destinatário guardadas 30 dias e limpas depois (decisão de 15/10, pend:3254 item (f)). As
-- variáveis congeladas no claim (B5.4b2, email_campaign_recipients.variables) ficam 30 dias para poder ver depois o
-- e-mail exato (B5.6b) e então viram null; a linha do destinatário fica (estado, datas, contadores).
-- 1) email_variables_cleanup(), só service_role (o cron roda como o dono): põe null em variables de destinatário
--    - em estado final que passa por lote: sent, unknown, failed, bounced, complained (queued e os skipped_* não têm
--      lote nem variáveis; sending nunca);
--    - de lote fechado (email_campaign_batches.state sent, unknown ou failed; sending e retry são lote aberto, que o
--      claim ainda repete e congela de novo);
--    - com o lote fechado há mais de 30 dias. A data é email_campaign_batches.updated_at: o lote fecha no
--      email_campaign_batch_result (sent ou failed) ou no claim (unknown), na mesma transação em que os destinatários
--      dele saem de sending, e nada mexe num lote depois de fechado. O updated_at do destinatário não serve: o
--      descadastro (B5.4c) mexe nele sem mudar o estado.
--    Idempotente (só conta o que ainda tem variables); devolve quantas linhas limpou.
-- 2) índice parcial dos destinatários que ainda têm variables: a varredura diária não cresce com o histórico limpo.
-- 3) cron diário mw-email-variables-cleanup às 04:23 UTC (01:23 em Recife), direto no banco: sem HTTP e sem segredo.

-- a) guarda: as tabelas e a coluna da B5.4b2 existem; a função, o índice e o cron ainda não
do $$
begin
  if to_regclass('manywolf.email_campaign_batches') is null
     or not exists (select 1 from pg_catalog.pg_attribute a
                    where a.attrelid = 'manywolf.email_campaign_recipients'::regclass and a.attname = 'variables'
                      and not a.attisdropped) then
    raise exception 'email_campaign_batches ou email_campaign_recipients.variables ausente; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_variables_cleanup')
     or to_regclass('manywolf.email_campaign_recipients_variables_idx') is not null
     or exists (select 1 from cron.job c where c.jobname = 'mw-email-variables-cleanup') then
    raise exception 'A B5.4b3 já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) índice
create index email_campaign_recipients_variables_idx on manywolf.email_campaign_recipients (campaign_id, batch_no)
  where variables is not null;

-- c) limpeza
create function manywolf.email_variables_cleanup()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  update manywolf.email_campaign_recipients r
  set variables = null, updated_at = now()
  from manywolf.email_campaign_batches b
  where b.campaign_id = r.campaign_id and b.batch_no = r.batch_no
    and b.state in ('sent', 'unknown', 'failed')
    and b.updated_at < now() - interval '30 days'
    and r.variables is not null
    and r.status in ('sent', 'unknown', 'failed', 'bounced', 'complained');
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

revoke execute on function manywolf.email_variables_cleanup() from public, anon, authenticated;
grant execute on function manywolf.email_variables_cleanup() to service_role;

-- d) todo dia às 04:23 UTC
select cron.schedule('mw-email-variables-cleanup', '23 4 * * *', $$select manywolf.email_variables_cleanup()$$);

commit;
