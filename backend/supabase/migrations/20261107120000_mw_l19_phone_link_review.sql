begin;

-- L.19 (antes da B5.4a): contato que ganhou o e-mail só pelo telefone fica marcado para revisão e fora das campanhas.
-- Na importação, a linha sem contato com o mesmo e-mail que casa com um único contato sem e-mail pelo telefone
-- (contact_import_resolve, by_phone; 20261003130000:103-150) preenche o e-mail desse contato: se o telefone for de
-- outra pessoa, o consentimento da lista vale para quem nunca aceitou. Agora:
-- 1) contacts.email_review_at (pendente desde) e contacts.email_review_import_id (a importação que vinculou; fica
--    depois da revisão, como origem); a B5.4a usa email_review_at is null na regra do público;
-- 2) import_contacts_batch grava a marca quando o update pelo telefone preenche um e-mail vazio; update pelo e-mail e
--    create não marcam; o resto igual ao da B5.1d4 (20261004210000:46-270);
-- 3) contact_import_report ganha phone_links: quantos contatos a importação vinculou pelo telefone (conta pela
--    email_review_import_id, então não cai depois da revisão); o resto igual ao da B5.1c (20261004120000:183-228);
-- 4) contacts_list: email_status phone_link_review (depois de no_email e suppressed, antes de consented), aceito no
--    filtro; o resto igual ao da B5.1h (20261009120000:25-156);
-- 5) contact_email_review_confirm(p_workspace_id, p_contact_id) → boolean: admin e editor apagam a marca (true);
--    sem marca, false sem mudar nada. Erros, nesta ordem: P0002 "Workspace não encontrado." (nulo, inexistente ou
--    de quem não é membro), P0002 "Contato não encontrado." (inexistente ou de outro workspace), 42501 "Só admin e
--    editor podem revisar contatos." (agent e viewer).
-- Mesmas assinaturas e grants nas 3 funções trocadas (create or replace, sem overload). Desfazer o vínculo (apagar o
-- e-mail do contato) fica para depois do lançamento.

-- a) guarda: as 3 funções têm de ser as últimas do repositório. Corpo pelo md5 do prosrc com CRLF convertido em LF e
-- recusa de \r solto; assinatura, volatilidade e search_path por igualdade
do $$
declare
  v_expected constant text[] := array[
    ['import_contacts_batch', 'p_import_id uuid, p_first_line integer, p_rows jsonb', 'v',
     'fa56b8acd6fc39b60405007ece2a145b'],
    ['contact_import_report', 'p_import_id uuid', 'v', '1602c30a127755c17de92c5164fb4a20'],
    ['contacts_list', 'p_workspace_id uuid, p_search text, p_tag_ids uuid[], p_email_status text[], p_cursor text', 's',
     '3908a893b8da9955945cce21fc58aa1d']];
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
           and p.provolatile = v_expected[i][3]::"char"
           and p.prosecdef and p.proconfig = array['search_path=""']
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_expected[i][4]) then
      raise exception 'A % do banco não é a última do repositório; nada foi aplicado.', v_expected[i][1];
    end if;
  end loop;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'contact_email_review_confirm') then
    raise exception 'A contact_email_review_confirm já existe; nada foi aplicado.';
  end if;
end
$$;

-- b) a marca no contato; a importação que vinculou fica como origem (sem importação, sem marca)
alter table manywolf.contacts
  add column email_review_at timestamptz,
  add column email_review_import_id uuid references manywolf.contact_imports (id) on delete set null,
  add constraint contacts_email_review_check check (email_review_at is null or email_review_import_id is not null);
create index contacts_email_review_import_idx on manywolf.contacts (email_review_import_id)
  where email_review_import_id is not null;

