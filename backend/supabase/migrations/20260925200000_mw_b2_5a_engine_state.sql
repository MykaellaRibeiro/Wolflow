begin;

-- a) mensagem do engine: uma por (run, nó); run apagado só desvincula
alter table manywolf.messages add column node_id text;
create unique index messages_run_node_key on manywolf.messages (run_id, node_id) where run_id is not null;
alter table manywolf.messages add constraint messages_run_fkey
  foreign key (run_id, workspace_id)
  references manywolf.flow_runs (id, workspace_id) on delete set null (run_id);

-- b) depois da private reply, nenhum envio até haver inbound novo
alter table manywolf.flow_runs add column private_reply_sent_at timestamptz;

-- c) mesma assinatura do B1.9c: substitui sem overload; grava o mesmo, devolve também o contexto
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

-- d) cria o run do gatilho para o contato; reprocessar o mesmo source_ref devolve o mesmo run
create function manywolf.start_flow_run(p_trigger_id uuid, p_contact_id uuid, p_source_ref text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_flow_id uuid;
  v_version_id uuid;
  v_ig_account_id uuid;
  v_active boolean;
  v_flow_status text;
  v_archived_at timestamptz;
  v_graph jsonb;
  v_node_id text;
  v_run_id uuid;
  v_paused boolean;
begin
  if p_source_ref is null or btrim(p_source_ref) = '' then
    raise exception 'A origem do disparo é obrigatória.' using errcode = '22023';
  end if;

  select t.workspace_id into v_workspace_id
  from manywolf.flow_triggers t
  where t.id = p_trigger_id;
  if not found then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'trigger_inactive');
  end if;

  if not exists (
    select 1 from manywolf.contacts ct where ct.id = p_contact_id and ct.workspace_id = v_workspace_id
  ) then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;

  -- um contato por vez: as regras abaixo leem e gravam sob o mesmo lock
  perform pg_advisory_xact_lock(hashtextextended('flow_run:' || v_workspace_id::text || ':' || p_contact_id::text, 0));

  -- reprocessar o mesmo disparo devolve o run existente
  select r.id into v_run_id
  from manywolf.flow_runs r
  where r.trigger_id = p_trigger_id and r.source_ref = p_source_ref and r.workspace_id = v_workspace_id;
  if found then
    return jsonb_build_object('run_id', v_run_id, 'created', false, 'reason', null);
  end if;

  select t.flow_id, t.flow_version_id, t.ig_account_id, t.active
    into v_flow_id, v_version_id, v_ig_account_id, v_active
  from manywolf.flow_triggers t
  where t.id = p_trigger_id and t.workspace_id = v_workspace_id;
  if not v_active then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'trigger_inactive');
  end if;

  -- for share: pausar ou arquivar espera este disparo terminar
  select f.status, f.archived_at into v_flow_status, v_archived_at
  from manywolf.flows f
  where f.id = v_flow_id and f.workspace_id = v_workspace_id
  for share;
  if v_flow_status is distinct from 'active' or v_archived_at is not null then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'flow_inactive');
  end if;

  select v.graph into v_graph
  from manywolf.flow_versions v
  where v.id = v_version_id and v.workspace_id = v_workspace_id;
  select n->>'id' into v_node_id
  from jsonb_array_elements(
    case when jsonb_typeof(v_graph->'nodes') = 'array' then v_graph->'nodes' else '[]'::jsonb end
  ) n
  where n->>'type' = 'trigger'
  limit 1;
  if v_node_id is null then
    raise exception 'A versão do fluxo não tem gatilho.' using errcode = '22023';
  end if;

  select c.automation_paused into v_paused
  from manywolf.conversations c
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_ig_account_id and c.contact_id = p_contact_id;

  if v_paused then
    -- fica registrado; o unique impede repetir o mesmo disparo
    insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
      current_node_id, finished_at)
    values (v_workspace_id, v_version_id, p_trigger_id, p_contact_id, p_source_ref, 'skipped_paused',
      v_node_id, now())
    on conflict (trigger_id, source_ref) do nothing
    returning id into v_run_id;
    if v_run_id is null then
      select r.id into v_run_id
      from manywolf.flow_runs r
      where r.trigger_id = p_trigger_id and r.source_ref = p_source_ref and r.workspace_id = v_workspace_id;
      return jsonb_build_object('run_id', v_run_id, 'created', false, 'reason', null);
    end if;
    return jsonb_build_object('run_id', v_run_id, 'created', true, 'reason', 'paused');
  end if;

  -- uma execução por contato por fluxo, em qualquer versão
  if exists (
    select 1
    from manywolf.flow_runs r
    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
    where r.workspace_id = v_workspace_id and r.contact_id = p_contact_id and v.flow_id = v_flow_id
      and r.status <> 'skipped_paused'
  ) then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'already_served');
  end if;

  -- um fluxo por vez
  if exists (
    select 1 from manywolf.flow_runs r
    where r.workspace_id = v_workspace_id and r.contact_id = p_contact_id
      and r.status in ('waiting_input', 'waiting_delay')
  ) then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'contact_busy');
  end if;

  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
    current_node_id)
  values (v_workspace_id, v_version_id, p_trigger_id, p_contact_id, p_source_ref, 'running', v_node_id)
  on conflict (trigger_id, source_ref) do nothing
  returning id into v_run_id;
  if v_run_id is null then
    select r.id into v_run_id
    from manywolf.flow_runs r
    where r.trigger_id = p_trigger_id and r.source_ref = p_source_ref and r.workspace_id = v_workspace_id;
    return jsonb_build_object('run_id', v_run_id, 'created', false, 'reason', null);
  end if;
  return jsonb_build_object('run_id', v_run_id, 'created', true, 'reason', null);
