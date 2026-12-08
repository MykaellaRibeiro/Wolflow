begin;

-- Correções da B5.1 (B5.1b, revisão do Codex) sobre 20261003120000_mw_b5_1_contact_import.sql:
-- S1/B3) contact_import_access: toda ação da Edge confere membership e papel (admin, editor) antes de ler o corpo e
--     usa o workspace canônico devolvido aqui, no caminho do bucket e nas RPCs;
-- B1/B2) contact_import_resolve: e-mail e telefone resolvidos sempre; telefone de outro contato que não o do e-mail é
--     phone_conflict sem mudar nada; a mesma resolução no lote e na prévia (contact_import_preview, só leitura);
-- B4) motivo too_many_columns (linha com mais colunas que o cabeçalho), marcado pela Edge;
-- I1) lote recusado antes do loop acima de 2 MB, com string acima de 1.000 caracteres, mais de 50 tags ou mais de 50
--     campos por linha; avisos name_invalid, tag_invalid e tags_limit vindos da Edge;
-- I4) consentimento com a versão e o sha256 do texto aceito; o texto fica só em consent_terms.
-- contact_import_blocked sai (a prévia usa contact_import_preview); start_contact_import ganha p_terms_version
-- (drop antes, sem overload).

-- a) guarda: as 4 funções recriadas ou removidas têm de ser as da B5.1. Corpo pelo md5 do prosrc com CRLF convertido
-- em LF e recusa de \r solto; assinatura e search_path por igualdade. Sem importação gravada (as colunas novas do
-- consentimento entram not null)
do $$
declare
  v_expected constant text[] := array[
    ['import_contacts_batch', 'p_import_id uuid, p_first_line integer, p_rows jsonb', '008dc746924bd9419177571de1ca1407'],
    ['start_contact_import', 'p_import_id uuid, p_consent_source text, p_consent_confirmed boolean',
     'a3b86e59587e13ee291ce2a8e44f30b8'],
    ['contact_import_report', 'p_import_id uuid', 'e02883298b8f3777124976c86b4e34e4'],
    ['contact_import_blocked', 'p_import_id uuid, p_emails text[]', 'd8a3e608d3c0de1720ea5e21724b2e58']];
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
      raise exception 'A % do banco não é a da B5.1 (20261003120000); nada foi aplicado.', v_expected[i][1];
    end if;
  end loop;
  if exists (select 1 from manywolf.contact_imports i where i.status <> 'previewed')
     or exists (select 1 from manywolf.contact_email_consents) then
    raise exception 'Há importação gravada antes da B5.1b; nada foi aplicado.';
  end if;
end
$$;

-- b) motivos novos: too_many_columns (ignorada), name_invalid (aviso)
alter table manywolf.contact_import_issues drop constraint contact_import_issues_reason_check;
alter table manywolf.contact_import_issues add constraint contact_import_issues_reason_check check (reason in (
  'email_invalid', 'duplicate_in_file', 'too_many_columns', 'blocked', 'phone_conflict',
  'phone_invalid', 'field_invalid', 'name_invalid', 'tag_invalid', 'tags_limit'));

-- c) texto do consentimento, num lugar só: o front lê daqui o texto da versão que mostra; a importação grava a versão
-- e o sha256 do texto. Texto da plataforma, sem workspace; versão nova é linha nova, nunca update
create table manywolf.consent_terms (
  version text primary key,
  body text not null,
  created_at timestamptz not null default now(),
  constraint consent_terms_version_check check (version ~ '^[a-z0-9][a-z0-9._-]{0,31}$'),
  constraint consent_terms_body_check check (char_length(btrim(body)) between 10 and 4000)
);
insert into manywolf.consent_terms (version, body) values ('v1',
  'Confirmo que as pessoas desta lista autorizaram receber e-mails da minha empresa, que sei de onde veio cada '
  || 'contato e que quem pedir para sair será tirado da lista.');

alter table manywolf.contact_imports
  add column terms_version text references manywolf.consent_terms (version),
  add column terms_sha256 text,
  drop constraint contact_imports_consent_check,
  add constraint contact_imports_consent_check check (status = 'previewed'
    or (consent_source is not null and consented_by is not null and consented_at is not null
        and terms_version is not null and terms_sha256 ~ '^[0-9a-f]{64}$'));
