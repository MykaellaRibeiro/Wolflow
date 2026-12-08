begin;

-- B24c/B27c: correções da auditoria de 14/11 (revisor no lugar do Codex).
-- 1) ALTO B27b (20270160120000:420): a marca do purge passa a 'purged:' || md5 do id || ':' || id interno (o mesmo @
--    reconectado e apagado de novo não esbarra no unique de ig_user_id); a ingest_ig_event reconhece a conta apagada
--    pelo prefixo 'purged:' || md5 do id; a ig_data_retention apaga uma conta por vez num bloco com exception (o erro
--    de uma vai para o log com o id interno e o código, e as outras seguem).
-- 2) ALTO B24b (20270158120000:116-120): messages.sending_at (nova) com a hora em que a claim_outbound_send leva a
--    mensagem de pending para sending; a confirm_send_by_reply só confirma por mensagem do contato com o sent_at da
--    Meta depois dessa hora (não a created_at: na espera implícita da B24 a mensagem é criada antes da resposta que
--    retoma o run, e essa resposta virava prova do envio); sem sending_at, nada muda. O sent_at da mensagem confirmada
--    e a resposta privada marcada passam a ser a hora do sending.
-- 3) MÉDIO B27 (20270160120000:373-379): a ig_account_purge, depois de travar a conta, sai sem mudar nada se a conta
--    não estiver disconnected ou tiver disconnected_at nulo ou de menos de 30 dias (reconexão durante o cron).
-- 4) MÉDIO B27 (20270159120000:135-142): índice de expressão webhook_events_ig_entry_idx em (payload ->> 'entry_id') dos
--    eventos do Instagram; a ig_account_purge apaga os eventos da conta uma vez, em lotes de 1000, antes dos contatos.
-- 5) BAIXOS: B27b: no purge dos dias seguintes (conta já marcada), o evento ainda sem processar com o id original sai
--    pelo md5 da marca (o 1º purge já apaga pelo id original); B16: a campaign_utm_set recusa a troca da UTM do
--    disparo ou da campanha do WhatsApp com envio em sending, sent ou unknown (22023).
-- create or replace com as mesmas assinaturas, atributos e grants. Guarda: nada da B24c/B27c; as 6 funções numa versão
-- cada, com o md5 (LF) de hoje (iguais no banco real e no PGlite em 14/11).

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'messages'
             and column_name = 'sending_at')
     or exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
                where n.nspname = 'manywolf' and c.relname = 'webhook_events_ig_entry_idx')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and (p.prosrc like '%B27c%' or p.prosrc like '%B24c%')) then
    raise exception 'A B24c/B27c já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('ingest_ig_event', 'c31b5eb89732085e514c22357c26f79e'),
                             ('ig_account_purge', '00693dff10f0ff1217cb2df29c580df6'),
                             ('ig_data_retention', 'b33773f7a59b7f26def1e38e18fb0ebf'),
                             ('claim_outbound_send', 'e7c014e37c04ce2718d2436df657a55c'),
                             ('confirm_send_by_reply', '909f227e499e217b496c4eb36ae615c0'),
                             ('campaign_utm_set', '5b83d50b443104286636b9416480f5f9') loop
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

-- b) hora do sending (sem grant ao authenticated: o front não lê)
alter table manywolf.messages add column sending_at timestamptz;

-- c) eventos do Instagram por conta
create index webhook_events_ig_entry_idx on manywolf.webhook_events ((payload ->> 'entry_id')) where provider = 'instagram';

-- d) B27c: a ingest reconhece a marca pelo prefixo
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

  -- B27b: conta desconectada, ou já apagada pelo purge e não reconectada: nada é gravado e o evento bruto sai; o job
  -- conclui sem disparar nem retomar. B27c: a marca do purge é 'purged:' || md5 do id || ':' || id interno (a mesma
  -- conta pode ser apagada mais de uma vez); reconhecida pelo prefixo 'purged:' || md5 do id
  select a.status into v_account_status
  from manywolf.ig_accounts a
  where a.ig_user_id = v_payload->>'entry_id';
  if v_account_status = 'disconnected'
     or (v_account_status is null and exists (select 1 from manywolf.ig_accounts a
                                              where a.ig_user_id like 'purged:' || md5(v_payload->>'entry_id') || '%')) then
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

-- e) B27c: o purge confere a conta depois do lock, apaga os eventos por conta em lotes e marca com o id interno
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
  v_status text;
  v_disconnected_at timestamptz;
  v_contact uuid;
  v_r jsonb;
  v_contacts jsonb := '{}'::jsonb;
  v_total jsonb := jsonb_build_object('webhook_events', 0, 'runs', 0, 'conversations', 0, 'messages', 0, 'comments', 0);
  v_k text;
  v_n int;
  v_events int := 0;
  v_media int;
