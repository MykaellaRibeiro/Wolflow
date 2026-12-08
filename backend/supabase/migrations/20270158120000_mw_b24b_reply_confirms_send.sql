begin;

-- B24b: resposta do contato confirma envio sem confirmação (dona, 13/11). Caso real: run de comentário das 13:28 UTC;
-- a resposta privada com botão saiu da Meta (eco às 13:28:48), mas a chamada HTTP caiu em timeout e a mensagem ficou em
-- sending sem mid; a pessoa tocou no botão às 13:28:50 com o run ainda em running (a retomada não achou espera) e a
-- tentativa seguinte do job falhou o run com "envio sem confirmação da Meta; confira a conversa" (mw-job-worker
-- engine.ts: a mensagem já em sending no início do nó, ou o timeout do próprio envio).
-- confirm_send_by_reply (só service_role, nova): com o dono do job, o run em running no nó e a mensagem outbound do
-- nó em sending, sob o lock do run e depois o da conversa (a ordem da apply_send_outcome), procura mensagem do
-- contato gravada depois da nossa (clique, quick reply ou texto). Sem nenhuma: confirmed false e nada muda (o motor
-- falha como antes). Com resposta: a mensagem vira sent (sem mid; sent_at = a criação dela, antes da resposta), a
-- resposta privada fica marcada no run e no comentário quando o envio era ela (com o mesmo horário, e não now(): a
-- janela da próxima mensagem abre com a resposta da pessoa depois da resposta privada; com now() ela ficaria antes e o
-- run cairia na espera da B24), e o run anda no mesmo passo: pelo 1º toque numa escolha do nó
-- (p_targets: marca do botão ou da quick reply → destino), ou, sem toque numa escolha, pelo avanço de quem recebeu
-- (p_on_reply: o mesmo do envio confirmado; nó com botões espera o toque, nó sem botões segue a saída padrão).
-- Nenhuma função existente muda. Guarda: nada da B24b; advance_run e is_run_owner numa versão cada, com o md5 (LF) de
-- hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'confirm_send_by_reply') then
    raise exception 'A B24b já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('advance_run', 'd4ef7d764aff5e68feea7419988c7c18'),
                             ('is_run_owner', '554e6a484d4b60d6b54352b6d5e1dab5') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) a resposta do contato confirma a mensagem em sending e o run segue
create function manywolf.confirm_send_by_reply(p_message_id uuid, p_run_id uuid, p_node_id text, p_targets jsonb,
  p_on_reply jsonb, p_via_private_reply boolean, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_contact_id uuid;
  v_current text;
  v_status text;
  v_account_id uuid;
  v_direction text;
  v_message_status text;
  v_message_node text;
  v_created_at timestamptz;
  v_conversation_id uuid;
  v_replies int;
  v_target text;
  v_decided text;
  v_step text;
  v_next text;
  v_run_status text;
  v_until timestamptz;
  v_source_ref text;
begin
  if p_message_id is null or p_node_id is null or jsonb_typeof(p_targets) is distinct from 'object'
     or jsonb_typeof(p_on_reply) is distinct from 'object'
     or coalesce(p_on_reply->>'step_status', '') not in ('entered', 'completed')
     or coalesce(p_on_reply->>'run_status', '') not in ('running', 'waiting_input', 'completed')
     or (p_on_reply->>'run_status' = 'waiting_input') <> (p_on_reply->>'waiting_until' is not null)
     or (p_on_reply->>'run_status' = 'running' and p_on_reply->>'next_node_id' is null)
     or exists (select 1 from jsonb_each(p_targets) e where jsonb_typeof(e.value) is distinct from 'string') then
    raise exception 'Confirmação de envio inválida.' using errcode = '22023';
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
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token)
     or v_status <> 'running' or v_current is distinct from p_node_id then
    return jsonb_build_object('confirmed', false);
  end if;

  select m.direction, m.status, m.node_id, m.created_at, m.conversation_id
    into v_direction, v_message_status, v_message_node, v_created_at, v_conversation_id
  from manywolf.messages m
  where m.id = p_message_id and m.run_id = p_run_id and m.workspace_id = v_workspace_id;
  if not found then
    raise exception 'Mensagem não encontrada nesta execução.' using errcode = 'P0002';
  end if;
  if v_direction <> 'outbound' or v_message_status <> 'sending' or v_message_node is distinct from p_node_id then
    return jsonb_build_object('confirmed', false);
  end if;

  select t.ig_account_id into v_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id;

  -- 2º lock: a conversa (conta + contato), a mesma chave da ingest; a resposta que a ingest está gravando entra antes
  -- desta leitura ou depois desta decisão
  perform pg_advisory_xact_lock(hashtextextended(v_account_id::text || ':' || v_contact_id::text, 0));

  -- mensagens do contato nesta conversa (conta + contato) gravadas depois da nossa
  select count(*) into v_replies
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_account_id and c.contact_id = v_contact_id
    and m.direction = 'inbound' and m.created_at > v_created_at;
  if v_replies = 0 then
    return jsonb_build_object('confirmed', false);
  end if;

  -- o 1º toque numa escolha deste nó (marca "p" + 20 hex de p_targets), pelo horário da Meta
  select p_targets ->> coalesce(m.raw_payload -> 'postback' ->> 'payload',
                                m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
    into v_target
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_account_id and c.contact_id = v_contact_id
    and m.direction = 'inbound' and m.created_at > v_created_at
    and coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
        ~ '^p[0-9a-f]{20}$'
    and p_targets ? coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
  order by m.sent_at nulls last, m.created_at, m.id
  limit 1;

  if v_target is not null then
    v_decided := 'click';
    v_step := 'completed';
    v_next := v_target;
    v_run_status := 'running';
    v_until := null;
  else
    v_decided := 'reply';
    v_step := p_on_reply->>'step_status';
    v_next := p_on_reply->>'next_node_id';
    v_run_status := p_on_reply->>'run_status';
    v_until := (p_on_reply->>'waiting_until')::timestamptz;
  end if;

  update manywolf.messages m
  set status = 'sent', sent_at = coalesce(m.sent_at, m.created_at)
  where m.id = p_message_id and m.workspace_id = v_workspace_id;

  -- como a mark_private_reply_sent, com o horário da criação da mensagem; source_ref do run de comentário é o comment_id
  if coalesce(p_via_private_reply, false) then
    update manywolf.flow_runs r
    set private_reply_sent_at = coalesce(r.private_reply_sent_at, v_created_at), updated_at = now()
    where r.id = p_run_id and r.workspace_id = v_workspace_id
    returning r.source_ref into v_source_ref;
    update manywolf.ig_comments ic
    set private_reply_sent_at = coalesce(ic.private_reply_sent_at, v_created_at)
    where ic.workspace_id = v_workspace_id and ic.ig_account_id = v_account_id and ic.comment_id = v_source_ref;
  end if;
  perform manywolf.advance_run(p_run_id, p_node_id, v_step, v_next, v_run_status, null, v_until, null, p_job_id,
    p_claim_token);

  return jsonb_build_object('confirmed', true, 'decided', v_decided, 'run_status', v_run_status, 'next_node_id', v_next);
end
$$;

revoke execute on function manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.confirm_send_by_reply(uuid, uuid, text, jsonb, jsonb, boolean, bigint, uuid)
  to service_role;

commit;
