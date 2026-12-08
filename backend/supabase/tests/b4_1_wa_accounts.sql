-- WhatsApp pela Evolution (B4.1): start_wa_connection (created, limite de 3 fora de disconnected, disconnected voltando
-- no limite, pending, reconnecting, already_connected, outro workspace e inexistente not_found, workspace nulo);
-- ingest_wa_event de connection.update (open conecta e grava número e nome, repetição already_done, evento mais velho
-- e connecting sem efeito, close de connected avisa uma vez, close de pending_qr não avisa, refused com qr_limit, open
-- em disconnected ignorado; número connected em outro workspace: disconnected com o motivo, 1 aviso, logout_instance,
-- retry do job com a instância, close do logout sem trocar o motivo, reconectar tira a instância; o mesmo em outra conta
-- deste workspace), mensagens (contato por telefone
-- com o pushName, fromMe sem nome, mesmo telefone mesmo contato, @lid sem telefone, conta desconectada ignorada),
-- messages.update ignored, groups.upsert com o nome, group-participants.update (add com objeto e texto, @lid sem
-- contato, remove, evento mais velho não reativa, repetição sem linha nova, grupo criado pelo evento, promote só
-- com is_admin desde a B4.2b), instância desconhecida, evento do Instagram not_found; RLS, colunas, permissões, versões e índice do
-- número; store_wa_webhook_event (evento e job juntos, reenvio sem duplicar, job recusado desfaz o evento);
-- accept_wa_private_send_risk (papéis, outro workspace, cloud_api, versão inválida, gravação única).
-- B4.1b (20261005170000): comparações anuláveis com is distinct from; contato pelo telefone com e sem o 9 (canal
-- existente sem o lock do workspace, contato importado ganha o canal, dois contatos com a mesma chave dão contato novo
-- e 1 aviso); instância desconhecida sem evento nem job e job com o workspace da conta; aceite sem FK e com o e-mail
-- fora do select; pending_qr parado há mais de 15 min expira sem aviso e é reaproveitado, o de 14 min fica.
-- O usuário é um que já existe em auth.users, viewer de w1 (admin só na seção 9). Os eventos são linhas do teste; nada
-- chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_p1 text := '5599' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pc text := '5598' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pd text := '5597' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pe text := '5596' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pf text := '5595' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pg text := '5594' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_g1 text := '1203' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') || '@g.us';
  v_g2 text := '1204' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') || '@g.us';
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_a1 uuid; v_a2 uuid; v_a3 uuid; v_a4 uuid; v_b1 uuid;
  v_i1 text; v_i2 text; v_i4 text; v_ib text;
  v_row record;
  v_acc manywolf.wa_accounts;
  v_res jsonb;
  v_e bigint;
  v_e_open bigint;
  v_e_remove bigint;
  v_next bigint;
  v_cloud uuid;
  v_role text;
  v_terms text;
  v_n int;
  v_k1 uuid;
  v_k2 uuid;
  v_gp manywolf.wa_group_participants;
  v_err text;
  v_w3 uuid; v_w4 uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_c4 uuid;
  v_x1 uuid; v_x2 uuid; v_x3 uuid;
  v_lock bigint;
  v_n8 text; v_m8 text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');

  -- 1) start_wa_connection: 3 contas novas, a 4ª recusada; disconnected libera a vaga e não volta no limite
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  if v_row.result is distinct from 'created' or v_row.evolution_instance is distinct from 'mw-' || v_row.wa_account_id::text then
    raise exception 'FALHOU 1: conta nova %', v_row;
  end if;
  v_a1 := v_row.wa_account_id;
  v_i1 := v_row.evolution_instance;
  select * into v_acc from manywolf.wa_accounts a where a.id = v_a1;
  if v_acc.workspace_id is distinct from v_w1 or v_acc.provider is distinct from 'evolution' or v_acc.status is distinct from 'pending_qr' or v_acc.phone is not null then
    raise exception 'FALHOU 1: linha da conta nova';
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  v_a2 := v_row.wa_account_id;
  v_i2 := v_row.evolution_instance;
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  v_a3 := v_row.wa_account_id;
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  if v_row.result is distinct from 'limit_reached' or v_row.wa_account_id is not null
     or (select count(*) from manywolf.wa_accounts a where a.workspace_id = v_w1) <> 3 then
    raise exception 'FALHOU 1: 4ª conta passou do limite %', v_row;
  end if;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_a3;
  select * into v_row from manywolf.start_wa_connection(v_w1, null);
  if v_row.result is distinct from 'created' then raise exception 'FALHOU 1: vaga da disconnected %', v_row; end if;
  v_a4 := v_row.wa_account_id;
  v_i4 := v_row.evolution_instance;
  select * into v_row from manywolf.start_wa_connection(v_w1, v_a3);
  if v_row.result is distinct from 'limit_reached'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a3) is distinct from 'disconnected' then
    raise exception 'FALHOU 1: disconnected voltou com 3 ativas %', v_row;
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w1, v_a1);
  if v_row.result is distinct from 'pending' or v_row.wa_account_id is distinct from v_a1 or v_row.evolution_instance is distinct from v_i1 then
    raise exception 'FALHOU 1: pending %', v_row;
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w2, v_a1);
  if v_row.result is distinct from 'not_found' or v_row.wa_account_id is not null then
    raise exception 'FALHOU 1: conta de outro workspace %', v_row;
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w1, gen_random_uuid());
  if v_row.result is distinct from 'not_found' then raise exception 'FALHOU 1: conta inexistente %', v_row; end if;
  begin
    perform manywolf.start_wa_connection(null, null);
    raise exception 'FALHOU 1: workspace nulo aceito';
  exception when sqlstate '22023' then null;
  end;
  select * into v_row from manywolf.start_wa_connection(v_w2, null);
  v_b1 := v_row.wa_account_id;
  v_ib := v_row.evolution_instance;

  -- 2) connection.update. start_wa_connection gravou status_event_at = now(); evento com received_at depois aplica
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open1', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('instance', v_i1, 'state', 'open', 'statusReason', 200,
      'wuid', v_p1 || '@s.whatsapp.net', 'profileName', 'Loja Teste')), now() + interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select * into v_acc from manywolf.wa_accounts a where a.id = v_a1;
  if v_res->>'result' is distinct from 'processed' or (v_res->>'workspace_id')::uuid is distinct from v_w1 or (v_res->>'wa_account_id')::uuid is distinct from v_a1
     or v_acc.status is distinct from 'connected' or v_acc.phone is distinct from v_p1 or v_acc.profile_name is distinct from 'Loja Teste'
     or v_acc.connected_at is distinct from now() + interval '1 minute' or v_acc.status_reason is not null then
    raise exception 'FALHOU 2: open %', v_res;
  end if;
  if manywolf.ingest_wa_event(v_e)->>'result' is distinct from 'already_done'
     or (select e.status from manywolf.webhook_events e where e.id = v_e) is distinct from 'processed' then
    raise exception 'FALHOU 2: repetição do open';
  end if;

  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':velho', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now() - interval '1 hour')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'ignored' or v_res->>'reason' is distinct from 'stale'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'connected' then
    raise exception 'FALHOU 2: close mais velho que o open %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':connecting', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'connecting', 'statusReason', 200)), now() + interval '2 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'connecting' or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'connected' then
    raise exception 'FALHOU 2: connecting mudou o status %', v_res;
  end if;

  -- queda definitiva de connected: disconnected com o statusReason e 1 aviso
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':close1', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now() + interval '3 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select * into v_acc from manywolf.wa_accounts a where a.id = v_a1;
  if v_res->>'result' is distinct from 'processed' or v_acc.status is distinct from 'disconnected' or v_acc.status_reason is distinct from '401'
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'wa_account_disconnected' and n.user_id is null
           and n.body = 'Um número de WhatsApp desconectou. Leia o QR Code de novo para reconectar.') <> 1 then
    raise exception 'FALHOU 2: close de connected %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open-depois', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + interval '4 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'account_disconnected'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'disconnected' then
    raise exception 'FALHOU 2: open em disconnected %', v_res;
  end if;

  -- close de pending_qr (w2) não avisa; refused grava qr_limit
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':closeb', jsonb_build_object('event', 'connection.update', 'instance', v_ib,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now() + interval '3 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select a.status from manywolf.wa_accounts a where a.id = v_b1) is distinct from 'disconnected'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w2) then
    raise exception 'FALHOU 2: close de pending_qr';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':refused', jsonb_build_object('event', 'connection.update', 'instance', v_i4,
    'data', jsonb_build_object('state', 'refused', 'statusReason', 428)), now() + interval '3 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  select * into v_acc from manywolf.wa_accounts a where a.id = v_a4;
  if v_acc.status is distinct from 'disconnected' or v_acc.status_reason is distinct from 'qr_limit' then
    raise exception 'FALHOU 2: refused';
  end if;

  -- reconectar: a1 volta a pending_qr (status_event_at = now()) e o open seguinte conecta
  select * into v_row from manywolf.start_wa_connection(v_w1, v_a1);
  if v_row.result is distinct from 'reconnecting' or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'pending_qr' then
    raise exception 'FALHOU 2: reconnecting %', v_row;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open2', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net', 'profileName', 'Loja Teste')),
    now() + interval '5 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  select * into v_row from manywolf.start_wa_connection(v_w1, v_a1);
  if (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'connected' or v_row.result is distinct from 'already_connected' then
    raise exception 'FALHOU 2: reconexão %', v_row;
  end if;

  -- o mesmo número (connected em w1) lido no QR de outro workspace: não conecta, disconnected com o motivo, 1 aviso e a
  -- instância para o logout do worker; o retry do job recebe a instância de novo; o close do logout não troca o motivo
  select * into v_row from manywolf.start_wa_connection(v_w2, v_b1);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':openb', jsonb_build_object('event', 'connection.update', 'instance', v_ib,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || ':12@s.whatsapp.net')), now() + interval '6 minutes')
  returning id into v_e_open;
  v_res := manywolf.ingest_wa_event(v_e_open);
  select * into v_acc from manywolf.wa_accounts a where a.id = v_b1;
  if v_row.result is distinct from 'reconnecting' or v_res->>'result' is distinct from 'processed' or v_res->>'reason' is distinct from 'number_in_use'
     or v_res->>'logout_instance' is distinct from v_ib or v_acc.status is distinct from 'disconnected'
     or v_acc.status_reason is distinct from 'número já conectado em outro workspace' or v_acc.phone is not null
     or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'connected'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w2) <> 1
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w2 and n.kind = 'wa_number_in_use' and n.user_id is null
           and n.body = 'O número lido no QR Code não foi conectado: número já conectado em outro workspace.') <> 1 then
    raise exception 'FALHOU 2: número de outro workspace %', v_res;
  end if;
  v_res := manywolf.ingest_wa_event(v_e_open);
  if v_res->>'result' is distinct from 'already_done' or v_res->>'reason' is distinct from 'number_in_use' or v_res->>'logout_instance' is distinct from v_ib
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w2) <> 1 then
    raise exception 'FALHOU 2: retry do logout %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':closeb-logout', jsonb_build_object('event', 'connection.update', 'instance', v_ib,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now() + interval '6 minutes 30 seconds')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'account_disconnected'
     or (select a.status_reason from manywolf.wa_accounts a where a.id = v_b1) is distinct from 'número já conectado em outro workspace' then
    raise exception 'FALHOU 2: close do logout trocou o motivo %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':msgb', jsonb_build_object('event', 'messages.upsert', 'instance', v_ib,
    'data', jsonb_build_object('key', jsonb_build_object('id', 'MB1', 'remoteJid', v_pc || '@s.whatsapp.net',
      'fromMe', false), 'pushName', 'Maria')), now() + interval '7 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'account_disconnected'
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w2) then
    raise exception 'FALHOU 2: mensagem de conta desconectada %', v_res;
  end if;
  -- reconectar troca o status_event_at: o retry do job já não recebe a instância
  select * into v_row from manywolf.start_wa_connection(v_w2, v_b1);
  v_res := manywolf.ingest_wa_event(v_e_open);
  if v_row.result is distinct from 'reconnecting' or v_res->>'result' is distinct from 'already_done' or v_res->>'logout_instance' is not null then
    raise exception 'FALHOU 2: retry depois de reconectar %', v_res;
  end if;

  -- o mesmo número no QR de outra conta deste workspace (a2, pending_qr): mesmo bloqueio, motivo deste workspace
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':opena2', jsonb_build_object('event', 'connection.update', 'instance', v_i2,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + interval '6 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select * into v_acc from manywolf.wa_accounts a where a.id = v_a2;
  if v_res->>'reason' is distinct from 'number_in_use' or v_res->>'logout_instance' is distinct from v_i2 or v_acc.status is distinct from 'disconnected'
     or v_acc.status_reason is distinct from 'número já conectado neste workspace'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'connected'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_number_in_use') <> 1 then
    raise exception 'FALHOU 2: número de outra conta deste workspace %', v_res;
  end if;

  -- 3) mensagens de a1: contato por telefone; o pushName só de quem manda
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':m1', jsonb_build_object('event', 'messages.upsert', 'instance', v_i1,
    'data', jsonb_build_object('key', jsonb_build_object('id', 'M1', 'remoteJid', v_pc || '@s.whatsapp.net',
      'fromMe', false), 'pushName', ' Maria ', 'message', jsonb_build_object('conversation', 'oi'))),
    now() + interval '7 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  v_k1 := (v_res->>'contact_id')::uuid;
  if v_res->>'result' is distinct from 'processed' or v_k1 is null
     or (select c.name from manywolf.contacts c where c.id = v_k1 and c.workspace_id = v_w1) is distinct from 'Maria'
     or (select c.phone from manywolf.contacts c where c.id = v_k1) is distinct from '+' || v_pc
     or (select count(*) from manywolf.contact_channels cc
         where cc.workspace_id = v_w1 and cc.channel = 'whatsapp' and cc.external_id = v_pc and cc.contact_id = v_k1) <> 1 then
    raise exception 'FALHOU 3: mensagem recebida %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':m2', jsonb_build_object('event', 'send.message', 'instance', v_i1,
    'data', jsonb_build_object('key', jsonb_build_object('id', 'M2', 'remoteJid', v_pc || '@s.whatsapp.net',
      'fromMe', true), 'pushName', 'Você')), now() + interval '8 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if (v_res->>'contact_id')::uuid is distinct from v_k1 or (select c.name from manywolf.contacts c where c.id = v_k1) is distinct from 'Maria' then
    raise exception 'FALHOU 3: enviada pela API %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':m3', jsonb_build_object('event', 'messages.upsert', 'instance', v_i1,
    'data', jsonb_build_object('key', jsonb_build_object('id', 'M3', 'remoteJid', v_pd || '@s.whatsapp.net',
      'fromMe', true), 'pushName', 'Você')), now() + interval '8 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  v_k2 := (v_res->>'contact_id')::uuid;
  if v_k2 is null or v_k2 = v_k1 or (select c.name from manywolf.contacts c where c.id = v_k2) is not null then
    raise exception 'FALHOU 3: enviada pelo celular %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':m4', jsonb_build_object('event', 'messages.upsert', 'instance', v_i1,
    'data', jsonb_build_object('key', jsonb_build_object('id', 'M4', 'remoteJid', '123456789012345@lid',
      'fromMe', false), 'pushName', 'Lid')), now() + interval '8 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'no_phone' then raise exception 'FALHOU 3: @lid %', v_res; end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':ack', jsonb_build_object('event', 'messages.update', 'instance', v_i1,
    'data', jsonb_build_object('keyId', 'M2', 'remoteJid', v_pc || '@s.whatsapp.net', 'fromMe', true,
      'status', 'READ')), now() + interval '9 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'ignored' or v_res->>'reason' is distinct from 'message_status'
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w1) <> 2 then
    raise exception 'FALHOU 3: messages.update %', v_res;
  end if;

  -- 4) grupos: nome pelo groups.upsert, entradas com objeto (Baileys 7) e texto, saída, evento mais velho
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':gup', jsonb_build_object('event', 'groups.upsert', 'instance', v_i1,
    'data', jsonb_build_array(jsonb_build_object('id', v_g1, 'subject', 'MW teste B4.1'))), now() + interval '9 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select g.subject from manywolf.wa_groups g where g.wa_account_id = v_a1 and g.group_jid = v_g1) is distinct from 'MW teste B4.1' then
    raise exception 'FALHOU 4: groups.upsert';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':add1', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'add', 'author', v_pc || '@s.whatsapp.net',
      'participants', jsonb_build_array(
        jsonb_build_object('id', v_pe || '@s.whatsapp.net'),
        jsonb_build_object('id', '223456789012345@lid', 'phoneNumber', v_pf || '@s.whatsapp.net'),
        jsonb_build_object('id', '323456789012345@lid')))), now() + interval '10 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or (select count(*) from manywolf.wa_group_events ge
         join manywolf.wa_groups g on g.id = ge.group_id
         where ge.webhook_event_id = v_e and ge.action = 'add' and g.group_jid = v_g1 and ge.workspace_id = v_w1
           and ge.author_jid = v_pc || '@s.whatsapp.net' and ge.occurred_at = now() + interval '10 minutes') <> 3
     or (select count(*) from manywolf.wa_group_events ge where ge.webhook_event_id = v_e and ge.contact_id is not null) <> 2
     or (select ge.phone from manywolf.wa_group_events ge
         where ge.webhook_event_id = v_e and ge.participant_jid = '223456789012345@lid') is distinct from v_pf
     or (select count(*) from manywolf.wa_group_participants gp
         where gp.workspace_id = v_w1 and gp.joined_at = now() + interval '10 minutes' and gp.left_at is null) <> 3
     or exists (select 1 from manywolf.wa_group_participants gp
                where gp.participant_jid = '323456789012345@lid' and (gp.phone is not null or gp.contact_id is not null))
     or (select count(*) from manywolf.contact_channels cc
         where cc.workspace_id = v_w1 and cc.channel = 'whatsapp' and cc.external_id in (v_pe, v_pf)) <> 2 then
    raise exception 'FALHOU 4: entrada com objeto %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':add2', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'add', 'participants', jsonb_build_array(v_pg || '@s.whatsapp.net'))),
    now() + interval '11 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select ge.phone from manywolf.wa_group_events ge where ge.webhook_event_id = v_e) is distinct from v_pg then
    raise exception 'FALHOU 4: entrada com texto';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':remove', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'remove', 'author', v_pe || '@s.whatsapp.net',
      'participants', jsonb_build_array(jsonb_build_object('id', v_pe || '@s.whatsapp.net')))),
    now() + interval '12 minutes')
  returning id into v_e_remove;
  perform manywolf.ingest_wa_event(v_e_remove);
  select gp.* into v_gp from manywolf.wa_group_participants gp
  join manywolf.wa_groups g on g.id = gp.group_id
  where g.group_jid = v_g1 and gp.participant_jid = v_pe || '@s.whatsapp.net';
  if v_gp.left_at is distinct from now() + interval '12 minutes' or v_gp.joined_at is distinct from now() + interval '10 minutes'
     or (select count(*) from manywolf.wa_group_events ge where ge.webhook_event_id = v_e_remove and ge.action = 'remove') <> 1 then
    raise exception 'FALHOU 4: saída';
  end if;
  -- entrada recebida antes da saída e processada depois: fica no histórico, o estado continua fora do grupo
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':add-velho', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'add',
      'participants', jsonb_build_array(jsonb_build_object('id', v_pe || '@s.whatsapp.net')))),
    now() + interval '11 minutes 30 seconds')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  select gp.* into v_gp from manywolf.wa_group_participants gp
  join manywolf.wa_groups g on g.id = gp.group_id
  where g.group_jid = v_g1 and gp.participant_jid = v_pe || '@s.whatsapp.net';
  if v_gp.left_at is distinct from now() + interval '12 minutes'
     or (select count(*) from manywolf.wa_group_events ge where ge.webhook_event_id = v_e) <> 1 then
    raise exception 'FALHOU 4: entrada mais velha reativou';
  end if;
  select count(*) into v_n from manywolf.wa_group_events ge where ge.workspace_id = v_w1;
  if manywolf.ingest_wa_event(v_e_remove)->>'result' is distinct from 'already_done'
     or (select count(*) from manywolf.wa_group_events ge where ge.workspace_id = v_w1) <> v_n or v_n <> 6 then
    raise exception 'FALHOU 4: repetição da saída (% eventos)', v_n;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':g2', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g2, 'action', 'add', 'participants', jsonb_build_array(v_pc || '@s.whatsapp.net'))),
    now() + interval '13 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a1 and g.group_jid = v_g2 and g.subject is null) <> 1
     or (select ge.contact_id from manywolf.wa_group_events ge where ge.webhook_event_id = v_e) is distinct from v_k1 then
    raise exception 'FALHOU 4: grupo criado pelo evento';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':promote', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'promote', 'participants', jsonb_build_array(v_pg || '@s.whatsapp.net'))),
    now() + interval '14 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  -- B4.2b (20261016120000): promote muda só is_admin, sem evento de entrada (detalhe em tests/b4_2b_wa_group_sync.sql)
  if v_res->>'result' is distinct from 'processed' or exists (select 1 from manywolf.wa_group_events ge where ge.webhook_event_id = v_e)
     or (select gp.is_admin from manywolf.wa_group_participants gp
         join manywolf.wa_groups g on g.id = gp.group_id
         where g.group_jid = v_g1 and gp.participant_jid = v_pg || '@s.whatsapp.net') is distinct from true then
    raise exception 'FALHOU 4: promote %', v_res;
  end if;

  -- 5) instância desconhecida e evento de outro provedor
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':desconhecida', jsonb_build_object('event', 'messages.upsert', 'instance', v_tag,
    'data', jsonb_build_object('key', jsonb_build_object('id', 'X1', 'remoteJid', v_pc || '@s.whatsapp.net'))), now())
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'reason' is distinct from 'unknown_instance' or v_res->>'workspace_id' is not null
     or (select e.status from manywolf.webhook_events e where e.id = v_e) is distinct from 'ignored' then
    raise exception 'FALHOU 5: instância desconhecida %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload)
  values ('instagram', v_tag || ':ig', '{}'::jsonb)
  returning id into v_e;
  if manywolf.ingest_wa_event(v_e)->>'result' is distinct from 'not_found'
     or (select e.status from manywolf.webhook_events e where e.id = v_e) is distinct from 'pending' then
    raise exception 'FALHOU 5: evento do Instagram';
  end if;

  -- 6) RLS: viewer de w1 vê as contas e os grupos de w1 e nada de w2; evolution_instance escondida; sem escrita
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if (select count(a.id) from manywolf.wa_accounts a where a.workspace_id in (v_w1, v_w2)) <> 4
     or exists (select 1 from manywolf.wa_accounts a where a.workspace_id = v_w2)
     or (select count(g.id) from manywolf.wa_groups g where g.workspace_id = v_w1) <> 2
     or (select count(gp.group_id) from manywolf.wa_group_participants gp where gp.workspace_id = v_w1) <> 5
     or (select count(ge.id) from manywolf.wa_group_events ge where ge.workspace_id = v_w1) <> 7 then
    raise exception 'FALHOU 6: leitura do viewer';
  end if;
  begin
    select a.evolution_instance into v_err from manywolf.wa_accounts a where a.id = v_a1;
    raise exception 'FALHOU 6: evolution_instance visível';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance) values (v_w1, 'evolution', v_tag);
    raise exception 'FALHOU 6: authenticated inseriu conta';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.start_wa_connection(v_w1, null);
    raise exception 'FALHOU 6: authenticated chamou start_wa_connection';
  exception when insufficient_privilege then null;
  end;
  reset role;
  set local role anon;
  begin
    select count(a.id) into v_n from manywolf.wa_accounts a;
    raise exception 'FALHOU 6: anon leu wa_accounts';
  exception when insufficient_privilege then null;
  end;
  reset role;

  -- 7) colunas, permissões e versões
  if has_column_privilege('authenticated', 'manywolf.wa_accounts', 'evolution_instance', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'status_event_at', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_accounts', 'status', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_accounts', 'phone', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_accounts', 'private_send_risk_accepted_at', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_accounts', 'private_send_risk_accepted_by', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_accounts', 'private_send_risk_terms_version', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'private_send_risk_accepted_at', 'UPDATE')
     or has_table_privilege('authenticated', 'manywolf.wa_group_events', 'insert')
     or has_table_privilege('anon', 'manywolf.wa_groups', 'select') then
    raise exception 'FALHOU 7: colunas e tabelas';
  end if;
  -- número bloqueado só enquanto connected
  if (select pg_get_indexdef(i.indexrelid) from pg_index i
      where i.indexrelid = 'manywolf.wa_accounts_provider_phone_key'::regclass)
     not like '%UNIQUE INDEX wa_accounts_provider_phone_key ON manywolf.wa_accounts USING btree (provider, phone) WHERE (status = ''connected''::text)' then
    raise exception 'FALHOU 7: índice do número';
  end if;
  if has_function_privilege('authenticated', 'manywolf.store_wa_webhook_event(text, jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.store_wa_webhook_event(text, jsonb)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.store_wa_webhook_event(text, jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.accept_wa_private_send_risk(uuid, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.accept_wa_private_send_risk(uuid, text)', 'execute') then
    raise exception 'FALHOU 7: permissões das RPCs novas';
  end if;
  if has_function_privilege('authenticated', 'manywolf.start_wa_connection(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.start_wa_connection(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.upsert_wa_contact(uuid, text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.upsert_wa_contact(uuid, text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.start_wa_connection(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.upsert_wa_contact(uuid, text, text)', 'execute') then
    raise exception 'FALHOU 7: permissões';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('start_wa_connection', 'ingest_wa_event', 'upsert_wa_contact',
      'store_wa_webhook_event', 'accept_wa_private_send_risk')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 5 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('start_wa_connection', 'ingest_wa_event', 'upsert_wa_contact',
                      'store_wa_webhook_event', 'accept_wa_private_send_risk')) <> 5 then
    raise exception 'FALHOU 7: versões';
  end if;

  -- 8) store_wa_webhook_event: evento e job juntos, reenvio sem duplicar, job recusado desfaz o evento
  v_e := manywolf.store_wa_webhook_event(v_tag || ':store',
    jsonb_build_object('event', 'connection.update', 'instance', v_i1));
  if v_e is null
     or (select count(*) from manywolf.webhook_events e
         where e.id = v_e and e.provider = 'evolution' and e.event_id = v_tag || ':store' and e.status = 'pending'
           and e.payload->>'instance' = v_i1) <> 1
     or (select count(*) from manywolf.jobs j
         where j.dedupe_key = 'wa_process_event:' || v_e and j.kind = 'wa_process_event' and j.status = 'pending'
           and j.workspace_id = v_w1 and j.payload = jsonb_build_object('webhook_event_id', v_e)) <> 1 then
    raise exception 'FALHOU 8: evento e job juntos';
  end if;
  if manywolf.store_wa_webhook_event(v_tag || ':store', jsonb_build_object('instance', v_i1)) is not null
     or (select count(*) from manywolf.webhook_events e where e.provider = 'evolution' and e.event_id = v_tag || ':store') <> 1
     or (select count(*) from manywolf.jobs j where j.payload = jsonb_build_object('webhook_event_id', v_e)) <> 1 then
    raise exception 'FALHOU 8: reenvio duplicou';
  end if;
  -- job dos próximos ids já existe: o insert do job falha e o evento não fica
  v_next := nextval(pg_get_serial_sequence('manywolf.webhook_events', 'id'));
  insert into manywolf.jobs (kind, payload, dedupe_key)
  select 'wa_process_event', '{}'::jsonb, 'wa_process_event:' || g from generate_series(v_next + 1, v_next + 50) g;
  begin
    perform manywolf.store_wa_webhook_event(v_tag || ':sem-job', jsonb_build_object('instance', v_i1));
    raise exception 'FALHOU 8: evento gravado com o job recusado';
  exception when unique_violation then null;
  end;
  if exists (select 1 from manywolf.webhook_events e where e.provider = 'evolution' and e.event_id = v_tag || ':sem-job') then
    raise exception 'FALHOU 8: evento ficou sem job';
  end if;
  begin
    perform manywolf.store_wa_webhook_event(' ', '{}'::jsonb);
    raise exception 'FALHOU 8: event_id vazio aceito';
  exception when sqlstate '22023' then null;
  end;

  -- 9) accept_wa_private_send_risk pelo usuário do teste: viewer, agent e editor 42501; admin grava uma vez
  insert into manywolf.wa_accounts (workspace_id, provider, status) values (v_w1, 'cloud_api', 'disconnected')
  returning id into v_cloud;
  foreach v_role in array array['viewer', 'agent', 'editor'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    begin
      perform manywolf.accept_wa_private_send_risk(v_a1, 'v1');
      raise exception 'FALHOU 9: % aceitou o risco', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin
    perform manywolf.accept_wa_private_send_risk(v_b1, 'v1');
    raise exception 'FALHOU 9: número de outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.accept_wa_private_send_risk(gen_random_uuid(), 'v1');
    raise exception 'FALHOU 9: número inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.accept_wa_private_send_risk(v_cloud, 'v1');
    raise exception 'FALHOU 9: cloud_api aceitou';
  exception when sqlstate '22023' then null;
  end;
  foreach v_terms in array array[null, ' ', repeat('v', 21)]::text[] loop
    begin
      perform manywolf.accept_wa_private_send_risk(v_a1, v_terms);
      raise exception 'FALHOU 9: versão % aceita', coalesce(v_terms, 'nula');
    exception when sqlstate '22023' then null;
    end;
  end loop;
  if not manywolf.accept_wa_private_send_risk(v_a1, 'v1') or manywolf.accept_wa_private_send_risk(v_a1, 'v2') then
    raise exception 'FALHOU 9: aceite do admin e repetição';
  end if;
  reset role;
  select * into v_acc from manywolf.wa_accounts a where a.id = v_a1;
  if v_acc.private_send_risk_accepted_at is distinct from now() or v_acc.private_send_risk_accepted_by is distinct from v_user
     or v_acc.private_send_risk_terms_version is distinct from 'v1'
     or v_acc.private_send_risk_accepted_email is distinct from (select u.email from auth.users u where u.id = v_user)
     or exists (select 1 from manywolf.wa_accounts a
                where a.workspace_id in (v_w1, v_w2) and a.id <> v_a1 and a.private_send_risk_accepted_at is not null) then
    raise exception 'FALHOU 9: campos do aceite';
  end if;

  -- 10) B4.1b (20261005170000). Cada chamada antes do IF que confere o resultado (snapshot de antes da chamada)
  -- (2) contato pelo telefone, num workspace novo: nada desta transação pegou o lock do workspace dele antes
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  v_lock := hashtextextended('mw_contact_import_ws:' || v_w3::text, 0);
  -- canal whatsapp existente: o mesmo contato, nome no vazio, e nenhum lock do workspace nesta sessão (pg_locks)
  insert into manywolf.contacts (workspace_id, phone) values (v_w3, '+' || v_pc) returning id into v_c1;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w3, v_c1, 'whatsapp', v_pc);
  v_c4 := manywolf.upsert_wa_contact(v_w3, v_pc, 'Ana');
  if v_c4 is distinct from v_c1
     or (select c.name from manywolf.contacts c where c.id = v_c1) is distinct from 'Ana'
     or exists (select 1 from pg_catalog.pg_locks l
                where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.objsubid = 1
                  and l.classid::bigint = ((v_lock >> 32) & 4294967295) and l.objid::bigint = (v_lock & 4294967295)) then
    raise exception 'FALHOU 10: canal existente (contato % ou lock do workspace)', v_c4;
  end if;
  -- contato importado com o 9 (+55 81 9 9xxxxxxx), WhatsApp sem o 9 (55 81 9xxxxxxx): ganha o canal, sem contato novo;
  -- o telefone do contato fica; agora com o lock do workspace (controle do caso acima)
  v_n8 := '9' || lpad((floor(random() * 1e7))::bigint::text, 7, '0');
  insert into manywolf.contacts (workspace_id, phone) values (v_w3, '+55819' || v_n8) returning id into v_c2;
  v_c4 := manywolf.upsert_wa_contact(v_w3, '5581' || v_n8, 'Bia');
  if v_c4 is distinct from v_c2
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w3) <> 2
     or (select count(*) from manywolf.contact_channels cc
         where cc.workspace_id = v_w3 and cc.contact_id = v_c2 and cc.channel = 'whatsapp'
           and cc.external_id = '5581' || v_n8) <> 1
     or (select c.phone from manywolf.contacts c where c.id = v_c2) is distinct from '+55819' || v_n8
     or (select c.name from manywolf.contacts c where c.id = v_c2) is distinct from 'Bia'
     or not exists (select 1 from pg_catalog.pg_locks l
                    where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.objsubid = 1
                      and l.classid::bigint = ((v_lock >> 32) & 4294967295)
                      and l.objid::bigint = (v_lock & 4294967295)) then
    raise exception 'FALHOU 10: contato importado com o 9 (contato %)', v_c4;
  end if;
  -- dois contatos com a mesma chave: não escolhe; contato novo do WhatsApp com o canal e 1 aviso; a repetição cai no
  -- canal novo, sem aviso novo
  v_m8 := '8' || lpad((floor(random() * 1e7))::bigint::text, 7, '0');
  insert into manywolf.contacts (workspace_id, phone) values (v_w3, '+55819' || v_m8), (v_w3, '+5581' || v_m8);
  v_c3 := manywolf.upsert_wa_contact(v_w3, '5581' || v_m8, null);
  if v_c3 is null
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w3) <> 5
     or (select cc.contact_id from manywolf.contact_channels cc
         where cc.workspace_id = v_w3 and cc.channel = 'whatsapp' and cc.external_id = '5581' || v_m8) is distinct from v_c3
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w3 and n.kind = 'wa_contact_ambiguous' and n.user_id is null
           and n.body = 'Um número de WhatsApp tem o mesmo telefone de mais de um contato. Junte os contatos repetidos.') <> 1 then
    raise exception 'FALHOU 10: dois contatos com o mesmo telefone (contato %)', v_c3;
  end if;
  v_c4 := manywolf.upsert_wa_contact(v_w3, '5581' || v_m8, null);
  if v_c4 is distinct from v_c3
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w3) <> 5
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w3) <> 1 then
    raise exception 'FALHOU 10: repetição do número ambíguo (contato %)', v_c4;
  end if;

  -- (3)(4) instância desconhecida (ou ausente): P0002, sem evento nem job; o job da instância conhecida tem o
  -- workspace da conta (seção 8)
  begin
    perform manywolf.store_wa_webhook_event(v_tag || ':sem-conta',
      jsonb_build_object('event', 'messages.upsert', 'instance', v_tag || '-x'));
    raise exception 'FALHOU 10: instância desconhecida gravada';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.store_wa_webhook_event(v_tag || ':sem-instancia', '{}'::jsonb);
    raise exception 'FALHOU 10: evento sem instância gravado';
  exception when sqlstate 'P0002' then null;
  end;
  if exists (select 1 from manywolf.webhook_events e
             where e.provider = 'evolution' and e.event_id in (v_tag || ':sem-conta', v_tag || ':sem-instancia')) then
    raise exception 'FALHOU 10: evento de instância desconhecida ficou';
  end if;

  -- (5) aceite sem FK para auth.users; e-mail fora do select de authenticated (o valor está na seção 9)
  if exists (select 1 from pg_catalog.pg_constraint c
             where c.conrelid = 'manywolf.wa_accounts'::regclass and c.contype = 'f'
               and c.confrelid = 'auth.users'::regclass)
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'private_send_risk_accepted_email', 'SELECT')
     or not has_column_privilege('service_role', 'manywolf.wa_accounts', 'private_send_risk_accepted_email', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_accounts', 'private_send_risk_accepted_by', 'SELECT') then
    raise exception 'FALHOU 10: autoria do aceite';
  end if;

  -- (6) pending_qr parado há mais de 15 min expira sem aviso e é reaproveitado pela conexão nova; o de 14 min fica e
  -- conta no limite
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  select r.wa_account_id into v_x1 from manywolf.start_wa_connection(v_w4, null) r;
  select r.wa_account_id into v_x2 from manywolf.start_wa_connection(v_w4, null) r;
  select r.wa_account_id into v_x3 from manywolf.start_wa_connection(v_w4, null) r;
  -- a B4.2i só reaproveita a vaga com a instância já apagada pela limpeza (evolution_deleted_at) e troca o nome dela
  update manywolf.wa_accounts a
  set status_event_at = now() - interval '20 minutes', created_at = now() - interval '20 minutes',
      evolution_deleted_at = now() where a.id = v_x1;
  update manywolf.wa_accounts a
  set status_event_at = now() - interval '16 minutes', created_at = now() - interval '16 minutes',
      evolution_deleted_at = now() where a.id = v_x2;
  update manywolf.wa_accounts a set status_event_at = now() - interval '14 minutes' where a.id = v_x3;
  select * into v_row from manywolf.start_wa_connection(v_w4, null);
  if v_row.result is distinct from 'reconnecting' or v_row.wa_account_id is distinct from v_x1
     or v_row.evolution_instance is distinct from (select a.evolution_instance from manywolf.wa_accounts a where a.id = v_x1)
     or v_row.evolution_instance not like 'mw-%'
     or (select a.status from manywolf.wa_accounts a where a.id = v_x1) is distinct from 'pending_qr'
     or (select a.status from manywolf.wa_accounts a where a.id = v_x2) is distinct from 'disconnected'
     or (select a.status_reason from manywolf.wa_accounts a where a.id = v_x2) is distinct from 'qr_expired'
     or (select a.status from manywolf.wa_accounts a where a.id = v_x3) is distinct from 'pending_qr'
     or (select count(*) from manywolf.wa_accounts a where a.workspace_id = v_w4) <> 3
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w4) then
    raise exception 'FALHOU 10: expiração e reaproveitamento %', v_row;
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w4, null);
  if v_row.result is distinct from 'reconnecting' or v_row.wa_account_id is distinct from v_x2 then
    raise exception 'FALHOU 10: 2ª expirada reaproveitada %', v_row;
  end if;
  select * into v_row from manywolf.start_wa_connection(v_w4, null);
  if v_row.result is distinct from 'limit_reached'
     or (select count(*) from manywolf.wa_accounts a where a.workspace_id = v_w4) <> 3 then
    raise exception 'FALHOU 10: limite com as reaproveitadas %', v_row;
  end if;
  -- pending_qr parado pedido pelo id: expira e volta como reconnecting (2 ativas, cabe no limite), ainda sem aviso
  update manywolf.wa_accounts a set status_event_at = now() - interval '16 minutes' where a.id = v_x3;
  select * into v_row from manywolf.start_wa_connection(v_w4, v_x3);
  if v_row.result is distinct from 'reconnecting' or v_row.wa_account_id is distinct from v_x3
     or (select a.status from manywolf.wa_accounts a where a.id = v_x3) is distinct from 'pending_qr'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w4) then
    raise exception 'FALHOU 10: pending_qr parado pelo id %', v_row;
  end if;

  raise exception 'OK: start_wa_connection com created, limite de 3 fora de disconnected, disconnected voltando no limite recusada, pending, reconnecting, already_connected, outro workspace e inexistente not_found e workspace nulo 22023; connection.update com open gravando número e nome, repetição already_done, close mais velho stale e connecting sem efeito, close de connected com 1 aviso, close de pending_qr sem aviso, refused com qr_limit, open em disconnected ignorado; número connected em outro workspace não conecta (disconnected com o motivo, 1 aviso, logout_instance, retry com a instância, close do logout sem trocar o motivo, reconectar tira a instância) e o mesmo em outra conta deste workspace, eventos dela ignorados; mensagem recebida com contato por telefone e pushName, enviada pela API no mesmo contato sem trocar o nome, enviada pelo celular sem nome, @lid sem telefone, messages.update ignored; groups.upsert com o nome, entrada com objeto e texto, @lid sem contato, saída, entrada mais velha sem reativar, repetição sem linha nova, grupo criado pelo evento, promote só com is_admin e sem evento; instância desconhecida e evento do Instagram; RLS do viewer, coluna escondida, sem escrita, anon recusado, permissões, versões e índice do número; store_wa_webhook_event com evento e job juntos, reenvio sem duplicar e job recusado sem evento; accept_wa_private_send_risk com viewer, agent e editor 42501, outro workspace e inexistente P0002, cloud_api e versão inválida 22023, admin grava uma vez e repetição false; B4.1b: canal existente sem o lock do workspace, contato importado com o 9 ganha o canal sem contato novo, dois contatos com a mesma chave dão contato novo e 1 aviso, instância desconhecida e sem instância P0002 sem evento nem job, job com o workspace da conta, aceite sem FK com o e-mail fora do select, pending_qr de mais de 15 min expira sem aviso e é reaproveitado (o mais antigo primeiro), o de 14 min fica e conta no limite, parado pedido pelo id volta reconnecting passaram (rollback proposital)';
end
$$;
