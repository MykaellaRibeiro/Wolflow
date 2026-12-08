begin;

-- Correção da B3.4 (B3.4b) sobre 20260930160000_mw_b3_4_automation_pause.sql, mesma assinatura e retorno:
-- end_paused_run relê automation_paused depois de travar a conversa; retomada entre o get_run_context do motor e o
-- lock devolve {"ended": false, "reason": "not_paused"} sem mudar run, mensagem nem passo (o motor reagenda o job).

-- guarda: a end_paused_run do banco tem de ser a da B3.4 (20260930160000:95-154). Corpo comparado pelo md5 do prosrc
-- com CRLF convertido em LF e recusado se sobrar \r (guardado literalmente); assinatura e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'end_paused_run') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'end_paused_run'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_run_id uuid, p_expected_node_id text, p_job_id bigint, p_claim_token uuid'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '8eac8ef7c55cd09e730a4df58e28bf7f') then
    raise exception 'A end_paused_run do banco não é a da B3.4 (20260930160000); nada foi aplicado.';
  end if;
end
$$;

-- a) B3.4 + releitura da pausa: depois do lock da conversa, a pausa é lida de novo, com a linha da conversa em
-- for share (a retomada, set_automation_paused, espera este encerramento); sem pausa, ended false e nada muda
create or replace function manywolf.end_paused_run(p_run_id uuid, p_expected_node_id text, p_job_id bigint,
  p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason constant text := 'Automação pausada na conversa; o fluxo foi encerrado.';
  v_not_sent constant text := 'Não enviada: a automação foi pausada nesta conversa.';
  v_workspace_id uuid;
  v_contact_id uuid;
  v_current text;
  v_status text;
  v_ig_account_id uuid;
  v_message_id uuid;
  v_paused boolean;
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
  if v_status not in ('running', 'waiting_input', 'waiting_delay') or v_current is distinct from p_expected_node_id then
    return jsonb_build_object('applied', false, 'run_status', v_status, 'next_node_id', v_current);
  end if;

  select t.ig_account_id into v_ig_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  -- 2º lock: conversa (conta + contato), o mesmo do ingest e do apply_send_outcome
  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));

  -- retomada entre a leitura do motor e este lock: não encerra. Sem conversa, sem pausa
  select c.automation_paused into v_paused
  from manywolf.conversations c
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_ig_account_id and c.contact_id = v_contact_id
  for share;
  if v_paused is not true then
    return jsonb_build_object('ended', false, 'reason', 'not_paused');
  end if;

  -- pending não tem mid: sem 3º lock
  select m.id into v_message_id
  from manywolf.messages m
  where m.run_id = p_run_id and m.node_id = p_expected_node_id and m.workspace_id = v_workspace_id
    and m.status = 'pending' and m.provider_message_id is null
  for update;
  if found then
    perform manywolf.mark_message_failed(v_message_id, 'automation_paused', v_not_sent);
  end if;

  update manywolf.public_replies p
  set status = 'failed', error_code = 'automation_paused', error_message = v_not_sent
  where p.run_id = p_run_id and p.node_id = p_expected_node_id and p.workspace_id = v_workspace_id
    and p.status = 'pending' and p.provider_reply_id is null;

  perform manywolf.advance_run(p_run_id, p_expected_node_id, 'skipped', p_expected_node_id, 'completed', null, null,
    v_reason, p_job_id, p_claim_token);
  return jsonb_build_object('applied', true, 'run_status', 'completed', 'next_node_id', p_expected_node_id);
end
$$;

-- mesma assinatura: o create or replace mantém as permissões da B3.4 (só service_role)

commit;
