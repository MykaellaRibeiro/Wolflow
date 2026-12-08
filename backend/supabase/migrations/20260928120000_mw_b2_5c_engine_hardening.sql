begin;

-- a) pausa de envio por conta (erro 368) e contato que não recebe mais (551, 1545041)
alter table manywolf.ig_accounts add column sends_paused_until timestamptz;
alter table manywolf.contacts add column unreachable_at timestamptz;

-- b) mesma assinatura do B2.5a: inclui commented_at do comentário do run e a pausa da conta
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
                           where a.id = t.ig_account_id and a.workspace_id = r.workspace_id))
  into v_result
  from manywolf.flow_runs r
  join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  join manywolf.contacts ct on ct.id = r.contact_id and ct.workspace_id = r.workspace_id
  where r.id = p_run_id and r.workspace_id = v_workspace_id;

  return v_result;
end
$$;

-- c) devolve o job para a fila num horário, sem gastar a tentativa; só quem tem o claim_token atual
create function manywolf.reschedule_job(p_id bigint, p_claim_token uuid, p_run_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_run_at is null then
    raise exception 'O horário da nova tentativa é obrigatório.' using errcode = '22023';
  end if;

  perform 1
  from manywolf.jobs
  where id = p_id and status = 'running' and claim_token = p_claim_token
  for update;
  if not found then
    return 'not_owner';
  end if;

  update manywolf.jobs
  set status = 'pending', next_run_at = p_run_at, attempts = greatest(attempts - 1, 0),
      locked_at = null, claim_token = null, updated_at = now()
  where id = p_id;
  return 'pending';
end
$$;

-- d1) erro 190: a conta precisa ser reconectada
create function manywolf.mark_ig_account_needs_reconnect(p_ig_account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select a.workspace_id into v_workspace_id
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  update manywolf.ig_accounts a
  set status = 'needs_reconnect', updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;
end
$$;

-- d2) erro 368: pausa os envios da conta; uma pausa mais curta não encurta a atual
create function manywolf.pause_ig_account_sends(p_ig_account_id uuid, p_until timestamptz)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  if p_until is null then
    raise exception 'O fim da pausa é obrigatório.' using errcode = '22023';
  end if;

  select a.workspace_id into v_workspace_id
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  update manywolf.ig_accounts a
  set sends_paused_until = greatest(a.sends_paused_until, p_until), updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;
end
$$;

-- d3) erro 551 ou 1545041: o contato não está disponível
create function manywolf.mark_contact_unreachable(p_contact_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select ct.workspace_id into v_workspace_id
  from manywolf.contacts ct
  where ct.id = p_contact_id;
  if not found then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;

  update manywolf.contacts ct
  set unreachable_at = now(), updated_at = now()
  where ct.id = p_contact_id and ct.workspace_id = v_workspace_id;
end
$$;

-- d4) aviso para o workspace; o mesmo kind não lido nas últimas 24 h não duplica
create function manywolf.notify_workspace(p_workspace_id uuid, p_kind text, p_body text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_kind is null or btrim(p_kind) = '' or p_body is null or btrim(p_body) = '' then
    raise exception 'O tipo e o texto do aviso são obrigatórios.' using errcode = '22023';
  end if;
  if not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;

  -- dois workers com o mesmo erro ao mesmo tempo: um só insere
  perform pg_advisory_xact_lock(hashtextextended('notify:' || p_workspace_id::text || ':' || p_kind, 0));

  if exists (
    select 1 from manywolf.notifications n
    where n.workspace_id = p_workspace_id and n.kind = p_kind and n.user_id is null
      and n.read_at is null and n.created_at > now() - interval '24 hours'
  ) then
    return false;
  end if;

  insert into manywolf.notifications (workspace_id, kind, body)
  values (p_workspace_id, p_kind, p_body);
  return true;
end
$$;

revoke execute on function manywolf.reschedule_job(bigint, uuid, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.mark_ig_account_needs_reconnect(uuid) from public, anon, authenticated;
revoke execute on function manywolf.pause_ig_account_sends(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.mark_contact_unreachable(uuid) from public, anon, authenticated;
revoke execute on function manywolf.notify_workspace(uuid, text, text) from public, anon, authenticated;
grant execute on function manywolf.reschedule_job(bigint, uuid, timestamptz) to service_role;
grant execute on function manywolf.mark_ig_account_needs_reconnect(uuid) to service_role;
grant execute on function manywolf.pause_ig_account_sends(uuid, timestamptz) to service_role;
grant execute on function manywolf.mark_contact_unreachable(uuid) to service_role;
grant execute on function manywolf.notify_workspace(uuid, text, text) to service_role;

commit;
