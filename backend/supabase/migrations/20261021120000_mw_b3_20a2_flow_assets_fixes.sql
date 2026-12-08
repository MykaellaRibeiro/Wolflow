begin;

-- B3.20a2: ressalvas do Codex na B3.20a (b2d65ff). O que muda no banco:
-- a) flow_asset_reserve: reserva não enviada reservada de novo DENTRO da janela de 3 h também renova created_at (volta a
--    contar por mais 3 h; antes só a de fora da janela renovava); fora da janela, passa pela cota como nova (como
--    antes); asset já enviado: existing sem tocar em nada. O teto da imagem sai da condição do IF para uma variável
--    (regra do topo do APLICADAS). Mesma assinatura e retorno: create or replace sem overload, permissões mantidas;
-- b) flow_asset_quota_bytes: 1000000000 (decimal, como os demais limites; era 1073741824);
-- c) flow_asset_ext: video/ogg grava .ogg (era .ogv). Os checks que dependem dela (flow_assets_mime_check e
--    flow_assets_path_check) são removidos e recriados nesta migration, validando as linhas existentes;
-- d) flow_asset_mark_uploaded ganha p_actor (SECURITY, o mesmo achado do Codex na B5.3b: só conferia o par
--    id/workspace); mesma validação e mesma ordem de erro da flow_asset_reserve (P0002 workspace, depois 42501 ator
--    fora de admin/editor); a assinatura muda, então drop e create (sem overload); só service_role. Nenhuma Edge
--    publicada chama a função (a mw-flow-asset da B3.20b1 ainda não existe e vai passar o userId).
-- A flow_asset_pending_window, a paths e a get não mudam.

-- guarda: as 4 funções são as da B3.20a (20261019120000), uma versão de cada, corpo pelo md5 do prosrc com CRLF
-- convertido em LF; os 2 checks existem; nenhuma linha com video/ogg (o path .ogv dela não passaria no check novo)
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('flow_asset_reserve', 'flow_asset_quota_bytes', 'flow_asset_ext',
          'flow_asset_mark_uploaded')) <> 4
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and ((p.proname = 'flow_asset_reserve'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_actor uuid, '
                   || 'p_kind text, p_mime text, p_size_bytes integer, p_sha256 text, p_original_name text'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '2464c474b187cf57acb41f7ef6e63738')
             or (p.proname = 'flow_asset_quota_bytes'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = ''
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'f1ffe73f40a15c12de3ef75634d76040')
             or (p.proname = 'flow_asset_ext'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_kind text, p_mime text'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '2451770cb120b80eb464f7bc8e8b303b')
             or (p.proname = 'flow_asset_mark_uploaded'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_asset_id uuid'
                 and p.prosecdef and p.proconfig = array['search_path=""']
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '5d607e7d638976cef9705a25aeea2499'))) <> 4
     or (select count(*) from pg_catalog.pg_constraint c
         where c.conrelid = 'manywolf.flow_assets'::regclass
           and c.conname in ('flow_assets_mime_check', 'flow_assets_path_check')) <> 2
     or exists (select 1 from manywolf.flow_assets a where a.mime = 'video/ogg') then
    raise exception 'As funções da B3.20a no banco não são as esperadas, ou já existe anexo video/ogg; nada foi aplicado.';
  end if;
end
$$;

-- c) video/ogg grava .ogg; checks que dependem da função removidos e recriados (validam as linhas existentes)
alter table manywolf.flow_assets drop constraint flow_assets_mime_check, drop constraint flow_assets_path_check;

create or replace function manywolf.flow_asset_ext(p_kind text, p_mime text)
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
    when 'video:video/ogg' then 'ogg'
    when 'video:video/x-msvideo' then 'avi'
    when 'video:video/quicktime' then 'mov'
    when 'video:video/webm' then 'webm'
    when 'audio:audio/aac' then 'aac'
    when 'audio:audio/mp4' then 'm4a'
    when 'audio:audio/wav' then 'wav'
  end
$$;

alter table manywolf.flow_assets
  add constraint flow_assets_mime_check check (manywolf.flow_asset_ext(kind, mime) is not null),
  add constraint flow_assets_path_check check (path = workspace_id::text || '/' || id::text || '.'
    || manywolf.flow_asset_ext(kind, mime));

-- b) cota por workspace (bytes dos enviados e das reservas não enviadas dentro da janela)
create or replace function manywolf.flow_asset_quota_bytes()
returns bigint
language sql
immutable
set search_path = ''
as $$
  select 1000000000::bigint
$$;

-- a) reserva pela Edge (service_role) sob o lock do workspace; p_actor conferido aqui (auth.uid() é nulo com
-- service_role). existing (mesmo sha256 e kind no workspace; devolve mime, path e nome gravados, sem trocar; uploaded
-- diz se o objeto já subiu), quota (passaria da cota, nada gravado) ou new (path <workspace_id>/<id>.<ext>, id
-- aleatório). Reserva não enviada reservada de novo: dentro da janela renova created_at (continua contando); fora da
-- janela confere a cota como nova e, se couber, renova; se não couber, quota sem mudar nada. Asset enviado: existing
-- sem tocar em nada.
-- Erros: P0002 → 42501 → 22023
create or replace function manywolf.flow_asset_reserve(p_workspace_id uuid, p_actor uuid, p_kind text, p_mime text,
  p_size_bytes int, p_sha256 text, p_original_name text)
returns table (status text, id uuid, kind text, mime text, path text, original_name text, uploaded boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.flow_assets;
  v_ext text := manywolf.flow_asset_ext(p_kind, p_mime);
  v_max int;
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
  v_max := case p_kind when 'image' then 8000000 else 25000000 end;
  if p_size_bytes is null or p_size_bytes not between 1 and v_max then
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
    if v_row.uploaded_at is null then
      -- fora da janela não está em v_used: só volta a contar se couber
      if v_row.created_at <= now() - manywolf.flow_asset_pending_window()
         and v_used + v_row.size_bytes > manywolf.flow_asset_quota_bytes() then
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

-- d) marcar o arquivo como enviado: só admin ou editor do workspace, como na reserva
drop function manywolf.flow_asset_mark_uploaded(uuid, uuid);

-- true marcou (ou já estava marcado, uploaded_at não muda); false para inexistente ou de outro workspace.
-- Erros: P0002 → 42501
create function manywolf.flow_asset_mark_uploaded(p_workspace_id uuid, p_actor uuid, p_asset_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_actor is null or not exists (
      select 1 from manywolf.memberships m
      where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role in ('admin', 'editor')) then
    raise exception 'Só admin e editor podem enviar arquivos.' using errcode = '42501';
  end if;
  update manywolf.flow_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  return found;
end
$$;

revoke execute on function manywolf.flow_asset_mark_uploaded(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function manywolf.flow_asset_mark_uploaded(uuid, uuid, uuid) to service_role;

commit;
