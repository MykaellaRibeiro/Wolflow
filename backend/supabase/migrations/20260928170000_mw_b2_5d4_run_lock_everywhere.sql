begin;

-- Regra (B2.5d4): toda função que altera mensagem ou run trava o run primeiro (run → conversa → mid).
-- Já travavam o run primeiro e ficam como estão: create_outbound_message, advance_run, apply_send_outcome.
-- Só chamadas por dentro do apply_send_outcome, que já travou o run: mark_message_sent, mark_message_failed
-- (o engine não as chama mais direto desde o B2.5d). start_flow_run só insere run novo, sob o lock do contato.

-- a) mesma assinatura do B2.5b: trava o run da mensagem antes do compare-and-set pending → sending;
-- run fora de running → false. Mensagem sem run: sem lock de run, como antes.
create or replace function manywolf.claim_outbound_send(p_message_id uuid)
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

-- b) mesma assinatura do B2.5b: mesmo lock do run antes de sending → pending; run fora de running → false
create or replace function manywolf.release_outbound_send(p_message_id uuid)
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

  -- 1º lock: run
  if v_run_id is not null then
    select r.status into v_run_status
    from manywolf.flow_runs r
    where r.id = v_run_id and r.workspace_id = v_workspace_id
    for update;
    if v_run_status is distinct from 'running' then
      return false;
    end if;
  end if;

  update manywolf.messages m
  set status = 'pending'
  where m.id = p_message_id and m.workspace_id = v_workspace_id
    and m.direction = 'outbound' and m.status = 'sending' and m.provider_message_id is null;
  return found;
end
$$;

-- c) mesma assinatura do B2.5a: trava o run explicitamente antes de gravar no run e no comentário
create or replace function manywolf.mark_private_reply_sent(p_run_id uuid)
returns void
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
end
$$;

commit;
