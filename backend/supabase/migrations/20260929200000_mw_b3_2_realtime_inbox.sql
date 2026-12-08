begin;

-- Caixa de entrada em tempo real (B3.2): conversations e messages entram na publicação do Realtime (postgres_changes),
-- autorizadas pela RLS de SELECT que já existe (current_workspace_ids). REPLICA IDENTITY fica DEFAULT nas duas: a RLS
-- não vale para DELETE, e com FULL o DELETE levaria a linha antiga a assinante de outro workspace. Mensagem ganha
-- media_type, gerado de attachments (ingest, worker e webhook não mudam), e a lista da B3.1 devolve o tipo da mídia
-- como preview quando a conversa não tem texto.

-- a) guarda: a conversations_list do banco tem de ser a da B3.1 (20260929180000_mw_b3_1_inbox_list.sql:60-154).
-- Corpo comparado pelo md5 do prosrc (guardado literalmente); assinatura e atributos por igualdade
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
           = 'p_account_id uuid, p_tab text, p_flow_id uuid, p_media_id text, p_tag_ids uuid[], p_search text, p_cursor text'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 's' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and md5(p.prosrc) = '21611b82231511858d0d5819c367f36e') then
    raise exception 'A conversations_list do banco não é a da B3.1 (20260929180000); nada foi aplicado.';
  end if;
end
$$;

-- b) tipo da mídia da mensagem; NULL = sem anexo
create type manywolf.media_type as enum ('image', 'audio', 'video', 'sticker', 'share', 'story_mention', 'template',
  'unknown');

-- c) pelo 1º anexo, no formato da Meta ({type, payload}). Figurinha chega como image com payload.sticker_id; ig_reel,
-- reel e ig_post contam como compartilhamento; outro type, type ausente ou item fora do formato: unknown. Sem anexo
-- (null, [] ou não array): null. Nunca levanta erro: roda dentro do insert do ingest
create function manywolf.message_media_type(p_attachments jsonb)
returns manywolf.media_type
language sql
immutable
set search_path = ''
as $$
  select case
    when jsonb_typeof(p_attachments) is distinct from 'array' or p_attachments = '[]'::jsonb then null
    when p_attachments->0->>'type' = 'image'
      and jsonb_typeof(p_attachments->0->'payload'->'sticker_id') in ('number', 'string') then 'sticker'
    when p_attachments->0->>'type' = 'image' then 'image'
    when p_attachments->0->>'type' = 'audio' then 'audio'
    when p_attachments->0->>'type' = 'video' then 'video'
    when p_attachments->0->>'type' in ('share', 'ig_reel', 'reel', 'ig_post') then 'share'
    when p_attachments->0->>'type' = 'story_mention' then 'story_mention'
    when p_attachments->0->>'type' = 'template' then 'template'
    else 'unknown'
  end::manywolf.media_type
$$;

-- d) coluna gerada: quem grava mensagem continua gravando só attachments; as linhas antigas são calculadas aqui.
-- Liberada para authenticated: sem o grant de coluna o Realtime tira media_type do evento
alter table manywolf.messages add column media_type manywolf.media_type
  generated always as (manywolf.message_media_type(attachments)) stored;

grant select (media_type) on manywolf.messages to authenticated;

-- e) publicação do Realtime: só acrescenta a tabela que ainda não está nela
do $$
declare
  v_all boolean;
  v_table text;
begin
  select p.puballtables into v_all from pg_catalog.pg_publication p where p.pubname = 'supabase_realtime';
  if not found then
    raise exception 'A publicação supabase_realtime não existe; nada foi aplicado.';
  end if;
  if v_all then
    raise exception 'A publicação supabase_realtime é FOR ALL TABLES; nada foi aplicado.';
  end if;
  foreach v_table in array array['conversations', 'messages'] loop
    if not exists (select 1 from pg_catalog.pg_publication_tables t
                   where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf' and t.tablename = v_table) then
      execute format('alter publication supabase_realtime add table manywolf.%I', v_table);
    end if;
  end loop;
end
$$;

-- f) lista da B3.1 com preview da mídia: sem texto, o rótulo do media_type da última mensagem (sent_at =
-- last_message_at); sem texto e sem tipo, 'Mensagem'. Mesma assinatura: o create or replace mantém os grants da B3.1
create or replace function manywolf.conversations_list(p_account_id uuid default null, p_tab text default null,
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

commit;
