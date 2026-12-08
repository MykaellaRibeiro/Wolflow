begin;

-- Apagar fluxo (B3.9): some da lista e o histórico fica. Apagar é esconder: flows.deleted_at; nada sai do banco, porque
-- o DELETE levaria em cascata versões, gatilhos, runs, passos e respostas públicas e soltaria as mensagens do run
-- (20260925120000_mw_b2_1_flows.sql:31-127, 20260925200000_mw_b2_5a_engine_state.sql:6-8). Só fluxo arquivado e sem
-- run vivo. A policy de flows não muda (esconder é exibição, não autorização): flows_overview e as pastas da
-- inbox_counters excluem o apagado; conversation_origin e conversations_list não mudam, a origem mantém o fluxo.

-- a) guardas: delete_flow e deleted_at ainda não existem; flows_overview é a da B2.3a
-- (20260925170000_mw_b2_3a_flow_rpcs.sql:189-199), conferida pelo md5 do pg_get_viewdef contra uma view temporária
-- com o mesmo texto; inbox_counters é a da B3.7 (20261002120000_mw_b3_7_inbox_workspace.sql:170-219), corpo pelo md5
-- do prosrc com CRLF convertido em LF e recusado se sobrar \r, assinatura e atributos por igualdade
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'delete_flow')
     or exists (select 1 from information_schema.columns c
                where c.table_schema = 'manywolf' and c.table_name = 'flows' and c.column_name = 'deleted_at') then
    raise exception 'delete_flow ou flows.deleted_at já existem; nada foi aplicado.';
  end if;

  create temp view mw_b3_9_flows_overview_b2_3a as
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
  if not exists (
       select 1
       from pg_catalog.pg_class c
       join pg_catalog.pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'manywolf' and c.relname = 'flows_overview' and c.relkind = 'v'
         and c.reloptions = array['security_invoker=true']
         and md5(pg_catalog.pg_get_viewdef(c.oid)) = md5(pg_catalog.pg_get_viewdef('mw_b3_9_flows_overview_b2_3a'::regclass))) then
    raise exception 'A flows_overview do banco não é a da B2.3a (20260925170000); nada foi aplicado.';
  end if;
  drop view mw_b3_9_flows_overview_b2_3a;

  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'inbox_counters') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'inbox_counters'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_account_id uuid'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 's' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '34699b9209fbb92f17a30c0ebdc456a6') then
    raise exception 'A inbox_counters do banco não é a da B3.7 (20261002120000); nada foi aplicado.';
  end if;
end
$$;

-- b) apagado só depois de arquivado; arquivado é final (set_flow_status), então apagado também é
alter table manywolf.flows add column deleted_at timestamptz;
alter table manywolf.flows add constraint flows_deleted_archived_check
  check (deleted_at is null or status = 'archived');

-- c) apaga (esconde) o fluxo. Lock da linha: o for share do start_flow_run espera ou é esperado. true = apagou;
-- false = já estava apagado. Erros nesta ordem: não encontrado ou não membro (P0002), papel (42501), não arquivado ou
-- com run vivo (22023)
create function manywolf.delete_flow(p_flow_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_deleted_at timestamptz;
  v_live int;
  v_runs text;
begin
  select f.workspace_id, f.status, f.deleted_at into v_workspace_id, v_status, v_deleted_at
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Fluxo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite apagar fluxos.' using errcode = '42501';
  end if;
  if v_deleted_at is not null then
    return false;
  end if;
  if v_status <> 'archived' then
    raise exception 'Arquive o fluxo antes de apagar.' using errcode = '22023';
  end if;

  select count(*) into v_live
  from manywolf.flow_runs r
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  where v.flow_id = p_flow_id and v.workspace_id = v_workspace_id
    and r.status in ('running', 'waiting_input', 'waiting_delay');
  if v_live > 0 then
    v_runs := v_live || case when v_live = 1 then ' execução' else ' execuções' end;
    raise exception 'Este fluxo tem % em andamento. Tente apagar de novo quando nenhuma estiver em andamento.', v_runs
      using errcode = '22023';
  end if;

  update manywolf.flows f
  set deleted_at = now(), updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id;
  return true;
end
$$;

-- d) lista de fluxos da B2.3a sem os apagados; mesmas colunas e security_invoker (create or replace mantém os grants)
create or replace view manywolf.flows_overview with (security_invoker = true) as
select f.id, f.workspace_id, f.name, f.status, f.active_version_id, f.updated_at,
  coalesce(s.runs_7d, 0) as runs_7d,
  coalesce(s.completed_7d, 0) as completed_7d
from manywolf.flows f
left join lateral (
  select count(*) as runs_7d, count(*) filter (where r.status = 'completed') as completed_7d
  from manywolf.flow_versions v
  join manywolf.flow_runs r on r.flow_version_id = v.id and r.workspace_id = v.workspace_id
  where v.flow_id = f.id and v.workspace_id = f.workspace_id and r.created_at >= now() - interval '7 days'
) s on true
where f.deleted_at is null;

-- e) contadores da B3.7; folders sem fluxo apagado (a conversa continua nas abas e na pasta do post). Resto igual
create or replace function manywolf.inbox_counters(p_workspace_id uuid, p_account_id uuid default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_account_id is not null and not exists (
      select 1 from manywolf.ig_accounts a where a.id = p_account_id and a.workspace_id = p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  with conv as (
    select c.unread_count,
      manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.last_message_at, c.last_inbound_at) as tab,
      case when c.status = 'open'
        then manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id) end as origin
    from manywolf.conversations c
    where c.workspace_id = p_workspace_id and c.channel = 'instagram' and c.last_message_at is not null
      and (p_account_id is null or c.ig_account_id = p_account_id)
  )
  select jsonb_build_object(
    'tabs', (select jsonb_object_agg(k.tab, jsonb_build_object(
        'total', (select count(*) from conv o where o.tab = k.tab),
        'unread', (select count(*) from conv o where o.tab = k.tab and o.unread_count > 0)))
      from unnest(array['awaiting_lead', 'lead_replied', 'in_service', 'resolved']) k(tab)),
    'folders', (select coalesce(jsonb_agg(jsonb_build_object('flow_id', g.flow_id, 'flow_name', g.flow_name,
        'total', g.total, 'unread', g.unread) order by g.flow_name, g.flow_id), '[]'::jsonb)
      from (select (o.origin->>'flow_id')::uuid as flow_id, o.origin->>'flow_name' as flow_name, count(*) as total,
              count(*) filter (where o.unread_count > 0) as unread
            from conv o
            join manywolf.flows f on f.id = (o.origin->>'flow_id')::uuid and f.workspace_id = p_workspace_id
            where o.origin is not null and f.deleted_at is null
            group by 1, 2) g),
    'post_folders', (select coalesce(jsonb_agg(jsonb_build_object('media_id', g.media_id, 'total', g.total,
        'unread', g.unread) order by g.total desc, g.media_id), '[]'::jsonb)
      from (select o.origin->>'media_id' as media_id, count(*) as total,
              count(*) filter (where o.unread_count > 0) as unread
            from conv o
            where o.origin->>'media_id' is not null
            group by 1) g))
    into v_result;
  return v_result;
end
$$;

-- f) só authenticated: delete_flow depende do auth.uid()
revoke execute on function manywolf.delete_flow(uuid) from public, anon, service_role;
grant execute on function manywolf.delete_flow(uuid) to authenticated;

commit;
