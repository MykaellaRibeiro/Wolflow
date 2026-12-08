begin;

-- Importação de contatos por CSV (B5.1), base do e-mail marketing. O arquivo fica no bucket privado
-- mw-contact-imports (<workspace_id>/<import_id>/source.csv), sem policy em storage.objects: só a Edge
-- mw-contact-import lê e grava, pelo service_role. A Edge lê o arquivo e manda as linhas em lotes; as RPCs abaixo
-- conferem o papel (admin e editor importam) e gravam. Regras:
-- - e-mail normalizado (minúsculas, sem espaço) e único por workspace em contacts.email;
-- - mesmo e-mail atualiza o contato; sem e-mail igual, o telefone igual (com e sem o 9 do celular BR) de um contato
--   sem e-mail (Instagram ou WhatsApp) recebe o e-mail; telefone de contato com outro e-mail: linha ignorada;
-- - a importação só acrescenta: nome, telefone, e-mail e campo preenchem o vazio; tags somam; até 50 tags novas;
-- - e-mail da lista de bloqueio do workspace nunca cria nem atualiza contato;
-- - consentimento declarado na importação e gravado por contato (origem, data, importação, quem).

-- a) e-mail já normalizado: minúsculas ASCII, até 254 caracteres, parte local até 64, domínio com ponto e último
-- rótulo começando por letra. Mesma regra de EMAIL_RE em functions/mw-contact-import/csv.ts
create function manywolf.email_is_valid(p_email text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_email is not null
    and char_length(p_email) <= 254
    and char_length(split_part(p_email, '@', 1)) <= 64
    and p_email ~ '^[a-z0-9!#$%&''*+/=?^_`{|}~-]+(\.[a-z0-9!#$%&''*+/=?^_`{|}~-]+)*@([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]([a-z0-9-]*[a-z0-9])?$'
$$;

-- b) chave de comparação do telefone: celular BR sem o 9 (+55 DDD 9 + 8 dígitos de 6 a 9), para casar com o número do
-- WhatsApp que chega sem o 9 (20261002140000_mw_b4_1_wa_accounts.sql:37,150); o resto fica como está
create function manywolf.phone_match_key(p_phone text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when p_phone ~ '^\+55[1-9][1-9]9[6-9][0-9]{7}$' then substr(p_phone, 1, 5) || substr(p_phone, 7)
              else p_phone end
$$;

alter table manywolf.contacts add constraint contacts_email_check check (email is null or manywolf.email_is_valid(email));
create unique index contacts_workspace_email_key on manywolf.contacts (workspace_id, email) where email is not null;
create index contacts_workspace_phone_key_idx on manywolf.contacts (workspace_id, manywolf.phone_match_key(phone))
  where phone is not null;

-- c) importação: arquivo, mapeamento de colunas, consentimento e progresso. Quem importou e quem consentiu sem FK: o
-- registro sobrevive à remoção do usuário
create table manywolf.contact_imports (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  created_by uuid not null,
  file_name text not null,
  file_sha256 text not null,
  file_size int not null,
  total_rows int not null,
  mapping jsonb not null,
  status text not null default 'previewed',
  consent_source text,
  consented_by uuid,
  consented_at timestamptz,
  processed_through int not null default 0,
  created_count int not null default 0,
  updated_count int not null default 0,
  new_tags int not null default 0,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  constraint contact_imports_status_check check (status in ('previewed', 'running', 'done')),
  constraint contact_imports_file_name_check check (char_length(file_name) between 1 and 255),
  constraint contact_imports_file_sha256_check check (file_sha256 ~ '^[0-9a-f]{64}$'),
  constraint contact_imports_file_size_check check (file_size between 1 and 10485760),
  constraint contact_imports_total_rows_check check (total_rows between 1 and 50000),
  constraint contact_imports_mapping_check check (jsonb_typeof(mapping) = 'object'),
  constraint contact_imports_progress_check check (processed_through between 0 and total_rows),
  constraint contact_imports_new_tags_check check (new_tags between 0 and 50),
  constraint contact_imports_consent_check check (status = 'previewed'
    or (consent_source is not null and consented_by is not null and consented_at is not null)),
  constraint contact_imports_id_workspace_key unique (id, workspace_id)
);
create index contact_imports_workspace_idx on manywolf.contact_imports (workspace_id, created_at desc);

-- linha ignorada (email_invalid, duplicate_in_file, blocked, phone_conflict) ou importada com aviso; sem dado pessoal:
-- o CSV de erros é montado pela Edge a partir do arquivo
create table manywolf.contact_import_issues (
  workspace_id uuid not null,
  import_id uuid not null,
  line_no int not null,
  reason text not null,
  constraint contact_import_issues_pkey primary key (import_id, line_no, reason),
  constraint contact_import_issues_line_check check (line_no >= 1),
  constraint contact_import_issues_reason_check check (reason in ('email_invalid', 'duplicate_in_file', 'blocked',
    'phone_conflict', 'phone_invalid', 'field_invalid', 'tag_invalid', 'tags_limit')),
  constraint contact_import_issues_import_fkey foreign key (import_id, workspace_id)
    references manywolf.contact_imports (id, workspace_id) on delete cascade
);

