begin;

-- B34 (15/11): imagens do e-mail até 5 MB. Um e-mail exportado do Marka chegou sem a foto do topo: a foto de modelo
-- passava de 1 MB e a importação do HTML pronto a tirava do modelo. A Edge mw-email-template sobe para 5 MB (o
-- upload-image e a importação; acima de 1 MB entra com o aviso image_heavy), e o banco tinha o mesmo teto de 1 MB em
-- 3 lugares, que sobem juntos:
-- - email_assets_bytes_check (bytes between 1 and 1048576);
-- - email_asset_reserve (recusa acima de 1048576 com "A imagem pode ter até 1 MB.");
-- - o bucket mw-email-assets (file_size_limit 1048576).
-- A cota de 200 MB por workspace não muda. Aplicar ANTES do deploy da mw-email-template: com a Edge nova e o banco
-- velho, a imagem de 1 a 5 MB é recusada na reserva.
-- email_asset_reserve: create or replace com o corpo de hoje (md5 com CRLF trocado por LF) e só o trecho "B34"; mesma
-- assinatura, atributos e grants.

-- a) guarda: a B34 já no banco recusa; a email_asset_reserve numa versão, com o md5 (LF) de hoje; o check e o bucket
--    com o teto de hoje
do $$
begin
  if exists (select 1 from pg_catalog.pg_constraint c
             where c.conrelid = 'manywolf.email_assets'::regclass and c.conname = 'email_assets_bytes_check'
               and pg_catalog.pg_get_constraintdef(c.oid) like '%5242880%') then
    raise exception 'A B34 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_asset_reserve') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_asset_reserve'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '5e197c879bf4e85578582fdea6f0afcf') then
    raise exception 'email_asset_reserve diferente do esperado; nada foi aplicado.';
  end if;
  if not exists (select 1 from pg_catalog.pg_constraint c
                 where c.conrelid = 'manywolf.email_assets'::regclass and c.conname = 'email_assets_bytes_check'
                   and pg_catalog.pg_get_constraintdef(c.oid) like '%1048576%')
     or not exists (select 1 from storage.buckets b where b.id = 'mw-email-assets' and b.file_size_limit = 1048576) then
    raise exception 'email_assets_bytes_check ou o bucket mw-email-assets diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) a tabela das imagens
alter table manywolf.email_assets
  drop constraint email_assets_bytes_check,
  add constraint email_assets_bytes_check check (bytes between 1 and 5242880);

-- c) a reserva
create or replace function manywolf.email_asset_reserve(p_workspace_id uuid, p_actor uuid, p_sha256 text, p_content_type text,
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
  -- B34: até 5 MB
  if p_bytes is null or p_bytes not between 1 and 5242880 then
    raise exception 'A imagem pode ter até 5 MB.' using errcode = '22023';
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

-- d) o bucket
update storage.buckets set file_size_limit = 5242880 where id = 'mw-email-assets';

commit;
