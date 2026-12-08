begin;

-- Correções da revisão da B2.7 (B2.7b). As funções continuam só lendo o run e inserindo job;
-- quem altera o run é o advance_run, que trava o run primeiro.

-- a) mesma assinatura da B2.7: ignora a DM que iniciou um run do contato (source_ref) e a mensagem
-- enviada antes de o run entrar na espera atual (o "entered" mais recente do nó atual)
create or replace function manywolf.enqueue_flow_resume(p_webhook_event_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event_id text;
  v_status text;
  v_payload jsonb;
  v_kind text;
  v_event jsonb;
  v_account_id uuid;
  v_workspace_id uuid;
  v_mid text;
  v_direction text;
  v_contact_id uuid;
  v_sent_at timestamptz;
  v_run_id uuid;
  v_node_id text;
  v_entered_at timestamptz;
  v_choice text;
  v_job_id bigint;
begin
  select e.event_id, e.status, e.payload into v_event_id, v_status, v_payload
  from manywolf.webhook_events e
  where e.id = p_webhook_event_id and e.provider = 'instagram';
  v_kind := split_part(v_event_id, ':', 1);
  if v_status is distinct from 'processed' or v_kind not in ('message', 'postback') then
    return jsonb_build_object('run_id', null, 'enqueued', false);
  end if;

  -- workspace sempre o da conta conectada, nunca do payload
  select a.id, a.workspace_id into v_account_id, v_workspace_id
  from manywolf.ig_accounts a
  where a.ig_user_id = v_payload->>'entry_id';

  v_event := v_payload->'event';
  v_mid := coalesce(v_event->'message', v_event->'postback')->>'mid';

  -- a mensagem gravada pelo ingest dá a direção, o horário e o contato da conversa nesta conta
  select m.direction, m.sent_at, c.contact_id into v_direction, v_sent_at, v_contact_id
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.provider_message_id = v_mid
    and c.ig_account_id = v_account_id;
  if not found then
    return jsonb_build_object('run_id', null, 'enqueued', false);
  end if;

  -- a DM que iniciou um run do contato não responde a espera dele, mesmo reprocessada depois;
  -- run_id null: o handler reavalia o gatilho e o start_flow_run devolve o mesmo run
  if exists (
    select 1 from manywolf.flow_runs r
    where r.workspace_id = v_workspace_id and r.contact_id = v_contact_id and r.source_ref = v_mid
  ) then
    return jsonb_build_object('run_id', null, 'enqueued', false);
  end if;

  -- evento reprocessado: devolve o run que ele já retomou, sem job novo e sem abrir espaço para gatilho
  select r.id into v_run_id
  from manywolf.flow_runs r
  join manywolf.jobs j on j.dedupe_key = 'run_flow:' || r.id || ':resume:' || v_mid
  where r.workspace_id = v_workspace_id and r.contact_id = v_contact_id;
  if found then
    return jsonb_build_object('run_id', v_run_id, 'enqueued', false);
  end if;

  -- um fluxo por vez por contato (start_flow_run): no máximo um run esperando
  select r.id, r.current_node_id into v_run_id, v_node_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.workspace_id = v_workspace_id and r.contact_id = v_contact_id and t.ig_account_id = v_account_id
    and r.status = 'waiting_input';
  if not found then
    return jsonb_build_object('run_id', null, 'enqueued', false);
  end if;

  -- mensagem enviada antes de o run entrar na espera atual não responde a ela
  select max(s.created_at) into v_entered_at
  from manywolf.flow_run_steps s
  where s.run_id = v_run_id and s.workspace_id = v_workspace_id and s.node_id = v_node_id and s.status = 'entered';
  if v_sent_at < v_entered_at then
    return jsonb_build_object('run_id', null, 'enqueued', false);
  end if;

  -- payload do postback ou da quick reply: a marca do run que o engine mandou no botão
  v_choice := coalesce(v_event->'postback'->>'payload', v_event->'message'->'quick_reply'->>'payload');
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_workspace_id, 'run_flow',
    jsonb_build_object('run_id', v_run_id, 'input', jsonb_build_object(
      'type', case when v_kind = 'postback' then 'postback' when v_choice is not null then 'quick_reply' else 'text' end,
      'payload', v_choice,
      'is_echo', v_direction <> 'inbound',
      'node_id', v_node_id)),
    'run_flow:' || v_run_id || ':resume:' || v_mid)
  on conflict (dedupe_key) do nothing
  returning id into v_job_id;

  return jsonb_build_object('run_id', v_run_id, 'enqueued', v_job_id is not null);
end
$$;

-- b) varredura em lote: os vencidos mais antigos primeiro e só os que ainda não têm job, então cada
-- invocação avança sobre os seguintes; devolve quantos criou. Parâmetro novo: drop antes, sem overload
drop function manywolf.sweep_due_flow_runs();

create function manywolf.sweep_due_flow_runs(p_limit int default 200)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count int;
begin
  with vencidos as (
    select r.id, r.workspace_id, r.current_node_id, 'timeout' as input_type, r.waiting_until as due_at
    from manywolf.flow_runs r
    where r.status = 'waiting_input' and r.waiting_until <= now()
    union all
    select r.id, r.workspace_id, r.current_node_id, 'delay_done', r.next_run_at
    from manywolf.flow_runs r
    where r.status = 'waiting_delay' and r.next_run_at <= now()
  ), chaves as (
    select v.id, v.workspace_id, v.current_node_id, v.input_type, v.due_at,
      'run_flow:' || v.id || ':' || v.input_type || ':'
        || to_char(v.due_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as dedupe_key
    from vencidos v
  ), lote as (
    select c.id, c.workspace_id, c.current_node_id, c.input_type, c.dedupe_key
    from chaves c
    where not exists (select 1 from manywolf.jobs j where j.dedupe_key = c.dedupe_key)
    order by c.due_at, c.id
    limit p_limit
  )
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select l.workspace_id, 'run_flow',
    jsonb_build_object('run_id', l.id, 'input', jsonb_build_object('type', l.input_type, 'node_id', l.current_node_id)),
    l.dedupe_key
  from lote l
  on conflict (dedupe_key) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

revoke execute on function manywolf.sweep_due_flow_runs(int) from public, anon, authenticated;
grant execute on function manywolf.sweep_due_flow_runs(int) to service_role;

commit;
