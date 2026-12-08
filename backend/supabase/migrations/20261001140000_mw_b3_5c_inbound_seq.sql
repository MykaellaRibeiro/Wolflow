begin;

-- Correção da B3.5b (B3.5c, bloqueio do Codex): last_inbound_at não marca inbound novo, porque o ingest grava
-- greatest(last_inbound_at, sent_at) e uma DM com mid novo e sent_at igual ou anterior não muda o campo. A conversa
-- ganha inbound_seq, contador que sobe 1 a cada mensagem nova do contato no mesmo UPDATE que já reabre; o fechar da
-- set_conversation_resolved exige o inbound_seq lido no início. Mesmas assinaturas e retornos.
-- a) coluna inbound_seq (o grant de select de conversations para authenticated é da tabela inteira,
--    20260924182200_mw_b1_6_core.sql:248-250: a coluna nova já entra na leitura e no Realtime);
-- b) ingest_ig_event: inbound_seq no UPDATE da conversa;
-- c) set_conversation_resolved: o fechar confere inbound_seq no lugar de last_inbound_at.

-- guarda: a ingest_ig_event do banco tem de ser a da B3.5 (20261001120000:36-318) e a set_conversation_resolved a da
-- B3.5b (20261001130000:32-70). Corpo comparado pelo md5 do prosrc com CRLF convertido em LF e recusado se sobrar \r
-- (guardado literalmente); assinatura e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_webhook_event_id bigint'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '5cf67621ffcfce369340147c998b19e2') then
    raise exception 'A ingest_ig_event do banco não é a da B3.5 (20261001120000); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_conversation_id uuid, p_resolved boolean'
         and p.prorettype = 'boolean'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'fdd3265e504dc581583bb9b24f233dea') then
    raise exception 'A set_conversation_resolved do banco não é a da B3.5b (20261001130000); nada foi aplicado.';
  end if;
end
$$;

-- a) contador de mensagens novas do contato; as conversas que já existem começam em 0
alter table manywolf.conversations add column inbound_seq bigint not null default 0;

-- b) B3.5 + inbound_seq: sobe 1 no mesmo UPDATE que reabre, só com mensagem nova do contato (o if found da inserção);
-- eco, reação, seen, message_deleted, comentário e reprocessamento não passam por ele como inbound. O create or replace
-- mantém as permissões da B1.9 (só service_role)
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
            inbound_seq = c.inbound_seq + case when v_direction = 'inbound' then 1 else 0 end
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

-- c) B3.5b com inbound_seq no lugar de last_inbound_at: o fechar exige o inbound_seq lido no início; se o ingest gravou
-- uma mensagem do contato enquanto a RPC esperava o lock da linha, o UPDATE relê a versão nova, não acha a linha e a
-- função devolve false (a DM vence). Reabrir não muda
create or replace function manywolf.set_conversation_resolved(p_conversation_id uuid, p_resolved boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_inbound_seq bigint;
  v_status text;
begin
  select c.workspace_id, c.inbound_seq into v_workspace_id, v_inbound_seq
  from manywolf.conversations c
  where c.id = p_conversation_id;
  -- conversa de outro workspace ou de quem não é membro: a mesma resposta de conversa inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite resolver ou reabrir a conversa.' using errcode = '42501';
  end if;
  if p_resolved is null then
    raise exception 'Informe se a conversa fica resolvida ou não.' using errcode = '22023';
  end if;

  if p_resolved then
    v_status := 'closed';
  else
    v_status := 'open';
  end if;

  -- fechar: mensagem do contato gravada depois da leitura sobe inbound_seq e o UPDATE não acha a linha (false)
  update manywolf.conversations c
  set status = v_status
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id and c.status <> v_status
    and (not p_resolved or c.inbound_seq = v_inbound_seq);
  return found;
end
$$;

-- mesmas assinaturas: o create or replace mantém as permissões (ingest só service_role; RPC só authenticated)

commit;
