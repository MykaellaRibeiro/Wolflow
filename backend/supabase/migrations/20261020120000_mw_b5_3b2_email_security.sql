begin;

-- B5.3b2: achados do Codex na B5.3a + B5.3b (20261018120000). O que muda no banco:
-- a) email_asset_mark_uploaded ganha p_actor (SECURITY: só conferia o par id/workspace); mesma validação e mesma
--    ordem de erro da email_asset_reserve (P0002 workspace, depois 42501 ator fora de admin/editor); a assinatura
--    muda, então drop e create (sem overload). Nenhuma Edge publicada chama a função (a mw-email-template da B5.3c
--    ainda não tem deploy e já passa p_actor);
-- b) leitura direta de email_templates: a policy só mostra o que não está arquivado, e authenticated só seleciona as
--    colunas que a email_template_get devolve (sai deleted_at, created_by e updated_by). As RPCs são security definer
--    e não mudam;
-- c) índice completo em email_templates(workspace_id): o cascade da exclusão do workspace e a RLS não dependem do
--    índice parcial da lista (só deleted_at is null).

-- guarda: o banco tem de estar como a B5.3b deixou. Corpo pelo md5 do prosrc com CRLF convertido em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_asset_mark_uploaded') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_asset_mark_uploaded'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid, p_workspace_id uuid'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'a5cd99b96480dde902a413cb80299f08')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_template_get') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_template_get'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3f0536988f3fb4d4a253ed16db479492')
     or not exists (select 1 from pg_catalog.pg_policies p where p.schemaname = 'manywolf'
                    and p.tablename = 'email_templates' and p.policyname = 'email_templates_select_member')
     or to_regclass('manywolf.email_templates_workspace_idx') is not null then
    raise exception 'O banco não está como a B5.3b deixou (20261018120000) ou a B5.3b2 já foi aplicada; nada foi aplicado.';
  end if;
end
$$;

-- a) marcar a imagem como subida: só admin ou editor do workspace, como na reserva
drop function manywolf.email_asset_mark_uploaded(uuid, uuid);

-- true marcou (ou já estava marcado); false para linha inexistente ou de outro workspace
create function manywolf.email_asset_mark_uploaded(p_workspace_id uuid, p_actor uuid, p_id uuid)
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
    raise exception 'Só admin e editor podem enviar imagens.' using errcode = '42501';
  end if;
  update manywolf.email_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_id and a.workspace_id = p_workspace_id;
  return found;
end
$$;

revoke execute on function manywolf.email_asset_mark_uploaded(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function manywolf.email_asset_mark_uploaded(uuid, uuid, uuid) to service_role;

-- b) arquivado some da leitura direta; colunas de auditoria só pelas RPCs
drop policy email_templates_select_member on manywolf.email_templates;
create policy email_templates_select_member on manywolf.email_templates for select to authenticated
  using (deleted_at is null and workspace_id in (select manywolf.current_workspace_ids()));
revoke select (deleted_at, created_by, updated_by) on manywolf.email_templates from authenticated;

-- c) índice completo do workspace
create index email_templates_workspace_idx on manywolf.email_templates (workspace_id);

commit;
