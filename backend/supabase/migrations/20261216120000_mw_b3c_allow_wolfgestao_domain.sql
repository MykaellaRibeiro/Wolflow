begin;

-- B3c: a raiz wolfgestao.com passa a ser aceita como domínio de envio (decisão da dona de 19/10: remetente
-- contato@wolfgestao.com no domínio principal, risco de reputação aceito; revê a decisão 007 só para esse nome). Os
-- outros bloqueios continuam: resend.com, resend.dev e subdomínios deles, e os sufixos .local, .localhost, .test,
-- .example, .invalid, .internal e .arpa. Só a email_domain_reserve muda; mesma assinatura e retorno, create or replace
-- sem overload, grants mantidos (authenticated executa; public e anon não).

-- guarda: a email_domain_reserve do banco é a da B5.2b (20261005190000_mw_b5_2b_email_domains_fixes.sql:63-114), uma
-- versão só, corpo pelo md5 do prosrc com CRLF convertido em LF (249def12da3ff6f8ebc91405462047c8) e recusado se
-- sobrar \r; assinatura, retorno e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_name text'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(id uuid, name text, status text, resend_domain_id text)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '249def12da3ff6f8ebc91405462047c8') then
    raise exception 'A email_domain_reserve do banco não é a da B5.2b (20261005190000); nada foi aplicado.';
  end if;
end
$$;

-- igual à B5.2b, menos 'wolfgestao.com' na lista de nomes bloqueados
create or replace function manywolf.email_domain_reserve(p_workspace_id uuid, p_name text)
returns table (id uuid, name text, status text, resend_domain_id text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := regexp_replace(lower(btrim(coalesce(p_name, ''))), '\.$', '');
  v_row manywolf.email_domains;
  v_id uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar o domínio de envio.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 4 and 253
     or v_name !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{0,58}[a-z0-9])$' then
    raise exception 'Domínio inválido. Use um nome como news.suaempresa.com.br.' using errcode = '22023';
  end if;
  if v_name ~ '\.(local|localhost|test|example|invalid|internal|arpa)$'
     or v_name in ('resend.com', 'resend.dev')
     or v_name ~ '\.resend\.(com|dev)$' then
    raise exception 'Este domínio não pode ser usado para envio.' using errcode = '22023';
  end if;

  -- dois cadastros ao mesmo tempo no workspace não passam do limite de 1
  perform pg_advisory_xact_lock(hashtextextended('mw_email_domain:' || p_workspace_id::text, 0));

  select * into v_row from manywolf.email_domains d where d.workspace_id = p_workspace_id for update;
  if found then
    if v_row.name = v_name and v_row.status = 'creating' then
      return query select v_row.id, v_row.name, v_row.status, v_row.resend_domain_id;
      return;
    end if;
    raise exception 'Este workspace já tem um domínio de envio. Remova o atual para cadastrar outro.'
      using errcode = '22023';
  end if;

  -- unique(workspace_id) já conferido sob o lock: o conflito que sobra é o nome de outro workspace
  insert into manywolf.email_domains (workspace_id, name, created_by)
  values (p_workspace_id, v_name, auth.uid())
  on conflict do nothing
  returning id into v_id;
  if v_id is null then
    raise exception 'Este domínio não está disponível.' using errcode = '22023';
  end if;
  return query select v_id, v_name, 'creating'::text, null::text;
end
$$;

commit;
