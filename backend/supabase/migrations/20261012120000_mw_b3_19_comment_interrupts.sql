begin;

-- Comentário novo encerra fluxo em espera (B3.19, decisão do produto de 07/10; decisão 011): gatilho de comentário
-- (flow_triggers.kind = 'ig_comment') que casa com um fluxo para um contato com run vivo de OUTRO fluxo em waiting_input
-- ou waiting_delay: o run vivo vira interrupted (motivo em last_error, run novo em interrupted_by_run_id) e o novo
-- começa, na mesma transação. Run vivo em running e gatilho de DM continuam contact_busy; pausa (skipped_paused) e
-- already_served continuam antes, então o mesmo fluxo nunca é interrompido. A assinatura não muda (o tipo vem do
-- gatilho) e o mw-job-worker não muda: job já na fila do run interrompido para no engine (status fora de running e da
-- espera), a varredura e a retomada por DM só olham runs em espera e o envio exige running.
-- O interrompido conta como iniciado e não como concluído (dashboard_kpis, flows_overview), entra nas pastas por
-- fluxo (B3.18) e continua valendo para o already_served do fluxo dele.
-- a) guarda: start_flow_run é a da B2.5a2 (20260925210000_mw_b2_5a2_fix_review.sql:4-135), corpo pelo md5 do prosrc
--    com CRLF convertido em LF e recusado se sobrar \r (md5 calculado do arquivo, sem consultar o banco), assinatura e
--    atributos por igualdade; o check de status ainda sem interrupted e a coluna nova ainda ausente;
-- b) status interrupted no check; interrupted_by_run_id com FK no mesmo workspace e só em run interrupted; índice
--    parcial para a FK;
-- c) select da coluna nova para authenticated (as 15 da 20260930200000_mw_b3_6c_flow_runs_owner_columns.sql:22-24
--    continuam);
-- d) start_flow_run com a interrupção. Ordem dos locks igual à da end_paused_run (B3.4b): contato (flow_run:), run,
--    conversa (conta do run interrompido + contato), mensagens; o motor trava o run antes da conversa e nunca pega o
--    lock flow_run:. Create or replace mantém security definer e o execute só de service_role.

-- a) guarda
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'start_flow_run') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'start_flow_run'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_trigger_id uuid, p_contact_id uuid, p_source_ref text'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '1153e24a66487a4c972a7f821d8ecf43') then
    raise exception 'A start_flow_run do banco não é a da B2.5a2 (20260925210000); nada foi aplicado.';
  end if;
  if not exists (
       select 1 from pg_catalog.pg_constraint k
       where k.conrelid = 'manywolf.flow_runs'::regclass and k.conname = 'flow_runs_status_check'
         and position('''expired''' in pg_catalog.pg_get_constraintdef(k.oid)) > 0
         and position('interrupted' in pg_catalog.pg_get_constraintdef(k.oid)) = 0)
     or exists (
       select 1 from information_schema.columns c
       where c.table_schema = 'manywolf' and c.table_name = 'flow_runs' and c.column_name = 'interrupted_by_run_id') then
    raise exception 'O check de status de flow_runs ou a coluna interrupted_by_run_id não estão como esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) status interrupted e o run que interrompeu
alter table manywolf.flow_runs drop constraint flow_runs_status_check;
alter table manywolf.flow_runs
  add constraint flow_runs_status_check check (status in ('running','waiting_input','waiting_delay','completed',
    'failed','ended_window_closed','skipped_paused','expired','interrupted')),
  add column interrupted_by_run_id uuid,
  add constraint flow_runs_interrupted_by_fkey foreign key (interrupted_by_run_id, workspace_id)
    references manywolf.flow_runs (id, workspace_id),
  add constraint flow_runs_interrupted_by_check check (interrupted_by_run_id is null or status = 'interrupted');
create index flow_runs_interrupted_by_idx on manywolf.flow_runs (interrupted_by_run_id)
  where interrupted_by_run_id is not null;

-- c) a coluna nova legível pelo membro, como as outras 15
grant select (interrupted_by_run_id) on manywolf.flow_runs to authenticated;

-- d) B2.5a2 + interrupção do run em espera por comentário; resto igual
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

  -- reprocessar o mesmo disparo devolve o run existente
  select r.id into v_run_id
  from manywolf.flow_runs r
  where r.trigger_id = p_trigger_id and r.source_ref = p_source_ref and r.workspace_id = v_workspace_id;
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
    on conflict (trigger_id, source_ref) do nothing
    returning id into v_run_id;
    if v_run_id is null then
      select r.id into v_run_id
      from manywolf.flow_runs r
      where r.trigger_id = p_trigger_id and r.source_ref = p_source_ref and r.workspace_id = v_workspace_id;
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
  on conflict (trigger_id, source_ref) do nothing
  returning id into v_run_id;
  if v_run_id is null then
    select r.id into v_run_id
    from manywolf.flow_runs r
    where r.trigger_id = p_trigger_id and r.source_ref = p_source_ref and r.workspace_id = v_workspace_id;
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
