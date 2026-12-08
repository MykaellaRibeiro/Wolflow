begin;

-- B10b (01-PRD R3; achado do Codex em handlers.ts:237 e da auditoria B10): no máximo 1 run por comentário ou DM no
-- workspace, qualquer gatilho, garantido no banco. O retry do process_event refaz o casamento com os gatilhos atuais;
-- com o fluxo A terminado e outro fluxo B passando a casar, o unique (trigger_id, source_ref) deixava um 2º run e uma
-- 2ª private reply ou resposta pública no mesmo comentário.
-- a) índice único flow_runs_workspace_source_key em (workspace_id, source_ref);
-- b) start_flow_run (mesma assinatura e mesma resposta): procura o run existente por workspace e source_ref, não mais
--    por gatilho e source_ref, e devolve esse run (created false, reason null); os inserts usam "on conflict do
--    nothing", que cobre os 2 uniques. O resto é o corpo da B3.19 (20261012120000), igual.
-- Índice e função na mesma transação.

-- guarda: nada da B10b ainda, a start_flow_run é a da B3.19 (md5 com LF) numa versão só, e nenhum source_ref repetido
do $$
declare
  v_n int;
  v_md5 text;
begin
  if to_regclass('manywolf.flow_runs_workspace_source_key') is not null then
    raise exception 'A B10b já foi aplicada (flow_runs_workspace_source_key); nada foi aplicado.';
  end if;
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'start_flow_run';
  if v_n <> 1 or v_md5 is distinct from '0bc938a17465db4e589176507a8d8640' then
    raise exception 'A start_flow_run não é a versão esperada da B3.19 (% versões); nada foi aplicado.', v_n;
  end if;
  if exists (
    select 1 from manywolf.flow_runs r group by r.workspace_id, r.source_ref having count(*) > 1
  ) then
    raise exception 'Há mais de um run para o mesmo source_ref; nada foi aplicado.';
  end if;
end
$$;

create unique index flow_runs_workspace_source_key on manywolf.flow_runs (workspace_id, source_ref);

