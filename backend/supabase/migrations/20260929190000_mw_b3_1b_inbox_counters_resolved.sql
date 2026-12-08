begin;

-- Contador da aba resolved (B3.1b, revisão do Codex). O inbox_counters da B3.1 filtrava status = 'open' e montava só
-- três abas. Agora conta com o mesmo recorte e a mesma conversation_tab da conversations_list (instagram, com mensagem,
-- conta opcional) e devolve sempre as quatro abas, com zero quando não há conversa. Pastas continuam só das conversas
-- open: a origem só é calculada para elas.
create or replace function manywolf.inbox_counters(p_account_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with conv as (
    select c.unread_count,
      manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.last_message_at, c.last_inbound_at) as tab,
      case when c.status = 'open'
        then manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id) end as origin
    from manywolf.conversations c
    where c.channel = 'instagram' and c.last_message_at is not null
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
            where o.origin is not null
            group by 1, 2) g))
$$;

revoke execute on function manywolf.inbox_counters(uuid) from public, anon;
grant execute on function manywolf.inbox_counters(uuid) to authenticated, service_role;

commit;
