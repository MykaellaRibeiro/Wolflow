begin;

-- B5.3b: modelos de e-mail e imagens (docs/design/B5.3-B5.7-email-marketing.md §2, decisão 012). O que muda no banco:
-- a) email_templates: modelo do workspace, kind blocks (source = MJML) ou html (source = HTML original); html é o
--    saneado, o que vale; revision para não perder edição concorrente; arquivar = deleted_at (nada é apagado);
-- b) email_assets: imagem re-hospedada; o objeto no bucket é <id>.<png|jpg|gif> (uuid aleatório da reserva, sem o id do
--    workspace no link público); dedupe pelo unique (workspace_id, sha256); até 1 MB por imagem e 200 MB por
--    workspace; uploaded_at fecha o upload em 2 passos (reserva, objeto no bucket, marca);
-- c) bucket mw-email-assets: público só para leitura pela URL, upload só pela Edge (service_role); sem policy em
--    storage.objects (projeto compartilhado com o WolfOS: decisão 000);
-- d) RPCs do front (authenticated): email_template_access, email_templates_list, email_template_get,
--    email_template_archive; erros P0002 → 42501 → 22023; admin e editor escrevem, todo membro lê;
-- e) RPCs internas (service_role) da Edge mw-email-template (B5.3c): email_template_save (revisão conferida),
--    email_asset_reserve e email_asset_mark_uploaded.
-- Nenhum caminho apaga email_assets nem objeto do bucket pela API (só o cascade de exclusão do workspace apaga as
-- linhas); a B5.4 amarra as imagens das campanhas enviadas (email_campaign_assets com on delete restrict).

-- guarda: nada da B5.3b existe ainda
do $$
begin
  if to_regclass('manywolf.email_templates') is not null or to_regclass('manywolf.email_assets') is not null
     or exists (select 1 from storage.buckets b where b.id = 'mw-email-assets')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and (p.proname like 'email\_template%' or p.proname like 'email\_asset%')) then
    raise exception 'A B5.3b já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- nomes de variável aceitos no modelo; se a chave do custom existe em custom_fields é a Edge que confere (422)
create function manywolf.email_template_variables_ok(p_vars text[])
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(bool_and(v is not null and v ~ '^(first_name|name|email|custom\.[^\s{}|"]{1,64})$'), true)
  from unnest(p_vars) as v
$$;

-- a) modelos
create table manywolf.email_templates (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text not null,
  kind text not null,
  source text not null,
  html text not null,
  text text not null,
  variables text[] not null default '{}',
  revision int not null default 1,
  deleted_at timestamptz,
  created_by uuid not null,
  updated_by uuid not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint email_templates_id_workspace_key unique (id, workspace_id),
  constraint email_templates_name_check check (char_length(name) between 1 and 120 and name = btrim(name)
    and name !~ '[\r\n]'),
  constraint email_templates_kind_check check (kind in ('blocks', 'html')),
  constraint email_templates_size_check check (octet_length(source) <= 1048576 and octet_length(html) <= 1048576
    and octet_length(text) <= 1048576),
  constraint email_templates_variables_check check (cardinality(variables) <= 100
    and manywolf.email_template_variables_ok(variables)),
  constraint email_templates_revision_check check (revision >= 1)
);
-- lista do front: 50 por página, mais recentes primeiro, só os não arquivados
create index email_templates_list_idx on manywolf.email_templates (workspace_id, updated_at desc, id desc)
  where deleted_at is null;

-- b) imagens
create table manywolf.email_assets (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  sha256 text not null,
  content_type text not null,
  bytes int not null,
  path text not null,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  uploaded_at timestamptz,
  constraint email_assets_id_workspace_key unique (id, workspace_id),
  constraint email_assets_workspace_sha256_key unique (workspace_id, sha256),
  constraint email_assets_path_key unique (path),
  constraint email_assets_sha256_check check (sha256 ~ '^[0-9a-f]{64}$'),
  constraint email_assets_content_type_check check (content_type in ('image/png', 'image/jpeg', 'image/gif')),
  constraint email_assets_bytes_check check (bytes between 1 and 1048576),
  constraint email_assets_path_check check (path = id::text || '.'
    || case content_type when 'image/png' then 'png' when 'image/jpeg' then 'jpg' else 'gif' end)
);

-- c) bucket público só para leitura pela URL; sem policy em storage.objects: listar e gravar só o service_role
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mw-email-assets', 'mw-email-assets', true, 1048576, array['image/png', 'image/jpeg', 'image/gif']);

