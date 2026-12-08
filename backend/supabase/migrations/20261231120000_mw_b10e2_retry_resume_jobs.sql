begin;

-- B10e2 (Codex da B10e, a1286db): a send_job_retry_block recusava qualquer run em waiting_input ou waiting_delay,
-- inclusive o próprio job de retomada que morreu (delay_done, timeout ou resposta do contato). A chave única do job
-- morto impede a sweep_due_flow_runs de criar outro, e o run ficava preso para sempre. Agora o job de retomada volta com
-- "tentar de novo" quando o input é do nó atual e o tipo combina com o estado (a mesma conferência do engine, waitingFor);
-- sem input, nó diferente ou tipo que não combina seguem recusados com o texto de hoje. A list_failed_jobs mostra o
-- motivo "O fluxo parou antes de continuar. Você pode tentar de novo." nesse caso. O resto das 2 funções é o da B10e.

-- guarda: as 2 funções da B10e (md5 com LF), numa versão cada e com os atributos de hoje
do $$
declare
  v_row record;
  v_bad text[] := '{}';
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'list_failed_jobs'
               and p.prosrc like '%O fluxo parou antes de continuar%') then
    raise exception 'A B10e2 já foi aplicada (list_failed_jobs com o texto da retomada); nada foi aplicado.';
  end if;
  for v_row in
    select e.fn,
      (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = e.fn) as versions,
      (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = e.fn
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = e.md5 and p.prosecdef = e.secdef and p.provolatile = e.vol
         and p.proconfig = array['search_path=""']) as matching
    from (values
      ('send_job_retry_block', '566c0a9bed3edcd25769718585062f24', false, 's'),
      ('list_failed_jobs', '2e70cd660d81339521a27bb848c9613b', true, 's')
    ) as e(fn, md5, secdef, vol)
  loop
    if v_row.versions <> 1 or v_row.matching <> 1 then
      v_bad := v_bad || v_row.fn;
    end if;
  end loop;
  if cardinality(v_bad) > 0 then
    raise exception 'Funções fora da versão esperada (%); nada foi aplicado.', array_to_string(v_bad, ', ');
  end if;
end
$$;

-- B10e + job de retomada do nó atual; resto igual (create or replace mantém os grants: só o dono)
create or replace function manywolf.send_job_retry_block(p_job_id bigint)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  c_cautious constant text := 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.';
  c_window constant text := 'A janela de 24 h fechou. Aguarde o contato responder.';
  v_ws uuid;
  v_kind text;
  v_payload jsonb;
  v_status text;
  v_code text;
  v_conversation uuid;
  v_last timestamptz;
  v_run record;
  v_account_status text;
  v_commented timestamptz;
  v_input jsonb;