begin
  select a.workspace_id, a.ig_user_id, a.vault_secret_id, a.status, a.disconnected_at
    into v_ws, v_ig_user_id, v_secret, v_status, v_disconnected_at
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if v_ws is null then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  -- B27c: a conta conferida de novo depois do lock: reconectada (ou desconectada há menos de 30 dias) entre a escolha
  -- da rotina e este ponto, nada muda
  if v_status is distinct from 'disconnected' or v_disconnected_at is null
     or v_disconnected_at > now() - interval '30 days' then
    return jsonb_build_object('skipped', true);
  end if;

  -- B27c: os eventos do webhook da conta saem primeiro, de uma vez por conta e em lotes de 1000 (índice
  -- webhook_events_ig_entry_idx); o delete por contato da ig_erase_contact_data não acha mais nada. Conta já marcada
  -- (purge dos dias seguintes): o evento que chegou com o id original e nunca foi processado (a ingest apaga os
  -- processados) sai pelo md5 do id da marca
  if v_ig_user_id not like 'purged:%' then
    loop
      with d as (delete from manywolf.webhook_events e
                 where e.id in (select e2.id from manywolf.webhook_events e2
                                where e2.provider = 'instagram' and e2.payload ->> 'entry_id' = v_ig_user_id
                                limit 1000)
                 returning 1)
      select count(*) into v_n from d;
      v_events := v_events + v_n;
      exit when v_n < 1000;
    end loop;
  else
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'instagram' and e.status in ('pending', 'processing', 'failed')
                 and md5(e.payload ->> 'entry_id') = split_part(v_ig_user_id, ':', 2)
               returning 1)
    select count(*) into v_events from d;
  end if;
  v_total := jsonb_set(v_total, '{webhook_events}', to_jsonb(v_events));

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

  -- o que sobrou da conta: comentário sem contato
  with d as (delete from manywolf.ig_comments ic where ic.workspace_id = v_ws and ic.ig_account_id = p_ig_account_id
             returning 1)
  select count(*) into v_n from d;
  v_total := jsonb_set(v_total, '{comments}', to_jsonb((v_total ->> 'comments')::int + v_n));

  if v_secret is not null then
    delete from vault.secrets s where s.id = v_secret;
  end if;

  -- B27b: os posts da conta e o perfil dela; fica só o id interno e o workspace (os fluxos que apontam para a conta não
  -- quebram). B27c: o ig_user_id vira 'purged:' || md5 do id || ':' || id interno (único mesmo se o mesmo @ for
  -- reconectado e apagado de novo): a ingest ainda reconhece a conta (e apaga o que chegar) e reconectar cria uma conta
  -- nova pela save_ig_connection. Já marcada, a marca não muda
  with d as (delete from manywolf.ig_media m where m.workspace_id = v_ws and m.ig_account_id = p_ig_account_id
             returning 1)
  select count(*) into v_media from d;
  update manywolf.ig_accounts a
  set ig_user_id = case when a.ig_user_id like 'purged:%' then a.ig_user_id
                        else 'purged:' || md5(a.ig_user_id) || ':' || a.id::text end,
      username = null, name = null, profile_picture_url = null, vault_secret_id = null, token_expires_at = null,
      webhook_subscribed = false, updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_ws;

  return v_total || jsonb_build_object('contacts', v_contacts, 'token', v_secret is not null, 'posts', v_media);
end
$$;

-- f) B27c: uma conta por vez na rotina
create or replace function manywolf.ig_data_retention()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_n int := 0;
  v_r jsonb;
begin
  for v_id in
    select a.id from manywolf.ig_accounts a
    where a.status = 'disconnected' and a.disconnected_at <= now() - interval '30 days'
    order by a.disconnected_at
  loop
    -- B27c: uma conta por vez; o erro de uma desfaz só ela, vai para o log (o id interno e o código) e a rotina segue.
    -- Conta pulada pelo purge (reconectada no meio) não conta
    begin
      v_r := manywolf.ig_account_purge(v_id);
      if not (v_r ? 'skipped') then
        v_n := v_n + 1;
      end if;
    exception when others then
      raise warning 'mw-ig-data-retention: conta % não apagada (%: %)', v_id, sqlstate, sqlerrm;
    end;
  end loop;
  return v_n;
end
$$;

