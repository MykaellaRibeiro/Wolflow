begin;

-- a) mesma assinatura do B2.5a: contact_busy passa a contar também run em running
create or replace function manywolf.start_flow_run(p_trigger_id uuid, p_contact_id uuid, p_source_ref text)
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
      and r.status in ('running', 'waiting_input', 'waiting_delay')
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

-- b) mesma assinatura do B2.5a: trava o run antes de ler o status; mesma ordem do advance_run
-- (run primeiro, depois a conversa)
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

-- c) mesma assinatura do B2.5a: trava o run antes do compare-and-set
create or replace function manywolf.advance_run(p_run_id uuid, p_expected_node_id text, p_step_status text,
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
  select r.workspace_id, r.current_node_id, r.status into v_workspace_id, v_current, v_status
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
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
commit;
