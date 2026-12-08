begin;

-- Consentimento com o e-mail consentido (B5.1d4, achado A do plano da B5.1d3): contact_email_consents guardava só o
-- contact_id; se contacts.email mudasse depois (edição, outra importação, chave de serviço), o aceite passava a valer
-- para um endereço que nunca aceitou.
-- 1) contact_email_consents.email: o e-mail normalizado da linha importada (o mesmo gravado em contacts.email no
--    lote), not null, no formato de manywolf.email_is_valid, com índice (workspace_id, email) para a regra de envio
--    da B5.4 (consentimento com email = e-mail atual do contato e e-mail fora da lista de bloqueio);
-- 2) linhas existentes preenchidas com o contacts.email atual do contato; contato sem e-mail faz o set not null
--    falhar e nada é aplicado (nada é apagado nem inventado);
-- 3) import_contacts_batch grava o e-mail no consentimento; o resto igual ao da B5.1b, mesma assinatura e grants.
-- Nenhum grant novo: a coluna herda o fechamento da B5.1d2 (só SELECT de service_role na tabela).

-- a) guarda: import_contacts_batch tem de ser a da B5.1b. Corpo pelo md5 do prosrc com CRLF convertido em LF e
-- recusa de \r solto; assinatura e search_path por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'import_contacts_batch') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'import_contacts_batch'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_import_id uuid, p_first_line integer, p_rows jsonb'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '83da236cd682d678fc6651a5b8178df6') then
    raise exception 'A import_contacts_batch do banco não é a da B5.1b; nada foi aplicado.';
  end if;
end
$$;

-- b) e-mail consentido: as linhas existentes com o e-mail atual do contato; sem e-mail, o set not null recusa tudo
alter table manywolf.contact_email_consents add column email text;
update manywolf.contact_email_consents x
set email = c.email
from manywolf.contacts c
where c.id = x.contact_id and c.workspace_id = x.workspace_id;
alter table manywolf.contact_email_consents
  alter column email set not null,
  add constraint contact_email_consents_email_check check (manywolf.email_is_valid(email));
create index contact_email_consents_workspace_email_idx on manywolf.contact_email_consents (workspace_id, email);

-- c) lote com o e-mail no consentimento; o resto igual ao da B5.1b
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

    -- B5.1d4: o e-mail da linha, o mesmo gravado em contacts.email, fica no consentimento
    insert into manywolf.contact_email_consents
      (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
    values (v_ws, v_contact, p_import_id, v_imp.consent_source, v_imp.consented_by, v_imp.consented_at,
            v_imp.terms_version, v_imp.terms_sha256, v_email)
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

-- d) permissões como as da B5.1: authenticated executa; anon e service_role não
revoke execute on function manywolf.import_contacts_batch(uuid, int, jsonb) from public, anon;
grant execute on function manywolf.import_contacts_batch(uuid, int, jsonb) to authenticated;

commit;