-- g) B24c: a hora do sending
create or replace function manywolf.claim_outbound_send(p_message_id uuid, p_job_id bigint, p_claim_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_run_id uuid;
  v_run_status text;
begin
  select m.workspace_id, m.run_id into v_workspace_id, v_run_id
  from manywolf.messages m
  where m.id = p_message_id;
  if not found then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;

  -- 1º lock: run (espera um apply_send_outcome em andamento no mesmo run)
  if v_run_id is not null then
    select r.status into v_run_status
    from manywolf.flow_runs r
    where r.id = v_run_id and r.workspace_id = v_workspace_id
    for update;
    if not manywolf.is_run_owner(v_run_id, p_job_id, p_claim_token) then
      return false;
    end if;
    if v_run_status is distinct from 'running' then
      return false;
    end if;
  end if;

  -- B24c: a hora em que a mensagem passa de pending para sending (logo antes do HTTP); só resposta da pessoa com o
  -- horário da Meta depois dela confirma o envio sem mid (confirm_send_by_reply)
  update manywolf.messages m
  set status = 'sending', sending_at = clock_timestamp()
  where m.id = p_message_id and m.workspace_id = v_workspace_id
    and m.direction = 'outbound' and m.status = 'pending' and m.provider_message_id is null;
  return found;
end
$$;

-- h) B24c: só resposta com o horário da Meta depois do sending confirma
create or replace function manywolf.confirm_send_by_reply(p_message_id uuid, p_run_id uuid, p_node_id text, p_targets jsonb,
  p_on_reply jsonb, p_via_private_reply boolean, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_contact_id uuid;
  v_current text;
  v_status text;
  v_account_id uuid;
  v_direction text;
  v_message_status text;
  v_message_node text;
  v_sending_at timestamptz;
  v_conversation_id uuid;
  v_replies int;
  v_target text;
  v_decided text;
  v_step text;
  v_next text;
  v_run_status text;
  v_until timestamptz;
  v_source_ref text;
begin
  if p_message_id is null or p_node_id is null or jsonb_typeof(p_targets) is distinct from 'object'
     or jsonb_typeof(p_on_reply) is distinct from 'object'
     or coalesce(p_on_reply->>'step_status', '') not in ('entered', 'completed')
     or coalesce(p_on_reply->>'run_status', '') not in ('running', 'waiting_input', 'completed')
     or (p_on_reply->>'run_status' = 'waiting_input') <> (p_on_reply->>'waiting_until' is not null)
     or (p_on_reply->>'run_status' = 'running' and p_on_reply->>'next_node_id' is null)
     or exists (select 1 from jsonb_each(p_targets) e where jsonb_typeof(e.value) is distinct from 'string') then
    raise exception 'Confirmação de envio inválida.' using errcode = '22023';
  end if;

  -- 1º lock: run
  select r.workspace_id, r.contact_id, r.current_node_id, r.status
    into v_workspace_id, v_contact_id, v_current, v_status
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token)
     or v_status <> 'running' or v_current is distinct from p_node_id then
    return jsonb_build_object('confirmed', false);
  end if;

  select m.direction, m.status, m.node_id, m.sending_at, m.conversation_id
    into v_direction, v_message_status, v_message_node, v_sending_at, v_conversation_id
  from manywolf.messages m
  where m.id = p_message_id and m.run_id = p_run_id and m.workspace_id = v_workspace_id;
  if not found then
    raise exception 'Mensagem não encontrada nesta execução.' using errcode = 'P0002';
  end if;
  if v_direction <> 'outbound' or v_message_status <> 'sending' or v_message_node is distinct from p_node_id then
    return jsonb_build_object('confirmed', false);
  end if;

  select t.ig_account_id into v_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id;

  -- 2º lock: a conversa (conta + contato), a mesma chave da ingest; a resposta que a ingest está gravando entra antes
  -- desta leitura ou depois desta decisão
  perform pg_advisory_xact_lock(hashtextextended(v_account_id::text || ':' || v_contact_id::text, 0));

  -- mensagens do contato nesta conversa (conta + contato) com o horário da Meta depois do sending da nossa (B24c: não a
  -- criação; na espera implícita da B24 a mensagem é criada antes da resposta que retoma o run, e essa resposta não
  -- confirma o envio). Sem sending_at (mensagem em sending desde antes da 20270164120000), nenhuma passa: nada muda
  select count(*) into v_replies
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_account_id and c.contact_id = v_contact_id
    and m.direction = 'inbound' and m.sent_at > v_sending_at;
  if v_replies = 0 then
    return jsonb_build_object('confirmed', false);
  end if;

  -- o 1º toque numa escolha deste nó (marca "p" + 20 hex de p_targets), pelo horário da Meta
  select p_targets ->> coalesce(m.raw_payload -> 'postback' ->> 'payload',
                                m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
    into v_target
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_account_id and c.contact_id = v_contact_id
    and m.direction = 'inbound' and m.sent_at > v_sending_at
    and coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
        ~ '^p[0-9a-f]{20}$'
    and p_targets ? coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
  order by m.sent_at nulls last, m.created_at, m.id
  limit 1;

  if v_target is not null then
    v_decided := 'click';
    v_step := 'completed';
    v_next := v_target;
    v_run_status := 'running';
    v_until := null;
  else
    v_decided := 'reply';
    v_step := p_on_reply->>'step_status';
    v_next := p_on_reply->>'next_node_id';
    v_run_status := p_on_reply->>'run_status';
    v_until := (p_on_reply->>'waiting_until')::timestamptz;
  end if;

  update manywolf.messages m
  set status = 'sent', sent_at = coalesce(m.sent_at, v_sending_at)
  where m.id = p_message_id and m.workspace_id = v_workspace_id;

  -- como a mark_private_reply_sent, com a hora do sending (B24c; antes da resposta); source_ref do run de comentário é
  -- o comment_id
  if coalesce(p_via_private_reply, false) then
    update manywolf.flow_runs r
    set private_reply_sent_at = coalesce(r.private_reply_sent_at, v_sending_at), updated_at = now()
    where r.id = p_run_id and r.workspace_id = v_workspace_id
    returning r.source_ref into v_source_ref;
    update manywolf.ig_comments ic
    set private_reply_sent_at = coalesce(ic.private_reply_sent_at, v_sending_at)
    where ic.workspace_id = v_workspace_id and ic.ig_account_id = v_account_id and ic.comment_id = v_source_ref;
  end if;
  perform manywolf.advance_run(p_run_id, p_node_id, v_step, v_next, v_run_status, null, v_until, null, p_job_id,
    p_claim_token);

  return jsonb_build_object('confirmed', true, 'decided', v_decided, 'run_status', v_run_status, 'next_node_id', v_next);
end
$$;

-- i) B16c: UTM do WhatsApp congelada no 1º envio
create or replace function manywolf.campaign_utm_set(p_kind text, p_id uuid, p_utm jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_status text;
  v_name text;
  v_problem text;
  v_utm jsonb;
  v_broadcasts uuid[];
begin
  if p_kind = 'wa_campaign' then
    select c.workspace_id, c.name into v_ws, v_name from manywolf.wa_group_campaigns c where c.id = p_id for update;
  elsif p_kind = 'wa_broadcast' then
    select b.workspace_id into v_ws from manywolf.wa_group_broadcasts b where b.id = p_id for update;
  elsif p_kind = 'email_campaign' then
    select c.workspace_id, c.status, c.name into v_ws, v_status, v_name from manywolf.email_campaigns c
    where c.id = p_id for update;
  end if;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem mudar a UTM da campanha.' using errcode = '42501';
  end if;
  if p_kind = 'email_campaign' and v_status <> 'draft' then
    raise exception 'A UTM desta campanha ficou congelada no agendamento.' using errcode = '22023';
  end if;
  -- B16c: no WhatsApp a UTM congela no 1º envio (o link gravado com ela); com envio em sending, sent ou unknown no
  -- disparo, ou em qualquer disparo das etapas da campanha, a troca é recusada
  if p_kind = 'wa_broadcast' then
    v_broadcasts := array[p_id];
  elsif p_kind = 'wa_campaign' then
    v_broadcasts := array(select st.broadcast_id from manywolf.wa_group_campaign_steps st
                          where st.campaign_id = p_id and st.workspace_id = v_ws and st.broadcast_id is not null);
  end if;
  if exists (select 1 from manywolf.wa_group_broadcast_sends s
             where s.workspace_id = v_ws and s.broadcast_id = any (v_broadcasts)
               and s.status in ('sending', 'sent', 'unknown')) then
    raise exception 'A UTM ficou congelada no primeiro envio.' using errcode = '22023';
  end if;
  v_problem := manywolf.utm_problem(p_utm, array['enabled', 'source', 'medium', 'campaign', 'content']);
  if v_problem = 'chaves' then
    raise exception 'Configuração de UTM inválida.' using errcode = '22023';
  end if;
  if v_problem = 'valor' then
    raise exception 'Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.' using errcode = '22023';
  end if;

  if p_kind = 'wa_campaign' then
    update manywolf.wa_group_campaigns c set utm = p_utm, updated_at = now() where c.id = p_id;
    v_utm := manywolf.utm_with_id(manywolf.utm_resolve(v_ws, 'whatsapp', p_utm, manywolf.utm_slug(v_name)), 'w', p_id);
  elsif p_kind = 'wa_broadcast' then
    update manywolf.wa_group_broadcasts b set utm = p_utm, updated_at = now() where b.id = p_id;
    v_utm := manywolf.utm_wa_for_broadcast(p_id);
  else
    update manywolf.email_campaigns c set utm = p_utm, updated_by = auth.uid(), updated_at = now() where c.id = p_id;
    v_utm := manywolf.utm_with_id(manywolf.utm_resolve(v_ws, 'email', p_utm, manywolf.utm_slug(v_name)), 'e', p_id);
  end if;
  return jsonb_build_object('override', p_utm, 'utm', v_utm);
end
$$;

commit;
