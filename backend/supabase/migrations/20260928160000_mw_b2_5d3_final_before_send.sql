begin;

-- mesma assinatura do B2.5d2: kind final com before_send = true (terminal antes do HTTP) exige a
-- mensagem em pending e a leva direto a failed nesta transação, sem claim antes; sem before_send
-- continua exigindo sending. Qualquer outro estado: applied false. Mesmos locks e mesma ordem.
create or replace function manywolf.apply_send_outcome(p_message_id uuid, p_run_id uuid, p_expected_node_id text,
  p_outcome jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text := p_outcome->>'kind';
  v_before_send boolean := p_outcome->>'kind' = 'final' and coalesce((p_outcome->>'before_send')::boolean, false);
  v_workspace_id uuid;
  v_contact_id uuid;
  v_current text;
  v_status text;
  v_ig_account_id uuid;
  v_message_status text;
  v_expected_status text;
  v_slot timestamptz := (p_outcome->>'slot_window_start')::timestamptz;
  v_run_at timestamptz;
begin
  if v_kind is null or v_kind not in ('sent', 'retry', 'final') then
    raise exception 'Resultado de envio inválido.' using errcode = '22023';
  end if;
  if v_kind = 'final' and (p_outcome->>'run_status' is null
     or p_outcome->>'run_status' not in ('failed', 'ended_window_closed', 'expired')) then
    raise exception 'Status final do run inválido.' using errcode = '22023';
  end if;
  if v_kind = 'sent' and (p_outcome->>'run_status' is null
     or p_outcome->>'run_status' not in ('running', 'waiting_input', 'completed')) then
    raise exception 'Status do run depois do envio inválido.' using errcode = '22023';
  end if;
  if v_kind = 'final' and p_outcome->>'notify_kind' is not null
     and manywolf.notification_text(p_outcome->>'notify_kind') is null then
    raise exception 'Tipo de aviso inválido.' using errcode = '22023';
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

  select t.ig_account_id into v_ig_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  select m.status into v_message_status
  from manywolf.messages m
  where m.id = p_message_id and m.run_id = p_run_id and m.workspace_id = v_workspace_id;
  if not found then
    raise exception 'Mensagem não encontrada nesta execução.' using errcode = 'P0002';
  end if;

  -- antes do HTTP a mensagem ainda está pending; depois, em sending (claim feito)
  v_expected_status := case when v_before_send then 'pending' else 'sending' end;
  if v_status <> 'running' or v_current is distinct from p_expected_node_id
     or v_message_status <> v_expected_status then
    return jsonb_build_object('applied', false, 'job_action', 'done');
  end if;

  -- 2º lock: conversa (conta + contato), o mesmo do ingest e do mark_message_sent
  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));

  if v_kind = 'sent' then
    -- 3º lock (mid) dentro do mark_message_sent
    perform manywolf.mark_message_sent(p_message_id, p_outcome->>'mid', now());
    if coalesce((p_outcome->>'via_private_reply')::boolean, false) then
      perform manywolf.mark_private_reply_sent(p_run_id);
    end if;
    perform manywolf.advance_run(p_run_id, p_expected_node_id, p_outcome->>'step_status',
      p_outcome->>'next_node_id', p_outcome->>'run_status', (p_outcome->>'next_run_at')::timestamptz,
      (p_outcome->>'waiting_until')::timestamptz, null);
    return jsonb_build_object('applied', true, 'job_action', 'done');
  end if;

  -- retry e final: o envio não saiu, a vaga volta
  if v_slot is not null then
    perform manywolf.release_private_reply_slot(v_ig_account_id, v_slot);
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
  perform manywolf.advance_run(p_run_id, p_expected_node_id, 'failed', p_expected_node_id,
    p_outcome->>'run_status', null, null, p_outcome->>'last_error');
  return jsonb_build_object('applied', true, 'job_action', 'done');
end
$$;

commit;
