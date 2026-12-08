begin;

-- B10d2 (Codex da B10d, dd73ff8):
-- a) set_flow_status: fluxo apagado pela delete_flow (soft delete, flows.deleted_at) também dá P0002 "Fluxo não
--    encontrado." (antes caía no 22023 do arquivado); o papel é conferido numa leitura sem trava e só depois vem o
--    "for update" (quem não é membro não trava a linha). Mesma assinatura e resposta; o resto é o corpo da B10d.
-- b) fail_orphan_ai_flow_drafts: o texto da falha passa a ser o do 03-FLUXO §3, "Não foi possível gerar. Tente de novo
--    ou monte manualmente." (o mesmo MESSAGES.generic da mw-flow-ai). O resto é o corpo da B6b, igual.

-- guarda: a set_flow_status é a da B10d e a fail_orphan_ai_flow_drafts é a da B6b (md5 com LF), cada uma numa versão
do $$
declare
  v_n int;
  v_md5 text;
  v_n2 int;
  v_md52 text;
begin
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'set_flow_status';
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n2, v_md52
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'fail_orphan_ai_flow_drafts';
  if v_n = 1 and exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'set_flow_status' and p.prosrc like '%deleted_at%'
  ) then
    raise exception 'A B10d2 já foi aplicada (set_flow_status com deleted_at); nada foi aplicado.';
  end if;
  if v_n <> 1 or v_md5 is distinct from '07fdc5850b8bcaabf4dfea40d2c87995' then
    raise exception 'A set_flow_status não é a versão esperada da B10d (% versões); nada foi aplicado.', v_n;
  end if;
  if v_n2 <> 1 or v_md52 is distinct from '031b67fedca1c6e8026069c64776e3d5' then
    raise exception 'A fail_orphan_ai_flow_drafts não é a versão esperada da B6b (% versões); nada foi aplicado.', v_n2;
  end if;
end
$$;

-- a) B10d + apagado e papel antes da trava; resto igual
create or replace function manywolf.set_flow_status(p_flow_id uuid, p_status text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_active_version_id uuid;
  v_deleted_at timestamptz;
begin
  -- leitura sem trava: fluxo que não existe, apagado ou de workspace de que o usuário não é membro dá P0002 (não
  -- revela o fluxo de outro workspace); membro sem papel admin ou editor, 42501
  select f.workspace_id, f.deleted_at into v_workspace_id, v_deleted_at
  from manywolf.flows f
  where f.id = p_flow_id;
  if not found or v_deleted_at is not null
     or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Fluxo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
  end if;

  -- só agora a trava; apagado entre a leitura e a trava também dá P0002
  select f.status, f.active_version_id, f.deleted_at into v_status, v_active_version_id, v_deleted_at
  from manywolf.flows f
  where f.id = p_flow_id and f.workspace_id = v_workspace_id
  for update;
  if not found or v_deleted_at is not null then
    raise exception 'Fluxo não encontrado.' using errcode = 'P0002';
  end if;
  if v_status = 'archived' then
    raise exception 'Fluxo arquivado não pode mudar de status.' using errcode = '22023';
  end if;

  if p_status = 'active' then
    if v_active_version_id is null then
      raise exception 'Publique o fluxo antes de ativar.' using errcode = '22023';
    end if;
    update manywolf.flow_triggers t
    set active = true
    where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.flow_version_id = v_active_version_id;

  elsif p_status = 'paused' then
    update manywolf.flow_triggers t
    set active = false
    where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.flow_version_id = v_active_version_id;

  elsif p_status = 'archived' then
    update manywolf.flow_triggers t
    set active = false
    where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.active;

  else
    raise exception 'Status inválido.' using errcode = '22023';
  end if;

  update manywolf.flows f
  set status = p_status,
      archived_at = case when p_status = 'archived' then now() else f.archived_at end,
      updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id;
  return p_status;
end
$$;

revoke execute on function manywolf.set_flow_status(uuid, text) from public, anon;
grant execute on function manywolf.set_flow_status(uuid, text) to authenticated;

-- b) B6b com o texto do 03-FLUXO; resto igual
create or replace function manywolf.fail_orphan_ai_flow_drafts()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  update manywolf.ai_flow_drafts d
  set status = 'failed', error_message = 'Não foi possível gerar. Tente de novo ou monte manualmente.', finished_at = now()
  where d.status in ('pending', 'running')
    and not exists (
      select 1 from manywolf.jobs j
      where j.dedupe_key = 'ai_flow_draft:' || d.id::text and j.kind = 'ai_flow_draft' and j.status <> 'dead'
    );
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

revoke execute on function manywolf.fail_orphan_ai_flow_drafts() from public, anon, authenticated;
grant execute on function manywolf.fail_orphan_ai_flow_drafts() to service_role;

commit;