end
$$;

-- e) tudo que o executor precisa para rodar o nó atual
create function manywolf.get_run_context(p_run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_result jsonb;
begin
  select r.workspace_id into v_workspace_id
  from manywolf.flow_runs r
  where r.id = p_run_id;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;

  select jsonb_build_object(
    'workspace_id', r.workspace_id,
    'status', r.status,
    'current_node_id', r.current_node_id,
    'graph', v.graph,
    'source_ref', r.source_ref,
    'trigger_kind', t.kind,
    'ig_account_id', t.ig_account_id,
    'contact', jsonb_build_object(
      'id', ct.id, 'name', ct.name, 'first_name', ct.first_name, 'username', ct.username,
      'igsid', (select cc.external_id from manywolf.contact_channels cc
                where cc.workspace_id = r.workspace_id and cc.contact_id = ct.id and cc.channel = 'instagram'
                order by cc.created_at limit 1)),
    'conversation', (select jsonb_build_object('id', c.id, 'last_inbound_at', c.last_inbound_at)
                     from manywolf.conversations c
                     where c.workspace_id = r.workspace_id and c.ig_account_id = t.ig_account_id
                       and c.contact_id = r.contact_id),
    'private_reply_sent_at', r.private_reply_sent_at,
    'created_at', r.created_at)
  into v_result
  from manywolf.flow_runs r
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  join manywolf.contacts ct on ct.id = r.contact_id and ct.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  return v_result;
end
$$;

-- f) grava a mensagem do nó antes do envio; reprocessar devolve a mesma e nunca cria outra
create function manywolf.create_outbound_message(p_run_id uuid, p_node_id text, p_body text, p_attachments jsonb)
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

  select r.workspace_id, r.contact_id, r.status into v_workspace_id, v_contact_id, v_run_status
  from manywolf.flow_runs r
  where r.id = p_run_id;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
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

  -- run terminado não ganha mensagem nova
  if v_run_status <> 'running' then
    raise exception 'A execução não está em andamento.' using errcode = '22023';
  end if;

  insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status,
    provider, run_id, node_id)
  values (v_workspace_id, v_conversation_id, 'outbound', p_body, coalesce(p_attachments, '[]'::jsonb), 'sending',
    'instagram', p_run_id, p_node_id)
  on conflict (run_id, node_id) where run_id is not null do nothing
  returning id into v_message_id;

  if v_message_id is null then
    select m.id, m.status into v_message_id, v_status
    from manywolf.messages m
    where m.run_id = p_run_id and m.node_id = p_node_id and m.workspace_id = v_workspace_id;
    return jsonb_build_object('message_id', v_message_id, 'status', v_status, 'existed', true);
  end if;
  return jsonb_build_object('message_id', v_message_id, 'status', 'sending', 'existed', false);