alter table manywolf.contact_email_consents
  add column terms_version text not null references manywolf.consent_terms (version),
  add column terms_sha256 text not null,
  add constraint contact_email_consents_terms_sha256_check check (terms_sha256 ~ '^[0-9a-f]{64}$');

-- d) workspace canônico para a Edge, antes de ler o corpo: inexistente ou não-membro → P0002; agent e viewer → 42501
create function manywolf.contact_import_access(p_workspace_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  select w.id into v_ws from manywolf.workspaces w where w.id = p_workspace_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite importar contatos.' using errcode = '42501';
  end if;
  return v_ws;
end
$$;

-- e) resolução de uma linha válida contra o banco, a mesma no lote e na prévia. Bloqueado primeiro; depois e-mail e
-- telefone (com e sem o 9), sempre: telefone de outro contato que não o do e-mail, de contato com outro e-mail ou de
-- mais de um contato → phone_conflict; contato do e-mail → update; senão, contato único do telefone e sem e-mail →
-- update pelo telefone (by_phone); senão create. contact_phone: telefone atual do contato achado. Interna
create function manywolf.contact_import_resolve(p_workspace_id uuid, p_email text, p_phone text)
returns table (outcome text, contact_id uuid, by_phone boolean, contact_phone text)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_contact uuid;
  v_contact_phone text;
  v_matches int := 0;
  v_match uuid;
  v_match_phone text;
  v_match_has_email boolean := false;
begin
  if exists (select 1 from manywolf.email_suppressions s where s.workspace_id = p_workspace_id and s.email = p_email) then
    return query select 'blocked'::text, null::uuid, false, null::text;
    return;
  end if;
  select c.id, c.phone into v_contact, v_contact_phone
  from manywolf.contacts c
  where c.workspace_id = p_workspace_id and c.email = p_email;
  if p_phone is not null then
    select count(*)::int, (array_agg(m.id))[1], (array_agg(m.phone))[1], coalesce(bool_or(m.email is not null), false)
      into v_matches, v_match, v_match_phone, v_match_has_email
    from (select c.id, c.phone, c.email from manywolf.contacts c
          where c.workspace_id = p_workspace_id and c.phone is not null
            and manywolf.phone_match_key(c.phone) = manywolf.phone_match_key(p_phone)
            and c.id is distinct from v_contact
          limit 2) m;
  end if;

  if v_matches > 0 and (v_contact is not null or v_matches > 1 or v_match_has_email) then
    return query select 'phone_conflict'::text, null::uuid, false, null::text;
  elsif v_contact is not null then
    return query select 'update'::text, v_contact, false, v_contact_phone;
  elsif v_matches = 1 then
    return query select 'update'::text, v_match, true, v_match_phone;
  else
    return query select 'create'::text, null::uuid, false, null::text;
  end if;
end
$$;

-- f) prévia sem gravar: até 5.000 linhas válidas [{email, phone}] na ordem do arquivo. Por linha: outcome (blocked,
-- phone_conflict, create, update), key (chave do telefone da linha) e claim (chave que a linha deixa num contato). A
-- Edge marca phone_conflict na linha cujo key uma linha anterior do mesmo arquivo deixou, como o lote faz gravando
create function manywolf.contact_import_preview(p_workspace_id uuid, p_rows jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_access(p_workspace_id);
  v_count int := case when jsonb_typeof(p_rows) = 'array' then jsonb_array_length(p_rows) else -1 end;
begin
  if v_count not between 0 and 5000 or pg_column_size(p_rows) > 2097152 then
    raise exception 'Não foi possível conferir a prévia.' using errcode = '22023';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
        'outcome', r.outcome,
        'key', manywolf.phone_match_key(p.phone),
        'claim', case
          when r.outcome = 'create' or (r.outcome = 'update' and r.by_phone) then manywolf.phone_match_key(p.phone)
          when r.outcome = 'update' and (r.contact_phone is null
            or manywolf.phone_match_key(r.contact_phone) = manywolf.phone_match_key(p.phone))
            then manywolf.phone_match_key(p.phone)
        end)
      order by e.ordinality)
    from jsonb_array_elements(p_rows) with ordinality e
    cross join lateral (select case when e.value->>'phone' ~ '^\+[1-9][0-9]{7,14}$' then e.value->>'phone' end
                        as phone) p
    cross join lateral manywolf.contact_import_resolve(v_ws, e.value->>'email', p.phone) r), '[]'::jsonb);
