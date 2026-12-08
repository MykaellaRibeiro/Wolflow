begin;

-- Envio manual (B3.3): admin ou agent manda texto numa conversa do Instagram. A mensagem nasce pending sem run, com
-- sent_by e client_message_id, e sai pelo mw-job-worker (job send_manual_message) com as peças do envio do motor:
-- claim_outbound_send (mensagem sem run: sem lock de run nem dono), sendMessage, mark_message_sent (watermark e
-- preview), release_outbound_send e mark_message_failed. Nenhuma função daqui trava ou altera run: só conversa → mid.
-- Todo envio manual pausa a automação da conversa (nenhum fluxo novo começa); o run ativo segue (parar é B3.4).

-- a) idempotência do envio manual: um client_message_id por conversa
alter table manywolf.messages add column client_message_id uuid;
create unique index messages_conversation_client_message_key on manywolf.messages (conversation_id, client_message_id)
  where client_message_id is not null;

-- b) chamada do atendente. Texto com a regra do ig-send (textOk): de 1 a 1000 code points e ao menos um caractere
-- fora do \s do JS. Repetir o client_message_id na conversa devolve a mesma mensagem, sem job nem pausa novos
create function manywolf.send_manual_message(p_conversation_id uuid, p_body text, p_client_message_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_channel text;
  v_ig_account_id uuid;
  v_contact_id uuid;
  v_last_inbound_at timestamptz;
  v_message_id uuid;
  v_status text;
begin
  if p_body is null
     or p_body !~ '[^\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]' then
    raise exception 'Escreva a mensagem antes de enviar.' using errcode = '22023';
  end if;
  if char_length(p_body) > 1000 then
    raise exception 'A mensagem pode ter até 1000 caracteres.' using errcode = '22023';
  end if;
  if p_client_message_id is null then
    raise exception 'O identificador da mensagem é obrigatório.' using errcode = '22023';
  end if;

  select c.workspace_id, c.channel, c.ig_account_id, c.contact_id
    into v_workspace_id, v_channel, v_ig_account_id, v_contact_id
  from manywolf.conversations c
  where c.id = p_conversation_id;
  -- conversa de outro workspace ou de quem não é membro: a mesma resposta de conversa inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite enviar mensagens.' using errcode = '42501';
  end if;
  if v_channel <> 'instagram' or v_ig_account_id is null then
    raise exception 'Esta conversa não é do Instagram.' using errcode = '22023';
  end if;

  -- 1º lock: conversa (conta + contato), o mesmo do upsert_ig_conversation, do ingest e do mark_message_sent
  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));

  select m.id, m.status into v_message_id, v_status
  from manywolf.messages m
  where m.conversation_id = p_conversation_id and m.client_message_id = p_client_message_id
    and m.workspace_id = v_workspace_id;
  if found then
    return jsonb_build_object('message_id', v_message_id, 'status', v_status, 'existed', true);
  end if;

  -- janela de 24 h: a mesma conta da lista (conversations_list: window_open)
  select c.last_inbound_at into v_last_inbound_at
  from manywolf.conversations c
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id;
  if v_last_inbound_at is null or v_last_inbound_at <= now() - interval '24 hours' then
    raise exception 'A janela de 24 horas fechou. O contato precisa mandar mensagem antes.' using errcode = '22023';
  end if;

  update manywolf.conversations c
  set automation_paused = true
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id and not c.automation_paused;

  insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status, provider,
    sent_by, client_message_id)
  values (v_workspace_id, p_conversation_id, 'outbound', p_body, '[]'::jsonb, 'pending', 'instagram',
    auth.uid(), p_client_message_id)
  returning id into v_message_id;

  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_workspace_id, 'send_manual_message', jsonb_build_object('message_id', v_message_id),
    'manual_send:' || v_message_id);

  -- acorda o worker agora, com a mesma chamada do cron (20260924200440_mw_b1_8b_worker_cron.sql:4-9); o pg_net só
  -- envia depois do commit. Falha aqui não desfaz o envio: o cron pega o job no minuto seguinte
  begin
    perform net.http_post(
      url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'x-mw-cron-secret', (select s.decrypted_secret from vault.decrypted_secrets s where s.name = 'mw_cron_secret')),
      body := '{}'::jsonb,
      timeout_milliseconds := 55000);
  exception when others then
    null;
  end;

  return jsonb_build_object('message_id', v_message_id, 'status', 'pending', 'existed', false);
end
$$;

-- c) o que o worker precisa para enviar; null se a mensagem não existe
create function manywolf.get_manual_send_context(p_message_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'workspace_id', m.workspace_id,
    'status', m.status,
    'body', m.body,
    'manual', m.run_id is null and m.client_message_id is not null,
    'ig_account_id', c.ig_account_id,
    'igsid', (select cc.external_id from manywolf.contact_channels cc
              where cc.workspace_id = m.workspace_id and cc.contact_id = c.contact_id and cc.channel = 'instagram'
              order by cc.created_at limit 1),
    'last_inbound_at', c.last_inbound_at,
    'sends_paused_until', (select a.sends_paused_until from manywolf.ig_accounts a
                           where a.id = c.ig_account_id and a.workspace_id = m.workspace_id))
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where m.id = p_message_id
$$;

