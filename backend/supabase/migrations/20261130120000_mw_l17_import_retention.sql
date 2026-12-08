begin;

-- L.17 + L.18: retenção do CSV da importação (30 dias) e limpeza da prévia abandonada (pend:428-434; plano aprovado em
-- 15/10). O arquivo fica em mw-contact-imports/<workspace>/<importação>/source.csv e só sai pela API do Storage, na
-- Edge mw-contact-retention (cron diário mw-contact-retention, migration 20261202120000); aqui ficam a marca, a fila e
-- as 2 RPCs, só de service_role.
-- 1) importação concluída (done) com finished_at há mais de 30 dias: perde só o arquivo. A linha fica sempre: a trilha
--    de consentimento (contact_email_consents) cai em cascata com ela. contact_imports.file_deleted_at marca o arquivo
--    apagado (só em done); depois disso o CSV de erros da importação deixa de sair.
-- 2) prévia (previewed) com created_at há mais de 30 dias e sem nenhum consentimento ligado: perde linha e arquivo. A
--    linha sai no banco primeiro, na mesma transação em que a importação entra na fila contact_import_purge (sem
--    grant): um commit que chegue depois recebe "não encontrada" e para limpo, sem ficar preso em running por arquivo
--    apagado no meio (o commit relê o arquivo a cada chamada). A fila só esvazia depois de o objeto sair do Storage:
--    falha do Storage deixa a entrada para a execução seguinte, sem arquivo órfão.
-- 3) running nunca entra; done nunca perde a linha.
-- contact_import_retention_due(p_limit): tira as prévias vencidas (até p_limit por chamada) e devolve a fila
-- (kind 'preview') e as concluídas vencidas sem marca (kind 'csv'), cada lista com até p_limit.
-- contact_import_retention_done(p_kind, p_workspace_id, p_import_id): depois do objeto apagado, 'csv' grava
-- file_deleted_at e 'preview' tira a entrada da fila; devolve applied ou gone (já feito ou não existe).

-- a) guarda: as tabelas da importação existem; nada da L.17 existe
do $$
begin
  if to_regclass('manywolf.contact_imports') is null or to_regclass('manywolf.contact_email_consents') is null then
    raise exception 'contact_imports ou contact_email_consents ausente; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.contact_imports'::regclass and a.attname = 'file_deleted_at'
               and not a.attisdropped)
     or to_regclass('manywolf.contact_import_purge') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('contact_import_retention_due', 'contact_import_retention_done')) then
    raise exception 'A L.17 já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) marca do arquivo apagado (só em done) e a fila das prévias tiradas
alter table manywolf.contact_imports
  add column file_deleted_at timestamptz,
  add constraint contact_imports_file_deleted_check check (file_deleted_at is null or status = 'done');
create index contact_imports_retention_idx on manywolf.contact_imports (status, finished_at)
  where status = 'done' and file_deleted_at is null;
create index contact_imports_preview_age_idx on manywolf.contact_imports (created_at) where status = 'previewed';

create table manywolf.contact_import_purge (
  import_id uuid primary key,
  workspace_id uuid not null,
  created_at timestamptz not null default now()
);
alter table manywolf.contact_import_purge enable row level security;
revoke all on table manywolf.contact_import_purge from public, anon, authenticated, service_role;

-- c) vencidas: tira as prévias e devolve o que a Edge apaga no Storage
create function manywolf.contact_import_retention_due(p_limit int)
returns table (kind text, workspace_id uuid, import_id uuid)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'contact_import_retention_due: limite inválido' using errcode = '22023';
  end if;
  -- prévia vencida e sem consentimento: a linha sai e a importação entra na fila, na mesma transação; a condição é
  -- conferida de novo na linha travada (um commit que começou no meio já a tirou de previewed)
  with gone as (
    delete from manywolf.contact_imports i
    where i.id in (select x.id from manywolf.contact_imports x
                   where x.status = 'previewed' and x.created_at < now() - interval '30 days'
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

-- d) depois do objeto apagado no Storage
create function manywolf.contact_import_retention_done(p_kind text, p_workspace_id uuid, p_import_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_kind is null or p_kind not in ('csv', 'preview') or p_workspace_id is null or p_import_id is null then
    raise exception 'contact_import_retention_done: entrada inválida' using errcode = '22023';
  end if;
  if p_kind = 'preview' then
    delete from manywolf.contact_import_purge p where p.import_id = p_import_id and p.workspace_id = p_workspace_id;
  else
    update manywolf.contact_imports i set file_deleted_at = now()
    where i.id = p_import_id and i.workspace_id = p_workspace_id and i.status = 'done' and i.file_deleted_at is null
      and i.finished_at < now() - interval '30 days';
  end if;
  return case when found then 'applied' else 'gone' end;
end
$$;

revoke execute on function manywolf.contact_import_retention_due(int),
  manywolf.contact_import_retention_done(text, uuid, uuid) from public, anon, authenticated;
grant execute on function manywolf.contact_import_retention_due(int),
  manywolf.contact_import_retention_done(text, uuid, uuid) to service_role;

commit;
