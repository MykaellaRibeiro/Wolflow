begin;

-- Retomada do fluxo (B2.7): evento do contato, prazo vencido e fim de delay viram job run_flow
-- { run_id, input }; input.node_id é o nó em que o run esperava (compare-and-set no engine).
-- As funções novas só leem o run e inserem job; quem altera o run é o advance_run, que trava o run primeiro.

-- a) mensagem ou postback do contato com run em waiting_input nesta conta vira job de retomada;
-- o mesmo evento não cria dois jobs (dedupe pelo mid)
create function manywolf.enqueue_flow_resume(p_webhook_event_id bigint)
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
  v_run_id uuid;
  v_node_id text;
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

  -- a mensagem gravada pelo ingest dá a direção e o contato da conversa nesta conta
  select m.direction, c.contact_id into v_direction, v_contact_id
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where m.workspace_id = v_workspace_id and m.provider = 'instagram' and m.provider_message_id = v_mid
    and c.ig_account_id = v_account_id;
  if not found then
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

  -- payload do postback ou da quick reply: o id da escolha que o ig-send mandou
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

-- b) vencimento: espera com prazo vencido vira job run_flow; o horário do vencimento entra na dedupe_key,
-- então rodar duas vezes não duplica. O mw-job-worker chama a cada invocação
create function manywolf.sweep_due_flow_runs()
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
    select v.id, v.workspace_id, v.current_node_id, v.input_type,
      'run_flow:' || v.id || ':' || v.input_type || ':'
        || to_char(v.due_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') as dedupe_key
    from vencidos v
  )
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select c.workspace_id, 'run_flow',
    jsonb_build_object('run_id', c.id, 'input', jsonb_build_object('type', c.input_type, 'node_id', c.current_node_id)),
    c.dedupe_key
  from chaves c
  where not exists (select 1 from manywolf.jobs j where j.dedupe_key = c.dedupe_key)
  on conflict (dedupe_key) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- c) mesma assinatura do B2.5c: inclui se o fluxo do run ainda está ligado (mesma regra do start_flow_run)
create or replace function manywolf.get_run_context(p_run_id uuid)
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
    'created_at', r.created_at,
    -- source_ref do run de comentário é o comment_id
    'commented_at', (select ic.commented_at from manywolf.ig_comments ic
                     where ic.workspace_id = r.workspace_id and ic.ig_account_id = t.ig_account_id
                       and ic.comment_id = r.source_ref),
    'sends_paused_until', (select a.sends_paused_until from manywolf.ig_accounts a
                           where a.id = t.ig_account_id and a.workspace_id = r.workspace_id),
    -- fluxo pausado ou arquivado: a retomada termina o run sem enviar
    'flow_active', (select f.status = 'active' and f.archived_at is null from manywolf.flows f
                    where f.id = v.flow_id and f.workspace_id = r.workspace_id))
  into v_result
  from manywolf.flow_runs r
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  join manywolf.contacts ct on ct.id = r.contact_id and ct.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  return v_result;
end
$$;

-- d) varredura dos prazos de waiting_input; a de waiting_delay já tem flow_runs_next_run_idx
create index flow_runs_waiting_until_idx on manywolf.flow_runs (waiting_until) where status = 'waiting_input';

-- e) runs já em waiting_input sem prazo (send_message com botões antes do B2.7): 24 h desde a última mudança
update manywolf.flow_runs r
set waiting_until = r.updated_at + interval '24 hours'
where r.status = 'waiting_input' and r.waiting_until is null;

revoke execute on function manywolf.enqueue_flow_resume(bigint) from public, anon, authenticated;
revoke execute on function manywolf.sweep_due_flow_runs() from public, anon, authenticated;
grant execute on function manywolf.enqueue_flow_resume(bigint) to service_role;
grant execute on function manywolf.sweep_due_flow_runs() to service_role;

commit;
