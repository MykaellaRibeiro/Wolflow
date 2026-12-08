begin;

-- Dono do run (B2.8b): o run tem um dono (job + claim_token). Toda função que o engine chama para alterar o run,
-- as mensagens ou as respostas públicas dele exige o token do dono; quem não é dono recebe false ou applied false,
-- nunca erro. Substitui a regra de tempo do APLICADAS.md ("um executor por run").
-- Sem token: release_outbound_send, mark_message_sent e mark_message_failed, que só rodam dentro do
-- apply_send_outcome depois de ele conferir o dono com o run travado.
-- Cada função abaixo tem o corpo da última migration dela, com a conferência do dono logo depois do lock do run.

-- a) dono do run; sem FK: job apagado conta como dono morto
alter table manywolf.flow_runs
  add column owner_job_id bigint,
  add column owner_claim_token uuid;

-- b) o job é o dono e ainda está com o claim gravado no run (finish_job, reschedule_job e a recuperação do
-- claim_jobs zeram o claim_token). Chamada com o run já travado.
create function manywolf.is_run_owner(p_run_id uuid, p_job_id bigint, p_claim_token uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from manywolf.flow_runs r
    join manywolf.jobs j on j.id = r.owner_job_id and j.claim_token = r.owner_claim_token
    where r.id = p_run_id and r.owner_job_id = p_job_id and r.owner_claim_token = p_claim_token
  );
$$;

-- c) o job pega o run antes da primeira alteração. O chamador precisa estar com o claim atual do job.
-- Com o run em running, outro dono vivo recusa. Dono nulo, o próprio job (claim novo depois de reschedule, retry
-- ou recuperação), dono morto ou run fora de running: grava o novo dono. Run fora de running não tem executor a
-- proteger; sem isso, um job que deixou o run esperando e não concluiu seguraria a retomada por até 10 minutos.
create function manywolf.acquire_run(p_run_id uuid, p_job_id bigint, p_claim_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_owner_job_id bigint;
  v_owner_claim_token uuid;
begin
  if not exists (select 1 from manywolf.jobs j where j.id = p_job_id and j.claim_token = p_claim_token) then
    return false;
  end if;

  -- 1º lock: run
  select r.workspace_id, r.status, r.owner_job_id, r.owner_claim_token
    into v_workspace_id, v_status, v_owner_job_id, v_owner_claim_token
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;

  if v_status = 'running' and v_owner_job_id is not null and v_owner_job_id <> p_job_id and exists (
    select 1 from manywolf.jobs j where j.id = v_owner_job_id and j.claim_token = v_owner_claim_token
  ) then
    return false;
  end if;

  update manywolf.flow_runs r
  set owner_job_id = p_job_id, owner_claim_token = p_claim_token
  where r.id = p_run_id and r.workspace_id = v_workspace_id;
  return true;
end
$$;

-- d) assinaturas novas com p_job_id e p_claim_token: drop antes, sem overload
drop function manywolf.advance_run(uuid, text, text, text, text, timestamptz, timestamptz, text);
drop function manywolf.create_outbound_message(uuid, text, text, jsonb);
drop function manywolf.mark_private_reply_sent(uuid);
drop function manywolf.claim_outbound_send(uuid);
drop function manywolf.apply_send_outcome(uuid, uuid, text, jsonb);
drop function manywolf.apply_flow_action(uuid, text, jsonb, text);
drop function manywolf.create_public_reply(uuid, text, text);
drop function manywolf.claim_public_reply(uuid);
drop function manywolf.apply_public_reply_outcome(uuid, uuid, text, jsonb);

-- e) advance_run (B2.5a2) + dono: quem não é dono recebe false, como o compare-and-set do nó
create function manywolf.advance_run(p_run_id uuid, p_expected_node_id text, p_step_status text,
  p_next_node_id text, p_run_status text, p_next_run_at timestamptz, p_waiting_until timestamptz, p_error text,
  p_job_id bigint, p_claim_token uuid)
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
  select r.workspace_id, r.current_node_id, r.status into v_workspace_id, v_current, v_status
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return false;
  end if;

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

