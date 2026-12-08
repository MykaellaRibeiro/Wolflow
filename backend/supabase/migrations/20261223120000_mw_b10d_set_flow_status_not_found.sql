begin;

-- B10d (pedido do front; 03-FLUXO: P0002 "Não encontrado", 42501 "Você não tem permissão para isso"): set_flow_status
-- passa a dar P0002 "Fluxo não encontrado." quando o fluxo não existe, foi apagado ou é de workspace de que o usuário
-- não é membro (o mesmo padrão da request_ai_flow_draft: não revela fluxo de outro workspace), e 42501 só para membro
-- sem papel admin ou editor. Mesma assinatura e resposta; o resto é o corpo da B2.3a (20260925170000), igual.

-- guarda: a set_flow_status é a da B2.3a (md5 com LF) numa versão só
do $$
declare
  v_n int;
  v_md5 text;
begin
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'set_flow_status';
  if v_n = 1 and exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'set_flow_status' and p.prosrc like '%Fluxo não encontrado.%'
  ) then
    raise exception 'A B10d já foi aplicada (set_flow_status com P0002); nada foi aplicado.';
  end if;
  if v_n <> 1 or v_md5 is distinct from 'ede731a25beefc1988d5918b66979868' then
    raise exception 'A set_flow_status não é a versão esperada da B2.3a (% versões); nada foi aplicado.', v_n;
  end if;
end
$$;

-- B2.3a + P0002 x 42501; resto igual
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
begin
  select f.workspace_id, f.status, f.active_version_id into v_workspace_id, v_status, v_active_version_id
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  -- B10d: fluxo que não existe, apagado ou de workspace de que o usuário não é membro: P0002 (não revela o fluxo de
  -- outro workspace); membro sem papel admin ou editor: 42501
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Fluxo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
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

commit;
