begin;

-- L.17b: achado do Codex na L.17 + L.18 (3c1058c, BLOQUEADO). Na contact_import_retention_due, o LIMIT da seleção das
-- prévias vencidas vinha antes da exclusão das que têm consentimento: com 200 prévias antigas protegidas, a seleção
-- pegava sempre as mesmas 200, o delete externo descartava todas e uma prévia elegível mais nova nunca entrava na fila
-- (o CSV dela ficava para sempre). Agora o filtro de consentimento vem dentro da seleção, antes do LIMIT; a rechecagem
-- na linha travada continua (um commit que começou no meio já a tirou de previewed). O resto do corpo, a assinatura, o
-- retorno, os atributos e os grants são os da 20261130120000 (create or replace mantém os grants: só service_role).
-- Guarda: uma versão, com o md5 da 20261130120000.

-- a) guarda
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_limit integer'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'f75e69e29408e1bfaf2f055a5204f36c') then
    raise exception 'contact_import_retention_due do banco não é a de 20261130120000 (uma versão, md5 f75e69e29408e1bfaf2f055a5204f36c); nada foi aplicado.';
  end if;
end
$$;

-- b) consentimento filtrado antes do LIMIT
create or replace function manywolf.contact_import_retention_due(p_limit int)
returns table (kind text, workspace_id uuid, import_id uuid)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'contact_import_retention_due: limite inválido' using errcode = '22023';
  end if;
  -- prévia vencida e sem consentimento: a linha sai e a importação entra na fila, na mesma transação. O consentimento
  -- é filtrado antes do LIMIT (L.17b: prévias protegidas não ocupam o lote) e conferido de novo na linha travada (um
  -- commit que começou no meio já a tirou de previewed)
  with gone as (
    delete from manywolf.contact_imports i
    where i.id in (select x.id from manywolf.contact_imports x
                   where x.status = 'previewed' and x.created_at < now() - interval '30 days'
                     and not exists (select 1 from manywolf.contact_email_consents c
                                     where c.import_id = x.id and c.workspace_id = x.workspace_id)
                   order by x.created_at
                   limit p_limit
                   for update skip locked)
      and i.status = 'previewed'
      and not exists (select 1 from manywolf.contact_email_consents c
                      where c.import_id = i.id and c.workspace_id = i.workspace_id)
    returning i.id, i.workspace_id
  )
  insert into manywolf.contact_import_purge (import_id, workspace_id)
  select g.id, g.workspace_id from gone g
  on conflict on constraint contact_import_purge_pkey do nothing;

  return query
    (select 'preview'::text, p.workspace_id, p.import_id
     from manywolf.contact_import_purge p
     order by p.created_at
     limit p_limit)
    union all
    (select 'csv'::text, i.workspace_id, i.id
     from manywolf.contact_imports i
     where i.status = 'done' and i.file_deleted_at is null and i.finished_at < now() - interval '30 days'
     order by i.finished_at
     limit p_limit);
end
$$;

commit;
