begin;

-- B5.2c: só uma chamada ao Resend por reserva. A prova real da entrega 2 mostrou que o Resend aceita 2 domínios com o
-- mesmo nome no team: o duplo clique (2 creates em paralelo) passava as duas pela email_domain_reserve (a 2ª recebe a
-- mesma linha em 'creating', 20261005190000_mw_b5_2b_email_domains_fixes.sql:93-97), as duas chamavam o Resend e a 2ª
-- ficava com um domínio órfão e 500. A email_domain_reserve não muda. Coluna nova provider_call_at (fora do select de
-- authenticated) e email_domain_claim_create, de service_role, chamada pela mw-email-domain antes de qualquer create
-- ou remove de 'creating', com a linha travada:
--   first: linha em 'creating' sem chamada anterior; grava a hora e a Edge chama o Resend;
--   busy:  chamada anterior há menos de 30 s (o timeout de cada chamada ao Resend é 10 s); a Edge não chama o Resend;
--   retry: chamada anterior há 30 s ou mais (terminou sem vincular); grava a hora e a Edge procura pelo nome antes;
--   gone:  linha inexistente ou fora de 'creating'.

-- a) guarda: a tabela é a da B5.2 e nada da B5.2c existe ainda
do $$
begin
  if not exists (
       select 1 from pg_catalog.pg_constraint c
       where c.conrelid = 'manywolf.email_domains'::regclass and c.conname = 'email_domains_resend_check')
     or exists (
       select 1 from pg_catalog.pg_attribute a
       where a.attrelid = 'manywolf.email_domains'::regclass and a.attname = 'provider_call_at' and not a.attisdropped)
     or exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_domain_claim_create') then
    raise exception 'A B5.2c já foi aplicada em parte, ou email_domains não é a da B5.2; nada foi aplicado.';
  end if;
end
$$;

-- b) hora da última chamada ao Resend para esta reserva (create, reconcile ou remove de 'creating')
alter table manywolf.email_domains add column provider_call_at timestamptz;

-- c) claim da chamada ao Resend, com a linha travada
create function manywolf.email_domain_claim_create(p_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_id is null then
    raise exception 'email_domain_claim_create: id obrigatório' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found or v_row.status <> 'creating' then
    return 'gone';
  end if;
  if v_row.provider_call_at is not null and v_row.provider_call_at > now() - interval '30 seconds' then
    return 'busy';
  end if;

  update manywolf.email_domains d set provider_call_at = now(), updated_at = now() where d.id = p_id;
  return case when v_row.provider_call_at is null then 'first' else 'retry' end;
end
$$;

revoke execute on function manywolf.email_domain_claim_create(uuid) from public, anon, authenticated;
grant execute on function manywolf.email_domain_claim_create(uuid) to service_role;

commit;