-- d) resultado do envio manual numa transação, como o apply_send_outcome sem run e sem vaga de private reply.
-- Só o job deste envio com o claim atual aplica (mesma regra do is_run_owner, B2.8b; vínculo como no B2.8c);
-- os outros recebem applied false
create function manywolf.apply_manual_send_outcome(p_message_id uuid, p_outcome jsonb, p_job_id bigint,
  p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text := p_outcome->>'kind';
  v_before_send boolean := p_outcome->>'kind' = 'final' and coalesce((p_outcome->>'before_send')::boolean, false);
  v_workspace_id uuid;
  v_conversation_id uuid;
  v_run_id uuid;
  v_client_message_id uuid;
  v_ig_account_id uuid;
  v_contact_id uuid;
  v_status text;
  v_expected_status text;
  v_run_at timestamptz;
begin
  if v_kind is null or v_kind not in ('sent', 'retry', 'final') then
    raise exception 'Resultado de envio inválido.' using errcode = '22023';
  end if;
  if v_kind = 'sent' and coalesce(btrim(p_outcome->>'mid'), '') = '' then
    raise exception 'O id da mensagem no Instagram é obrigatório.' using errcode = '22023';
  end if;
  if v_kind = 'final' and coalesce(btrim(p_outcome->>'last_error'), '') = '' then
    raise exception 'O motivo da falha é obrigatório.' using errcode = '22023';
  end if;
  if v_kind = 'final' and p_outcome->>'notify_kind' is not null
     and manywolf.notification_text(p_outcome->>'notify_kind') is null then
    raise exception 'Tipo de aviso inválido.' using errcode = '22023';
  end if;

  select m.workspace_id, m.conversation_id, m.run_id, m.client_message_id
    into v_workspace_id, v_conversation_id, v_run_id, v_client_message_id
  from manywolf.messages m
  where m.id = p_message_id;
  if not found then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;
  if v_run_id is not null or v_client_message_id is null then
    raise exception 'A mensagem não é de envio manual.' using errcode = '22023';
  end if;

  if not exists (
    select 1 from manywolf.jobs j
    where j.id = p_job_id and j.claim_token = p_claim_token and j.kind = 'send_manual_message'
      and j.workspace_id = v_workspace_id and j.payload->>'message_id' = p_message_id::text
  ) then
    return jsonb_build_object('applied', false, 'job_action', 'done');
  end if;

  select c.ig_account_id, c.contact_id into v_ig_account_id, v_contact_id
  from manywolf.conversations c
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

  -- 1º lock: conversa (conta + contato), o mesmo do ingest e do mark_message_sent; mensagem sem run
  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));

  select m.status into v_status
  from manywolf.messages m
  where m.id = p_message_id and m.workspace_id = v_workspace_id;

  -- antes do HTTP a mensagem ainda está pending; depois, em sending (claim feito)
  v_expected_status := case when v_before_send then 'pending' else 'sending' end;
  if v_status <> v_expected_status then
    return jsonb_build_object('applied', false, 'job_action', 'done');
  end if;

  if v_kind = 'sent' then
    -- 2º lock (mid) dentro do mark_message_sent
    perform manywolf.mark_message_sent(p_message_id, p_outcome->>'mid', now());
    return jsonb_build_object('applied', true, 'job_action', 'done');
  end if;

  if v_kind = 'retry' then
    perform manywolf.release_outbound_send(p_message_id);
    if p_outcome->>'pause_until' is not null then
      perform manywolf.pause_ig_account_sends(v_ig_account_id, (p_outcome->>'pause_until')::timestamptz);
      perform manywolf.notify_workspace(v_workspace_id, 'ig_account_paused',
        manywolf.notification_text('ig_account_paused'));
      -- pausa maior já gravada vale: o job volta no fim dela
      select a.sends_paused_until into v_run_at
      from manywolf.ig_accounts a
      where a.id = v_ig_account_id and a.workspace_id = v_workspace_id;
      return jsonb_build_object('applied', true, 'job_action', 'reschedule', 'run_at', v_run_at);
    end if;
    return jsonb_build_object('applied', true, 'job_action', 'retry');
  end if;

  -- final (mark_message_failed aceita pending e sending)
  perform manywolf.mark_message_failed(p_message_id, p_outcome->>'error_code', p_outcome->>'last_error');
  if coalesce((p_outcome->>'reconnect')::boolean, false) then
    perform manywolf.mark_ig_account_needs_reconnect(v_ig_account_id);
  end if;
  if coalesce((p_outcome->>'unreachable')::boolean, false) then
    perform manywolf.mark_contact_unreachable(v_contact_id);
  end if;
  if p_outcome->>'notify_kind' is not null then
    perform manywolf.notify_workspace(v_workspace_id, p_outcome->>'notify_kind',
      manywolf.notification_text(p_outcome->>'notify_kind'));
  end if;
  return jsonb_build_object('applied', true, 'job_action', 'done');
end
$$;

-- e) o atendente chama só send_manual_message; contexto e resultado são do worker
revoke execute on function manywolf.send_manual_message(uuid, text, uuid) from public, anon;
revoke execute on function manywolf.get_manual_send_context(uuid) from public, anon, authenticated;
revoke execute on function manywolf.apply_manual_send_outcome(uuid, jsonb, bigint, uuid) from public, anon, authenticated;
grant execute on function manywolf.send_manual_message(uuid, text, uuid) to authenticated;
grant execute on function manywolf.get_manual_send_context(uuid) to service_role;
grant execute on function manywolf.apply_manual_send_outcome(uuid, jsonb, bigint, uuid) to service_role;

commit;
