begin;

-- B5.4f: DMARC do domínio de envio (desenho docs/design/B5.3-B5.7-email-marketing.md §3.7; decisões de 15/10). A
-- 20261104120000, antes reservada para esta subtarefa, foi descartada (a B5.4f vem depois de migrations mais novas).
-- O mw-email-worker, na ação check (pendentes a cada 15 min, verificados uma vez por dia), procura o TXT
-- _dmarc.<domínio> e, sem ele, _dmarc.<domínio organizacional>, e grava o resultado aqui:
-- 1) email_domains.dmarc_status (null = ainda não conferido; ok, missing, unknown) e dmarc_checked_at (a última
--    conferência com resposta definitiva: ok ou missing);
-- 2) email_domain_set_dmarc(p_id, p_workspace_id, p_status), só service_role: ok e missing gravam o status e a hora;
--    unknown (erro de DNS) não troca o status anterior (só marca unknown quando ainda não havia nenhum) nem a hora;
--    o aviso email_domain_dmarc_missing sai só na transição para missing (de outro status ou de nenhum);
--    devolve applied, kept (unknown com status anterior) ou gone (linha não existe mais nesse workspace);
-- 3) SELECT das 2 colunas para authenticated (a tela de campanha mostra o aviso; não bloqueia o envio).
-- Nenhuma função existente é trocada.

-- a) guarda: email_domains e notify_workspace existem; nada da B5.4f existe
do $$
begin
  if to_regclass('manywolf.email_domains') is null
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'notify_workspace') then
    raise exception 'email_domains ou notify_workspace ausente; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_domains'::regclass and a.attname in ('dmarc_status', 'dmarc_checked_at')
               and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_domain_set_dmarc') then
    raise exception 'A B5.4f já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) as 2 colunas
alter table manywolf.email_domains
  add column dmarc_status text,
  add column dmarc_checked_at timestamptz,
  add constraint email_domains_dmarc_status_check check (dmarc_status is null or dmarc_status in ('ok', 'missing', 'unknown'));

-- c) gravar o resultado da conferência
create function manywolf.email_domain_set_dmarc(p_id uuid, p_workspace_id uuid, p_status text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_id is null or p_workspace_id is null or p_status is null or p_status not in ('ok', 'missing', 'unknown') then
    raise exception 'email_domain_set_dmarc: entrada inválida' using errcode = '22023';
  end if;
  select * into v_row from manywolf.email_domains d where d.id = p_id and d.workspace_id = p_workspace_id for update;
  if not found then
    return 'gone';
  end if;
  -- erro de DNS: não troca o que já se sabia
  if p_status = 'unknown' then
    if v_row.dmarc_status is not null then
      return 'kept';
    end if;
    update manywolf.email_domains d set dmarc_status = 'unknown' where d.id = v_row.id;
    return 'applied';
  end if;
  update manywolf.email_domains d set dmarc_status = p_status, dmarc_checked_at = now() where d.id = v_row.id;
  -- aviso só na transição para missing
  if p_status = 'missing' and v_row.dmarc_status is distinct from 'missing' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_dmarc_missing',
      'O domínio de envio ' || v_row.name || ' não tem DMARC. Sem ele, Gmail e Yahoo podem recusar ou mandar para spam '
      || 'os e-mails das campanhas. Peça a quem cuida do DNS para criar o registro _dmarc.');
  end if;
  return 'applied';
end
$$;

revoke execute on function manywolf.email_domain_set_dmarc(uuid, uuid, text) from public, anon, authenticated;
grant execute on function manywolf.email_domain_set_dmarc(uuid, uuid, text) to service_role;

-- d) a tela lê as 2 colunas (as outras do grant da B5.2 não mudam; resend_domain_id, created_by, provider_call_at e
-- removing_at continuam de fora)
grant select (dmarc_status, dmarc_checked_at) on manywolf.email_domains to authenticated;

commit;
