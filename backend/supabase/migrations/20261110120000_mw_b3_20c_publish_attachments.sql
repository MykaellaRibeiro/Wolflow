begin;

-- B3.20c: anexos de fluxo (flow_assets) no publish, pelo banco. A publish_flow_version passa a recusar com 22023 o
-- grafo que cita, em data.attachments de qualquer nó, um arquivo inexistente ou de outro workspace, ainda não enviado
-- (uploaded_at nulo) ou de kind diferente do type do anexo; attachments que não é lista e item fora do formato
-- { type, asset_id uuid } também recusam. É a mesma regra que a mw-flow-save e a mw-flow-publish conferem antes
-- (validation_errors), repetida aqui para quem chamar a rpc direto. A mw-flow-publish já traduz o 22023 em 400
-- "Não foi possível publicar este fluxo." (contrato sem mudança). O resto da função é igual ao da B3.14
-- (20261006120000_mw_b3_14_next_post.sql:61-167): mesma assinatura e retorno, create or replace sem overload,
-- permissões mantidas (só service_role). Até a B3.20d, a mw-flow-publish recusa todo nó com anexo antes de chamar a
-- rpc; a rpc não recusa anexo válido (a B3.20d libera o publish sem migration nova).

-- guarda: a publish_flow_version do banco é a da B3.14, uma versão só, corpo pelo md5 do prosrc com CRLF convertido
-- em LF (37c9ecba0f41e571fa242532dd0bad1c) e recusado se sobrar \r; assinatura, retorno e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'publish_flow_version') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'publish_flow_version'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_flow_id uuid, p_user_id uuid, p_graph jsonb, p_expected_revision bigint'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(version_id uuid, version integer)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '37c9ecba0f41e571fa242532dd0bad1c') then
    raise exception 'A publish_flow_version do banco não é a da B3.14 (20261006120000); nada foi aplicado.';
  end if;
end
$$;

-- publish: igual à B3.14, mais a conferência dos anexos antes de gravar a versão
create or replace function manywolf.publish_flow_version(p_flow_id uuid, p_user_id uuid, p_graph jsonb,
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
  v_active_version_id uuid;
  v_version int;
  v_version_id uuid;
  v_count int;
  v_trigger jsonb;
  v_keywords text[];
  v_post_mode text;
  v_armed_from timestamptz;
  v_armed_at timestamptz;
  v_bound_media_id text;
  v_keep boolean := false;
  v_prev record;
begin
  select f.workspace_id, f.status, f.draft_revision, f.active_version_id
    into v_workspace_id, v_status, v_revision, v_active_version_id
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

  -- B3.20c: anexo só de arquivo deste workspace, já enviado e do mesmo kind; attachments fora de lista e item fora do
  -- formato também recusam (vale para quem chamar a rpc sem passar pela mw-flow-publish)
  if exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
    ) n
    where n->'data' ? 'attachments' and jsonb_typeof(n->'data'->'attachments') <> 'array'
  ) or exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
    ) n
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(n->'data'->'attachments') = 'array' then n->'data'->'attachments' else '[]'::jsonb end
    ) a
    left join manywolf.flow_assets fa
      on fa.workspace_id = v_workspace_id
     and fa.id = case when jsonb_typeof(a) = 'object'
                       and a->>'asset_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                      then (a->>'asset_id')::uuid end
    where fa.id is null or fa.uploaded_at is null or fa.kind is distinct from a->>'type'
  ) then
    raise exception 'O fluxo usa um anexo que não existe neste workspace, não terminou de enviar ou é de outro tipo.'
      using errcode = '22023';
  end if;

  v_keywords := array(select jsonb_array_elements_text(coalesce(v_trigger->'keywords', '[]'::jsonb)));
  -- sem post_mode no grafo: o comportamento de antes, pelo media_id
  v_post_mode := coalesce(v_trigger->>'post_mode', case when v_trigger->>'media_id' is null then 'any' else 'specific' end);
  if v_post_mode = 'next' then
    v_armed_from := (v_trigger->>'armed_from')::timestamptz;
    select t.kind, t.ig_account_id, t.match_mode, t.keywords, t.post_mode, t.armed_from, t.armed_at, t.bound_media_id
      into v_prev
    from manywolf.flow_triggers t
    where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.flow_version_id = v_active_version_id
    for update;
    if found then
      v_keep := v_prev.post_mode = 'next'
        and v_prev.kind = v_trigger->>'kind'
        and v_prev.ig_account_id = (v_trigger->>'ig_account_id')::uuid
        and v_prev.match_mode = v_trigger->>'match_mode'
        and v_prev.keywords = v_keywords
        and v_prev.armed_from is not distinct from v_armed_from;
    end if;
    if v_keep then
      v_armed_at := v_prev.armed_at;
      v_bound_media_id := v_prev.bound_media_id;
    else
      -- armed_from no passado ou ausente: vale a partir da publicação (greatest ignora null)
      v_armed_at := greatest(now(), v_armed_from);
    end if;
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
    keywords, match_mode, post_mode, armed_from, armed_at, bound_media_id)
  values (v_workspace_id, p_flow_id, v_version_id, v_trigger->>'kind', (v_trigger->>'ig_account_id')::uuid,
    v_trigger->>'media_id', v_keywords, v_trigger->>'match_mode', v_post_mode, v_armed_from, v_armed_at,
    v_bound_media_id);

  update manywolf.flows f
  set active_version_id = v_version_id, status = 'active', draft_graph = p_graph, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id;

  return query select v_version_id, v_version;
end
$$;

commit;