-- f) create_outbound_message (B2.5b) + dono: quem não é dono recebe applied false, sem insert
create function manywolf.create_outbound_message(p_run_id uuid, p_node_id text, p_body text,
  p_attachments jsonb, p_job_id bigint, p_claim_token uuid)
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
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return jsonb_build_object('applied', false);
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

-- g) mark_private_reply_sent (B2.5d4) + dono: devolve boolean (era void); quem não é dono recebe false
create function manywolf.mark_private_reply_sent(p_run_id uuid, p_job_id bigint, p_claim_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_source_ref text;
  v_ig_account_id uuid;
begin
  -- 1º lock: run
  select r.workspace_id into v_workspace_id
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return false;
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
  return true;
end
$$;

-- h) claim_outbound_send (B2.5d4) + dono: quem não é dono do run da mensagem recebe false.
-- Mensagem sem run: sem lock de run nem dono, como antes.
create function manywolf.claim_outbound_send(p_message_id uuid, p_job_id bigint, p_claim_token uuid)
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

  update manywolf.messages m
  set status = 'sending'
  where m.id = p_message_id and m.workspace_id = v_workspace_id
    and m.direction = 'outbound' and m.status = 'pending' and m.provider_message_id is null;
  return found;
end
$$;

-- i) apply_send_outcome (B2.5d3) + dono: quem não é dono recebe applied false; o token segue para advance_run e
-- mark_private_reply_sent
create function manywolf.apply_send_outcome(p_message_id uuid, p_run_id uuid, p_expected_node_id text,
  p_outcome jsonb, p_job_id bigint, p_claim_token uuid)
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
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return jsonb_build_object('applied', false, 'job_action', 'done');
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
      perform manywolf.mark_private_reply_sent(p_run_id, p_job_id, p_claim_token);
    end if;
    perform manywolf.advance_run(p_run_id, p_expected_node_id, p_outcome->>'step_status',
      p_outcome->>'next_node_id', p_outcome->>'run_status', (p_outcome->>'next_run_at')::timestamptz,
      (p_outcome->>'waiting_until')::timestamptz, null, p_job_id, p_claim_token);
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
    p_outcome->>'run_status', null, null, p_outcome->>'last_error', p_job_id, p_claim_token);
  return jsonb_build_object('applied', true, 'job_action', 'done');
end
$$;

