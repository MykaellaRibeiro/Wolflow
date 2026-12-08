begin;

-- Coluna do kanban da caixa de entrada (B3.15, pedido da QA): a aba deixa de ser "quem falou por último" (B3.1,
-- 20260929180000_mw_b3_1_inbox_list.sql:17-22). Com a regra antiga, o lead clicava num botão, ia para lead_replied e
-- voltava para awaiting_lead quando a automação respondia. Regra nova: resolved = closed; in_service = pausada ou
-- atribuída; lead_replied = o contato mandou mensagem nova (DM, quick reply, resposta a story ou clique, os eventos que
-- sobem o inbound_seq) depois de pelo menos uma mensagem nossa já enviada nessa conversa, para sempre; awaiting_lead =
-- o resto. Comentário não conta.
-- a) guardas: conversation_tab da B3.1 (20260929180000:10-23), conversations_list da B3.7 (20261002120000:53-166),
--    inbox_counters da B3.9 (20261005150000_mw_b3_9_delete_flow.sql:134-184) e ingest_ig_event da B3.5c
--    (20261001140000_mw_b3_5c_inbound_seq.sql:56-339). Corpo pelo md5 do prosrc com CRLF convertido em LF e recusado
--    se sobrar \r (md5 calculado dos arquivos, sem consultar o banco); assinatura e atributos por igualdade; a coluna
--    ainda não existe; backfill recusado acima de 200000 mensagens;
-- b) conversations.lead_engaged_at (o grant de select de conversations para authenticated é da tabela inteira,
--    20260924182200_mw_b1_6_core.sql:248-250: a coluna nova entra na leitura e no Realtime);
-- c) backfill pelo histórico de messages;
-- d) conversation_tab com p_lead_engaged_at no lugar de last_message_at e last_inbound_at: drop e create (create or
--    replace não troca nome de parâmetro; nenhum índice nem view usa a função);
-- e) conversations_list e inbox_counters chamando a nova; resto igual;
-- f) ingest_ig_event grava lead_engaged_at no mesmo UPDATE que sobe o inbound_seq.

-- a) guardas
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'conversation_tab') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'conversation_tab'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_status text, p_automation_paused boolean, p_assigned_to uuid, p_last_message_at timestamp with time zone, p_last_inbound_at timestamp with time zone'
         and p.prorettype = 'text'::regtype and l.lanname = 'sql' and p.provolatile = 'i' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '0030c0c08a51644dcac65101d59d783b') then
    raise exception 'A conversation_tab do banco não é a da B3.1 (20260929180000); nada foi aplicado.';
  end if;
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
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '727eec3c3d81887d763defb6dff6dc0e') then
    raise exception 'A conversations_list do banco não é a da B3.7 (20261002120000); nada foi aplicado.';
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
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3ea21dc2416a3cd75fd589acd20fedcf') then
    raise exception 'A inbox_counters do banco não é a da B3.9 (20261005150000); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_webhook_event_id bigint'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'bf54e0437fb7ff399d0e4956a338be7e') then
    raise exception 'A ingest_ig_event do banco não é a da B3.5c (20261001140000); nada foi aplicado.';
  end if;
  if exists (select 1 from information_schema.columns c
             where c.table_schema = 'manywolf' and c.table_name = 'conversations' and c.column_name = 'lead_engaged_at') then
    raise exception 'conversations.lead_engaged_at já existe; nada foi aplicado.';
  end if;
  if (select count(*) from manywolf.messages) > 200000 then
    raise exception 'Backfill grande demais para um statement; dividir por workspace. Nada foi aplicado.';
  end if;
end
$$;

-- b) quando o contato engajou: sent_at da primeira mensagem dele depois de uma nossa já enviada. Nula = ainda não
-- engajou; nunca volta a nula
alter table manywolf.conversations add column lead_engaged_at timestamptz;

-- c) conversas do Instagram que já existem: primeira mensagem nossa enviada (sent_at preenchido; pending, sending e
-- failed não têm) e a menor mensagem do contato depois dela. Um statement (a guarda recusa acima de 200000 mensagens)
update manywolf.conversations c
set lead_engaged_at = s.engaged_at
from (
  select i.conversation_id, i.workspace_id, min(i.sent_at) as engaged_at
  from (
    select m.conversation_id, m.workspace_id, min(m.sent_at) as first_out
    from manywolf.messages m
    where m.direction = 'outbound' and m.sent_at is not null
    group by m.conversation_id, m.workspace_id
  ) o
  join manywolf.messages i
    on i.conversation_id = o.conversation_id and i.workspace_id = o.workspace_id
   and i.direction = 'inbound' and i.sent_at > o.first_out
  group by i.conversation_id, i.workspace_id
) s
where c.id = s.conversation_id and c.workspace_id = s.workspace_id and c.channel = 'instagram'
  and c.lead_engaged_at is null;

