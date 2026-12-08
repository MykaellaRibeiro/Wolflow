begin;

-- B24: espera automática depois da resposta privada (dona, 05/11; decisões do tech lead de 05/11). Fluxo de comentário
-- com mensagens seguidas sem botão nem espera: a mensagem que a Meta ainda não deixa mandar (resposta privada enviada e
-- nada da pessoa depois) fica pendente e o run espera no nó (waiting_input, prazo de 7 dias da resposta privada); a
-- resposta da pessoa retoma o run nesse nó pela enqueue_flow_resume de sempre (antes dos gatilhos de DM, sem run novo)
-- e as mensagens saem em série; vencido o prazo, o run termina sem enviar. A decisão é do motor (mw-job-worker); aqui:
-- 1) get_run_context: waiting_reply (o run em waiting_input no nó com a mensagem outbound dele pendente), para o motor
--    separar a espera implícita da espera de botão (mensagem já enviada). O resto igual à B3.4.
-- 2) sweep_due_flow_runs: retomada de reforço da espera implícita quando já há mensagem da pessoa depois da resposta
--    privada (a do webhook pode não ter achado o run em espera); chave run_flow:<run>:text:<última mensagem>. O resto
--    igual à B2.7b.
-- 3) end_flow_off_wait (só service_role, nova): fluxo pausado ou arquivado durante a espera implícita: com o dono do
--    job, o run em waiting_input no nó e o fluxo relido desligado sob o lock da conversa, a mensagem pending do nó vira
--    failed com o motivo fixo e o run termina completed com o passo skipped, no mesmo passo; fluxo ativo de novo: ended
--    false e nada muda.
-- As 2 de antes com create or replace, as mesmas assinaturas, atributos e grants. Guarda: nada da B24; as 2 numa versão
-- cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and (p.proname = 'end_flow_off_wait'
               or (p.proname = 'get_run_context' and p.prosrc like '%B24%'))) then
    raise exception 'A B24 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('get_run_context', 'sweep_due_flow_runs')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef and (p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) in (
           ('get_run_context', '3a1290af1e4a114774467d40af5aa2b5'),
           ('sweep_due_flow_runs', 'b00ff1d23dd7ad7d8036c51924270125'))) <> 2 then
    raise exception 'get_run_context ou sweep_due_flow_runs diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) o contexto do run, com a espera implícita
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
    'conversation', (select jsonb_build_object('id', c.id, 'last_inbound_at', c.last_inbound_at,
                       'automation_paused', c.automation_paused)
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
                    where f.id = v.flow_id and f.workspace_id = r.workspace_id),
    -- B24: espera implícita depois da resposta privada: o run espera no nó com a mensagem dele ainda pendente
    'waiting_reply', r.status = 'waiting_input' and exists (
      select 1 from manywolf.messages m
      where m.run_id = r.id and m.workspace_id = r.workspace_id and m.node_id = r.current_node_id
        and m.direction = 'outbound' and m.status = 'pending'))
  into v_result
  from manywolf.flow_runs r
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  join manywolf.contacts ct on ct.id = r.contact_id and ct.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  return v_result;
end
$$;

-- c) a varredura dos prazos, com a retomada de reforço da espera implícita
create or replace function manywolf.sweep_due_flow_runs(p_limit int default 200)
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
    union all
    -- B24: espera implícita (mensagem do nó pendente depois da resposta privada) com mensagem da pessoa depois da
    -- resposta privada: retoma pela última mensagem dela, mesmo que a retomada do webhook não tenha achado o run
    -- (chegou antes de o run entrar na espera ou com o horário da Meta anterior a ela)
    select r.id, r.workspace_id, r.current_node_id, 'text', c.last_inbound_at
    from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    join manywolf.conversations c on c.workspace_id = r.workspace_id and c.ig_account_id = t.ig_account_id
      and c.contact_id = r.contact_id
    where r.status = 'waiting_input' and r.private_reply_sent_at is not null
      and c.last_inbound_at > r.private_reply_sent_at
      and exists (select 1 from manywolf.messages m
                  where m.run_id = r.id and m.workspace_id = r.workspace_id and m.node_id = r.current_node_id
                    and m.direction = 'outbound' and m.status = 'pending')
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

-- d) fluxo desligado durante a espera implícita: a mensagem que esperava não sai e o run termina, no mesmo passo
create function manywolf.end_flow_off_wait(p_run_id uuid, p_expected_node_id text, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason constant text := 'fluxo desligado antes da resposta';
  v_not_sent constant text := 'Não enviada: o fluxo foi pausado ou arquivado antes de a pessoa responder.';
  v_workspace_id uuid;
  v_contact_id uuid;
  v_current text;
  v_status text;
  v_ig_account_id uuid;
  v_active boolean;
  v_message_id uuid;
begin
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
  if v_status <> 'waiting_input' or v_current is distinct from p_expected_node_id then
    return jsonb_build_object('applied', false, 'run_status', v_status, 'next_node_id', v_current);
  end if;

  select t.ig_account_id, (f.status = 'active' and f.archived_at is null)
    into v_ig_account_id, v_active
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  join manywolf.flows f on f.id = v.flow_id and f.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  -- 2º lock: conversa (conta + contato), o mesmo do ingest, do apply_send_outcome e da end_paused_run
  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));

  -- fluxo reativado entre a leitura do motor e este lock: não encerra
  if v_active is true then
    return jsonb_build_object('ended', false, 'reason', 'flow_active');
  end if;

  -- pending não tem mid: sem 3º lock
  select m.id into v_message_id
  from manywolf.messages m
  where m.run_id = p_run_id and m.node_id = p_expected_node_id and m.workspace_id = v_workspace_id
    and m.direction = 'outbound' and m.status = 'pending' and m.provider_message_id is null
  for update;
  if found then
    perform manywolf.mark_message_failed(v_message_id, 'flow_off', v_not_sent);
  end if;

  perform manywolf.advance_run(p_run_id, p_expected_node_id, 'skipped', p_expected_node_id, 'completed', null, null,
    v_reason, p_job_id, p_claim_token);
  return jsonb_build_object('applied', true, 'run_status', 'completed', 'next_node_id', p_expected_node_id);
end
$$;

-- e) privilégios: a nova só service_role; as 2 de antes mantêm os grants (create or replace)
revoke execute on function manywolf.end_flow_off_wait(uuid, text, bigint, uuid) from public, anon, authenticated;
grant execute on function manywolf.end_flow_off_wait(uuid, text, bigint, uuid) to service_role;

commit;