begin
  select j.workspace_id, j.kind, j.payload into v_ws, v_kind, v_payload from manywolf.jobs j where j.id = p_job_id;

  if v_kind = 'send_manual_message' then
    select m.status, m.error_code, m.conversation_id into v_status, v_code, v_conversation
    from manywolf.messages m
    where m.id::text = v_payload->>'message_id' and m.workspace_id = v_ws and m.direction = 'outbound'
      and m.run_id is null and m.client_message_id is not null;
    if not found then return c_cautious; end if;
    if v_status in ('sent', 'delivered', 'read') then return 'A mensagem já foi enviada.'; end if;
    if v_status = 'sending' or (v_status = 'failed' and v_code = 'unconfirmed') then return c_cautious; end if;
    if v_status = 'failed' then return 'A mensagem não foi enviada. Envie de novo pela conversa.'; end if;
    if v_status <> 'pending' then return c_cautious; end if;
    select c.last_inbound_at into v_last
    from manywolf.conversations c where c.id = v_conversation and c.workspace_id = v_ws;
    if v_last is null or v_last <= now() - interval '24 hours' then return c_window; end if;
    return null;
  end if;

  if v_kind = 'run_flow' then
    select r.id, r.status, r.current_node_id, r.contact_id, r.source_ref, r.private_reply_sent_at,
      t.kind as trigger_kind, t.ig_account_id, f.deleted_at
      into v_run
    from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
    join manywolf.flows f on f.id = v.flow_id and f.workspace_id = r.workspace_id
    where r.id::text = v_payload->>'run_id' and r.workspace_id = v_ws;
    if not found then return c_cautious; end if;
    if v_run.deleted_at is not null then return 'O fluxo foi apagado.'; end if;
    if v_run.status in ('completed', 'failed', 'ended_window_closed', 'skipped_paused', 'expired') then
      return 'Este fluxo já terminou para este contato.';
    end if;
    if v_run.status = 'interrupted' then return 'Este fluxo foi interrompido por um comentário novo do contato.'; end if;
    -- B10e2: run em espera: só o próprio job de retomada (input com o nó atual e o tipo do estado, a mesma conferência
    -- do engine); o engine relê o run, toma o ownership e avança 1 vez. A mensagem do nó em espera já saiu e a retomada
    -- não a reenvia; o próximo envio passa pelas regras do engine (janela e 7 dias)
    if v_run.status in ('waiting_input', 'waiting_delay') then
      v_input := v_payload->'input';
      if jsonb_typeof(v_input) is distinct from 'object'
         or v_input->>'node_id' is distinct from v_run.current_node_id
         or not (case when v_input->>'type' = 'delay_done' then v_run.status = 'waiting_delay'
                      when v_input->>'type' in ('timeout', 'text', 'postback', 'quick_reply')
                        then v_run.status = 'waiting_input'
                      else false end) then
        return 'Este fluxo está aguardando o contato e continua sozinho.';
      end if;
      select a.status into v_account_status
      from manywolf.ig_accounts a where a.id = v_run.ig_account_id and a.workspace_id = v_ws;
      if v_account_status is distinct from 'connected' then
        return 'A conta do Instagram precisa ser reconectada antes de tentar de novo.';
      end if;
      return null;
    end if;
    if v_run.status <> 'running' then return c_cautious; end if;

    -- mensagem do nó atual: ausente ou pending pode; o resto não
    select m.status, m.error_code into v_status, v_code
    from manywolf.messages m
    where m.run_id = v_run.id and m.workspace_id = v_ws and m.node_id = v_run.current_node_id
      and m.direction = 'outbound'
    order by m.created_at desc
    limit 1;
    if found then
      if v_status in ('sent', 'delivered', 'read') then return 'A mensagem já foi enviada.'; end if;
      if v_status = 'sending' or (v_status = 'failed' and v_code = 'unconfirmed') then return c_cautious; end if;
      if v_status = 'failed' then return 'A mensagem não foi enviada. Envie de novo pela conversa.'; end if;
      if v_status <> 'pending' then return c_cautious; end if;
    end if;

    select a.status into v_account_status
    from manywolf.ig_accounts a where a.id = v_run.ig_account_id and a.workspace_id = v_ws;
    if v_account_status is distinct from 'connected' then
      return 'A conta do Instagram precisa ser reconectada antes de tentar de novo.';
    end if;

    -- o canal do próximo envio, como o motor decide: private reply (comentário, ainda sem resposta) até 7 dias do
    -- comentário; o resto, DM dentro de 24 h da última mensagem do contato
    if v_run.trigger_kind = 'ig_comment' and v_run.private_reply_sent_at is null then
      select ic.commented_at into v_commented
      from manywolf.ig_comments ic
      where ic.workspace_id = v_ws and ic.ig_account_id = v_run.ig_account_id and ic.comment_id = v_run.source_ref;
      if v_commented is null or v_commented <= now() - interval '7 days' then
        return 'Passaram 7 dias desde o comentário.';
      end if;
    else
      select c.last_inbound_at into v_last
      from manywolf.conversations c
      where c.workspace_id = v_ws and c.ig_account_id = v_run.ig_account_id and c.contact_id = v_run.contact_id;
      if v_last is null or v_last <= now() - interval '24 hours' then return c_window; end if;
    end if;
    return null;
  end if;
  return null;
end
$$;

-- B10e + o motivo da retomada liberada; resto igual (create or replace mantém os grants)
create or replace function manywolf.list_failed_jobs(p_workspace_id uuid)
returns table (id bigint, kind text, status text, attempts int, failed_at timestamptz, reason text, can_retry boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Sem permissão para ver as tarefas deste workspace.' using errcode = '42501';
  end if;

  return query
  select j.id, j.kind, j.status, j.attempts, j.updated_at,
         case when j.kind in ('run_flow', 'send_manual_message')
              then coalesce(b.block, case when j.kind = 'run_flow' and jsonb_typeof(j.payload->'input') = 'object'
                                          then 'O fluxo parou antes de continuar. Você pode tentar de novo.'
                                          else 'A mensagem não foi enviada. Você pode tentar de novo.' end)
              else manywolf.job_failure_text(j.kind, j.last_error) end,
         case when j.kind in ('run_flow', 'send_manual_message') then b.block is null
              else (j.kind in ('ig_token_refresh', 'ig_media_sync') and exists (
                select 1 from manywolf.ig_accounts a
                where a.id::text = j.payload->>'ig_account_id' and a.workspace_id = j.workspace_id
                  and a.status = 'connected')) end
  from manywolf.jobs j
  cross join lateral (
    select case when j.kind in ('run_flow', 'send_manual_message') then manywolf.send_job_retry_block(j.id) end as block
  ) b
  where j.workspace_id = p_workspace_id and j.status in ('dead', 'failed')
  order by j.updated_at desc, j.id desc
  limit 100;
end
$$;

commit;
