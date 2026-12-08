begin;

-- revisão do rascunho: o publish só grava se ninguém salvou depois da leitura
alter table manywolf.flows add column draft_revision bigint not null default 0;

-- a) save incrementa a revisão e devolve a nova; retorno mudou, então drop antes
drop function manywolf.save_flow_draft(uuid, jsonb);
create function manywolf.save_flow_draft(p_flow_id uuid, p_graph jsonb)
returns table (updated_at timestamptz, draft_revision bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_updated_at timestamptz;
  v_revision bigint;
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
  set draft_graph = p_graph, draft_revision = f.draft_revision + 1, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id
  returning f.updated_at, f.draft_revision into v_updated_at, v_revision;
  return query select v_updated_at, v_revision;
end
$$;

-- b) publish recebe a revisão lida pela Edge; outra revisão no lock = alguém salvou no meio
drop function manywolf.publish_flow_version(uuid, uuid, jsonb);
create function manywolf.publish_flow_version(p_flow_id uuid, p_user_id uuid, p_graph jsonb,
  p_expected_revision bigint)
returns table (version_id uuid, version int)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_revision bigint;
  v_version int;
  v_version_id uuid;
  v_count int;
  v_trigger jsonb;
begin
  select f.workspace_id, f.status, f.draft_revision into v_workspace_id, v_status, v_revision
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
  if v_revision is distinct from p_expected_revision then
    raise exception 'o rascunho mudou' using errcode = '40001';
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

revoke execute on function manywolf.save_flow_draft(uuid, jsonb) from public, anon;
revoke execute on function manywolf.publish_flow_version(uuid, uuid, jsonb, bigint) from public, anon, authenticated;
grant execute on function manywolf.save_flow_draft(uuid, jsonb) to authenticated;
grant execute on function manywolf.publish_flow_version(uuid, uuid, jsonb, bigint) to service_role;

commit;
