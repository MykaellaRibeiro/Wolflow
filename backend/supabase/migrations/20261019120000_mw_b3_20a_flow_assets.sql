begin;

-- B3.20a: anexos nas mensagens do Instagram (imagem, PDF, vídeo, áudio). O que muda no banco:
-- a) flow_assets: arquivo do workspace que o grafo cita pelo id (attachments[].asset_id), nunca pela URL; tipos e
--    tetos da Meta em bytes decimais (nunca aceitar aqui o que a Meta recusa no envio): imagem png/jpeg até
--    8000000; PDF, vídeo (mp4, ogg, avi, mov, webm) e áudio (aac, m4a, wav, mp4) até 25000000; GIF fora; objeto no
--    bucket em <workspace_id>/<id>.<ext>; dedupe pelo unique (workspace_id, sha256, kind) (o mesmo mp4 como vídeo e
--    como áudio são 2 linhas); original_name é o nome do arquivo enviado; uploaded_at fecha o upload em 2 passos
--    (reserva, objeto no bucket, marca);
-- b) bucket mw-flow-assets privado: a Meta busca por URL assinada de 1 h gerada pelo motor a cada envio (B3.20d);
--    sem policy em storage.objects (projeto compartilhado com o WolfOS: decisão 000);
-- c) cota de 1 GB por workspace em flow_asset_quota_bytes(); conta os enviados e as reservas não enviadas feitas
--    dentro de flow_asset_pending_window() (3 h); as duas constantes ficam juntas (mudar com create or replace);
-- d) RPCs internas (service_role) da Edge mw-flow-asset (B3.20b) e do motor (B3.20d): flow_asset_reserve,
--    flow_asset_mark_uploaded, flow_asset_paths; admin e editor enviam (os papéis que editam fluxo);
-- e) RPC do front (authenticated): flow_asset_get, metadados sem o path, para todo membro.
-- Nenhum caminho apaga flow_assets nem objeto do bucket pela API (só o cascade de exclusão do workspace apaga as
-- linhas; os objetos ficam para a L.35).

-- guarda: nada da B3.20a existe ainda
do $$
begin
  if to_regclass('manywolf.flow_assets') is not null
     or exists (select 1 from storage.buckets b where b.id = 'mw-flow-assets')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname like 'flow\_asset%') then
    raise exception 'A B3.20a já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- tipos aceitos: extensão do objeto para o par (kind, mime); nulo = fora da lista
create function manywolf.flow_asset_ext(p_kind text, p_mime text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_kind || ':' || p_mime
    when 'image:image/png' then 'png'
    when 'image:image/jpeg' then 'jpg'
    when 'file:application/pdf' then 'pdf'
    when 'video:video/mp4' then 'mp4'
    when 'video:video/ogg' then 'ogv'
    when 'video:video/x-msvideo' then 'avi'
    when 'video:video/quicktime' then 'mov'
    when 'video:video/webm' then 'webm'
    when 'audio:audio/aac' then 'aac'
    when 'audio:audio/mp4' then 'm4a'
    when 'audio:audio/wav' then 'wav'
  end
$$;

-- c) cota por workspace (bytes dos enviados e das reservas não enviadas dentro da janela)
create function manywolf.flow_asset_quota_bytes()
returns bigint
language sql
immutable
set search_path = ''
as $$
  select 1073741824::bigint
$$;

-- reserva não enviada mais velha que isto não conta na cota
create function manywolf.flow_asset_pending_window()
returns interval
language sql
immutable
set search_path = ''
as $$
  select interval '3 hours'
$$;