-- consentimento por contato e importação: a origem declarada, quem confirmou e quando
create table manywolf.contact_email_consents (
  workspace_id uuid not null,
  contact_id uuid not null,
  import_id uuid not null,
  source text not null,
  granted_by uuid not null,
  granted_at timestamptz not null,
  created_at timestamptz not null default now(),
  constraint contact_email_consents_pkey primary key (contact_id, import_id),
  constraint contact_email_consents_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade,
  constraint contact_email_consents_import_fkey foreign key (import_id, workspace_id)
    references manywolf.contact_imports (id, workspace_id) on delete cascade
);
create index contact_email_consents_import_idx on manywolf.contact_email_consents (import_id);

-- lista de bloqueio por workspace, pelo e-mail (sobrevive ao contato). Nesta etapa só o service_role grava; os itens
-- do envio (Resend) gravam descadastro, devolução e spam
create table manywolf.email_suppressions (
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  email text not null,
  reason text not null,
  created_at timestamptz not null default now(),
  constraint email_suppressions_pkey primary key (workspace_id, email),
  constraint email_suppressions_email_check check (manywolf.email_is_valid(email)),
  constraint email_suppressions_reason_check check (reason in ('unsubscribed', 'bounced', 'complaint'))
);

-- d) bucket privado do arquivo; só text/csv (a Edge define o tipo) e até 10 MB
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mw-contact-imports', 'mw-contact-imports', false, 10485760, array['text/csv']);

-- e) workspace da importação com a regra de erro da casa (20260930150000_mw_b1_11b_tags_jobs_fixes.sql:9-10):
-- inexistente, de outro workspace ou não-membro → P0002; agent e viewer → 42501. Interna, chamada pelas RPCs abaixo
create function manywolf.contact_import_workspace(p_import_id uuid)
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  select i.workspace_id into v_ws from manywolf.contact_imports i where i.id = p_import_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Importação não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite importar contatos.' using errcode = '42501';
  end if;
  return v_ws;
end
$$;

-- f) importação nova, criada pela prévia da Edge depois de ler o arquivo. O mapeamento guarda o índice das colunas
create function manywolf.create_contact_import(
  p_workspace_id uuid,
  p_file_name text,
  p_file_sha256 text,
  p_file_size int,
  p_total_rows int,
  p_mapping jsonb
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

  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping)
  values (p_workspace_id, auth.uid(), btrim(p_file_name), p_file_sha256, p_file_size, p_total_rows, p_mapping)
  returning id into v_id;
  return v_id;
end
$$;

-- g) quais e-mails da prévia estão bloqueados no workspace da importação (a gravação confere de novo)
create function manywolf.contact_import_blocked(p_import_id uuid, p_emails text[])
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_workspace(p_import_id);
begin
  if coalesce(cardinality(p_emails), 0) > 5000 then
    raise exception 'Não foi possível conferir a lista de bloqueio.' using errcode = '22023';
  end if;
  return array(
    select s.email from manywolf.email_suppressions s
    where s.workspace_id = v_ws and s.email = any (coalesce(p_emails, '{}'::text[]))
    order by s.email);
end
$$;

-- h) consentimento declarado: origem em texto e confirmação. Só sai de previewed; repetir devolve o status sem mudar
create function manywolf.start_contact_import(p_import_id uuid, p_consent_source text, p_consent_confirmed boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_workspace(p_import_id);
  v_status text;
  v_source text := btrim(regexp_replace(coalesce(p_consent_source, ''), '\s+', ' ', 'g'));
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

  update manywolf.contact_imports i
  set status = 'running', consent_source = v_source, consented_by = auth.uid(), consented_at = now()
  where i.id = p_import_id;
  return 'running';
end
$$;

-- i) grava um lote de até 1.000 linhas, na ordem do arquivo (linha 1 = 1ª depois do cabeçalho). Linha já recusada
-- pela Edge vem só com o motivo (issue). Lote repetido ou fora de ordem (commit chamado duas vezes) não muda nada e
-- devolve onde a importação parou. Importações do mesmo workspace em fila: a busca pelo telefone não corre com outra
create function manywolf.import_contacts_batch(p_import_id uuid, p_first_line int, p_rows jsonb)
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
  v_warn text[];
  v_email text;
  v_name text;
  v_phone text;
  v_contact uuid;
  v_matches int;
  v_has_email boolean;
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

  perform pg_advisory_xact_lock(hashtextextended('mw_contact_import_ws:' || v_ws::text, 0));
  select i.status, i.total_rows, i.processed_through, i.consent_source, i.consented_by, i.consented_at, i.new_tags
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
    if v_issue is not null and v_issue not in ('email_invalid', 'duplicate_in_file') then
      raise exception 'Não foi possível ler o lote da importação.' using errcode = '22023';
    end if;
    if v_issue is null then
      v_email := v_row->>'email';
      if not manywolf.email_is_valid(v_email) then
        v_issue := 'email_invalid';
      elsif exists (select 1 from manywolf.email_suppressions s where s.workspace_id = v_ws and s.email = v_email) then
        v_issue := 'blocked';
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
        select w from jsonb_array_elements_text(
          case when jsonb_typeof(v_row->'warnings') = 'array' then v_row->'warnings' else '[]'::jsonb end) w
        where w in ('phone_invalid', 'field_invalid'));

      select c.id into v_contact from manywolf.contacts c where c.workspace_id = v_ws and c.email = v_email;
      if v_contact is null and v_phone is not null then
        select count(*)::int, (array_agg(m.id))[1], coalesce(bool_or(m.email is not null), false)
          into v_matches, v_contact, v_has_email
        from (select c.id, c.email from manywolf.contacts c
              where c.workspace_id = v_ws and c.phone is not null
                and manywolf.phone_match_key(c.phone) = manywolf.phone_match_key(v_phone)
              limit 2) m;
        if v_matches > 1 or v_has_email then
          v_issue := 'phone_conflict';
          v_contact := null;
        end if;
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

    insert into manywolf.contact_email_consents (workspace_id, contact_id, import_id, source, granted_by, granted_at)
    values (v_ws, v_contact, p_import_id, v_imp.consent_source, v_imp.consented_by, v_imp.consented_at)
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

