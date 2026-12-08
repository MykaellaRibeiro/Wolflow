begin;

-- a) mesma assinatura do B2.5a2: a mensagem nasce pending; o envio só sai depois do claim (pending → sending)
create or replace function manywolf.create_outbound_message(p_run_id uuid, p_node_id text, p_body text,
  p_attachments jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_contact_id uuid;
  v_ig_account_id uuid;
  v_run_status text;
  v_conversation_id uuid;
  v_message_id uuid;
  v_status text;
begin
  if p_node_id is null or btrim(p_node_id) = '' then
    raise exception 'O nó da mensagem é obrigatório.' using errcode = '22023';
  end if;

  -- advance_run espera este insert terminar; o status lido aqui vale até o commit
  select r.workspace_id, r.contact_id, r.status into v_workspace_id, v_contact_id, v_run_status
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if v_run_status <> 'running' then
    raise exception 'A execução não está em andamento.' using errcode = '22023';
  end if;

  select t.ig_account_id into v_ig_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  -- segura o lock da conversa (conta + contato) até o commit, o mesmo do ingest e do mark_message_sent
  v_conversation_id := manywolf.upsert_ig_conversation(v_workspace_id, v_ig_account_id, v_contact_id);

  select m.id, m.status into v_message_id, v_status
  from manywolf.messages m
  where m.run_id = p_run_id and m.node_id = p_node_id and m.workspace_id = v_workspace_id;
  if found then
    return jsonb_build_object('message_id', v_message_id, 'status', v_status, 'existed', true);
  end if;

  insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status,
    provider, run_id, node_id)
  values (v_workspace_id, v_conversation_id, 'outbound', p_body, coalesce(p_attachments, '[]'::jsonb), 'pending',
    'instagram', p_run_id, p_node_id)
  on conflict (run_id, node_id) where run_id is not null do nothing
  returning id into v_message_id;

  if v_message_id is null then
    select m.id, m.status into v_message_id, v_status
    from manywolf.messages m
    where m.run_id = p_run_id and m.node_id = p_node_id and m.workspace_id = v_workspace_id;
    return jsonb_build_object('message_id', v_message_id, 'status', v_status, 'existed', true);
  end if;
  return jsonb_build_object('message_id', v_message_id, 'status', 'pending', 'existed', false);
end
$$;

-- b) compare-and-set antes do HTTP: só um executor envia; false = a mensagem não está mais pending
create function manywolf.claim_outbound_send(p_message_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select m.workspace_id into v_workspace_id
  from manywolf.messages m
  where m.id = p_message_id;
  if not found then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;

  update manywolf.messages m
  set status = 'sending'
  where m.id = p_message_id and m.workspace_id = v_workspace_id
    and m.direction = 'outbound' and m.status = 'pending' and m.provider_message_id is null;
  return found;
end
$$;

-- c) a Meta recusou com erro explícito que permite retry: a mensagem volta a poder ser enviada
create function manywolf.release_outbound_send(p_message_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select m.workspace_id into v_workspace_id
  from manywolf.messages m
  where m.id = p_message_id;
  if not found then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;

  update manywolf.messages m
  set status = 'pending'
  where m.id = p_message_id and m.workspace_id = v_workspace_id
    and m.direction = 'outbound' and m.status = 'sending' and m.provider_message_id is null;
  return found;
end
$$;

-- d) mesma assinatura do B2.6: só aceita mensagem em sending (o claim veio antes do HTTP)
create or replace function manywolf.mark_message_sent(p_message_id uuid, p_provider_message_id text,
  p_sent_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_conversation_id uuid;
  v_ig_account_id uuid;
  v_contact_id uuid;
  v_direction text;
  v_status text;
  v_mid text;
  v_body text;
  v_states text[];
  v_watermark timestamptz;
  v_final text;
begin
  if p_provider_message_id is null or btrim(p_provider_message_id) = '' or p_sent_at is null then
    raise exception 'O id da mensagem no Instagram e o horário de envio são obrigatórios.' using errcode = '22023';
  end if;

  select m.workspace_id, m.conversation_id into v_workspace_id, v_conversation_id
  from manywolf.messages m
  where m.id = p_message_id;
  if not found then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;

  select c.ig_account_id, c.contact_id into v_ig_account_id, v_contact_id
  from manywolf.conversations c
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;
  if v_ig_account_id is null then
    raise exception 'A mensagem não é de uma conversa do Instagram.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('message:instagram:' || p_provider_message_id, 0));

  select m.direction, m.status, m.provider_message_id, m.body into v_direction, v_status, v_mid, v_body
  from manywolf.messages m
  where m.id = p_message_id and m.workspace_id = v_workspace_id
  for update;

  -- repetir a mesma chamada devolve o status atual
  if v_mid = p_provider_message_id then
    return v_status;
  end if;
  if v_direction <> 'outbound' or v_status <> 'sending' or v_mid is not null then
    raise exception 'A mensagem não está aguardando envio.' using errcode = '22023';
  end if;

  with consumidos as (
    delete from manywolf.pending_message_states p
    where p.workspace_id = v_workspace_id and p.provider = 'instagram' and p.provider_message_id = p_provider_message_id
    returning p.state
  )
  select array_agg(state) into v_states from consumidos;

  select c.last_read_watermark into v_watermark
  from manywolf.conversations c
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

  v_final := case
    when 'deleted' = any (v_states) then 'deleted'
    when 'read' = any (v_states) or p_sent_at <= v_watermark then 'read'
    else 'sent'
  end;

  update manywolf.messages m
  set status = v_final, provider = 'instagram', provider_message_id = p_provider_message_id, sent_at = p_sent_at
  where m.id = p_message_id and m.workspace_id = v_workspace_id;

  -- preview só muda se a mensagem não for mais antiga que a última
  update manywolf.conversations c
  set last_message_at = greatest(c.last_message_at, p_sent_at),
      last_message_preview = case when c.last_message_at is null or p_sent_at >= c.last_message_at
                                  then left(v_body, 120) else c.last_message_preview end
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

  return v_final;
end
$$;

-- e) mesma assinatura do B2.5a: already_done de evento processed devolve o mesmo contexto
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

revoke execute on function manywolf.claim_outbound_send(uuid) from public, anon, authenticated;
revoke execute on function manywolf.release_outbound_send(uuid) from public, anon, authenticated;
grant execute on function manywolf.claim_outbound_send(uuid) to service_role;
grant execute on function manywolf.release_outbound_send(uuid) to service_role;

commit;
