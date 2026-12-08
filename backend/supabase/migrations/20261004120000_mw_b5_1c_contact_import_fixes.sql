begin;

-- Correções da B5.1b (B5.1c, revisão do Codex em 7e88640) sobre 20261003130000_mw_b5_1b_contact_import_fixes.sql:
-- 1) contact_imports.encoding: codificação do arquivo (utf-8 ou windows-1252), detectada ou escolhida por quem importa
--    na prévia; a Edge lê o arquivo com ela no commit e no CSV de erros. create_contact_import ganha p_encoding (drop
--    antes, sem overload);
-- 2) consent_terms imutável: trigger recusa UPDATE e DELETE para qualquer papel, inclusive service_role (versão nova é
--    linha nova); start_contact_import ganha p_terms_sha256, o sha256 do texto que o front exibiu, e recusa (22023) se
--    não for o da versão (drop antes, sem overload);
-- 3) contact_import_new_tags: tags da prévia que ainda não existem no workspace, para a Edge simular o limite de 50
--    tags novas por importação como o lote;
-- contact_import_report devolve a codificação.

-- a) guarda: as 3 funções recriadas têm de ser as de antes (create_contact_import da B5.1, start_contact_import e
-- contact_import_report da B5.1b). Corpo pelo md5 do prosrc com CRLF convertido em LF e recusa de \r solto; assinatura
-- e search_path por igualdade. Sem importação gravada (encoding entra not null)
do $$
declare
  v_expected constant text[] := array[
    ['create_contact_import', 'p_workspace_id uuid, p_file_name text, p_file_sha256 text, p_file_size integer, '
      || 'p_total_rows integer, p_mapping jsonb', 'cf665498dad2a943af442ac16dc9e6c5'],
    ['start_contact_import', 'p_import_id uuid, p_consent_source text, p_consent_confirmed boolean, p_terms_version text',
     '4a6fc5ec2384e5ed9c8fcd0d68d18546'],
    ['contact_import_report', 'p_import_id uuid', '637ee8ba772dc157172eceed9737851d']];
  i int;
begin
  for i in 1 .. array_length(v_expected, 1) loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_expected[i][1]) <> 1
       or not exists (
         select 1
         from pg_catalog.pg_proc p
         join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = v_expected[i][1]
           and pg_catalog.pg_get_function_identity_arguments(p.oid) = v_expected[i][2]
           and p.prosecdef and p.proconfig = array['search_path=""']
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_expected[i][3]) then
      raise exception 'A % do banco não é a de antes da B5.1c (B5.1 ou B5.1b); nada foi aplicado.', v_expected[i][1];
    end if;
  end loop;
  if exists (select 1 from manywolf.contact_imports) then
    raise exception 'Há importação gravada antes da B5.1c; nada foi aplicado.';
  end if;
end
$$;

-- b) codificação do arquivo, gravada na prévia
alter table manywolf.contact_imports
  add column encoding text not null,
  add constraint contact_imports_encoding_check check (encoding in ('utf-8', 'windows-1252'));

-- c) texto do consentimento imutável para qualquer papel, inclusive service_role: versão nova é linha nova
create function manywolf.consent_terms_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'O texto de consentimento não muda: publique uma versão nova.';
end
$$;
create trigger consent_terms_immutable before update or delete on manywolf.consent_terms
  for each row execute function manywolf.consent_terms_immutable();

-- d) importação nova com a codificação usada na prévia; o resto igual ao da B5.1
drop function manywolf.create_contact_import(uuid, text, text, int, int, jsonb);
create function manywolf.create_contact_import(
  p_workspace_id uuid,
  p_file_name text,
  p_file_sha256 text,
  p_file_size int,
  p_total_rows int,
  p_mapping jsonb,
  p_encoding text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite importar contatos.' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_file_name, ''))) not between 1 and 255 or coalesce(p_file_sha256, '') !~ '^[0-9a-f]{64}$'
     or coalesce(p_file_size, 0) not between 1 and 10485760 then
    raise exception 'O arquivo precisa ser um CSV de até 10 MB.' using errcode = '22023';
  end if;
  if coalesce(p_total_rows, 0) not between 1 and 50000 then
    raise exception 'O arquivo precisa ter de 1 a 50 mil linhas de contato.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_mapping) is distinct from 'object' or jsonb_typeof(p_mapping->'email') is distinct from 'number' then
    raise exception 'Escolha a coluna do e-mail.' using errcode = '22023';
  end if;
  if p_encoding is null or p_encoding not in ('utf-8', 'windows-1252') then
    raise exception 'Escolha a codificação do arquivo.' using errcode = '22023';
  end if;

  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding)
  values (p_workspace_id, auth.uid(), btrim(p_file_name), p_file_sha256, p_file_size, p_total_rows, p_mapping, p_encoding)
  returning id into v_id;
  return v_id;
end
$$;