-- B3.19 + 1 run por source_ref (B10b); resto igual
create or replace function manywolf.start_flow_run(p_trigger_id uuid, p_contact_id uuid, p_source_ref text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason constant text := 'Interrompido: o contato comentou num post de outro fluxo.';
  v_not_sent constant text := 'Não enviada: o fluxo foi interrompido por um comentário em outro fluxo.';
  v_workspace_id uuid;
  v_flow_id uuid;
  v_version_id uuid;
  v_ig_account_id uuid;
  v_active boolean;
  v_flow_status text;
  v_archived_at timestamptz;
  v_graph jsonb;
  v_node_id text;
  v_run_id uuid;
  v_paused boolean;
  v_kind text;
  v_live_id uuid;
  v_live_status text;
  v_live_node_id text;
  v_live_account_id uuid;
  v_message_id uuid;
begin
  if p_source_ref is null or btrim(p_source_ref) = '' then
    raise exception 'A origem do disparo é obrigatória.' using errcode = '22023';
  end if;

  select t.workspace_id into v_workspace_id
  from manywolf.flow_triggers t
  where t.id = p_trigger_id;
  if not found then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'trigger_inactive');
  end if;

  if not exists (
    select 1 from manywolf.contacts ct where ct.id = p_contact_id and ct.workspace_id = v_workspace_id
  ) then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;

  -- um contato por vez: as regras abaixo leem e gravam sob o mesmo lock
  perform pg_advisory_xact_lock(hashtextextended('flow_run:' || v_workspace_id::text || ':' || p_contact_id::text, 0));

  -- reprocessar o mesmo comentário ou DM, por qualquer gatilho, devolve o run existente (B10b)
  select r.id into v_run_id
  from manywolf.flow_runs r
  where r.workspace_id = v_workspace_id and r.source_ref = p_source_ref;
  if found then
    return jsonb_build_object('run_id', v_run_id, 'created', false, 'reason', null);
  end if;

  select t.flow_id, t.flow_version_id, t.ig_account_id, t.active, t.kind
    into v_flow_id, v_version_id, v_ig_account_id, v_active, v_kind
  from manywolf.flow_triggers t
  where t.id = p_trigger_id and t.workspace_id = v_workspace_id;
  if not v_active then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'trigger_inactive');
  end if;

  -- for share: pausar ou arquivar espera este disparo terminar
  select f.status, f.archived_at into v_flow_status, v_archived_at
  from manywolf.flows f
  where f.id = v_flow_id and f.workspace_id = v_workspace_id
  for share;
  if v_flow_status is distinct from 'active' or v_archived_at is not null then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'flow_inactive');
  end if;

  select v.graph into v_graph
  from manywolf.flow_versions v
  where v.id = v_version_id and v.workspace_id = v_workspace_id;
  select n->>'id' into v_node_id
  from jsonb_array_elements(
    case when jsonb_typeof(v_graph->'nodes') = 'array' then v_graph->'nodes' else '[]'::jsonb end
  ) n
  where n->>'type' = 'trigger'
  limit 1;
  if v_node_id is null then
    raise exception 'A versão do fluxo não tem gatilho.' using errcode = '22023';
  end if;

  select c.automation_paused into v_paused
  from manywolf.conversations c
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_ig_account_id and c.contact_id = p_contact_id;

  if v_paused then
    -- fica registrado; o unique impede repetir o mesmo disparo
    insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
      current_node_id, finished_at)
    values (v_workspace_id, v_version_id, p_trigger_id, p_contact_id, p_source_ref, 'skipped_paused',
      v_node_id, now())
    on conflict do nothing
    returning id into v_run_id;
    if v_run_id is null then
      select r.id into v_run_id
      from manywolf.flow_runs r
      where r.workspace_id = v_workspace_id and r.source_ref = p_source_ref;
      return jsonb_build_object('run_id', v_run_id, 'created', false, 'reason', null);
    end if;
    return jsonb_build_object('run_id', v_run_id, 'created', true, 'reason', 'paused');
  end if;

  -- uma execução por contato por fluxo, em qualquer versão
  if exists (
    select 1
    from manywolf.flow_runs r
    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
    where r.workspace_id = v_workspace_id and r.contact_id = p_contact_id and v.flow_id = v_flow_id
      and r.status <> 'skipped_paused'
  ) then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'already_served');
  end if;

  -- um fluxo por vez: o run vivo do contato, travado (o motor trava o run antes de mudá-lo; o status lido aqui vale
  -- até o commit). Running, ou gatilho que não é comentário: contact_busy. Comentário com o run vivo esperando: o run
  -- novo começa e o vivo é interrompido nesta transação (B3.19)
  select r.id, r.status, r.current_node_id, t.ig_account_id
    into v_live_id, v_live_status, v_live_node_id, v_live_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.workspace_id = v_workspace_id and r.contact_id = p_contact_id
    and r.status in ('running', 'waiting_input', 'waiting_delay')
  order by r.created_at desc, r.id desc
  limit 1
  for update of r;
  if v_live_id is not null and (v_live_status = 'running' or v_kind is distinct from 'ig_comment') then
    return jsonb_build_object('run_id', null, 'created', false, 'reason', 'contact_busy');
  end if;

  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
    current_node_id)
  values (v_workspace_id, v_version_id, p_trigger_id, p_contact_id, p_source_ref, 'running', v_node_id)
  on conflict do nothing
  returning id into v_run_id;
  if v_run_id is null then
    select r.id into v_run_id
    from manywolf.flow_runs r
    where r.workspace_id = v_workspace_id and r.source_ref = p_source_ref;
    return jsonb_build_object('run_id', v_run_id, 'created', false, 'reason', null);
  end if;
  if v_live_id is null then
    return jsonb_build_object('run_id', v_run_id, 'created', true, 'reason', null);
  end if;

  -- 2º lock: conversa do run interrompido (conta dele + contato), o mesmo do ingest e do apply_send_outcome.
  -- Pending não tem mid: sem 3º lock
  perform pg_advisory_xact_lock(hashtextextended(v_live_account_id::text || ':' || p_contact_id::text, 0));
  for v_message_id in
    select m.id
    from manywolf.messages m
    where m.run_id = v_live_id and m.workspace_id = v_workspace_id and m.status = 'pending'
      and m.provider_message_id is null
    order by m.id
    for update
  loop
    perform manywolf.mark_message_failed(v_message_id, 'interrupted', v_not_sent);
  end loop;
  update manywolf.public_replies p
  set status = 'failed', error_code = 'interrupted', error_message = v_not_sent
  where p.run_id = v_live_id and p.workspace_id = v_workspace_id and p.status = 'pending'
    and p.provider_reply_id is null;

  -- passo do nó em que esperava e o run fora da espera; jobs já na fila param no engine
  insert into manywolf.flow_run_steps (workspace_id, run_id, node_id, status, error_message)
  values (v_workspace_id, v_live_id, v_live_node_id, 'skipped', v_reason);
  update manywolf.flow_runs r
  set status = 'interrupted', interrupted_by_run_id = v_run_id, next_run_at = null, waiting_until = null,
      last_error = v_reason, updated_at = now(), finished_at = now()
  where r.id = v_live_id and r.workspace_id = v_workspace_id;
  return jsonb_build_object('run_id', v_run_id, 'created', true, 'reason', null, 'interrupted_run_id', v_live_id);
end
$$;

commit;
