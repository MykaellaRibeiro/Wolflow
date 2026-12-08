begin;

-- a) cria fluxo em rascunho; só admin ou editor do workspace
create function manywolf.create_flow(p_workspace_id uuid, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_id uuid;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para criar fluxo neste workspace.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 1 and 120 then
    raise exception 'O nome do fluxo precisa ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;

  insert into manywolf.flows (workspace_id, name, created_by)
  values (p_workspace_id, v_name, auth.uid())
  returning id into v_id;
  return v_id;
end
$$;

-- b) salva o rascunho sem validar o grafo (validação é só no publish, em TypeScript)
create function manywolf.save_flow_draft(p_flow_id uuid, p_graph jsonb)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_updated_at timestamptz;
begin
  select f.workspace_id, f.status into v_workspace_id, v_status
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  -- fluxo inexistente e sem permissão respondem igual: não revela o que existe em outro workspace
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
  end if;
  if v_status = 'archived' then
    raise exception 'Fluxo arquivado não pode ser editado.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_graph) is distinct from 'object' or octet_length(p_graph::text) > 1048576 then
    raise exception 'O rascunho precisa ser um objeto de até 1 MB.' using errcode = '22023';
  end if;

  update manywolf.flows f
  set draft_graph = p_graph, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id
  returning f.updated_at into v_updated_at;
  return v_updated_at;
end
$$;

-- c) publica versão nova; só service_role, chamado pela Edge depois de validar o grafo
create function manywolf.publish_flow_version(p_flow_id uuid, p_user_id uuid, p_graph jsonb)
returns table (version_id uuid, version int)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_version int;
  v_version_id uuid;
  v_count int;
  v_trigger jsonb;
begin
  select f.workspace_id, f.status into v_workspace_id, v_status
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  -- sem auth.uid(): quem publica chega pelo parâmetro e é conferido direto em memberships
  if not found or not exists (
    select 1 from manywolf.memberships m
    where m.workspace_id = v_workspace_id and m.user_id = p_user_id and m.role in ('admin', 'editor')
  ) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
  end if;
  if v_status = 'archived' then
    raise exception 'Fluxo arquivado não pode ser publicado.' using errcode = '22023';
  end if;

  select count(*), (array_agg(n->'data'))[1] into v_count, v_trigger
  from jsonb_array_elements(
    case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
  ) n
  where n->>'type' = 'trigger';
  if v_count <> 1 then
    raise exception 'O fluxo precisa de exatamente 1 gatilho.' using errcode = '22023';
  end if;

  select coalesce(max(fv.version), 0) + 1 into v_version
  from manywolf.flow_versions fv
  where fv.flow_id = p_flow_id and fv.workspace_id = v_workspace_id;

  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph, published_by)
  values (v_workspace_id, p_flow_id, v_version, p_graph, p_user_id)
  returning id into v_version_id;

  -- gatilhos antigos ficam, inativos
  update manywolf.flow_triggers t
  set active = false
  where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.active;

  -- a FK composta (ig_account_id, workspace_id) recusa conta de outro workspace
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, media_id,
    keywords, match_mode)
  values (v_workspace_id, p_flow_id, v_version_id, v_trigger->>'kind', (v_trigger->>'ig_account_id')::uuid,
    v_trigger->>'media_id',
    array(select jsonb_array_elements_text(coalesce(v_trigger->'keywords', '[]'::jsonb))),
    v_trigger->>'match_mode');

  update manywolf.flows f
  set active_version_id = v_version_id, status = 'active', draft_graph = p_graph, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id;

  return query select v_version_id, v_version;
end
$$;

-- d) muda o status e liga ou desliga os gatilhos; arquivado é final
create function manywolf.set_flow_status(p_flow_id uuid, p_status text)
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

  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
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

-- e) lista de fluxos com execuções dos últimos 7 dias; RLS de quem consulta
create view manywolf.flows_overview with (security_invoker = true) as
select f.id, f.workspace_id, f.name, f.status, f.active_version_id, f.updated_at,
  coalesce(s.runs_7d, 0) as runs_7d,
  coalesce(s.completed_7d, 0) as completed_7d
from manywolf.flows f
left join lateral (
  select count(*) as runs_7d, count(*) filter (where r.status = 'completed') as completed_7d
  from manywolf.flow_versions v
  join manywolf.flow_runs r on r.flow_version_id = v.id and r.workspace_id = v.workspace_id
  where v.flow_id = f.id and v.workspace_id = f.workspace_id and r.created_at >= now() - interval '7 days'
) s on true;

revoke execute on function manywolf.create_flow(uuid, text) from public, anon;
revoke execute on function manywolf.save_flow_draft(uuid, jsonb) from public, anon;
revoke execute on function manywolf.publish_flow_version(uuid, uuid, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.set_flow_status(uuid, text) from public, anon;
grant execute on function manywolf.create_flow(uuid, text) to authenticated;
grant execute on function manywolf.save_flow_draft(uuid, jsonb) to authenticated;
grant execute on function manywolf.publish_flow_version(uuid, uuid, jsonb) to service_role;
grant execute on function manywolf.set_flow_status(uuid, text) to authenticated;

revoke all on manywolf.flows_overview from public, anon;
grant select on manywolf.flows_overview to authenticated;

commit;