end
$$;

-- g) sai: a prévia usa contact_import_preview
drop function manywolf.contact_import_blocked(uuid, text[]);

-- h) consentimento com a versão do texto aceito (p_terms_version, de consent_terms) e o sha256 dele
drop function manywolf.start_contact_import(uuid, text, boolean);
create function manywolf.start_contact_import(
  p_import_id uuid,
  p_consent_source text,
  p_consent_confirmed boolean,
  p_terms_version text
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
  if v_terms_sha256 is null then
    raise exception 'O texto de consentimento mudou. Recarregue a página e confirme de novo.' using errcode = '22023';
  end if;

  update manywolf.contact_imports i
  set status = 'running', consent_source = v_source, consented_by = auth.uid(), consented_at = now(),
      terms_version = p_terms_version, terms_sha256 = v_terms_sha256
  where i.id = p_import_id;
  return 'running';
end
$$;

-- i) lote: tetos antes do loop (I1), resolução por contact_import_resolve (B1), too_many_columns e avisos novos,
-- consentimento com a versão do texto (I4); o resto igual ao da B5.1
create or replace function manywolf.import_contacts_batch(p_import_id uuid, p_first_line int, p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_workspace(p_import_id);
  v_imp record;
  v_count int := case when jsonb_typeof(p_rows) = 'array' then jsonb_array_length(p_rows) else 0 end;
  v_last int;
  v_row jsonb;
  v_ord bigint;
  v_line int;
  v_issue text;
  v_outcome text;
  v_warn text[];
  v_email text;
  v_name text;
  v_phone text;
  v_contact uuid;
  v_tag text;
  v_tag_id uuid;
  v_key text;
  v_val jsonb;
  v_field_id uuid;
  v_field_type text;
  v_value jsonb;
  v_created int := 0;
  v_updated int := 0;
  v_new_tags int;
begin
  if v_count not between 1 and 1000 or p_first_line is null or p_first_line < 1 then
    raise exception 'Não foi possível ler o lote da importação.' using errcode = '22023';
  end if;
  -- tetos do lote: 2 MB; por linha, até 50 tags, até 50 campos e nenhuma string (valor ou chave) acima de 1.000
  if pg_column_size(p_rows) > 2097152
     or exists (
       select 1
       from jsonb_array_elements(p_rows) as r(value)
       where case when jsonb_typeof(r.value->'tags') = 'array' then jsonb_array_length(r.value->'tags') else 0 end > 50
          or case when jsonb_typeof(r.value->'fields') = 'object'
               then (select count(*) from jsonb_object_keys(r.value->'fields') as k(key)) else 0 end > 50
          or case when jsonb_typeof(r.value->'fields') = 'object'
               then exists (select 1 from jsonb_object_keys(r.value->'fields') as k(key) where char_length(k.key) > 1000)
               else false end
          or exists (select 1 from jsonb_path_query(r.value, '$.**') as v(value)
                     where jsonb_typeof(v.value) = 'string' and char_length(v.value #>> '{}') > 1000)) then
    raise exception 'Não foi possível ler o lote da importação.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mw_contact_import_ws:' || v_ws::text, 0));
  select i.status, i.total_rows, i.processed_through, i.consent_source, i.consented_by, i.consented_at, i.new_tags,
         i.terms_version, i.terms_sha256
    into v_imp
  from manywolf.contact_imports i
  where i.id = p_import_id
  for update;

  if v_imp.status = 'previewed' then
    raise exception 'Confirme a origem dos contatos antes de importar.' using errcode = '22023';
  end if;
  if v_imp.status = 'done' or p_first_line <> v_imp.processed_through + 1 then
    return jsonb_build_object('applied', false, 'processed_through', v_imp.processed_through, 'status', v_imp.status);
  end if;
  v_last := p_first_line + v_count - 1;
  if v_last > v_imp.total_rows then
    raise exception 'Não foi possível ler o lote da importação.' using errcode = '22023';
  end if;
  v_new_tags := v_imp.new_tags;

  for v_row, v_ord in select e.value, e.ordinality from jsonb_array_elements(p_rows) with ordinality e loop
    v_line := p_first_line + v_ord::int - 1;
    v_warn := '{}';
    v_contact := null;
    v_email := null;
    v_phone := null;

    v_issue := v_row->>'issue';
    if v_issue is not null and v_issue not in ('email_invalid', 'duplicate_in_file', 'too_many_columns') then
      raise exception 'Não foi possível ler o lote da importação.' using errcode = '22023';
    end if;
    if v_issue is null then
      v_email := v_row->>'email';
      if not manywolf.email_is_valid(v_email) then
        v_issue := 'email_invalid';
      end if;
    end if;

    if v_issue is null then
      v_phone := nullif(v_row->>'phone', '');
      if v_phone is not null and v_phone !~ '^\+[1-9][0-9]{7,14}$' then
        v_phone := null;
        v_warn := v_warn || 'phone_invalid'::text;
      end if;
      -- avisos da leitura do arquivo na Edge
      v_warn := v_warn || array(
        select w.value from jsonb_array_elements_text(
          case when jsonb_typeof(v_row->'warnings') = 'array' then v_row->'warnings' else '[]'::jsonb end) as w(value)
        where w.value in ('phone_invalid', 'field_invalid', 'name_invalid', 'tag_invalid', 'tags_limit'));

      select r.outcome, r.contact_id into v_outcome, v_contact
      from manywolf.contact_import_resolve(v_ws, v_email, v_phone) r;
      if v_outcome in ('blocked', 'phone_conflict') then
        v_issue := v_outcome;
      end if;
    end if;

    if v_issue is not null then
      insert into manywolf.contact_import_issues (workspace_id, import_id, line_no, reason)
      values (v_ws, p_import_id, v_line, v_issue)
      on conflict do nothing;
      continue;
    end if;

    v_name := nullif(btrim(v_row->>'name'), '');
    if v_contact is null then
      insert into manywolf.contacts (workspace_id, email, name, phone)
      values (v_ws, v_email, v_name, v_phone)
      returning id into v_contact;
      v_created := v_created + 1;
    else
      -- só acrescenta: nome, telefone e e-mail preenchem o vazio
      update manywolf.contacts c
      set name = coalesce(c.name, v_name),
          phone = coalesce(c.phone, v_phone),
          email = coalesce(c.email, v_email),
          updated_at = now()
      where c.id = v_contact and c.workspace_id = v_ws
        and ((c.name is null and v_name is not null) or (c.phone is null and v_phone is not null) or c.email is null);
      v_updated := v_updated + 1;
    end if;

    -- tags somam; nome pela normalização das tags (20260930150000_mw_b1_11b_tags_jobs_fixes.sql:47); até 50 novas
    for v_tag in
      select distinct manywolf.tag_name_normalize(t)
      from jsonb_array_elements_text(
        case when jsonb_typeof(v_row->'tags') = 'array' then v_row->'tags' else '[]'::jsonb end) t
    loop
      if char_length(v_tag) not between 1 and 50 then
        v_warn := v_warn || 'tag_invalid'::text;
        continue;
      end if;
      select t.id into v_tag_id from manywolf.tags t where t.workspace_id = v_ws and lower(t.name) = lower(v_tag);
      if v_tag_id is null then
        if v_new_tags >= 50 then
          v_warn := v_warn || 'tags_limit'::text;
          continue;
        end if;
        insert into manywolf.tags (workspace_id, name) values (v_ws, v_tag)
        on conflict do nothing
        returning id into v_tag_id;
        if v_tag_id is null then
          -- criada por outra pessoa no mesmo instante
          select t.id into v_tag_id from manywolf.tags t where t.workspace_id = v_ws and lower(t.name) = lower(v_tag);
        else
          v_new_tags := v_new_tags + 1;
        end if;
      end if;
      insert into manywolf.contact_tags (workspace_id, contact_id, tag_id)
      values (v_ws, v_contact, v_tag_id)
      on conflict do nothing;
    end loop;

    -- campo personalizado existente, valor pelo tipo como no set_field do motor
    -- (20260929130000_mw_b2_8b_run_owner.sql:479-511); só preenche o vazio
    for v_key, v_val in
      select f.key, f.value
      from jsonb_each(case when jsonb_typeof(v_row->'fields') = 'object' then v_row->'fields' else '{}'::jsonb end) f
    loop
      v_field_id := null;
      select cf.id, cf.field_type into v_field_id, v_field_type
      from manywolf.custom_fields cf
      where cf.workspace_id = v_ws and cf.key = v_key;
      v_value := case
        when v_field_id is null then null
        when v_field_type = 'text' and jsonb_typeof(v_val) = 'string' and btrim(v_val #>> '{}') <> '' then v_val
        when v_field_type = 'number' and jsonb_typeof(v_val) = 'number' then v_val
        when v_field_type = 'boolean' and jsonb_typeof(v_val) = 'boolean' then v_val
        when v_field_type = 'date' and jsonb_typeof(v_val) = 'string'
          and (v_val #>> '{}') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then v_val
      end;
      if v_value is not null and v_field_type = 'date' then
        begin
          if to_char((v_value #>> '{}')::date, 'YYYY-MM-DD') <> (v_value #>> '{}') then
            v_value := null;
          end if;
        exception when datetime_field_overflow or invalid_datetime_format then
          v_value := null;
        end;
      end if;
      if v_value is null then
        v_warn := v_warn || 'field_invalid'::text;
      else
        insert into manywolf.contact_field_values (workspace_id, contact_id, field_id, value)
        values (v_ws, v_contact, v_field_id, v_value)
        on conflict (contact_id, field_id) do nothing;
      end if;
    end loop;

    insert into manywolf.contact_email_consents
      (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256)
    values (v_ws, v_contact, p_import_id, v_imp.consent_source, v_imp.consented_by, v_imp.consented_at,
            v_imp.terms_version, v_imp.terms_sha256)
    on conflict (contact_id, import_id) do nothing;

    insert into manywolf.contact_import_issues (workspace_id, import_id, line_no, reason)
    select distinct v_ws, p_import_id, v_line, w from unnest(v_warn) w
    on conflict do nothing;
  end loop;

  update manywolf.contact_imports i
  set processed_through = v_last,
      created_count = i.created_count + v_created,
      updated_count = i.updated_count + v_updated,
      new_tags = v_new_tags,
      status = case when v_last = i.total_rows then 'done' else i.status end,
      finished_at = case when v_last = i.total_rows then now() end
  where i.id = p_import_id;

  return jsonb_build_object('applied', true, 'processed_through', v_last,
    'status', case when v_last = v_imp.total_rows then 'done' else 'running' end);
end
$$;

-- j) relatório com too_many_columns entre as ignoradas, name_invalid entre os avisos e a versão do texto aceito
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

-- k) permissões: o texto do consentimento legível por quem está logado; o resto só pelas RPCs
alter table manywolf.consent_terms enable row level security;
create policy consent_terms_select_authenticated on manywolf.consent_terms for select to authenticated using (true);
revoke all on table manywolf.consent_terms from public, anon, authenticated;
grant select on manywolf.consent_terms to authenticated;
grant all on table manywolf.consent_terms to service_role;

revoke execute on function manywolf.contact_import_access(uuid) from public, anon;
revoke execute on function manywolf.contact_import_resolve(uuid, text, text) from public, anon, authenticated;
revoke execute on function manywolf.contact_import_preview(uuid, jsonb) from public, anon;
revoke execute on function manywolf.start_contact_import(uuid, text, boolean, text) from public, anon;
grant execute on function manywolf.contact_import_access(uuid) to authenticated;
grant execute on function manywolf.contact_import_preview(uuid, jsonb) to authenticated;
grant execute on function manywolf.start_contact_import(uuid, text, boolean, text) to authenticated;

commit;
