-- Desconectar e remover número (B4.2j, 20261101120000). Antes dela: nada a conferir. Depois: begin e finish da ação
-- (workspace errado e ação inválida; disconnect grava a marca; close do logout antes do finish grava manual_disconnect
-- sem aviso; finish grava manual_disconnect; close depois não troca o motivo; repetição already_disconnected; Evolution
-- que falhou só limpa a marca; marca velha não vale; remove só de disconnected; removida some de begin, finish,
-- start_wa_connection, aceite de risco, pedido de sincronização e da leitura do membro; vaga removida não é
-- reaproveitada; desconectar libera a vaga do limite de 3); só service_role executa as novas; colunas novas ocultas.
-- Cada chamada num comando e a leitura no seguinte (o subselect do mesmo comando lê o snapshot de antes da chamada).
-- O usuário é um que já existe em auth.users. Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_pa text := '5590' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pb text := '5589' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a uuid; v_b uuid; v_c uuid; v_d uuid; v_f uuid; v_g uuid; v_h uuid;
  v_ia text; v_ib text;
  v_e bigint;
  v_res jsonb;
  v_txt text;
  v_n int;
  v_ok boolean;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'begin_wa_account_action') then
    raise exception 'PENDENTE: desconectar e remover número ainda não aplicado (antes da 20261101120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- 0) w1 com A e B connected e C pending_qr; w2 sem conta
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  select r.wa_account_id, r.evolution_instance into v_a, v_ia from manywolf.start_wa_connection(v_w1, null) r;
  select r.wa_account_id, r.evolution_instance into v_b, v_ib from manywolf.start_wa_connection(v_w1, null) r;
  select r.wa_account_id into v_c from manywolf.start_wa_connection(v_w1, null) r;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':openA', jsonb_build_object('event', 'connection.update', 'instance', v_ia,
    'data', jsonb_build_object('state', 'open', 'wuid', v_pa || '@s.whatsapp.net')), now())
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':openB', jsonb_build_object('event', 'connection.update', 'instance', v_ib,
    'data', jsonb_build_object('state', 'open', 'wuid', v_pb || '@s.whatsapp.net')), now())
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_accounts a where a.id in (v_a, v_b) and a.status = 'connected') <> 2
     or (select a.status from manywolf.wa_accounts a where a.id = v_c) is distinct from 'pending_qr' then
    raise exception 'FALHOU 0: A e B connected, C pending_qr';
  end if;

  -- 1) workspace errado: not_found; ação inválida: 22023
  v_res := manywolf.begin_wa_account_action(v_w2, v_a, 'disconnect');
  if v_res->>'result' is distinct from 'not_found' or v_res->>'evolution_instance' is not null then
    raise exception 'FALHOU 1: workspace errado %', v_res;
  end if;
  v_ok := false;
  begin
    perform manywolf.begin_wa_account_action(v_w1, v_a, 'connect');
  exception when sqlstate '22023' then
    v_ok := true;
  end;
  if not v_ok then raise exception 'FALHOU 1: ação inválida sem 22023'; end if;
  if (select a.disconnect_requested_at from manywolf.wa_accounts a where a.id = v_a) is not null then
    raise exception 'FALHOU 1: marca gravada sem begin válido';
  end if;

  -- 2) begin disconnect de A: ok com a instância e a marca; o status não muda
  v_res := manywolf.begin_wa_account_action(v_w1, v_a, 'disconnect');
  if v_res is distinct from jsonb_build_object('result', 'ok', 'evolution_instance', v_ia)
     or (select a.disconnect_requested_at from manywolf.wa_accounts a where a.id = v_a) is null
     or (select a.status from manywolf.wa_accounts a where a.id = v_a) is distinct from 'connected' then
    raise exception 'FALHOU 2: begin disconnect %', v_res;
  end if;

  -- 3) o close do próprio logout chega antes do finish: manual_disconnect, sem aviso no sino
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':closeA', jsonb_build_object('event', 'connection.update', 'instance', v_ia,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now())
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed' or v_res->>'reason' is distinct from 'manual_disconnect'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a) is distinct from 'disconnected'
     or (select a.status_reason from manywolf.wa_accounts a where a.id = v_a) is distinct from 'manual_disconnect'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_account_disconnected') then
    raise exception 'FALHOU 3: close do logout antes do finish %', v_res;
  end if;

  -- 4) finish com sucesso: manual_disconnect e a marca limpa
  v_txt := manywolf.finish_wa_account_action(v_w1, v_a, 'disconnect', true);
  if v_txt is distinct from 'disconnected'
     or (select a.status_reason from manywolf.wa_accounts a where a.id = v_a) is distinct from 'manual_disconnect'
     or (select a.disconnect_requested_at from manywolf.wa_accounts a where a.id = v_a) is not null then
    raise exception 'FALHOU 4: finish disconnect %', v_txt;
  end if;

  -- 5) close que chega depois: ignorado, o motivo não muda, sem aviso; disconnect de novo: already_disconnected
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':closeA2', jsonb_build_object('event', 'connection.update', 'instance', v_ia,
    'data', jsonb_build_object('state', 'close', 'statusReason', 428)), now() + interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'ignored' or v_res->>'reason' is distinct from 'account_disconnected'
     or (select a.status_reason from manywolf.wa_accounts a where a.id = v_a) is distinct from 'manual_disconnect'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_account_disconnected') then
    raise exception 'FALHOU 5: close depois trocou o motivo %', v_res;
  end if;
  v_res := manywolf.begin_wa_account_action(v_w1, v_a, 'disconnect');
  if v_res->>'result' is distinct from 'already_disconnected' then
    raise exception 'FALHOU 5: disconnect repetido %', v_res;
  end if;

  -- 6) remove só de disconnected: B connected e C pending_qr recusados (begin e finish)
  v_res := manywolf.begin_wa_account_action(v_w1, v_b, 'remove');
  if v_res->>'result' is distinct from 'not_disconnected' then
    raise exception 'FALHOU 6: remove de connected %', v_res;
  end if;
  v_res := manywolf.begin_wa_account_action(v_w1, v_c, 'remove');
  v_txt := manywolf.finish_wa_account_action(v_w1, v_c, 'remove', true);
  if v_res->>'result' is distinct from 'not_disconnected' or v_txt is distinct from 'not_disconnected'
     or (select a.removed_at from manywolf.wa_accounts a where a.id = v_c) is not null then
    raise exception 'FALHOU 6: remove de pending_qr % %', v_res, v_txt;
  end if;

  -- 7) Evolution falhou no disconnect de C: só a marca é limpa, o status fica
  v_res := manywolf.begin_wa_account_action(v_w1, v_c, 'disconnect');
  v_txt := manywolf.finish_wa_account_action(v_w1, v_c, 'disconnect', false);
  if v_res->>'result' is distinct from 'ok' or v_txt is distinct from 'cleared'
     or (select a.status from manywolf.wa_accounts a where a.id = v_c) is distinct from 'pending_qr'
     or (select a.disconnect_requested_at from manywolf.wa_accounts a where a.id = v_c) is not null then
    raise exception 'FALHOU 7: falha da Evolution % %', v_res, v_txt;
  end if;

  -- 8) marca velha (pedido abandonado há 5 min) não vale: close de B segue o caminho normal, com aviso
  update manywolf.wa_accounts a set disconnect_requested_at = now() - interval '5 minutes' where a.id = v_b;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':closeB', jsonb_build_object('event', 'connection.update', 'instance', v_ib,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now())
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed' or v_res->>'reason' is not null
     or (select a.status_reason from manywolf.wa_accounts a where a.id = v_b) is distinct from '401'
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'wa_account_disconnected') <> 1 then
    raise exception 'FALHOU 8: marca velha valeu %', v_res;
  end if;

  -- 9) remove de A (disconnected): removed_at e evolution_deleted_at; depois some de begin, finish e start
  v_res := manywolf.begin_wa_account_action(v_w1, v_a, 'remove');
  v_txt := manywolf.finish_wa_account_action(v_w1, v_a, 'remove', true);
  if v_res is distinct from jsonb_build_object('result', 'ok', 'evolution_instance', v_ia) or v_txt <> 'removed'
     or (select a.removed_at from manywolf.wa_accounts a where a.id = v_a) is null
     or (select a.evolution_deleted_at from manywolf.wa_accounts a where a.id = v_a) is null then
    raise exception 'FALHOU 9: remove % %', v_res, v_txt;
  end if;
  v_res := manywolf.begin_wa_account_action(v_w1, v_a, 'remove');
  v_txt := manywolf.finish_wa_account_action(v_w1, v_a, 'remove', true);
  v_ok := manywolf.begin_wa_account_action(v_w1, v_a, 'disconnect')->>'result' = 'not_found';
  if v_res->>'result' is distinct from 'not_found' or v_txt is distinct from 'not_found' or not v_ok then
    raise exception 'FALHOU 9: removida ainda achada % %', v_res, v_txt;
  end if;
  select r.result into v_txt from manywolf.start_wa_connection(v_w1, v_a) r;
  if v_txt is distinct from 'not_found' then
    raise exception 'FALHOU 9: start_wa_connection pela removida %', v_txt;
  end if;

  -- 10) vaga removida não é reaproveitada: D qr_expired sem número, removida; o próximo start cria conta nova
  select r.wa_account_id into v_d from manywolf.start_wa_connection(v_w1, null) r;
  update manywolf.wa_accounts a set status = 'disconnected', status_reason = 'qr_expired', status_event_at = now()
  where a.id = v_d;
  v_txt := manywolf.finish_wa_account_action(v_w1, v_d, 'remove', true);
  select r.wa_account_id, r.result into v_f, v_txt from manywolf.start_wa_connection(v_w1, null) r;
  if v_txt is distinct from 'created' or v_f = v_d then
    raise exception 'FALHOU 10: vaga removida reaproveitada (%)', v_txt;
  end if;

  -- 11) limite de 3 (C e F pending_qr): G cabe, o 4º não; desconectar G libera a vaga
  select r.wa_account_id into v_g from manywolf.start_wa_connection(v_w1, null) r;
  select r.result into v_txt from manywolf.start_wa_connection(v_w1, null) r;
  if v_g is null or v_txt is distinct from 'limit_reached' then
    raise exception 'FALHOU 11: limite com 3 ativos (%)', v_txt;
  end if;
  v_res := manywolf.begin_wa_account_action(v_w1, v_g, 'disconnect');
  v_txt := manywolf.finish_wa_account_action(v_w1, v_g, 'disconnect', true);
  select r.wa_account_id, r.result into v_h, v_txt from manywolf.start_wa_connection(v_w1, null) r;
  if v_txt is distinct from 'created' or v_h is null then
    raise exception 'FALHOU 11: desconectar não liberou a vaga (%)', v_txt;
  end if;

  -- 12) leitura do membro (viewer): a removida some, as outras aparecem
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from manywolf.wa_accounts a where a.workspace_id = v_w1 and a.id in (v_a, v_d);
  reset role;
  if v_n <> 0 then raise exception 'FALHOU 12: removida visível ao membro (%)', v_n; end if;
  set local role authenticated;
  select count(*) into v_n from manywolf.wa_accounts a where a.workspace_id = v_w1 and a.id in (v_b, v_c, v_f, v_g, v_h);
  reset role;
  if v_n <> 5 then raise exception 'FALHOU 12: contas não removidas visíveis (% de 5)', v_n; end if;

  -- 13) aceite de risco e pedido de sincronização pela removida, como admin: P0002 (como inexistente)
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin
    perform manywolf.accept_wa_private_send_risk(v_a, 'v1');
    raise exception 'FALHOU 13: aceite na removida';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.request_wa_group_sync(v_a);
    raise exception 'FALHOU 13: sincronização na removida';
  exception when sqlstate 'P0002' then null;
  end;
  reset role;

  -- 14) permissões e colunas ocultas
  if has_function_privilege('anon', 'manywolf.begin_wa_account_action(uuid, uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.begin_wa_account_action(uuid, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.finish_wa_account_action(uuid, uuid, text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.finish_wa_account_action(uuid, uuid, text, boolean)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.begin_wa_account_action(uuid, uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.finish_wa_account_action(uuid, uuid, text, boolean)', 'execute')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'removed_at', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'disconnect_requested_at', 'SELECT') then
    raise exception 'FALHOU 14: permissões';
  end if;

  raise exception 'OK: B4.2j: workspace errado not_found e ação inválida 22023; disconnect grava a marca, close do logout antes do finish dá manual_disconnect sem aviso, finish grava manual_disconnect, close depois não troca o motivo, repetição already_disconnected; Evolution que falhou só limpa a marca; marca velha não vale (motivo da Evolution e aviso); remove só de disconnected; removida some de begin, finish, start_wa_connection, aceite, sincronização e da leitura do membro; vaga removida não é reaproveitada; 4º recusado e desconectar libera a vaga; só service_role executa as novas e as colunas novas ficam ocultas (rollback proposital)';
end
$$;