-- a) arquivos
create table manywolf.flow_assets (
  id uuid primary key,
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  kind text not null,
  mime text not null,
  size_bytes int not null,
  sha256 text not null,
  original_name text not null,
  path text not null,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  uploaded_at timestamptz,
  constraint flow_assets_workspace_sha256_kind_key unique (workspace_id, sha256, kind),
  constraint flow_assets_kind_check check (kind in ('image', 'file', 'video', 'audio')),
  constraint flow_assets_mime_check check (manywolf.flow_asset_ext(kind, mime) is not null),
  constraint flow_assets_size_check check (size_bytes between 1
    and case kind when 'image' then 8000000 else 25000000 end),
  constraint flow_assets_sha256_check check (sha256 ~ '^[0-9a-f]{64}$'),
  constraint flow_assets_original_name_check check (char_length(original_name) between 1 and 200
    and original_name !~ '[\r\n/\\]'),
  constraint flow_assets_path_check check (path = workspace_id::text || '/' || id::text || '.'
    || manywolf.flow_asset_ext(kind, mime))
);

-- b) bucket privado; sem policy em storage.objects: ler e gravar só o service_role
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mw-flow-assets', 'mw-flow-assets', false, 25000000, array['image/png', 'image/jpeg', 'application/pdf',
  'video/mp4', 'video/ogg', 'video/x-msvideo', 'video/quicktime', 'video/webm', 'audio/aac', 'audio/mp4',
  'audio/wav']);

-- d) reserva pela Edge (service_role) sob o lock do workspace; p_actor conferido aqui (auth.uid() é nulo com
-- service_role). existing (mesmo sha256 e kind no workspace; devolve mime, path e nome gravados, sem trocar; uploaded
-- diz se o objeto já subiu), quota (passaria da cota, nada gravado) ou new (path <workspace_id>/<id>.<ext>, id
-- aleatório). Reserva não enviada fora da janela não conta na cota: ao ser reservada de novo, confere a cota como
-- nova e, se couber, volta a contar (created_at = now()); se não couber, quota sem mudar nada.
-- Erros: P0002 → 42501 → 22023
create function manywolf.flow_asset_reserve(p_workspace_id uuid, p_actor uuid, p_kind text, p_mime text,
  p_size_bytes int, p_sha256 text, p_original_name text)
returns table (status text, id uuid, kind text, mime text, path text, original_name text, uploaded boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.flow_assets;
  v_ext text := manywolf.flow_asset_ext(p_kind, p_mime);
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
    raise exception 'Só admin e editor podem enviar arquivos.' using errcode = '42501';
  end if;
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'Arquivo inválido.' using errcode = '22023';
  end if;
  if v_ext is null then
    raise exception 'Use imagem PNG ou JPG, PDF, vídeo (MP4, OGG, AVI, MOV, WEBM) ou áudio (AAC, M4A, WAV, MP4).'
      using errcode = '22023';
  end if;
  if p_size_bytes is null or p_size_bytes not between 1
     and (case p_kind when 'image' then 8000000 else 25000000 end) then
    raise exception 'A imagem pode ter até 8 MB; PDF, vídeo e áudio, até 25 MB.' using errcode = '22023';
  end if;
  if p_original_name is null or char_length(p_original_name) not between 1 and 200
     or p_original_name ~ '[\r\n/\\]' then
    raise exception 'O nome do arquivo deve ter de 1 a 200 caracteres, sem quebra de linha, / ou \.'
      using errcode = '22023';
  end if;

  -- duas reservas ao mesmo tempo no workspace não passam da cota
  perform pg_advisory_xact_lock(hashtextextended('mw_flow_assets:' || p_workspace_id::text, 0));

  select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
  where a.workspace_id = p_workspace_id
    and (a.uploaded_at is not null or a.created_at > now() - manywolf.flow_asset_pending_window());

  select * into v_row from manywolf.flow_assets a
  where a.workspace_id = p_workspace_id and a.sha256 = p_sha256 and a.kind = p_kind;
  if found then
    if v_row.uploaded_at is null and v_row.created_at <= now() - manywolf.flow_asset_pending_window() then
      if v_used + v_row.size_bytes > manywolf.flow_asset_quota_bytes() then
        return query select 'quota'::text, null::uuid, null::text, null::text, null::text, null::text, false;
        return;
      end if;
      update manywolf.flow_assets a set created_at = now()
      where a.id = v_row.id and a.workspace_id = p_workspace_id;
    end if;
    return query select 'existing'::text, v_row.id, v_row.kind, v_row.mime, v_row.path, v_row.original_name,
      v_row.uploaded_at is not null;
    return;
  end if;
  if v_used + p_size_bytes > manywolf.flow_asset_quota_bytes() then
    return query select 'quota'::text, null::uuid, null::text, null::text, null::text, null::text, false;
    return;
  end if;

  v_id := gen_random_uuid();
  v_path := p_workspace_id::text || '/' || v_id::text || '.' || v_ext;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by)
  values (v_id, p_workspace_id, p_kind, p_mime, p_size_bytes, p_sha256, p_original_name, v_path, p_actor);
  return query select 'new'::text, v_id, p_kind, p_mime, v_path, p_original_name, false;
