begin;

-- B3d: rastreio de aberturas e cliques do domínio de envio (plano aprovado em 20/10 e atualizado em 23/10; decisões
-- da dona de 23/10). Todo domínio novo nasce no Resend com o subdomínio "links" e com abertura e clique ligados
-- (mw-email-domain); nada muda o rastreio depois (sem PATCH). O estado vem do GET do Resend e é gravado aqui:
-- 1) email_domains.tracking_subdomain (nulo = sem subdomínio; um rótulo DNS), open_tracking e click_tracking (nulo =
--    ainda não lido ou o Resend não devolveu);
-- 2) email_domain_set_tracking(p_id, p_workspace_id, p_subdomain, p_open, p_click), só service_role: grava as 3
--    colunas como o Resend devolveu; nunca mexe em status, registros ou horas; devolve applied ou gone (linha não
--    existe nesse workspace). Chamada pela mw-email-domain (create e Verificar de domínio verificado) e pelo
--    mw-email-worker (check);
-- 3) SELECT das 3 colunas para authenticated (Configurações › E-mail mostra ativo, aguardando DNS ou desligado).
-- O registro CNAME de rastreio continua em records (record "Tracking"), gravado pelas funções de sempre. Nenhuma
-- função existente é trocada: email_domain_apply_check, email_domain_attach e email_domain_set_dmarc só são usadas.

-- a) guarda: nada da B3d existe; as 3 funções usadas numa versão, com o md5 (LF) de hoje
do $$
begin
  if to_regclass('manywolf.email_domains') is null then
    raise exception 'email_domains ausente; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_domains'::regclass
               and a.attname in ('tracking_subdomain', 'open_tracking', 'click_tracking') and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_domain_set_tracking') then
    raise exception 'A B3d já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('email_domain_apply_check', 'email_domain_attach', 'email_domain_set_dmarc')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and ((p.proname = 'email_domain_apply_check'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd047318c1e2961d8928e570c89c1a5fa')
             or (p.proname = 'email_domain_attach'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c0f32fee257561e80e49c31befcc5131')
             or (p.proname = 'email_domain_set_dmarc'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'deebb36613a93a33c208d71756e04040'))) <> 3 then
    raise exception 'apply_check, attach ou set_dmarc diferentes do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) as 3 colunas
alter table manywolf.email_domains
  add column tracking_subdomain text,
  add column open_tracking boolean,
  add column click_tracking boolean,
  add constraint email_domains_tracking_subdomain_check
    check (tracking_subdomain is null or tracking_subdomain ~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');

-- c) gravar o rastreio lido do Resend
create function manywolf.email_domain_set_tracking(p_id uuid, p_workspace_id uuid, p_subdomain text, p_open boolean,
  p_click boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_id is null or p_workspace_id is null
     or (p_subdomain is not null and p_subdomain !~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$') then
    raise exception 'email_domain_set_tracking: entrada inválida' using errcode = '22023';
  end if;
  update manywolf.email_domains d
  set tracking_subdomain = p_subdomain, open_tracking = p_open, click_tracking = p_click
  where d.id = p_id and d.workspace_id = p_workspace_id;
  if not found then
    return 'gone';
  end if;
  return 'applied';
end
$$;

revoke execute on function manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean)
  from public, anon, authenticated;
grant execute on function manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean) to service_role;

-- d) a tela lê as 3 colunas (as outras do grant da B5.2 e da B5.4f não mudam; resend_domain_id, created_by,
-- provider_call_at e removing_at continuam de fora)
grant select (tracking_subdomain, open_tracking, click_tracking) on manywolf.email_domains to authenticated;

commit;
