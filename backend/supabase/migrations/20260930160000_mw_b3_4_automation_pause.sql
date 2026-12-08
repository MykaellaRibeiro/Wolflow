begin;

-- Pausa da automação (B3.4): admin ou agent pausa e retoma a automação de uma conversa e marca como lida; o motor, no
-- passo seguinte de um run cuja conversa está pausada, encerra o run sem enviar (end_paused_run, com o claim do job).
-- Retomar só libera fluxos novos: nada aqui reabre run terminado. Ordem de locks de sempre: run → conversa → mid.
-- a) get_run_context, mesma assinatura da B2.7: conversation.automation_paused;
-- b) end_paused_run, do motor;
-- c) set_automation_paused e mark_conversation_read, do atendente.

-- guarda: a get_run_context do banco tem de ser a da B2.7 (20260928180000_mw_b2_7_resume.sql:131-185).
-- Corpo comparado pelo md5 do prosrc sem \r (guardado literalmente): a B2.7 foi aplicada pelo SQL Editor com CRLF
-- (scripts/prova-b3-4.ts --preflight); assinatura e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'get_run_context') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'get_run_context'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_run_id uuid'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r', '')) = 'd34079638edf94212358c7d31a6ccd68') then
    raise exception 'A get_run_context do banco não é a da B2.7 (20260928180000); nada foi aplicado.';
  end if;
end
$$;

-- a) mesma assinatura da B2.7: a conversa leva automation_paused (o motor encerra o run no passo seguinte)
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

-- b) o motor encerra o run da conversa pausada no passo seguinte. Só o dono (job + claim_token), com o run no nó
-- esperado, em running ou numa espera; senão applied false e nada muda. A decisão de encerrar é a leitura do passo
-- (get_run_context). A mensagem e a resposta pública pending do nó, deixadas por uma tentativa anterior (368, retry),
-- viram failed sem sair; sending fica como está, porque o envio pode ter saído (o motor não reenvia). O run termina
-- completed com o passo skipped e o motivo, como o fluxo desligado
create function manywolf.end_paused_run(p_run_id uuid, p_expected_node_id text, p_job_id bigint, p_claim_token uuid)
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

-- c) atendente pausa (p_paused true) ou retoma (false) a automação da conversa. Retomar não mexe em run: o run
-- encerrado segue terminal e só fluxos novos voltam a começar (start_flow_run). true = mudou; repetir devolve false
-- sem UPDATE (sem evento no Realtime). Erros: não encontrado, papel, validação, nesta ordem
create function manywolf.set_automation_paused(p_conversation_id uuid, p_paused boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select c.workspace_id into v_workspace_id
  from manywolf.conversations c
  where c.id = p_conversation_id;
  -- conversa de outro workspace ou de quem não é membro: a mesma resposta de conversa inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite pausar ou retomar a automação.' using errcode = '42501';
  end if;
  if p_paused is null then
    raise exception 'Informe se a automação fica pausada ou não.' using errcode = '22023';
  end if;

  update manywolf.conversations c
  set automation_paused = p_paused
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id and c.automation_paused <> p_paused;
  return found;
end
$$;

-- d) atendente marca a conversa como lida: unread_count é um só por conversa. true = zerou; já lida devolve false
-- sem UPDATE. Erros: não encontrado, depois papel
create function manywolf.mark_conversation_read(p_conversation_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select c.workspace_id into v_workspace_id
  from manywolf.conversations c
  where c.id = p_conversation_id;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite marcar a conversa como lida.' using errcode = '42501';
  end if;

  update manywolf.conversations c
  set unread_count = 0
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id and c.unread_count <> 0;
  return found;
end
$$;

-- e) o atendente chama set_automation_paused e mark_conversation_read; end_paused_run é do worker.
-- get_run_context: create or replace mantém as permissões da B2.5a
revoke execute on function manywolf.end_paused_run(uuid, text, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.set_automation_paused(uuid, boolean) from public, anon;
revoke execute on function manywolf.mark_conversation_read(uuid) from public, anon;
grant execute on function manywolf.end_paused_run(uuid, text, bigint, uuid) to service_role;
grant execute on function manywolf.set_automation_paused(uuid, boolean) to authenticated;
grant execute on function manywolf.mark_conversation_read(uuid) to authenticated;

commit;