end
$$;

-- g) compare-and-set do nó atual; false = outro executor já avançou ou o run terminou
create function manywolf.advance_run(p_run_id uuid, p_expected_node_id text, p_step_status text,
  p_next_node_id text, p_run_status text, p_next_run_at timestamptz, p_waiting_until timestamptz, p_error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_current text;
  v_status text;
begin
  select r.workspace_id into v_workspace_id
  from manywolf.flow_runs r
  where r.id = p_run_id;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;

  select r.current_node_id, r.status into v_current, v_status
  from manywolf.flow_runs r
  where r.id = p_run_id and r.workspace_id = v_workspace_id
  for update;

  if v_current is distinct from p_expected_node_id
     or v_status not in ('running', 'waiting_input', 'waiting_delay') then
    return false;
  end if;

  insert into manywolf.flow_run_steps (workspace_id, run_id, node_id, status, error_message)
  values (v_workspace_id, p_run_id, p_expected_node_id, p_step_status, p_error);

  update manywolf.flow_runs r
  set current_node_id = p_next_node_id,
      status = p_run_status,
      next_run_at = p_next_run_at,
      waiting_until = p_waiting_until,
      last_error = p_error,
      updated_at = now(),
      finished_at = case when p_run_status in ('completed', 'failed', 'ended_window_closed', 'skipped_paused', 'expired')
                         then now() end
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  return true;
end
$$;

-- h) marca a private reply no run e no comentário; repetir mantém o primeiro horário
create function manywolf.mark_private_reply_sent(p_run_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_source_ref text;
  v_ig_account_id uuid;
begin
  select r.workspace_id into v_workspace_id
  from manywolf.flow_runs r
  where r.id = p_run_id;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;

  update manywolf.flow_runs r
  set private_reply_sent_at = coalesce(r.private_reply_sent_at, now()), updated_at = now()
  where r.id = p_run_id and r.workspace_id = v_workspace_id
  returning r.source_ref into v_source_ref;

  select t.ig_account_id into v_ig_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  -- source_ref do run de comentário é o comment_id
  update manywolf.ig_comments ic
  set private_reply_sent_at = coalesce(ic.private_reply_sent_at, now())
  where ic.workspace_id = v_workspace_id and ic.ig_account_id = v_ig_account_id and ic.comment_id = v_source_ref;
end
$$;

revoke execute on function manywolf.start_flow_run(uuid, uuid, text) from public, anon, authenticated;
revoke execute on function manywolf.get_run_context(uuid) from public, anon, authenticated;
revoke execute on function manywolf.create_outbound_message(uuid, text, text, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.advance_run(uuid, text, text, text, text, timestamptz, timestamptz, text)
  from public, anon, authenticated;
revoke execute on function manywolf.mark_private_reply_sent(uuid) from public, anon, authenticated;
grant execute on function manywolf.start_flow_run(uuid, uuid, text) to service_role;
grant execute on function manywolf.get_run_context(uuid) to service_role;
grant execute on function manywolf.create_outbound_message(uuid, text, text, jsonb) to service_role;
grant execute on function manywolf.advance_run(uuid, text, text, text, text, timestamptz, timestamptz, text)
  to service_role;
grant execute on function manywolf.mark_private_reply_sent(uuid) to service_role;

commit;