-- j) apply_flow_action (B2.8) + dono: quem não é dono recebe applied false; o token segue para advance_run
create function manywolf.apply_flow_action(p_run_id uuid, p_expected_node_id text, p_action jsonb,
  p_next_node_id text, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text := p_action->>'kind';
  v_workspace_id uuid;
  v_contact_id uuid;
  v_current text;
  v_status text;
  v_ig_account_id uuid;
  v_tag_id uuid;
  v_field_id uuid;
  v_field_type text;
  v_raw jsonb;
  v_text text;
  v_value jsonb;
  v_conversation_id uuid;
  v_next text := p_next_node_id;
  v_run_status text := case when p_next_node_id is null then 'completed' else 'running' end;
  v_error text;
begin
  if v_kind is null
     or v_kind not in ('add_tag', 'remove_tag', 'set_field', 'pause_automation', 'notify', 'handoff') then
    raise exception 'Ação inválida.' using errcode = '22023';
  end if;
  if v_kind = 'notify' and coalesce(btrim(p_action->>'message'), '') = '' then
    raise exception 'O texto do aviso é obrigatório.' using errcode = '22023';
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
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return jsonb_build_object('applied', false, 'run_status', v_status, 'next_node_id', v_current);
  end if;
  if v_status <> 'running' or v_current is distinct from p_expected_node_id then
    return jsonb_build_object('applied', false, 'run_status', v_status, 'next_node_id', v_current);
  end if;

  select t.ig_account_id into v_ig_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  case v_kind
    when 'add_tag', 'remove_tag' then
      select t.id into v_tag_id
      from manywolf.tags t
      where t.workspace_id = v_workspace_id and t.id::text = lower(btrim(p_action->>'tag_id'));
      if v_tag_id is null then
        v_error := 'A tag usada no fluxo não existe neste workspace.';
      elsif v_kind = 'add_tag' then
        insert into manywolf.contact_tags (workspace_id, contact_id, tag_id)
        values (v_workspace_id, v_contact_id, v_tag_id)
        on conflict (contact_id, tag_id) do nothing;
      else
        delete from manywolf.contact_tags ct
        where ct.workspace_id = v_workspace_id and ct.contact_id = v_contact_id and ct.tag_id = v_tag_id;
      end if;

    when 'set_field' then
      select f.id, f.field_type into v_field_id, v_field_type
      from manywolf.custom_fields f
      where f.workspace_id = v_workspace_id and f.key = p_action->>'field_key';
      if v_field_id is null then
        v_error := 'O campo usado no fluxo não existe neste workspace.';
      else
        -- valor pelo tipo do campo: número e booleano também aceitam texto; data só AAAA-MM-DD de data real
        v_raw := p_action->'value';
        v_text := case when jsonb_typeof(v_raw) = 'string' then btrim(v_raw #>> '{}') end;
        v_value := case
          when v_field_type = 'text' and jsonb_typeof(v_raw) = 'string' then v_raw
          when v_field_type = 'number' and jsonb_typeof(v_raw) = 'number' then v_raw
          when v_field_type = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$' then to_jsonb(v_text::numeric)
          when v_field_type = 'boolean' and jsonb_typeof(v_raw) = 'boolean' then v_raw
          when v_field_type = 'boolean' and lower(v_text) in ('true', 'false') then to_jsonb(lower(v_text)::boolean)
        end;
        if v_field_type = 'date' and v_text ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          begin
            if to_char(v_text::date, 'YYYY-MM-DD') = v_text then
              v_value := to_jsonb(v_text);
            end if;
          exception when datetime_field_overflow or invalid_datetime_format then
            v_value := null;
          end;
        end if;

        if v_value is null then
          v_error := 'O valor da ação não é válido para o campo "' || (p_action->>'field_key') || '".';
        else
          insert into manywolf.contact_field_values (workspace_id, contact_id, field_id, value)
          values (v_workspace_id, v_contact_id, v_field_id, v_value)
          on conflict (contact_id, field_id) do update set value = excluded.value, updated_at = now();
        end if;
      end if;

    when 'pause_automation', 'handoff' then
      -- 2º lock: conversa (conta + contato); nenhum fluxo novo começa nesta conversa (start_flow_run: paused)
      v_conversation_id := manywolf.upsert_ig_conversation(v_workspace_id, v_ig_account_id, v_contact_id);
      update manywolf.conversations c
      set automation_paused = true
      where c.id = v_conversation_id and c.workspace_id = v_workspace_id;
      if v_kind = 'handoff' then
        insert into manywolf.notifications (workspace_id, kind, body)
        values (v_workspace_id, 'flow_handoff', 'Um contato pediu atendimento humano.');
      end if;
      v_next := p_expected_node_id;
      v_run_status := 'completed';

    when 'notify' then
      -- texto escrito pelo operador no nó
      insert into manywolf.notifications (workspace_id, kind, body)
      values (v_workspace_id, 'flow_notify', left(btrim(p_action->>'message'), 500));
  end case;

  if v_error is not null then
    perform manywolf.advance_run(p_run_id, p_expected_node_id, 'failed', p_expected_node_id, 'failed',
      null, null, v_error, p_job_id, p_claim_token);
    return jsonb_build_object('applied', true, 'run_status', 'failed', 'next_node_id', p_expected_node_id);
  end if;
  perform manywolf.advance_run(p_run_id, p_expected_node_id, 'completed', v_next, v_run_status, null, null, null,
    p_job_id, p_claim_token);
  return jsonb_build_object('applied', true, 'run_status', v_run_status, 'next_node_id', v_next);
end
$$;

-- k) create_public_reply (B2.8) + dono: quem não é dono recebe applied false, sem insert
create function manywolf.create_public_reply(p_run_id uuid, p_node_id text, p_body text, p_job_id bigint,
  p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_run_status text;
  v_source_ref text;
  v_trigger_kind text;
  v_id uuid;
  v_status text;
  v_body text;
begin
  if p_node_id is null or btrim(p_node_id) = '' then
    raise exception 'O nó da resposta pública é obrigatório.' using errcode = '22023';
  end if;
  if p_body is null then
    raise exception 'O texto da resposta pública é obrigatório.' using errcode = '22023';
  end if;

  -- 1º lock: run
  select r.workspace_id, r.status, r.source_ref into v_workspace_id, v_run_status, v_source_ref
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return jsonb_build_object('applied', false);
  end if;
  if v_run_status <> 'running' then
    raise exception 'A execução não está em andamento.' using errcode = '22023';
  end if;

  select t.kind into v_trigger_kind
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;
  if v_trigger_kind is distinct from 'ig_comment' then
    raise exception 'Resposta pública só em execução de comentário.' using errcode = '22023';
  end if;

  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body)
  values (v_workspace_id, p_run_id, p_node_id, v_source_ref, p_body)
  on conflict (run_id, node_id) do nothing
  returning id into v_id;
  if v_id is not null then
    return jsonb_build_object('public_reply_id', v_id, 'status', 'pending', 'body', p_body, 'existed', false);
  end if;

  select p.id, p.status, p.body into v_id, v_status, v_body
  from manywolf.public_replies p
  where p.run_id = p_run_id and p.node_id = p_node_id and p.workspace_id = v_workspace_id;
  return jsonb_build_object('public_reply_id', v_id, 'status', v_status, 'body', v_body, 'existed', true);
end
$$;

-- l) claim_public_reply (B2.8) + dono: quem não é dono recebe false
create function manywolf.claim_public_reply(p_public_reply_id uuid, p_job_id bigint, p_claim_token uuid)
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
  select p.workspace_id, p.run_id into v_workspace_id, v_run_id
  from manywolf.public_replies p
  where p.id = p_public_reply_id;
  if not found then
    raise exception 'Resposta pública não encontrada.' using errcode = 'P0002';
  end if;

  -- 1º lock: run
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

  update manywolf.public_replies p
  set status = 'sending'
  where p.id = p_public_reply_id and p.workspace_id = v_workspace_id
    and p.status = 'pending' and p.provider_reply_id is null;
  return found;
