-- Número de WhatsApp liberado ao conectar (B44, W111 e W112, 20270183120000). Antes dela: PENDENTE. Depois:
-- a) conectar (open da conta em pending_qr) libera: quando, o número e quem (o 1º admin do workspace, não o agente
--    mais antigo); wa_sync_released da instância true;
-- b) reconectar com outro número libera o novo (número e quem; a liberação do anterior sai);
-- c) wa_account_sync_revoke ainda desliga, e a reconexão do mesmo número (a Evolution reabre a cada ~50 min) não liga
--    de novo; open por novo QR depois do revoke libera;
-- d) conta removida não é tocada (em pending_qr e em disconnected);
-- e) outro workspace não é afetado; workspace sem admin conecta e fica filtrado (o check pede quem);
-- f) ingest_wa_event numa versão, security definer.
-- Usa 3 usuários que já existem em auth.users; tudo como postgres e desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u1 uuid; v_u2 uuid; v_u3 uuid;
  v_w uuid; v_w2 uuid; v_w3 uuid;
  v_a uuid; v_inst text;
  v_gone uuid; v_gone_inst text;
  v_gone2 uuid; v_gone2_inst text;
  v_b uuid; v_b_inst text;
  v_c uuid; v_c_inst text;
  v_p1 text := '5597' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_p2 text := '5596' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_p3 text := '5595' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_p4 text := '5594' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_p5 text := '5593' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_p6 text := '5592' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_n int := 0;
  v_e bigint;
  v_res jsonb;
  v_got text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosrc like '%B44 (W111%') then
    raise exception 'PENDENTE: número de WhatsApp liberado ao conectar ainda não aplicado (antes da 20270183120000)';
  end if;
  select u.id into v_u1 from auth.users u order by u.created_at, u.id limit 1;
  select u.id into v_u2 from auth.users u order by u.created_at, u.id offset 1 limit 1;
  select u.id into v_u3 from auth.users u order by u.created_at, u.id offset 2 limit 1;
  if v_u3 is null then raise exception 'FALHOU: menos de 3 usuários em auth.users para o teste'; end if;

  -- W: agente mais antigo (u1), depois 2 admins (u2 e u3); W2: admin u1; W3: só agente
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role, created_at) values
    (v_w, v_u1, 'agent', now() - interval '3 days'), (v_w, v_u3, 'admin', now() - interval '1 day'),
    (v_w, v_u2, 'admin', now() - interval '2 days'), (v_w2, v_u1, 'admin', now() - interval '1 day'),
    (v_w3, v_u2, 'agent', now() - interval '1 day');

  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'pending_qr', now() - interval '1 hour')
  returning id, evolution_instance into v_a, v_inst;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at, removed_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'pending_qr', now() - interval '1 hour', now())
  returning id, evolution_instance into v_gone, v_gone_inst;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at, removed_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', now() - interval '1 hour', now())
  returning id, evolution_instance into v_gone2, v_gone2_inst;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
    status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_p5, now(), now() - interval '1 hour')
  returning id, evolution_instance into v_b, v_b_inst;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_w3, 'evolution', 'mw-' || gen_random_uuid(), 'pending_qr', now() - interval '1 hour')
  returning id, evolution_instance into v_c, v_c_inst;

  -- a) conectar libera em nome do 1º admin
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select a.status || '|' || a.phone || '|' || coalesce(a.sync_released_phone, '-') || '|'
         || coalesce(a.sync_released_by::text, '-') || '|' || (a.sync_released_at is not null)::text
  into v_got from manywolf.wa_accounts a where a.id = v_a;
  if v_res->>'result' is distinct from 'processed'
     or v_got is distinct from 'connected|' || v_p1 || '|' || v_p1 || '|' || v_u2::text || '|true'
     or not manywolf.wa_sync_released(v_inst) then
    raise exception 'FALHOU a: conectar não liberou: % [%]', v_res, v_got;
  end if;

  -- b) reconectar com outro número libera o novo
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p2 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select a.phone || '|' || coalesce(a.sync_released_phone, '-') || '|' || coalesce(a.sync_released_by::text, '-')
  into v_got from manywolf.wa_accounts a where a.id = v_a;
  if v_res->>'result' is distinct from 'processed'
     or v_got is distinct from v_p2 || '|' || v_p2 || '|' || v_u2::text
     or not manywolf.wa_sync_released(v_inst) then
    raise exception 'FALHOU b: outro número não liberou: % [%]', v_res, v_got;
  end if;

  -- c) revoke desliga; a reconexão do mesmo número não liga de novo
  v_res := manywolf.wa_account_sync_revoke(v_a, v_u1);
  if v_res - 'revoked_at' is distinct from jsonb_build_object('wa_account_id', v_a, 'workspace_id', v_w)
     or manywolf.wa_sync_released(v_inst) then
    raise exception 'FALHOU c1: revoke %', v_res;
  end if;
  for i in 1..2 loop
    v_n := v_n + 1;
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
      'data', jsonb_build_object('state', 'open', 'wuid', v_p2 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
    returning id into v_e;
    v_res := manywolf.ingest_wa_event(v_e);
    if v_res->>'result' is distinct from 'processed' or manywolf.wa_sync_released(v_inst)
       or (select num_nonnulls(a.sync_released_at, a.sync_released_by, a.sync_released_phone)
           from manywolf.wa_accounts a where a.id = v_a) <> 0 then
      raise exception 'FALHOU c2: reconexão do mesmo número religou depois do revoke: %', v_res;
    end if;
  end loop;
  -- novo QR (start_wa_connection põe em pending_qr) e open: libera de novo
  update manywolf.wa_accounts a set status = 'pending_qr', status_event_at = now() + v_n * interval '1 minute'
  where a.id = v_a;
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p2 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed' or not manywolf.wa_sync_released(v_inst) then
    raise exception 'FALHOU c3: novo QR depois do revoke não liberou: %', v_res;
  end if;

  -- d) conta removida não é tocada
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_gone_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p3 || '@s.whatsapp.net')), now() + v_n * interval '1 minute');
  perform manywolf.ingest_wa_event(e.id) from manywolf.webhook_events e
  where e.provider = 'evolution' and e.event_id = v_tag || ':' || v_n;
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_gone2_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p4 || '@s.whatsapp.net')), now() + v_n * interval '1 minute');
  perform manywolf.ingest_wa_event(e.id) from manywolf.webhook_events e
  where e.provider = 'evolution' and e.event_id = v_tag || ':' || v_n;
  if exists (select 1 from manywolf.wa_accounts a where a.id in (v_gone, v_gone2)
             and num_nonnulls(a.sync_released_at, a.sync_released_by, a.sync_released_phone) <> 0)
     or manywolf.wa_sync_released(v_gone_inst) or manywolf.wa_sync_released(v_gone2_inst) then
    raise exception 'FALHOU d: conta removida liberada';
  end if;

  -- e) outro workspace não é afetado; workspace sem admin fica filtrado
  if (select num_nonnulls(a.sync_released_at, a.sync_released_by, a.sync_released_phone)
      from manywolf.wa_accounts a where a.id = v_b) <> 0 or manywolf.wa_sync_released(v_b_inst) then
    raise exception 'FALHOU e1: outro workspace afetado';
  end if;
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_c_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p6 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or (select a.status || '|' || num_nonnulls(a.sync_released_at, a.sync_released_by, a.sync_released_phone)
         from manywolf.wa_accounts a where a.id = v_c) is distinct from 'connected|0'
     or manywolf.wa_sync_released(v_c_inst) then
    raise exception 'FALHOU e2: workspace sem admin: %', v_res;
  end if;

  -- f) versões
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef) <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1 then
    raise exception 'FALHOU f: versões da ingest_wa_event';
  end if;

  raise exception 'OK: B44: conectar libera em nome do 1º admin; outro número libera o novo; revoke desliga e a reconexão do mesmo número não religa, novo QR religa; conta removida e outro workspace intocados; sem admin fica filtrado; 1 versão (rollback proposital)';
end
$$;