-- d) aba da conversa: resolved = closed; in_service = pausada ou atribuída; lead_replied = engajou; awaiting_lead = o
-- resto. A mesma regra que o front aplica na linha de conversations que chega pelo Realtime
drop function manywolf.conversation_tab(text, boolean, uuid, timestamptz, timestamptz);
create function manywolf.conversation_tab(p_status text, p_automation_paused boolean, p_assigned_to uuid,
  p_lead_engaged_at timestamptz)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_status = 'closed' then 'resolved'
    when p_automation_paused or p_assigned_to is not null then 'in_service'
    when p_lead_engaged_at is not null then 'lead_replied'
    else 'awaiting_lead'
  end
$$;

-- e) lista da B3.7 e contadores da B3.9 com a aba nova; resto igual (create or replace mantém os grants)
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
      c.last_inbound_at, c.unread_count, c.assigned_to, c.automation_paused,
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

-- f) B3.5c + lead_engaged_at: no mesmo UPDATE que sobe inbound_seq, só com mensagem nova do contato (o if found da
-- inserção); reprocessar não chega aqui e o coalesce nunca troca a primeira marca. O create or replace mantém as
-- permissões da B1.9 (só service_role)
create or replace function manywolf.ingest_ig_event(p_webhook_event_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event_id text;
  v_status text;
  v_payload jsonb;
  v_event jsonb;
  v_kind text;
  v_account_id uuid;
  v_workspace_id uuid;
  v_value jsonb;
  v_msg jsonb;
  v_entry_time numeric;
  v_contact_id uuid;
  v_conversation_id uuid;
  v_direction text;
  v_body text;
  v_sent_at timestamptz;
  v_mid text;
  v_message_id uuid;
  v_states text[];
  v_watermark timestamptz;
  v_result text := 'processed';
  v_reason text;
  v_event_kind text;
  v_text text;
  v_media_id text;
  v_comment_id text;
  v_postback_payload text;
  v_engaged_at timestamptz;
begin
  select e.event_id, e.status, e.payload into v_event_id, v_status, v_payload
  from manywolf.webhook_events e
  where e.id = p_webhook_event_id and e.provider = 'instagram'
  for update;

  if not found then
    return jsonb_build_object('result', 'not_found', 'reason', null);
  end if;
  if v_status = 'ignored' then
    return jsonb_build_object('result', 'already_done', 'reason', null);
  end if;
  if v_status = 'processed' then
    -- mesmo contexto do 1º processamento, lido das linhas já gravadas: o retry do job reavalia o gatilho
    select e.reason into v_reason
    from manywolf.webhook_events e
    where e.id = p_webhook_event_id;
    select a.id, a.workspace_id into v_account_id, v_workspace_id
    from manywolf.ig_accounts a
    where a.ig_user_id = v_payload->>'entry_id';
    v_kind := split_part(v_event_id, ':', 1);
    v_event := v_payload->'event';

    if v_kind in ('comment', 'live_comment') then
      select ic.contact_id, ic.text, ic.media_id, ic.comment_id into v_contact_id, v_text, v_media_id, v_comment_id
      from manywolf.ig_comments ic
      where ic.workspace_id = v_workspace_id and ic.comment_id = v_event->'value'->>'id';
      if v_kind = 'comment' then
        v_event_kind := 'comment';
      end if;
    elsif v_kind in ('message', 'postback') then
      v_mid := coalesce(v_event->'message', v_event->'postback')->>'mid';
      select m.conversation_id, m.direction, m.body, c.contact_id
        into v_conversation_id, v_direction, v_text, v_contact_id
      from manywolf.messages m
      join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
      where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.provider_message_id = v_mid;
      -- eco de humano não dispara fluxo: sem event_kind
      if v_direction = 'inbound' then
        v_event_kind := v_kind;
      end if;
      if v_kind = 'postback' then
        v_postback_payload := v_event->'postback'->>'payload';
      end if;
    end if;

    return jsonb_build_object('result', 'already_done', 'reason', v_reason,
      'workspace_id', v_workspace_id, 'ig_account_id', v_account_id, 'contact_id', v_contact_id,
      'conversation_id', v_conversation_id, 'event_kind', v_event_kind, 'text', v_text,
      'media_id', v_media_id, 'comment_id', v_comment_id, 'mid', v_mid, 'postback_payload', v_postback_payload);
  end if;

  -- workspace sempre o da conta conectada, nunca do payload
  select a.id, a.workspace_id into v_account_id, v_workspace_id
  from manywolf.ig_accounts a
  where a.ig_user_id = v_payload->>'entry_id';

  v_kind := split_part(v_event_id, ':', 1);
  v_event := v_payload->'event';

  if v_account_id is null then
    v_result := 'ignored';
    v_reason := 'unknown_account';

  elsif v_kind in ('comment', 'live_comment') then
    v_value := v_event->'value';
    if v_value->'from'->>'id' = v_payload->>'entry_id' then
      v_result := 'ignored';
      v_reason := 'own_comment';
    else
      if v_value->'from'->>'id' is not null then
        v_contact_id := manywolf.upsert_ig_contact(v_workspace_id, v_value->'from'->>'id', v_value->'from'->>'username');
      end if;
      -- entry.time de comentário vem em segundos; o de messaging, em ms
      v_entry_time := (v_payload->>'entry_time')::numeric;
      insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, media_id, parent_comment_id,
        ad_id, ad_title, contact_id, text, commented_at)
      values (v_workspace_id, v_account_id, v_value->>'id', v_value->'media'->>'id', v_value->>'parent_id',
        v_value->'media'->>'ad_id', v_value->'media'->>'ad_title', v_contact_id, v_value->>'text',
        to_timestamp(case when v_entry_time > 100000000000 then v_entry_time / 1000 else v_entry_time end))
      on conflict (comment_id) do nothing;

      -- live_comment não dispara fluxo: sem event_kind
      if v_kind = 'comment' then
        v_event_kind := 'comment';
      end if;
      v_text := v_value->>'text';
      v_media_id := v_value->'media'->>'id';
      v_comment_id := v_value->>'id';
    end if;

  elsif v_kind in ('message', 'postback') then
    v_msg := coalesce(v_event->'message', v_event->'postback');
    v_sent_at := to_timestamp((v_event->>'timestamp')::numeric / 1000);
    if v_kind = 'message' and v_msg->'is_echo' = 'true'::jsonb then
      if v_msg->>'metadata' = 'SENT_BY_AUTOMACOES' then
        v_result := 'ignored';
        v_reason := 'own_echo';
      else
        -- eco sem nosso metadata: humano respondeu pelo app; o contato é o recipient
        v_direction := 'outbound';
        v_contact_id := manywolf.upsert_ig_contact(v_workspace_id, v_event->'recipient'->>'id', null);
      end if;
    else
      v_direction := 'inbound';
      v_contact_id := manywolf.upsert_ig_contact(v_workspace_id, v_event->'sender'->>'id', null);
    end if;

    if v_direction is not null then
      v_body := case when v_kind = 'postback' then v_msg->>'title' else v_msg->>'text' end;
      v_mid := v_msg->>'mid';
      -- upsert_ig_conversation segura o lock por conversa (conta + contato) até o commit,
      -- o mesmo do caminho do watermark
      v_conversation_id := manywolf.upsert_ig_conversation(v_workspace_id, v_account_id, v_contact_id);

      -- mesmo lock do deleted/read: a ordem de chegada não importa sob concorrência
      perform pg_advisory_xact_lock(hashtextextended('message:instagram:' || v_mid, 0));

      insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status,
        provider, provider_message_id, raw_payload, sent_at)
      values (v_workspace_id, v_conversation_id, v_direction, v_body,
        case when v_kind = 'message' then coalesce(v_msg->'attachments', '[]'::jsonb) else '[]'::jsonb end,
        case when v_direction = 'inbound' then 'received' else 'sent' end,
        'instagram', v_mid, v_event, v_sent_at)
      on conflict (provider, provider_message_id) where provider_message_id is not null do nothing
      returning id into v_message_id;

      if found then
        -- estados que chegaram antes: deleted vence read; read só vale para outbound
        with consumidos as (
          delete from manywolf.pending_message_states p
          where p.workspace_id = v_workspace_id and p.provider = 'instagram' and p.provider_message_id = v_mid
          returning p.state
        )
        select array_agg(state) into v_states from consumidos;

        select c.last_read_watermark into v_watermark
        from manywolf.conversations c
        where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

        if 'deleted' = any (v_states) then
          update manywolf.messages m set status = 'deleted'
          where m.id = v_message_id and m.workspace_id = v_workspace_id;
        elsif v_direction = 'outbound' and ('read' = any (v_states) or v_sent_at <= v_watermark) then
          update manywolf.messages m set status = 'read'
          where m.id = v_message_id and m.workspace_id = v_workspace_id;
        end if;

        -- B3.15: mensagem nova do contato depois de uma nossa já enviada (sent_at preenchido: automação, equipe ou eco
        -- de humano) marca o engajamento; a primeira marca fica. Comentário não passa por aqui
        if v_direction = 'inbound' and exists (
            select 1 from manywolf.messages m
            where m.conversation_id = v_conversation_id and m.workspace_id = v_workspace_id
              and m.direction = 'outbound' and m.sent_at < v_sent_at) then
          v_engaged_at := v_sent_at;
        end if;

        -- preview só muda se a mensagem não for mais antiga que a última; mensagem do contato reabre a conversa
        -- resolvida e sobe inbound_seq (qualquer sent_at), eco de humano não
        update manywolf.conversations c
        set last_message_at = greatest(c.last_message_at, v_sent_at),
            last_message_preview = case when c.last_message_at is null or v_sent_at >= c.last_message_at
                                        then left(v_body, 120) else c.last_message_preview end,
            last_inbound_at = case when v_direction = 'inbound'
                                   then greatest(c.last_inbound_at, v_sent_at) else c.last_inbound_at end,
            unread_count = c.unread_count + case when v_direction = 'inbound' then 1 else 0 end,
            status = case when v_direction = 'inbound' then 'open' else c.status end,
            inbound_seq = c.inbound_seq + case when v_direction = 'inbound' then 1 else 0 end,
            lead_engaged_at = coalesce(c.lead_engaged_at, v_engaged_at)
        where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

        if v_direction = 'inbound' then
          update manywolf.contacts ct
          set last_seen_at = greatest(ct.last_seen_at, v_sent_at), updated_at = now()
          where ct.id = v_contact_id and ct.workspace_id = v_workspace_id;
        end if;
      end if;

      -- eco de humano não dispara fluxo: sem event_kind
      if v_direction = 'inbound' then
        v_event_kind := v_kind;
      end if;
      v_text := v_body;
      if v_kind = 'postback' then
        v_postback_payload := v_msg->>'payload';
      end if;
    end if;

  elsif v_kind = 'message_deleted' then
    v_mid := v_event->'message'->>'mid';
    perform pg_advisory_xact_lock(hashtextextended('message:instagram:' || v_mid, 0));

    update manywolf.messages m
    set status = 'deleted'
    where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.provider_message_id = v_mid;

    if not found then
      insert into manywolf.pending_message_states (workspace_id, provider, provider_message_id, state)
      values (v_workspace_id, 'instagram', v_mid, 'deleted')
      on conflict do nothing;
      v_reason := 'state_pending';
    end if;

  elsif v_kind = 'seen' and v_event->'read'->>'mid' is not null then
    v_mid := v_event->'read'->>'mid';
    perform pg_advisory_xact_lock(hashtextextended('message:instagram:' || v_mid, 0));

    update manywolf.messages m
    set status = 'read'
    where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.provider_message_id = v_mid
      and m.direction = 'outbound' and m.status in ('sent', 'delivered');

    -- pendente só quando a mensagem ainda não existe, não quando o status não permite read
    if not found and not exists (
      select 1 from manywolf.messages m
      where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.provider_message_id = v_mid
    ) then
      insert into manywolf.pending_message_states (workspace_id, provider, provider_message_id, state)
      values (v_workspace_id, 'instagram', v_mid, 'read')
      on conflict do nothing;
      v_reason := 'state_pending';
    end if;

  elsif v_kind = 'seen' then
    -- read só com watermark: tudo que enviamos até esse horário foi lido, inclusive o que chegar depois
    v_watermark := to_timestamp((v_event->'read'->>'watermark')::numeric / 1000);
    v_contact_id := manywolf.upsert_ig_contact(v_workspace_id, v_event->'sender'->>'id', null);
    v_conversation_id := manywolf.upsert_ig_conversation(v_workspace_id, v_account_id, v_contact_id);

    update manywolf.conversations c
    set last_read_watermark = greatest(c.last_read_watermark, v_watermark)
    where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

    update manywolf.messages m
    set status = 'read'
    where m.workspace_id = v_workspace_id and m.conversation_id = v_conversation_id
      and m.direction = 'outbound' and m.status in ('sent', 'delivered') and m.sent_at <= v_watermark;

  elsif v_kind in ('reaction', 'referral') then
    v_result := 'ignored';
    v_reason := v_kind;

  else
    v_result := 'ignored';
    v_reason := 'unknown';
  end if;

  update manywolf.webhook_events
  set status = v_result, reason = v_reason, processed_at = now()
  where id = p_webhook_event_id;

  if v_result <> 'processed' then
    return jsonb_build_object('result', v_result, 'reason', v_reason);
  end if;
  -- contexto para o engine; só event_kind não nulo dispara fluxo
  return jsonb_build_object('result', v_result, 'reason', v_reason,
    'workspace_id', v_workspace_id, 'ig_account_id', v_account_id, 'contact_id', v_contact_id,
    'conversation_id', v_conversation_id, 'event_kind', v_event_kind, 'text', v_text,
    'media_id', v_media_id, 'comment_id', v_comment_id, 'mid', v_mid, 'postback_payload', v_postback_payload);
end
$$;

revoke execute on function manywolf.conversation_tab(text, boolean, uuid, timestamptz) from public, anon;
grant execute on function manywolf.conversation_tab(text, boolean, uuid, timestamptz) to authenticated, service_role;

commit;