-- j) relatório: contadores, ignorados e avisos por motivo, e o que a Edge precisa para continuar (workspace,
-- mapeamento, sha256 do arquivo)
create function manywolf.contact_import_report(p_import_id uuid)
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
              where x.import_id = i.id and x.reason in ('email_invalid', 'duplicate_in_file', 'blocked', 'phone_conflict')
              group by x.reason) r), '{}'::jsonb),
      'warnings', coalesce((
        select jsonb_object_agg(r.reason, r.n)
        from (select x.reason, count(*) as n from manywolf.contact_import_issues x
              where x.import_id = i.id and x.reason in ('phone_invalid', 'field_invalid', 'tag_invalid', 'tags_limit')
              group by x.reason) r), '{}'::jsonb),
      'mapping', i.mapping,
      'consent_source', i.consent_source,
      'consented_at', i.consented_at,
      'created_at', i.created_at,
      'finished_at', i.finished_at)
    into v_report
  from manywolf.contact_imports i
  where i.id = p_import_id and i.workspace_id = v_ws;
  return v_report;
end
$$;

-- k) linhas com motivo, para o CSV de erros: [[linha, motivo], ...] na ordem do arquivo
create function manywolf.contact_import_issue_lines(p_import_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid := manywolf.contact_import_workspace(p_import_id);
begin
  return coalesce((
    select jsonb_agg(jsonb_build_array(x.line_no, x.reason) order by x.line_no, x.reason)
    from manywolf.contact_import_issues x
    where x.import_id = p_import_id and x.workspace_id = v_ws), '[]'::jsonb);
end
$$;

-- l) RLS e permissões: o relatório pela RLS só para admin e editor; o resto só pelas RPCs
alter table manywolf.contact_imports enable row level security;
alter table manywolf.contact_import_issues enable row level security;
alter table manywolf.contact_email_consents enable row level security;
alter table manywolf.email_suppressions enable row level security;

create policy contact_imports_select_editor on manywolf.contact_imports for select to authenticated
  using (manywolf.has_role(workspace_id, array['admin', 'editor']));

revoke all on table manywolf.contact_imports, manywolf.contact_import_issues, manywolf.contact_email_consents,
  manywolf.email_suppressions from public, anon, authenticated;
grant select on manywolf.contact_imports to authenticated;
grant all on table manywolf.contact_imports, manywolf.contact_import_issues, manywolf.contact_email_consents,
  manywolf.email_suppressions to service_role;

revoke execute on function manywolf.email_is_valid(text) from public, anon, authenticated;
revoke execute on function manywolf.phone_match_key(text) from public, anon, authenticated;
revoke execute on function manywolf.contact_import_workspace(uuid) from public, anon, authenticated;
revoke execute on function manywolf.create_contact_import(uuid, text, text, int, int, jsonb) from public, anon;
revoke execute on function manywolf.contact_import_blocked(uuid, text[]) from public, anon;
revoke execute on function manywolf.start_contact_import(uuid, text, boolean) from public, anon;
revoke execute on function manywolf.import_contacts_batch(uuid, int, jsonb) from public, anon;
revoke execute on function manywolf.contact_import_report(uuid) from public, anon;
revoke execute on function manywolf.contact_import_issue_lines(uuid) from public, anon;
grant execute on function manywolf.email_is_valid(text) to service_role;
grant execute on function manywolf.phone_match_key(text) to service_role;
grant execute on function manywolf.create_contact_import(uuid, text, text, int, int, jsonb) to authenticated;
grant execute on function manywolf.contact_import_blocked(uuid, text[]) to authenticated;
grant execute on function manywolf.start_contact_import(uuid, text, boolean) to authenticated;
grant execute on function manywolf.import_contacts_batch(uuid, int, jsonb) to authenticated;
grant execute on function manywolf.contact_import_report(uuid) to authenticated;
grant execute on function manywolf.contact_import_issue_lines(uuid) to authenticated;

commit;
