begin;

-- Caixa de entrada (B3.1): lista com abas, filtros e cursor, e contadores por aba e por pasta. Só Instagram nesta
-- entrega. Leitura para authenticated com security invoker: a RLS das tabelas já filtra o workspace.
-- Aba: resolved = closed; entre as abertas, in_service (automação pausada ou atribuída) vence; depois lead_replied
-- (o último inbound é a última mensagem: last_inbound_at e last_message_at andam com a mesma data) e awaiting_lead
-- (a última mensagem é nossa). Conversa ainda sem mensagem (last_message_at nulo) não aparece.

-- a) aba da conversa
create function manywolf.conversation_tab(p_status text, p_automation_paused boolean, p_assigned_to uuid,
  p_last_message_at timestamptz, p_last_inbound_at timestamptz)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_status = 'closed' then 'resolved'
    when p_automation_paused or p_assigned_to is not null then 'in_service'
    when p_last_inbound_at >= p_last_message_at then 'lead_replied'
    else 'awaiting_lead'
  end
$$;

-- b) origem: o run mais recente do contato nessa conta; post e permalink pelo comentário do run quando o gatilho é
-- de comentário. null sem run
create function manywolf.conversation_origin(p_workspace_id uuid, p_contact_id uuid, p_ig_account_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('flow_id', f.id, 'flow_name', f.name, 'media_id', cm.media_id,
    'permalink', md.permalink, 'thumbnail_url', md.thumbnail_url)
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  join manywolf.flows f on f.id = t.flow_id and f.workspace_id = t.workspace_id
  left join manywolf.ig_comments cm
    on t.kind = 'ig_comment' and cm.comment_id = r.source_ref and cm.workspace_id = r.workspace_id
  left join manywolf.ig_media md on md.media_id = cm.media_id and md.workspace_id = cm.workspace_id
  where r.workspace_id = p_workspace_id and r.contact_id = p_contact_id and t.ig_account_id = p_ig_account_id
  order by r.created_at desc, r.id desc
  limit 1
$$;

-- c) texto da busca sem maiúscula e sem acento
create function manywolf.search_fold(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select translate(lower(p_text), 'áàâãäåéèêëíìîïóòôõöúùûüçñý', 'aaaaaaeeeeiiiiooooouuuucny')
$$;

-- d) lista: todos os filtros opcionais (null = todos), 30 por página, mais recentes primeiro (last_message_at, depois
-- id), cursor opaco (hex de last_message_at|id). Tag: o contato tem pelo menos uma das tags. Busca: nome ou username,
-- com % e _ literais, até 100 caracteres. Devolve { items: [...], next_cursor }
create function manywolf.conversations_list(p_account_id uuid default null, p_tab text default null,
  p_flow_id uuid default null, p_media_id text default null, p_tag_ids uuid[] default null,
  p_search text default null, p_cursor text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_search text := nullif(btrim(p_search), '');
  v_like text;
  v_at timestamptz;
  v_id uuid;
  v_items jsonb;
  v_n int;
  v_next text;
begin
  if p_tab is not null and p_tab not in ('awaiting_lead', 'lead_replied', 'in_service', 'resolved') then
    raise exception 'Aba inválida.' using errcode = '22023';
  end if;
  if length(v_search) > 100 then
    raise exception 'A busca pode ter até 100 caracteres.' using errcode = '22023';
  end if;
  if v_search is not null then
    v_like := '%' || replace(replace(replace(manywolf.search_fold(v_search), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;
  if p_cursor is not null then
    begin
      v_at := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
      v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
    exception when others then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end;
  end if;

  -- 31 linhas: a 31ª só diz se há próxima página; tags e origem só das linhas da página
  with page as materialized (
    select c.id, c.workspace_id, c.contact_id, c.channel, c.ig_account_id, c.last_message_preview, c.last_message_at,
      c.last_inbound_at, c.unread_count, c.assigned_to, c.automation_paused,
      manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.last_message_at, c.last_inbound_at) as tab
    from manywolf.conversations c
    where c.channel = 'instagram'
      and c.last_message_at is not null
      and (p_account_id is null or c.ig_account_id = p_account_id)
      and (p_tab is null
        or manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.last_message_at, c.last_inbound_at) = p_tab)
      and (v_at is null or (c.last_message_at, c.id) < (v_at, v_id))
      and (p_tag_ids is null or cardinality(p_tag_ids) = 0 or exists (
        select 1 from manywolf.contact_tags x
        where x.contact_id = c.contact_id and x.workspace_id = c.workspace_id and x.tag_id = any (p_tag_ids)))
      and (v_like is null or exists (
        select 1 from manywolf.contacts ct
        where ct.id = c.contact_id and ct.workspace_id = c.workspace_id
          and (manywolf.search_fold(ct.name) like v_like or manywolf.search_fold(ct.username) like v_like)))
      and (p_flow_id is null
        or (manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id)->>'flow_id')::uuid = p_flow_id)
      and (p_media_id is null
        or manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id)->>'media_id' = p_media_id)
    order by c.last_message_at desc, c.id desc
    limit 31
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'contact_id', p.contact_id,
      'contact_name', ct.name,
      'username', ct.username,
      'avatar_url', ct.avatar_url,
      'channel', p.channel,
      'ig_account_id', p.ig_account_id,
      'last_message_preview', p.last_message_preview,
      'last_message_at', p.last_message_at,
      'last_direction', case when p.last_inbound_at >= p.last_message_at then 'inbound' else 'outbound' end,
      'unread_count', p.unread_count,
      'assigned_to', p.assigned_to,
      'automation_paused', p.automation_paused,
      'window_open', coalesce(p.last_inbound_at > now() - interval '24 hours', false),
      'tab', p.tab,
      'tags', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name, t.id), '[]'::jsonb)
               from manywolf.contact_tags x
               join manywolf.tags t on t.id = x.tag_id and t.workspace_id = x.workspace_id
               where x.contact_id = p.contact_id and x.workspace_id = p.workspace_id),
      'origin', manywolf.conversation_origin(p.workspace_id, p.contact_id, p.ig_account_id))
    order by p.last_message_at desc, p.id desc), '[]'::jsonb), count(*)
    into v_items, v_n
  from page p
  left join manywolf.contacts ct on ct.id = p.contact_id and ct.workspace_id = p.workspace_id;

  if v_n > 30 then
    v_items := v_items - 30;
    v_next := encode(convert_to((v_items->29->>'last_message_at') || '|' || (v_items->29->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- e) contadores das conversas open: por aba { total, unread } e por pasta (fluxo de origem); unread = conversas com
-- unread_count > 0
create function manywolf.inbox_counters(p_account_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with open_conv as (
    select c.unread_count,
      manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.last_message_at, c.last_inbound_at) as tab,
      manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id) as origin
    from manywolf.conversations c
    where c.channel = 'instagram' and c.status = 'open' and c.last_message_at is not null
      and (p_account_id is null or c.ig_account_id = p_account_id)
  )
  select jsonb_build_object(
    'tabs', (select jsonb_object_agg(k.tab, jsonb_build_object(
        'total', (select count(*) from open_conv o where o.tab = k.tab),
        'unread', (select count(*) from open_conv o where o.tab = k.tab and o.unread_count > 0)))
      from unnest(array['awaiting_lead', 'lead_replied', 'in_service']) k(tab)),
    'folders', (select coalesce(jsonb_agg(jsonb_build_object('flow_id', g.flow_id, 'flow_name', g.flow_name,
        'total', g.total, 'unread', g.unread) order by g.flow_name, g.flow_id), '[]'::jsonb)
      from (select (o.origin->>'flow_id')::uuid as flow_id, o.origin->>'flow_name' as flow_name, count(*) as total,
              count(*) filter (where o.unread_count > 0) as unread
            from open_conv o
            where o.origin is not null
            group by 1, 2) g))
$$;

-- f) página da lista por conta, na ordem do cursor
create index conversations_ig_account_last_idx on manywolf.conversations (ig_account_id, last_message_at desc, id desc)
  where last_message_at is not null;

revoke execute on function manywolf.conversation_tab(text, boolean, uuid, timestamptz, timestamptz) from public, anon;
revoke execute on function manywolf.conversation_origin(uuid, uuid, uuid) from public, anon;
revoke execute on function manywolf.search_fold(text) from public, anon;
revoke execute on function manywolf.conversations_list(uuid, text, uuid, text, uuid[], text, text) from public, anon;
revoke execute on function manywolf.inbox_counters(uuid) from public, anon;
grant execute on function manywolf.conversation_tab(text, boolean, uuid, timestamptz, timestamptz) to authenticated, service_role;
grant execute on function manywolf.conversation_origin(uuid, uuid, uuid) to authenticated, service_role;
grant execute on function manywolf.search_fold(text) to authenticated, service_role;
grant execute on function manywolf.conversations_list(uuid, text, uuid, text, uuid[], text, text) to authenticated, service_role;
grant execute on function manywolf.inbox_counters(uuid) to authenticated, service_role;

commit;
