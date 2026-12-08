begin;

-- contato do Instagram por (workspace, igsid); o lock impede contato duplicado em eventos simultâneos
create function manywolf.upsert_ig_contact(p_workspace_id uuid, p_igsid text, p_username text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_contact_id uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || ':instagram:' || p_igsid, 0));

  select cc.contact_id into v_contact_id
  from manywolf.contact_channels cc
  where cc.workspace_id = p_workspace_id and cc.channel = 'instagram' and cc.external_id = p_igsid;

  if v_contact_id is null then
    insert into manywolf.contacts (workspace_id, username)
    values (p_workspace_id, p_username)
    returning id into v_contact_id;
    insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
    values (p_workspace_id, v_contact_id, 'instagram', p_igsid);
  elsif p_username is not null then
    update manywolf.contacts
    set username = p_username, updated_at = now()
    where id = v_contact_id and workspace_id = p_workspace_id and username is distinct from p_username;
  end if;

  return v_contact_id;
end
$$;

-- conversa por (conta, contato); o lock impede conversa duplicada
create function manywolf.upsert_ig_conversation(p_workspace_id uuid, p_ig_account_id uuid, p_contact_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conversation_id uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_ig_account_id::text || ':' || p_contact_id::text, 0));

  select c.id into v_conversation_id
  from manywolf.conversations c
  where c.workspace_id = p_workspace_id and c.ig_account_id = p_ig_account_id and c.contact_id = p_contact_id;

  if v_conversation_id is null then
    insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id)
    values (p_workspace_id, p_contact_id, 'instagram', p_ig_account_id)
    returning id into v_conversation_id;
  end if;

  return v_conversation_id;
end
$$;

-- processa um evento de webhook_events numa transação; reprocessar nunca duplica
-- regra: docs/instagram-integracao.md › Webhook e › Eco das nossas mensagens
create function manywolf.ingest_ig_event(p_webhook_event_id bigint)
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
  v_result text := 'processed';
  v_reason text;
begin
  select e.event_id, e.status, e.payload into v_event_id, v_status, v_payload
  from manywolf.webhook_events e
  where e.id = p_webhook_event_id and e.provider = 'instagram'
  for update;

  if not found then
    return jsonb_build_object('result', 'not_found', 'reason', null);
  end if;
  if v_status in ('processed', 'ignored') then
    return jsonb_build_object('result', 'already_done', 'reason', null);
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
      v_conversation_id := manywolf.upsert_ig_conversation(v_workspace_id, v_account_id, v_contact_id);

      insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status,
        provider, provider_message_id, raw_payload, sent_at)
      values (v_workspace_id, v_conversation_id, v_direction, v_body,
        case when v_kind = 'message' then coalesce(v_msg->'attachments', '[]'::jsonb) else '[]'::jsonb end,
        case when v_direction = 'inbound' then 'received' else 'sent' end,
        'instagram', v_msg->>'mid', v_event, v_sent_at)
      on conflict (provider, provider_message_id) where provider_message_id is not null do nothing;

      if found then
        -- preview só muda se a mensagem não for mais antiga que a última
        update manywolf.conversations c
        set last_message_at = greatest(c.last_message_at, v_sent_at),
            last_message_preview = case when c.last_message_at is null or v_sent_at >= c.last_message_at
                                        then left(v_body, 120) else c.last_message_preview end,
            last_inbound_at = case when v_direction = 'inbound'
                                   then greatest(c.last_inbound_at, v_sent_at) else c.last_inbound_at end,
            unread_count = c.unread_count + case when v_direction = 'inbound' then 1 else 0 end
        where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

        if v_direction = 'inbound' then
          update manywolf.contacts ct
          set last_seen_at = greatest(ct.last_seen_at, v_sent_at), updated_at = now()
          where ct.id = v_contact_id and ct.workspace_id = v_workspace_id;
        end if;
      end if;
    end if;

  elsif v_kind = 'message_deleted' then
    update manywolf.messages m
    set status = 'deleted'
    where m.workspace_id = v_workspace_id and m.provider = 'instagram'
      and m.provider_message_id = v_event->'message'->>'mid';

  elsif v_kind = 'seen' then
    update manywolf.messages m
    set status = 'read'
    where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.direction = 'outbound'
      and m.provider_message_id = v_event->'read'->>'mid' and m.status <> 'deleted';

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

  return jsonb_build_object('result', v_result, 'reason', v_reason);
end
$$;

revoke execute on function manywolf.upsert_ig_contact(uuid, text, text) from public, anon, authenticated;
revoke execute on function manywolf.upsert_ig_conversation(uuid, uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.ingest_ig_event(bigint) from public, anon, authenticated;
grant execute on function manywolf.upsert_ig_contact(uuid, text, text) to service_role;
grant execute on function manywolf.upsert_ig_conversation(uuid, uuid, uuid) to service_role;
grant execute on function manywolf.ingest_ig_event(bigint) to service_role;

commit;
