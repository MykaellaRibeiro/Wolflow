begin;

-- B27b: conta desconectada para de gravar e purge completo (ok do tech lead, 13/11; decisão da dona, 13/11: no purge, o
-- ig_user_id vira uma marca com hash).
-- 1) ingest_ig_event: evento de webhook de conta com status disconnected, ou de conta já apagada pelo purge (marca
--    'purged:' || md5 do id da conta) que não foi reconectada, é ignorado antes de qualquer gravação: nada de contato,
--    conversa, mensagem, comentário nem run (o job recebe ignored e não dispara nem retoma), e a linha do evento sai de
--    webhook_events. Vale também para o evento já processado que volta no retry do job. O resto igual à B3.23.
-- 2) ig_account_purge (rotina dos 30 dias): além do que a B27 apaga, os posts da conta (ig_media) e o perfil dela
--    (username, nome e foto); o ig_user_id vira 'purged:' || md5 do id (uma vez só) e webhook_subscribed false. Fica só
--    o id interno, o workspace e o status: os fluxos que apontam para a conta não quebram. Reconectar depois disso
--    cria uma conta nova (a save_ig_connection procura pelo id real), com outro id e o limite de 3 contado de novo.
-- As 2 com create or replace, as mesmas assinaturas, atributos e grants. Guarda: nada da B27b; as 2 numa versão cada,
-- com o md5 (LF) de hoje (a da B27 aplicada).

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'ig_account_purge')
               and p.prosrc like '%B27b%') then
    raise exception 'A B27b já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('ingest_ig_event', 'acbc75776b57d5665cbc93f3def09e3b'),
                             ('ig_account_purge', '9b5a41d728e9c5e78fdacfbcaea6fe46') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) a ingest ignora a conta desconectada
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
  v_account_status text;
begin
  select e.event_id, e.status, e.payload into v_event_id, v_status, v_payload
  from manywolf.webhook_events e
  where e.id = p_webhook_event_id and e.provider = 'instagram'
  for update;

  if not found then
    return jsonb_build_object('result', 'not_found', 'reason', null);
  end if;

  -- B27b: conta desconectada, ou já apagada pelo purge (ig_user_id = 'purged:' || md5 do id da conta) e não
  -- reconectada: nada é gravado e o evento bruto sai; o job conclui sem disparar nem retomar
  select a.status into v_account_status
  from manywolf.ig_accounts a
  where a.ig_user_id = v_payload->>'entry_id';
  if v_account_status = 'disconnected'
     or (v_account_status is null and exists (select 1 from manywolf.ig_accounts a
                                              where a.ig_user_id = 'purged:' || md5(v_payload->>'entry_id'))) then
    delete from manywolf.webhook_events e where e.id = p_webhook_event_id;
    return jsonb_build_object('result', 'ignored', 'reason', 'account_disconnected');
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

        -- B3.23: a mensagem do contato e a nossa (eco de humano) podem chegar fora de ordem: recalcula pela regra
        -- inteira, sob o lock da conversa já pego no upsert_ig_conversation; marca gravada não muda
        perform manywolf.refresh_lead_engaged(v_conversation_id, v_workspace_id);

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

-- c) o purge apaga os posts e o perfil da conta
create or replace function manywolf.ig_account_purge(p_ig_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_ig_user_id text;
  v_secret uuid;
  v_contact uuid;
  v_r jsonb;
  v_contacts jsonb := '{}'::jsonb;
  v_total jsonb := jsonb_build_object('webhook_events', 0, 'runs', 0, 'conversations', 0, 'messages', 0, 'comments', 0);
  v_k text;
  v_n int;
  v_media int;
begin
  select a.workspace_id, a.ig_user_id, a.vault_secret_id into v_ws, v_ig_user_id, v_secret
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if v_ws is null then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  for v_contact in
    select c.contact_id from manywolf.conversations c where c.workspace_id = v_ws and c.ig_account_id = p_ig_account_id
    union
    select ic.contact_id from manywolf.ig_comments ic
    where ic.workspace_id = v_ws and ic.ig_account_id = p_ig_account_id and ic.contact_id is not null
    union
    select r.contact_id from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    where r.workspace_id = v_ws and t.ig_account_id = p_ig_account_id
  loop
    v_r := manywolf.ig_erase_contact_data(v_ws, v_contact, array[p_ig_account_id]);
    v_contacts := jsonb_set(v_contacts, array[v_r ->> 'contact'],
      to_jsonb(coalesce((v_contacts ->> (v_r ->> 'contact'))::int, 0) + 1));
    foreach v_k in array array['webhook_events', 'runs', 'conversations', 'messages', 'comments'] loop
      v_total := jsonb_set(v_total, array[v_k], to_jsonb((v_total ->> v_k)::int + (v_r ->> v_k)::int));
    end loop;
  end loop;

  -- o que sobrou da conta: comentário sem contato e os eventos do webhook da conta (leituras, comentários próprios)
  with d as (delete from manywolf.ig_comments ic where ic.workspace_id = v_ws and ic.ig_account_id = p_ig_account_id
             returning 1)
  select count(*) into v_n from d;
  v_total := jsonb_set(v_total, '{comments}', to_jsonb((v_total ->> 'comments')::int + v_n));
  with d as (delete from manywolf.webhook_events e where e.provider = 'instagram' and e.payload ->> 'entry_id' = v_ig_user_id
             returning 1)
  select count(*) into v_n from d;
  v_total := jsonb_set(v_total, '{webhook_events}', to_jsonb((v_total ->> 'webhook_events')::int + v_n));

  if v_secret is not null then
    delete from vault.secrets s where s.id = v_secret;
  end if;

  -- B27b: os posts da conta e o perfil dela; fica só o id interno e o workspace (os fluxos que apontam para a conta não
  -- quebram). O ig_user_id vira 'purged:' || md5 do id: a ingest ainda reconhece a conta (e apaga o que chegar) e
  -- reconectar cria uma conta nova pela save_ig_connection. Já marcada, a marca não muda
  with d as (delete from manywolf.ig_media m where m.workspace_id = v_ws and m.ig_account_id = p_ig_account_id
             returning 1)
  select count(*) into v_media from d;
  update manywolf.ig_accounts a
  set ig_user_id = case when a.ig_user_id like 'purged:%' then a.ig_user_id else 'purged:' || md5(a.ig_user_id) end,
      username = null, name = null, profile_picture_url = null, vault_secret_id = null, token_expires_at = null,
      webhook_subscribed = false, updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_ws;

  return v_total || jsonb_build_object('contacts', v_contacts, 'token', v_secret is not null, 'posts', v_media);
end
$$;

commit;