end
$$;

-- m) apply_public_reply_outcome (B2.8) + dono: quem não é dono recebe applied false; o token segue para advance_run
create function manywolf.apply_public_reply_outcome(p_public_reply_id uuid, p_run_id uuid, p_expected_node_id text,
  p_outcome jsonb, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text := p_outcome->>'kind';
  v_before_send boolean := p_outcome->>'kind' = 'final' and coalesce((p_outcome->>'before_send')::boolean, false);
  v_workspace_id uuid;
  v_current text;
  v_status text;
  v_ig_account_id uuid;
  v_reply_status text;
  v_expected_status text;
  v_run_at timestamptz;
begin
  if v_kind is null or v_kind not in ('sent', 'retry', 'final') then
    raise exception 'Resultado de resposta pública inválido.' using errcode = '22023';
  end if;
  if v_kind in ('sent', 'final') and (p_outcome->>'run_status' is null
     or p_outcome->>'run_status' not in ('running', 'completed')) then
    raise exception 'Status do run depois da resposta pública inválido.' using errcode = '22023';
  end if;
  if v_kind = 'sent' and coalesce(btrim(p_outcome->>'reply_id'), '') = '' then
    raise exception 'O id da resposta pública é obrigatório.' using errcode = '22023';
  end if;
  if v_kind = 'retry' and p_outcome->>'pause_until' is null then
    raise exception 'O fim da pausa é obrigatório.' using errcode = '22023';
  end if;
  if v_kind = 'final' and coalesce(btrim(p_outcome->>'last_error'), '') = '' then
    raise exception 'O motivo da falha é obrigatório.' using errcode = '22023';
  end if;

  -- 1º lock: run
  select r.workspace_id, r.current_node_id, r.status into v_workspace_id, v_current, v_status
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token) then
    return jsonb_build_object('applied', false, 'job_action', 'done');
  end if;

  select t.ig_account_id into v_ig_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  select p.status into v_reply_status
  from manywolf.public_replies p
  where p.id = p_public_reply_id and p.run_id = p_run_id and p.workspace_id = v_workspace_id;
  if not found then
    raise exception 'Resposta pública não encontrada nesta execução.' using errcode = 'P0002';
  end if;

  -- antes do HTTP a resposta ainda está pending; depois, em sending (claim feito)
  v_expected_status := case when v_before_send then 'pending' else 'sending' end;
  if v_status <> 'running' or v_current is distinct from p_expected_node_id
     or v_reply_status <> v_expected_status then
    return jsonb_build_object('applied', false, 'job_action', 'done');
  end if;

  if v_kind = 'sent' then
    update manywolf.public_replies p
    set status = 'sent', provider_reply_id = btrim(p_outcome->>'reply_id'), sent_at = now()
    where p.id = p_public_reply_id and p.workspace_id = v_workspace_id;
    perform manywolf.advance_run(p_run_id, p_expected_node_id, 'completed', p_outcome->>'next_node_id',
      p_outcome->>'run_status', null, null, null, p_job_id, p_claim_token);
    return jsonb_build_object('applied', true, 'job_action', 'done');
  end if;

  if v_kind = 'retry' then
    update manywolf.public_replies p
    set status = 'pending'
    where p.id = p_public_reply_id and p.workspace_id = v_workspace_id;
    perform manywolf.pause_ig_account_sends(v_ig_account_id, (p_outcome->>'pause_until')::timestamptz);
    perform manywolf.notify_workspace(v_workspace_id, 'ig_account_paused',
      manywolf.notification_text('ig_account_paused'));
    -- pausa maior já gravada vale: o job volta no fim dela
    select a.sends_paused_until into v_run_at
    from manywolf.ig_accounts a
    where a.id = v_ig_account_id and a.workspace_id = v_workspace_id;
    return jsonb_build_object('applied', true, 'job_action', 'reschedule', 'run_at', v_run_at);
  end if;

  -- final: motivo gravado e o run segue
  update manywolf.public_replies p
  set status = 'failed', error_code = p_outcome->>'error_code', error_message = p_outcome->>'last_error'
  where p.id = p_public_reply_id and p.workspace_id = v_workspace_id;
  perform manywolf.advance_run(p_run_id, p_expected_node_id, 'failed', p_outcome->>'next_node_id',
    p_outcome->>'run_status', null, null, p_outcome->>'last_error', p_job_id, p_claim_token);
  return jsonb_build_object('applied', true, 'job_action', 'done');