-- c) lote: marca o contato cujo e-mail vazio foi preenchido pelo telefone; o resto igual ao da B5.1d4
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
  v_by_phone boolean;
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
    v_by_phone := false;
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

      select r.outcome, r.contact_id, r.by_phone into v_outcome, v_contact, v_by_phone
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
      -- só acrescenta: nome, telefone e e-mail preenchem o vazio. L.19: e-mail vazio preenchido pelo telefone marca o
      -- contato para revisão (o c.email da direita é o de antes do update)
      update manywolf.contacts c
      set name = coalesce(c.name, v_name),
          phone = coalesce(c.phone, v_phone),
          email = coalesce(c.email, v_email),
          email_review_at = case when v_by_phone and c.email is null then now() else c.email_review_at end,
          email_review_import_id = case when v_by_phone and c.email is null then p_import_id
                                        else c.email_review_import_id end,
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

-- d) relatório com phone_links; o resto igual ao da B5.1c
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
      'phone_links', (select count(*) from manywolf.contacts c
                      where c.email_review_import_id = i.id and c.workspace_id = i.workspace_id),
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

-- e) lista com phone_link_review; o resto igual ao da B5.1h
create or replace function manywolf.contacts_list(p_workspace_id uuid, p_search text default null, p_tag_ids uuid[] default null,
  p_email_status text[] default null, p_cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := nullif(btrim(p_search), '');
  v_like text;
  v_digits text;
  v_at timestamptz;
  v_id uuid;
  v_items jsonb;
  v_n int;
  v_next text;
begin
  -- workspace nulo, inexistente ou de quem não é membro: a mesma resposta; as tags, quando vêm, são do workspace
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if exists (
      select 1 from unnest(coalesce(p_tag_ids, '{}'::uuid[])) as t(id)
      where not exists (select 1 from manywolf.tags g where g.id = t.id and g.workspace_id = p_workspace_id)) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if length(v_search) > 100 then
    raise exception 'A busca pode ter até 100 caracteres.' using errcode = '22023';
  end if;
  if coalesce(cardinality(p_tag_ids), 0) > 50 then
    raise exception 'Escolha até 50 tags.' using errcode = '22023';
  end if;
  if exists (
      select 1 from unnest(coalesce(p_email_status, '{}'::text[])) as s(v)
      where s.v is null or s.v not in ('no_email', 'suppressed', 'phone_link_review', 'consented', 'no_consent')) then
    raise exception 'Filtro de e-mail inválido.' using errcode = '22023';
  end if;
  if v_search is not null then
    v_like := '%' || replace(replace(replace(manywolf.search_fold(v_search), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_digits := regexp_replace(v_search, '[^0-9]', '', 'g');
    if length(v_digits) < 3 then
      v_digits := null;
    end if;
  end if;
  if p_cursor is not null then
    begin
      v_at := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
      v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
    exception when others then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end;
  end if;

  -- 51 linhas: a 51ª só diz se há próxima página; canais, tags e origem só das linhas da página
  with page as materialized (
    select c.id, c.workspace_id, c.name, c.first_name, c.username, c.avatar_url, c.email, c.phone, c.created_at,
      s.reason as suppression_reason, st.email_status
    from manywolf.contacts c
    left join manywolf.email_suppressions s on s.workspace_id = c.workspace_id and s.email = c.email
    cross join lateral (
      select case
               when c.email is null then 'no_email'
               when s.email is not null then 'suppressed'
               when c.email_review_at is not null then 'phone_link_review'
               when exists (select 1 from manywolf.contact_email_consents x
                            where x.contact_id = c.id and x.workspace_id = c.workspace_id and x.email = c.email)
                 then 'consented'
               else 'no_consent'
             end as email_status) st
    where c.workspace_id = p_workspace_id
      and (v_at is null or (c.created_at, c.id) < (v_at, v_id))
      and (coalesce(cardinality(p_tag_ids), 0) = 0 or exists (
        select 1 from manywolf.contact_tags x
        where x.contact_id = c.id and x.workspace_id = c.workspace_id and x.tag_id = any (p_tag_ids)))
      and (v_like is null
        or manywolf.search_fold(c.name) like v_like
        or manywolf.search_fold(c.email) like v_like
        or (v_digits is not null and regexp_replace(c.phone, '[^0-9]', '', 'g') like '%' || v_digits || '%'))
      and (coalesce(cardinality(p_email_status), 0) = 0 or st.email_status = any (p_email_status))
    order by c.created_at desc, c.id desc
    limit 51
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'first_name', p.first_name,
      'username', p.username,
      'avatar_url', p.avatar_url,
      'email', p.email,
      'phone', p.phone,
      'instagram_username', case when exists (
          select 1 from manywolf.contact_channels ch
          where ch.contact_id = p.id and ch.workspace_id = p.workspace_id and ch.channel = 'instagram')
        then p.username end,
      'channels', to_jsonb(array(
        select u.v from (
          select ch.channel as v from manywolf.contact_channels ch
          where ch.contact_id = p.id and ch.workspace_id = p.workspace_id
          union
          select 'email' where p.email is not null) u
        order by u.v)),
      'tags', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name, t.id), '[]'::jsonb)
               from manywolf.contact_tags x
               join manywolf.tags t on t.id = x.tag_id and t.workspace_id = x.workspace_id
               where x.contact_id = p.id and x.workspace_id = p.workspace_id),
      'email_status', p.email_status,
      'email_suppression_reason', p.suppression_reason,
      'origin', case
          when fc.created_at is null and fi.created_at is null then 'unknown'
          when fi.created_at is null or fc.created_at <= fi.created_at then fc.channel
          else 'import'
        end,
      'created_at', p.created_at)
    order by p.created_at desc, p.id desc), '[]'::jsonb), count(*)
    into v_items, v_n
  from page p
  left join lateral (
    select ch.channel, ch.created_at from manywolf.contact_channels ch
    where ch.contact_id = p.id and ch.workspace_id = p.workspace_id
    order by ch.created_at, ch.channel
    limit 1) fc on true
  left join lateral (
    select min(x.created_at) as created_at from manywolf.contact_email_consents x
    where x.contact_id = p.id and x.workspace_id = p.workspace_id) fi on true;

  if v_n > 50 then
    v_items := v_items - 50;
    v_next := encode(convert_to((v_items->49->>'created_at') || '|' || (v_items->49->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- f) revisão: admin e editor confirmam o vínculo e a marca some; sem marca, false sem mudar nada. Erros na ordem:
-- P0002 (workspace, depois contato) e 42501
create function manywolf.contact_email_review_confirm(p_workspace_id uuid, p_contact_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_done boolean;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from manywolf.contacts c where c.id = p_contact_id and c.workspace_id = p_workspace_id) then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem revisar contatos.' using errcode = '42501';
  end if;
  update manywolf.contacts c
  set email_review_at = null,
      updated_at = now()
  where c.id = p_contact_id and c.workspace_id = p_workspace_id and c.email_review_at is not null;
  get diagnostics v_done = row_count;
  return v_done;
end
$$;

-- g) permissões: as 3 trocadas como antes (create or replace mantém; repetidas aqui como nas migrations da B5.1);
-- a nova só para authenticated, porque depende da membership do auth.uid()
revoke execute on function manywolf.import_contacts_batch(uuid, int, jsonb) from public, anon;
grant execute on function manywolf.import_contacts_batch(uuid, int, jsonb) to authenticated;
revoke execute on function manywolf.contact_import_report(uuid) from public, anon;
grant execute on function manywolf.contact_import_report(uuid) to authenticated;
revoke execute on function manywolf.contacts_list(uuid, text, uuid[], text[], text) from public, anon, service_role;
grant execute on function manywolf.contacts_list(uuid, text, uuid[], text[], text) to authenticated;
revoke execute on function manywolf.contact_email_review_confirm(uuid, uuid) from public, anon, service_role;
grant execute on function manywolf.contact_email_review_confirm(uuid, uuid) to authenticated;

commit;
