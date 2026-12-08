begin;

-- Nós condition, action, public_reply e handoff (B2.8). Regra: toda função que altera trava o run primeiro
-- (run → conversa); o efeito de cada nó e o avanço do run vão numa transação só, pelo advance_run.

-- a) resposta pública no comentário: 1 por run e nó; mesmo protocolo da DM (pending → sending → sent/failed)
create table manywolf.public_replies (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  run_id uuid not null,
  node_id text not null,
  comment_id text not null,
  body text not null,
  status text not null default 'pending',
  provider_reply_id text,
  error_code text,
  error_message text,
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  constraint public_replies_status_check check (status in ('pending','sending','sent','failed')),
  constraint public_replies_run_node_key unique (run_id, node_id),
  constraint public_replies_run_fkey foreign key (run_id, workspace_id)
    references manywolf.flow_runs (id, workspace_id) on delete cascade
);
create index public_replies_workspace_idx on manywolf.public_replies (workspace_id);

-- só service_role: RLS ligada e nenhuma policy
alter table manywolf.public_replies enable row level security;
revoke all on table manywolf.public_replies from public, anon, authenticated;
grant all on table manywolf.public_replies to service_role;

-- b) condition: dos valores pedidos, os que o contato do run tem no workspace do run;
-- id inválido ou de outro workspace não bate e conta como "não tem"
create function manywolf.get_run_contact_tags(p_run_id uuid, p_tag_ids text[])
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_contact_id uuid;
  v_result text[];
begin
  select r.workspace_id, r.contact_id into v_workspace_id, v_contact_id
  from manywolf.flow_runs r
  where r.id = p_run_id;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;

  select coalesce(array_agg(x), '{}') into v_result
  from unnest(coalesce(p_tag_ids, '{}')) x
  where exists (
    select 1 from manywolf.contact_tags ct
    where ct.workspace_id = v_workspace_id and ct.contact_id = v_contact_id and ct.tag_id::text = lower(btrim(x))
  );
  return v_result;
end
$$;

-- c) action e handoff: trava o run, aplica o efeito e avança na mesma transação.
-- Run fora de running ou em outro nó: applied false, nada muda (repetir o nó é sem efeito).
-- Tag e campo sempre do workspace do run; não achou ou valor inválido: run failed com motivo legível.
-- Aviso por insert direto: o notify_workspace deduplica o kind por 24 h e engoliria o aviso de outro contato.
create function manywolf.apply_flow_action(p_run_id uuid, p_expected_node_id text, p_action jsonb,
  p_next_node_id text)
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
      null, null, v_error);
    return jsonb_build_object('applied', true, 'run_status', 'failed', 'next_node_id', p_expected_node_id);
  end if;
  perform manywolf.advance_run(p_run_id, p_expected_node_id, 'completed', v_next, v_run_status, null, null, null);
  return jsonb_build_object('applied', true, 'run_status', v_run_status, 'next_node_id', v_next);
end
$$;

-- d) resposta pública nasce pending; comment_id é o source_ref do run de comentário, nunca do payload.
-- Já existe: devolve a linha como está (o texto gravado não muda)
create function manywolf.create_public_reply(p_run_id uuid, p_node_id text, p_body text)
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

-- e) claim pending → sending sob o lock do run; run fora de running → false
create function manywolf.claim_public_reply(p_public_reply_id uuid)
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

-- f) resultado da resposta pública e avanço do run numa transação só (espelho do apply_send_outcome, sem conversa):
-- sent e final seguem o run para next_node_id (erro na resposta pública não mata o fluxo);
-- retry só no 368: volta a pending, pausa a conta e o job volta no fim da pausa
create function manywolf.apply_public_reply_outcome(p_public_reply_id uuid, p_run_id uuid, p_expected_node_id text,
  p_outcome jsonb)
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
      p_outcome->>'run_status', null, null, null);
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
    p_outcome->>'run_status', null, null, p_outcome->>'last_error');
  return jsonb_build_object('applied', true, 'job_action', 'done');
end
$$;

revoke execute on function manywolf.get_run_contact_tags(uuid, text[]) from public, anon, authenticated;
revoke execute on function manywolf.apply_flow_action(uuid, text, jsonb, text) from public, anon, authenticated;
revoke execute on function manywolf.create_public_reply(uuid, text, text) from public, anon, authenticated;
revoke execute on function manywolf.claim_public_reply(uuid) from public, anon, authenticated;
revoke execute on function manywolf.apply_public_reply_outcome(uuid, uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function manywolf.get_run_contact_tags(uuid, text[]) to service_role;
grant execute on function manywolf.apply_flow_action(uuid, text, jsonb, text) to service_role;
grant execute on function manywolf.create_public_reply(uuid, text, text) to service_role;
grant execute on function manywolf.claim_public_reply(uuid) to service_role;
grant execute on function manywolf.apply_public_reply_outcome(uuid, uuid, text, jsonb) to service_role;

commit;