-- e) consentimento: além da versão, o sha256 do texto que o front exibiu tem de ser o dela; o resto igual ao da B5.1b
drop function manywolf.start_contact_import(uuid, text, boolean, text);
create function manywolf.start_contact_import(
  p_import_id uuid,
  p_consent_source text,
  p_consent_confirmed boolean,
  p_terms_version text,
  p_terms_sha256 text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_workspace(p_import_id);
  v_status text;
  v_source text := btrim(regexp_replace(coalesce(p_consent_source, ''), '\s+', ' ', 'g'));
  v_terms_sha256 text;
begin
  select i.status into v_status from manywolf.contact_imports i where i.id = p_import_id and i.workspace_id = v_ws
  for update;
  if v_status <> 'previewed' then
    return v_status;
  end if;
  if char_length(v_source) not between 3 and 200 then
    raise exception 'Informe de onde vieram os contatos (de 3 a 200 caracteres).' using errcode = '22023';
  end if;
  if p_consent_confirmed is not true then
    raise exception 'Confirme que os contatos autorizaram receber seus e-mails.' using errcode = '22023';
  end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms_sha256
  from manywolf.consent_terms t
  where t.version = p_terms_version;
  if v_terms_sha256 is null or v_terms_sha256 is distinct from p_terms_sha256 then
    raise exception 'O texto de consentimento mudou. Recarregue a página e confirme de novo.' using errcode = '22023';
  end if;

  update manywolf.contact_imports i
  set status = 'running', consent_source = v_source, consented_by = auth.uid(), consented_at = now(),
      terms_version = p_terms_version, terms_sha256 = v_terms_sha256
  where i.id = p_import_id;
  return 'running';
end
$$;

-- f) tags da prévia que ainda não existem no workspace, pela comparação do lote (nome por tag_name_normalize, sem
-- caixa); até 5.000 por chamada, em qualquer ordem
create function manywolf.contact_import_new_tags(p_workspace_id uuid, p_tags text[])
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_access(p_workspace_id);
begin
  if coalesce(cardinality(p_tags), 0) > 5000 or pg_column_size(p_tags) > 2097152 then
    raise exception 'Não foi possível conferir a prévia.' using errcode = '22023';
  end if;
  return array(
    select distinct t.name
    from unnest(coalesce(p_tags, '{}'::text[])) as t(name)
    where not exists (select 1 from manywolf.tags g
                      where g.workspace_id = v_ws and lower(g.name) = lower(manywolf.tag_name_normalize(t.name))));
end
$$;

-- g) relatório com a codificação; o resto igual ao da B5.1b
create or replace function manywolf.contact_import_report(p_import_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_workspace(p_import_id);
  v_report jsonb;
begin
  select jsonb_build_object(
      'id', i.id,
      'workspace_id', i.workspace_id,
      'status', i.status,
      'file_name', i.file_name,
      'file_sha256', i.file_sha256,
      'encoding', i.encoding,
      'total_rows', i.total_rows,
      'processed_rows', i.processed_through,
      'created', i.created_count,
      'updated', i.updated_count,
      'new_tags', i.new_tags,
      'ignored', coalesce((
        select jsonb_object_agg(r.reason, r.n)
        from (select x.reason, count(*) as n from manywolf.contact_import_issues x
              where x.import_id = i.id
                and x.reason in ('email_invalid', 'duplicate_in_file', 'too_many_columns', 'blocked', 'phone_conflict')
              group by x.reason) r), '{}'::jsonb),
      'warnings', coalesce((
        select jsonb_object_agg(r.reason, r.n)
        from (select x.reason, count(*) as n from manywolf.contact_import_issues x
              where x.import_id = i.id
                and x.reason in ('phone_invalid', 'field_invalid', 'name_invalid', 'tag_invalid', 'tags_limit')
              group by x.reason) r), '{}'::jsonb),
      'mapping', i.mapping,
      'consent_source', i.consent_source,
      'consented_at', i.consented_at,
      'terms_version', i.terms_version,
      'created_at', i.created_at,
      'finished_at', i.finished_at)
    into v_report
  from manywolf.contact_imports i
  where i.id = p_import_id and i.workspace_id = v_ws;
  return v_report;
end
$$;

-- h) permissões das funções recriadas e da nova, como as da B5.1b
revoke execute on function manywolf.create_contact_import(uuid, text, text, int, int, jsonb, text) from public, anon;
revoke execute on function manywolf.start_contact_import(uuid, text, boolean, text, text) from public, anon;
revoke execute on function manywolf.contact_import_new_tags(uuid, text[]) from public, anon;
grant execute on function manywolf.create_contact_import(uuid, text, text, int, int, jsonb, text) to authenticated;
grant execute on function manywolf.start_contact_import(uuid, text, boolean, text, text) to authenticated;
grant execute on function manywolf.contact_import_new_tags(uuid, text[]) to authenticated;

commit;