-- d) acesso de escrita da Edge (com o JWT de quem edita): não membro, nulo e inexistente P0002; agent e viewer 42501
create function manywolf.email_template_access(p_workspace_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;
  return p_workspace_id;
end
$$;

-- lista: 50 por página, updated_at e id decrescentes, cursor opaco (hex de updated_at|id), sem source e html
create function manywolf.email_templates_list(p_workspace_id uuid, p_cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_at timestamptz;
  v_id uuid;
  v_items jsonb;
  v_n int;
  v_next text;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_cursor is not null then
    begin
      v_at := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
      v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
    exception when others then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end;
    if v_at is null or v_id is null then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end if;
  end if;

  -- 51 linhas: a 51ª só diz se há próxima página
  with page as materialized (
    select t.id, t.name, t.kind, t.revision, octet_length(t.html) as html_bytes, t.variables, t.created_at,
      t.updated_at
    from manywolf.email_templates t
    where t.workspace_id = p_workspace_id and t.deleted_at is null
      and (v_at is null or (t.updated_at, t.id) < (v_at, v_id))
    order by t.updated_at desc, t.id desc
    limit 51
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'kind', p.kind,
      'revision', p.revision,
      'html_bytes', p.html_bytes,
      'variables', to_jsonb(p.variables),
      'created_at', p.created_at,
      'updated_at', p.updated_at)
    order by p.updated_at desc, p.id desc), '[]'::jsonb), count(*)
    into v_items, v_n
  from page p;

  if v_n > 50 then
    v_items := v_items - 50;
    v_next := encode(convert_to((v_items->49->>'updated_at') || '|' || (v_items->49->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- modelo inteiro para o editor; nulo, inexistente, arquivado, de outro workspace ou de quem não é membro: P0002
create function manywolf.email_template_get(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_templates;
begin
  select * into v_row from manywolf.email_templates t where t.id = p_id and t.deleted_at is null;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  return jsonb_build_object(
    'id', v_row.id,
    'workspace_id', v_row.workspace_id,
    'name', v_row.name,
    'kind', v_row.kind,
    'source', v_row.source,
    'html', v_row.html,
    'text', v_row.text,
    'variables', to_jsonb(v_row.variables),
    'revision', v_row.revision,
    'html_bytes', octet_length(v_row.html),
    'created_at', v_row.created_at,
    'updated_at', v_row.updated_at);
end
$$;

-- arquivar: true arquivou, false já estava; revisão + 1 (um salvar com a revisão de antes vira conflict)
create function manywolf.email_template_archive(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_templates;
begin
  select * into v_row from manywolf.email_templates t where t.id = p_id for update;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem arquivar modelos de e-mail.' using errcode = '42501';
  end if;
  if v_row.deleted_at is not null then
    return false;
  end if;
  update manywolf.email_templates t
  set deleted_at = now(), revision = t.revision + 1, updated_by = auth.uid(), updated_at = now()
  where t.id = v_row.id and t.workspace_id = v_row.workspace_id;
  return true;
end
$$;

-- e) gravação pela Edge (service_role) depois do email_template_access com o JWT; p_actor conferido de novo aqui
-- (auth.uid() é nulo com service_role). created com revision 1; saved com revision + 1 só se p_expected_revision é
-- a atual; conflict devolve a revisão atual sem mudar nada; gone para inexistente, arquivado ou de outro workspace
create function manywolf.email_template_save(p_workspace_id uuid, p_actor uuid, p_id uuid, p_expected_revision int,
  p_name text, p_kind text, p_source text, p_html text, p_text text, p_variables text[])
returns table (status text, id uuid, revision int)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_row manywolf.email_templates;
  v_rev int;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_actor is null or not exists (
      select 1 from manywolf.memberships m
      where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role in ('admin', 'editor')) then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 1 and 120 or v_name ~ '[\r\n]' then
    raise exception 'O nome do modelo deve ter de 1 a 120 caracteres, numa linha só.' using errcode = '22023';
  end if;
  if p_kind is null or p_kind not in ('blocks', 'html') then
    raise exception 'Tipo de modelo inválido.' using errcode = '22023';
  end if;
  if p_source is null or p_html is null or p_text is null or octet_length(p_source) > 1048576
     or octet_length(p_html) > 1048576 or octet_length(p_text) > 1048576 then
    raise exception 'O modelo pode ter até 1 MB.' using errcode = '22023';
  end if;
  if p_variables is null or cardinality(p_variables) > 100 or not manywolf.email_template_variables_ok(p_variables) then
    raise exception 'Variáveis do modelo inválidas.' using errcode = '22023';
  end if;
  if p_id is not null and p_expected_revision is null then
    raise exception 'Revisão obrigatória ao salvar um modelo existente.' using errcode = '22023';
  end if;

  if p_id is null then
    insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, variables, created_by,
      updated_by)
    values (p_workspace_id, v_name, p_kind, p_source, p_html, p_text, p_variables, p_actor, p_actor)
    returning * into v_row;
    return query select 'created'::text, v_row.id, v_row.revision;
    return;
  end if;

  select * into v_row from manywolf.email_templates t
  where t.id = p_id and t.workspace_id = p_workspace_id for update;
  if not found or v_row.deleted_at is not null then
    return query select 'gone'::text, p_id, null::int;
    return;
  end if;
  if v_row.kind <> p_kind then
    raise exception 'O tipo do modelo não muda depois de criado.' using errcode = '22023';
  end if;
  if v_row.revision <> p_expected_revision then
    return query select 'conflict'::text, v_row.id, v_row.revision;
    return;
  end if;
  update manywolf.email_templates t
  set name = v_name, source = p_source, html = p_html, text = p_text, variables = p_variables,
      revision = t.revision + 1, updated_by = p_actor, updated_at = now()
  where t.id = v_row.id and t.workspace_id = p_workspace_id
  returning t.revision into v_rev;
  return query select 'saved'::text, v_row.id, v_rev;
end
$$;

-- reserva da imagem sob o lock do workspace: existing (mesmo sha256 no workspace; uploaded diz se o objeto já subiu),
-- quota (passaria de 200 MB, nada gravado) ou new (path <id>.<ext> com uuid aleatório)
create function manywolf.email_asset_reserve(p_workspace_id uuid, p_actor uuid, p_sha256 text, p_content_type text,
  p_bytes int)
returns table (status text, id uuid, path text, uploaded boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_assets;
  v_used bigint;
  v_id uuid;
  v_path text;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_actor is null or not exists (
      select 1 from manywolf.memberships m
      where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role in ('admin', 'editor')) then
    raise exception 'Só admin e editor podem enviar imagens.' using errcode = '42501';
  end if;
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'Imagem inválida.' using errcode = '22023';
  end if;
  if p_content_type is null or p_content_type not in ('image/png', 'image/jpeg', 'image/gif') then
    raise exception 'Use imagem PNG, JPG ou GIF.' using errcode = '22023';
  end if;
  if p_bytes is null or p_bytes not between 1 and 1048576 then
    raise exception 'A imagem pode ter até 1 MB.' using errcode = '22023';
  end if;

  -- duas reservas ao mesmo tempo no workspace não passam do teto
  perform pg_advisory_xact_lock(hashtextextended('mw_email_assets:' || p_workspace_id::text, 0));

  select * into v_row from manywolf.email_assets a where a.workspace_id = p_workspace_id and a.sha256 = p_sha256;
  if found then
    return query select 'existing'::text, v_row.id, v_row.path, v_row.uploaded_at is not null;
    return;
  end if;
  select coalesce(sum(a.bytes), 0) into v_used from manywolf.email_assets a where a.workspace_id = p_workspace_id;
  if v_used + p_bytes > 209715200 then
    return query select 'quota'::text, null::uuid, null::text, false;
    return;
  end if;

  v_id := gen_random_uuid();
  v_path := v_id::text || '.'
    || case p_content_type when 'image/png' then 'png' when 'image/jpeg' then 'jpg' else 'gif' end;
  insert into manywolf.email_assets (id, workspace_id, sha256, content_type, bytes, path, created_by)
  values (v_id, p_workspace_id, p_sha256, p_content_type, p_bytes, v_path, p_actor);
  return query select 'new'::text, v_id, v_path, false;
end
$$;

-- o objeto subiu no bucket: true marcou (ou já estava marcado); false para linha inexistente ou de outro workspace
create function manywolf.email_asset_mark_uploaded(p_id uuid, p_workspace_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_id and a.workspace_id = p_workspace_id;
  return found;
end
$$;

-- RLS, colunas e permissões: leitura por membro; escrita só pelas RPCs (security definer); ninguém apaga pela API
alter table manywolf.email_templates enable row level security;
alter table manywolf.email_assets enable row level security;
create policy email_templates_select_member on manywolf.email_templates for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy email_assets_select_member on manywolf.email_assets for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

revoke all on table manywolf.email_templates, manywolf.email_assets from public, anon, authenticated, service_role;
grant select (id, workspace_id, name, kind, source, html, text, variables, revision, deleted_at, created_by,
  updated_by, created_at, updated_at) on manywolf.email_templates to authenticated;
grant select (id, workspace_id, sha256, content_type, bytes, path, created_at, uploaded_at)
  on manywolf.email_assets to authenticated;
grant select on manywolf.email_templates, manywolf.email_assets to service_role;

revoke execute on function manywolf.email_template_variables_ok(text[]) from public, anon, authenticated, service_role;
revoke execute on function manywolf.email_template_access(uuid) from public, anon, service_role;
revoke execute on function manywolf.email_templates_list(uuid, text) from public, anon, service_role;
revoke execute on function manywolf.email_template_get(uuid) from public, anon, service_role;
revoke execute on function manywolf.email_template_archive(uuid) from public, anon, service_role;
revoke execute on function manywolf.email_template_save(uuid, uuid, uuid, int, text, text, text, text, text, text[])
  from public, anon, authenticated;
revoke execute on function manywolf.email_asset_reserve(uuid, uuid, text, text, int) from public, anon, authenticated;
revoke execute on function manywolf.email_asset_mark_uploaded(uuid, uuid) from public, anon, authenticated;

grant execute on function manywolf.email_template_access(uuid) to authenticated;
grant execute on function manywolf.email_templates_list(uuid, text) to authenticated;
grant execute on function manywolf.email_template_get(uuid) to authenticated;
grant execute on function manywolf.email_template_archive(uuid) to authenticated;
grant execute on function manywolf.email_template_save(uuid, uuid, uuid, int, text, text, text, text, text, text[])
  to service_role;
grant execute on function manywolf.email_asset_reserve(uuid, uuid, text, text, int) to service_role;
grant execute on function manywolf.email_asset_mark_uploaded(uuid, uuid) to service_role;

commit;
