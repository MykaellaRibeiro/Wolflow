-- Segurança e saúde da conta do WhatsApp (B4.2i + L.39, 20270139120000). Antes dela: PENDENTE. Depois:
-- a) B4.2i: vaga qr_expired com a instância ainda não apagada não é reaproveitada (o start cria conta nova); depois da
--    limpeza (mark_wa_instance_deleted) volta como reconnecting com nome novo e evolution_deleted_at limpo; o open do QR
--    antigo (nome antigo) é instância desconhecida e não conecta a conta reaberta; o open do nome novo conecta;
-- b) L.39: mark_wa_account_missing com outra instância, conta pending_qr ou removida não muda nada; a connected vira
--    disconnected (instance_missing) com 1 aviso wa_account_disconnected; a repetição não muda nem avisa de novo;
-- c) versões e privilégios.
-- Tudo como postgres; desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid;
  v_x1 uuid; v_old text; v_new text;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_i1 text;
  v_row record; v_res jsonb; v_e bigint; v_b boolean;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'mark_wa_account_missing') then
    raise exception 'PENDENTE: saúde da conta do WhatsApp ainda não aplicada (antes da 20270139120000)';
  end if;

  -- a) B4.2i
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  select r.wa_account_id, r.evolution_instance into v_x1, v_old from manywolf.start_wa_connection(v_w1, null) r;
  update manywolf.wa_accounts a set status_event_at = now() - interval '20 minutes',
    created_at = now() - interval '20 minutes' where a.id = v_x1;
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  if v_row.result is distinct from 'created' or v_row.wa_account_id = v_x1
     or (select a.status || '|' || a.status_reason || '|' || a.evolution_instance from manywolf.wa_accounts a
         where a.id = v_x1) is distinct from 'disconnected|qr_expired|' || v_old then
    raise exception 'FALHOU a1: vaga com a instância ainda não apagada reaproveitada %', v_row.result;
  end if;
  delete from manywolf.wa_accounts a where a.id = v_row.wa_account_id;
  if manywolf.mark_wa_instance_deleted(v_x1) is not true then
    raise exception 'FALHOU a2: limpeza não marcou a instância apagada';
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  v_new := v_row.evolution_instance;
  if v_row.result is distinct from 'reconnecting' or v_row.wa_account_id is distinct from v_x1
     or v_new is null or v_new = v_old or v_new !~ '^mw-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     or (select a.status from manywolf.wa_accounts a where a.id = v_x1) is distinct from 'pending_qr'
     or (select a.evolution_instance from manywolf.wa_accounts a where a.id = v_x1) is distinct from v_new
     or (select a.evolution_deleted_at from manywolf.wa_accounts a where a.id = v_x1) is not null then
    raise exception 'FALHOU a3: vaga apagada sem nome novo %', v_row.result;
  end if;
  -- QR antigo lido depois do reaproveitamento: o open chega com o nome antigo
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open-velho', jsonb_build_object('event', 'connection.update', 'instance', v_old,
    'data', jsonb_build_object('state', 'open', 'wuid', '5599911112222@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'unknown_instance'
     or (select a.status from manywolf.wa_accounts a where a.id = v_x1) is distinct from 'pending_qr'
     or (select a.phone from manywolf.wa_accounts a where a.id = v_x1) is not null then
    raise exception 'FALHOU a4: QR antigo conectou a conta reaberta %', v_res->>'reason';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open-novo', jsonb_build_object('event', 'connection.update', 'instance', v_new,
    'data', jsonb_build_object('state', 'open', 'wuid', '5599911112222@s.whatsapp.net')), now() + interval '2 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select a.status || '|' || a.phone from manywolf.wa_accounts a where a.id = v_x1)
     is distinct from 'connected|5599911112222' then
    raise exception 'FALHOU a5: o QR novo não conectou';
  end if;

  -- b) L.39
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
    status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5599933334444', now() - interval '1 day',
    now() - interval '1 day')
  returning id, evolution_instance into v_c1, v_i1;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'pending_qr', now()) returning id into v_c2;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
    status_event_at, removed_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5599955556666', now() - interval '1 day',
    now() - interval '1 day', now())
  returning id into v_c3;
  if manywolf.mark_wa_account_missing(v_c1, 'mw-' || gen_random_uuid()) is not false
     or manywolf.mark_wa_account_missing(v_c2, (select a.evolution_instance from manywolf.wa_accounts a where a.id = v_c2))
        is not false
     or manywolf.mark_wa_account_missing(v_c3, (select a.evolution_instance from manywolf.wa_accounts a where a.id = v_c3))
        is not false
     or (select a.status from manywolf.wa_accounts a where a.id = v_c1) is distinct from 'connected'
     or (select a.status from manywolf.wa_accounts a where a.id = v_c2) is distinct from 'pending_qr'
     or (select a.status from manywolf.wa_accounts a where a.id = v_c3) is distinct from 'connected'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w2) then
    raise exception 'FALHOU b1: mudou conta que não devia';
  end if;
  v_b := manywolf.mark_wa_account_missing(v_c1, v_i1);
  if v_b is not true
     or (select a.status || '|' || a.status_reason from manywolf.wa_accounts a where a.id = v_c1)
        is distinct from 'disconnected|instance_missing'
     or (select a.status_event_at from manywolf.wa_accounts a where a.id = v_c1) < now() - interval '1 minute'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w2) <> 1
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w2 and n.kind = 'wa_account_disconnected' and n.user_id is null
           and n.body = 'Um número de WhatsApp desconectou. Leia o QR Code de novo para reconectar.') <> 1 then
    raise exception 'FALHOU b2: conta sumida não desconectou com 1 aviso (%)', v_b;
  end if;
  if manywolf.mark_wa_account_missing(v_c1, v_i1) is not false
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w2) <> 1 then
    raise exception 'FALHOU b3: a repetição mudou ou avisou de novo';
  end if;

  -- c) versões e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('start_wa_connection', 'mark_wa_account_missing')) <> 2
     or not has_function_privilege('service_role', 'manywolf.mark_wa_account_missing(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.mark_wa_account_missing(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.mark_wa_account_missing(uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.start_wa_connection(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.start_wa_connection(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.start_wa_connection(uuid, uuid)', 'execute')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'mark_wa_account_missing' and p.prosecdef
                      and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU c: versões ou privilégios';
  end if;

  raise exception 'OK: B4.2i e L.39: vaga com a instância ainda não apagada não é reaproveitada; depois da limpeza volta com nome novo e o QR antigo não conecta a conta reaberta (instância desconhecida), o novo conecta; conta sumida da Evolution vira disconnected (instance_missing) com 1 aviso, sem repetir, e outra instância, pending_qr ou removida não mudam; versões e privilégios (rollback proposital)';
end
$$;
