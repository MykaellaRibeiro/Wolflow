begin;

-- Gatilho "no próximo post" (B3.14). post_mode do gatilho de comentário: any (qualquer post), specific (media_id) ou
-- next. O next fica armado desde armed_at (a publicação, ou o armed_from do grafo quando for depois dela) e o primeiro
-- post com posted_at > armed_at que receber a palavra vira bound_media_id (bind_next_trigger, chamada pelo
-- mw-job-worker); daí em diante vale como post específico. Republicar sem mudar o gatilho mantém armed_at e o vínculo;
-- mudar conta, modo, palavras ou armed_from rearma. Sem post_mode no grafo: any ou specific pelo media_id, como hoje.
-- Sem GRANT novo: authenticated já lê flow_triggers inteira (20260925120000_mw_b2_1_flows.sql:149).

-- a) guardas: colunas e bind_next_trigger ainda não existem; publish_flow_version é a da B2.3b
-- (20260925180000_mw_b2_3b_draft_revision.sql:44-125), corpo pelo md5 do prosrc com CRLF convertido em LF e recusado
-- se sobrar \r, assinatura e atributos por igualdade
do $$
begin
  if exists (select 1 from information_schema.columns c
             where c.table_schema = 'manywolf' and c.table_name = 'flow_triggers'
               and c.column_name in ('post_mode', 'armed_from', 'armed_at', 'bound_media_id'))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'bind_next_trigger') then
    raise exception 'As colunas da B3.14 ou bind_next_trigger já existem; nada foi aplicado.';
  end if;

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
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ff0b5fdc2b16c7ddb9462d149c79ef5a') then
    raise exception 'A publish_flow_version do banco não é a da B2.3b (20260925180000); nada foi aplicado.';
  end if;
end
$$;

-- b) colunas; gatilho com media_id já é post específico
alter table manywolf.flow_triggers
  add column post_mode text not null default 'any',
  add column armed_from timestamptz,
  add column armed_at timestamptz,
  add column bound_media_id text;
update manywolf.flow_triggers t set post_mode = 'specific' where t.media_id is not null;
alter table manywolf.flow_triggers
  add constraint flow_triggers_post_mode_check check (post_mode in ('any', 'specific', 'next')),
  add constraint flow_triggers_post_mode_kind_check check (post_mode = 'any' or kind = 'ig_comment'),
  add constraint flow_triggers_specific_media_check check ((post_mode = 'specific') = (media_id is not null)),
  add constraint flow_triggers_next_armed_check check ((post_mode = 'next') = (armed_at is not null)),
  add constraint flow_triggers_armed_from_check check (armed_from is null or post_mode = 'next'),
  add constraint flow_triggers_bound_media_check check (bound_media_id is null or post_mode = 'next');

-- c) publish: igual à B2.3b, mais post_mode, armed_from, armed_at e bound_media_id no gatilho novo. O gatilho da versão
-- em vigor é lido com for update antes de ser desativado: um bind_next_trigger no meio espera e depois vê o gatilho
-- inativo, então o vínculo copiado é sempre o último gravado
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

-- d) vínculo do gatilho next ao post do comentário, chamado pelo mw-job-worker antes do start_flow_run. O for update
-- serializa: dois comentários em dois posts novos ao mesmo tempo, o segundo espera e lê taken. result:
-- inactive (não é next ativo deste workspace), bound (vinculou agora ou já era este post), taken (já é de outro post),
-- media_unknown (post ainda não está em ig_media com posted_at; o worker busca na Graph e chama de novo),
-- older (posted_at <= armed_at: post anterior ao armado, nunca dispara)
create function manywolf.bind_next_trigger(p_workspace_id uuid, p_trigger_id uuid, p_media_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ig_account_id uuid;
  v_armed_at timestamptz;
  v_bound_media_id text;
  v_posted_at timestamptz;
begin
  if p_media_id is null or btrim(p_media_id) = '' then
    raise exception 'O post é obrigatório.' using errcode = '22023';
  end if;

  select t.ig_account_id, t.armed_at, t.bound_media_id into v_ig_account_id, v_armed_at, v_bound_media_id
  from manywolf.flow_triggers t
  where t.id = p_trigger_id and t.workspace_id = p_workspace_id and t.active and t.post_mode = 'next'
  for update;
  if not found then
    return jsonb_build_object('result', 'inactive');
  end if;
  if v_bound_media_id = p_media_id then
    return jsonb_build_object('result', 'bound', 'armed_at', v_armed_at);
  end if;
  if v_bound_media_id is not null then
    return jsonb_build_object('result', 'taken', 'armed_at', v_armed_at);
  end if;

  select m.posted_at into v_posted_at
  from manywolf.ig_media m
  where m.media_id = p_media_id and m.ig_account_id = v_ig_account_id and m.workspace_id = p_workspace_id;
  if v_posted_at is null then
    return jsonb_build_object('result', 'media_unknown', 'armed_at', v_armed_at);
  end if;
  if v_posted_at <= v_armed_at then
    return jsonb_build_object('result', 'older', 'armed_at', v_armed_at, 'posted_at', v_posted_at);
  end if;

  update manywolf.flow_triggers t
  set bound_media_id = p_media_id
  where t.id = p_trigger_id and t.workspace_id = p_workspace_id;
  return jsonb_build_object('result', 'bound', 'armed_at', v_armed_at, 'posted_at', v_posted_at);
end
$$;

revoke execute on function manywolf.bind_next_trigger(uuid, uuid, text) from public, anon, authenticated;
grant execute on function manywolf.bind_next_trigger(uuid, uuid, text) to service_role;

commit;