end
$$;

-- o objeto subiu no bucket: true marcou (ou já estava marcado, uploaded_at não muda); false para inexistente ou de
-- outro workspace
create function manywolf.flow_asset_mark_uploaded(p_workspace_id uuid, p_asset_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.flow_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  return found;
end
$$;

-- o que o motor manda para a Meta (B3.20d): só os enviados e do workspace; o que faltar não volta
create function manywolf.flow_asset_paths(p_workspace_id uuid, p_asset_ids uuid[])
returns table (id uuid, kind text, mime text, path text)
language sql
stable
security definer
set search_path = ''
as $$
  select a.id, a.kind, a.mime, a.path
  from manywolf.flow_assets a
  where a.workspace_id = p_workspace_id and a.id = any (p_asset_ids) and a.uploaded_at is not null
$$;

-- e) metadados para o editor de fluxo, sem o path; todo membro lê (não há 42501 nem 22023 aqui). Não membro, nulo e
-- inexistente: P0002; arquivo nulo, inexistente ou de outro workspace: P0002
create function manywolf.flow_asset_get(p_workspace_id uuid, p_asset_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row manywolf.flow_assets;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select * into v_row from manywolf.flow_assets a where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  if not found then
    raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
  end if;
  return jsonb_build_object(
    'id', v_row.id,
    'workspace_id', v_row.workspace_id,
    'kind', v_row.kind,
    'mime', v_row.mime,
    'size_bytes', v_row.size_bytes,
    'sha256', v_row.sha256,
    'original_name', v_row.original_name,
    'created_at', v_row.created_at,
    'uploaded_at', v_row.uploaded_at);
end
$$;

-- RLS, colunas e permissões: leitura por membro sem o path; escrita só pelas RPCs (security definer); ninguém
-- grava, apaga nem trunca pela API
alter table manywolf.flow_assets enable row level security;
create policy flow_assets_select_member on manywolf.flow_assets for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

revoke all on table manywolf.flow_assets from public, anon, authenticated, service_role;
grant select (id, workspace_id, kind, mime, size_bytes, sha256, original_name, created_at, uploaded_at)
  on manywolf.flow_assets to authenticated;
grant select on manywolf.flow_assets to service_role;

revoke execute on function manywolf.flow_asset_ext(text, text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.flow_asset_quota_bytes() from public, anon, authenticated, service_role;
revoke execute on function manywolf.flow_asset_pending_window() from public, anon, authenticated, service_role;
revoke execute on function manywolf.flow_asset_reserve(uuid, uuid, text, text, int, text, text)
  from public, anon, authenticated;
revoke execute on function manywolf.flow_asset_mark_uploaded(uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.flow_asset_paths(uuid, uuid[]) from public, anon, authenticated;
revoke execute on function manywolf.flow_asset_get(uuid, uuid) from public, anon, service_role;

grant execute on function manywolf.flow_asset_reserve(uuid, uuid, text, text, int, text, text) to service_role;
grant execute on function manywolf.flow_asset_mark_uploaded(uuid, uuid) to service_role;
grant execute on function manywolf.flow_asset_paths(uuid, uuid[]) to service_role;
grant execute on function manywolf.flow_asset_get(uuid, uuid) to authenticated;

commit;
