begin;

-- Pastas por fluxo = qualquer execução do fluxo (B3.18, pedido do produto; decisão 010): a pasta de um fluxo e a lista
-- filtrada por p_flow_id passam a ter as conversas abertas com pelo menos um run daquele fluxo (gatilho da conta da
-- conversa, status <> 'skipped_paused'), não só as que têm o fluxo como origem (o run mais recente). Quem passou por
-- 2 fluxos aparece nas 2 pastas; a soma das pastas pode passar do total. A origem do item (conversation_origin), as
-- abas, as pastas por post, a busca e as tags não mudam. Fluxo apagado continua fora das pastas (B3.9); a lista
-- filtrada por um fluxo apagado segue a regra nova.
-- a) guarda: conversations_list é a da B3.16 (20261007120000_mw_b3_16_list_fields.sql:38-153) e inbox_counters a da
--    B3.15 (20261006200000_mw_b3_15_inbox_tab_engaged.sql:257-307), corpo pelo md5 do prosrc com CRLF convertido em LF
--    e recusado se sobrar \r (md5 calculado do arquivo, sem consultar o banco), assinatura e atributos por igualdade;
-- b) conversations_list: só o filtro p_flow_id muda (exists em flow_runs × flow_triggers, pelo flow_runs_contact_idx
--    e pela pkey de flow_triggers; sem índice novo);
-- c) inbox_counters: conv leva também id, contact_id, ig_account_id e status; só o bloco folders muda (conversas
--    abertas × runs × gatilhos, distinto por conversa e fluxo, fluxo não apagado, nome por flows.name).
-- create or replace mantém security invoker, stable, search_path e os grants (authenticated e service_role).

-- a) guarda
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'conversations_list') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'conversations_list'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_workspace_id uuid, p_account_id uuid, p_tab text, p_flow_id uuid, p_media_id text, p_tag_ids uuid[], p_search text, p_cursor text'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 's' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ee66d05c96c4d5ace5b9cf09ff86ce09') then
    raise exception 'A conversations_list do banco não é a da B3.16 (20261007120000); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'inbox_counters') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'inbox_counters'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_workspace_id uuid, p_account_id uuid'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 's' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '7b8263d482f2dbd03eb724d01d411659') then
    raise exception 'A inbox_counters do banco não é a da B3.15 (20261006200000); nada foi aplicado.';
  end if;
end
$$;

-- b) lista da B3.16 com o filtro por fluxo em qualquer execução; resto igual
create or replace function manywolf.conversations_list(p_workspace_id uuid, p_account_id uuid default null,
  p_tab text default null, p_flow_id uuid default null, p_media_id text default null, p_tag_ids uuid[] default null,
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
  -- workspace nulo, inexistente ou de quem não é membro: a mesma resposta; a conta, quando vem, é do workspace
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_account_id is not null and not exists (
      select 1 from manywolf.ig_accounts a where a.id = p_account_id and a.workspace_id = p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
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
      c.last_inbound_at, c.unread_count, c.assigned_to, c.automation_paused, c.status, c.lead_engaged_at,
      manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at) as tab
    from manywolf.conversations c
    where c.workspace_id = p_workspace_id
      and c.channel = 'instagram'
      and c.last_message_at is not null
      and (p_account_id is null or c.ig_account_id = p_account_id)
      and (p_tab is null
        or manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at) = p_tab)
      and (p_tab is not null or (p_flow_id is null and p_media_id is null) or c.status = 'open')
      and (v_at is null or (c.last_message_at, c.id) < (v_at, v_id))
      and (p_tag_ids is null or cardinality(p_tag_ids) = 0 or exists (
        select 1 from manywolf.contact_tags x
        where x.contact_id = c.contact_id and x.workspace_id = c.workspace_id and x.tag_id = any (p_tag_ids)))
      and (v_like is null or exists (
        select 1 from manywolf.contacts ct
        where ct.id = c.contact_id and ct.workspace_id = c.workspace_id
          and (manywolf.search_fold(ct.name) like v_like or manywolf.search_fold(ct.username) like v_like)))
      and (p_flow_id is null or exists (
        select 1 from manywolf.flow_runs r
        join manywolf.flow_triggers t on t.id = r.trigger_id
        where r.workspace_id = c.workspace_id and t.workspace_id = c.workspace_id and r.contact_id = c.contact_id
          and t.ig_account_id = c.ig_account_id and t.flow_id = p_flow_id and r.status <> 'skipped_paused'))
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
      'last_message_preview', coalesce(nullif(p.last_message_preview, ''),
        (select case m.media_type when 'image' then 'Foto' when 'audio' then 'Áudio' when 'video' then 'Vídeo'
                  when 'sticker' then 'Figurinha' when 'share' then 'Compartilhamento'
                  when 'story_mention' then 'Menção no story' when 'template' then 'Mensagem com botão'
                  when 'unknown' then 'Mensagem' end
         from manywolf.messages m
         where m.conversation_id = p.id and m.workspace_id = p.workspace_id and m.sent_at = p.last_message_at
         order by m.created_at desc, m.id desc
         limit 1),
        'Mensagem'),
      'last_message_at', p.last_message_at,
      'last_direction', case when p.last_inbound_at >= p.last_message_at then 'inbound' else 'outbound' end,
      'unread_count', p.unread_count,
      'assigned_to', p.assigned_to,
      'automation_paused', p.automation_paused,
      'status', p.status,
      'lead_engaged_at', p.lead_engaged_at,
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

-- c) contadores da B3.15 com as pastas por fluxo em qualquer execução; abas e pastas por post iguais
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
    select c.id, c.contact_id, c.ig_account_id, c.status, c.unread_count,
      manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at) as tab,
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
      from (select f.id as flow_id, f.name as flow_name, count(*) as total,
              count(*) filter (where d.unread_count > 0) as unread
            from (select distinct o.id, o.unread_count, t.flow_id
                  from conv o
                  join manywolf.flow_runs r on r.workspace_id = p_workspace_id and r.contact_id = o.contact_id
                  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = p_workspace_id
                    and t.ig_account_id = o.ig_account_id
                  where o.status = 'open' and r.status <> 'skipped_paused') d
            join manywolf.flows f on f.id = d.flow_id and f.workspace_id = p_workspace_id
            where f.deleted_at is null
            group by f.id, f.name) g),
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

commit;