end
$$;

-- n) mesmas permissões de antes: só service_role; is_run_owner só é chamada por dentro das funções acima
revoke execute on function manywolf.is_run_owner(uuid, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.acquire_run(uuid, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.advance_run(uuid, text, text, text, text, timestamptz, timestamptz, text, bigint, uuid)
  from public, anon, authenticated;
revoke execute on function manywolf.create_outbound_message(uuid, text, text, jsonb, bigint, uuid)
  from public, anon, authenticated;
revoke execute on function manywolf.mark_private_reply_sent(uuid, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.claim_outbound_send(uuid, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.apply_send_outcome(uuid, uuid, text, jsonb, bigint, uuid)
  from public, anon, authenticated;
revoke execute on function manywolf.apply_flow_action(uuid, text, jsonb, text, bigint, uuid)
  from public, anon, authenticated;
revoke execute on function manywolf.create_public_reply(uuid, text, text, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.claim_public_reply(uuid, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.apply_public_reply_outcome(uuid, uuid, text, jsonb, bigint, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.acquire_run(uuid, bigint, uuid) to service_role;
grant execute on function manywolf.advance_run(uuid, text, text, text, text, timestamptz, timestamptz, text, bigint, uuid)
  to service_role;
grant execute on function manywolf.create_outbound_message(uuid, text, text, jsonb, bigint, uuid) to service_role;
grant execute on function manywolf.mark_private_reply_sent(uuid, bigint, uuid) to service_role;
grant execute on function manywolf.claim_outbound_send(uuid, bigint, uuid) to service_role;
grant execute on function manywolf.apply_send_outcome(uuid, uuid, text, jsonb, bigint, uuid) to service_role;
grant execute on function manywolf.apply_flow_action(uuid, text, jsonb, text, bigint, uuid) to service_role;
grant execute on function manywolf.create_public_reply(uuid, text, text, bigint, uuid) to service_role;
grant execute on function manywolf.claim_public_reply(uuid, bigint, uuid) to service_role;
grant execute on function manywolf.apply_public_reply_outcome(uuid, uuid, text, jsonb, bigint, uuid) to service_role;

commit;
