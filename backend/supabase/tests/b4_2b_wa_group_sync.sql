-- Sincronização de grupos do WhatsApp (B4.2b, 20261016120000): open enfileira perfil e sincronização (repetição sem job
-- novo) e limpa evolution_deleted_at; groups.upsert grava o grupo e 1 job de membros sem participante (B4.2c5) e a
-- apply_wa_group_members grava os membros base sem evento e sem contato, @lid com phoneNumber, admin e o número da
-- conta; snapshots do groups.upsert não reativam ninguém nem duplicam o job;
-- group-participants.update com o telefone do @lid pelo participantsData, promote e demote só com is_admin (desconhecido
-- entra como base, o mais velho que o último evento de admin não muda nada), add, remove e demote do número da conta;
-- apply_wa_group_sync (campos, repetição sem duplicar, lista vazia empty_ignored, grupo fora da lista, 500 com mais
-- membros e aviso, conta desconectada, erros); apply_wa_group_members (lotes, base sem evento nem contato, último lote com saída sem evento e o número da conta, linha com evento mais novo intacta, erros);
-- set_wa_profile_name, mark_wa_instance_deleted, enqueue_wa_maintenance e request_wa_group_sync (papéis e janela);
-- permissões e coluna oculta. O usuário é um que já existe em auth.users. Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_p1 text := '5599' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_p2 text := '5598' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pe text := '5597' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pf text := '5596' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_pg text := '5595' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_ph text := '5594' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_g1 text := '1205' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') || '@g.us';
  v_g2 text := '1206' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') || '@g.us';
  v_g3 text := '1207' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') || '@g.us';
  v_lid1 text := '6' || lpad((floor(random() * 1e14))::bigint::text, 14, '0') || '@lid';
  v_lid2 text := '7' || lpad((floor(random() * 1e14))::bigint::text, 14, '0') || '@lid';
  v_lid3 text := '8' || lpad((floor(random() * 1e14))::bigint::text, 14, '0') || '@lid';
  v_lid4 text := '9' || lpad((floor(random() * 1e14))::bigint::text, 14, '0') || '@lid';
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a1 uuid; v_a2 uuid; v_a3 uuid; v_a4 uuid; v_a5 uuid;
  v_i1 text; v_i2 text;
  v_gid1 uuid; v_gid2 uuid; v_gid3 uuid;
  v_e bigint;
  v_res jsonb;
  v_n int;
  v_t timestamptz;
  v_role text;
  v_ok boolean;
  v_snap text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');

  -- 1) open: perfil e sincronização enfileirados com o workspace da conta; evolution_deleted_at limpa; repetição e
  -- segundo open na janela sem job novo
  select r.wa_account_id, r.evolution_instance into v_a1, v_i1 from manywolf.start_wa_connection(v_w1, null) r;
  update manywolf.wa_accounts a set evolution_deleted_at = now() where a.id = v_a1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open1', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'connected'
     or (select a.evolution_deleted_at from manywolf.wa_accounts a where a.id = v_a1) is not null
     or (select count(*) from manywolf.jobs j
         where j.workspace_id = v_w1 and j.status = 'pending' and j.payload = jsonb_build_object('wa_account_id', v_a1)
           and j.kind in ('wa_profile_fetch', 'wa_group_sync') and j.dedupe_key like j.kind || ':' || v_a1::text || ':%') <> 2 then
    raise exception 'FALHOU 1: open %', v_res;
  end if;
  if manywolf.ingest_wa_event(v_e)->>'result' is distinct from 'already_done' then
    raise exception 'FALHOU 1: repetição do open';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':close1', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'close', 'statusReason', 401)), now() + interval '1 minute 10 seconds')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  perform manywolf.start_wa_connection(v_w1, v_a1);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open2', jsonb_build_object('event', 'connection.update', 'instance', v_i1,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + interval '1 minute 20 seconds')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or (select count(*) from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a1)) <> 2 then
    raise exception 'FALHOU 1: segundo open na janela %', v_res;
  end if;

  -- 2) groups.upsert com participants (B4.2c5, 20261105120000): só o grupo, o nome e 1 job de membros; nenhum
  -- participante (o nome do evento pode ser antigo). Os membros vêm pela apply_wa_group_members com a mesma lista (o
  -- caminho do mw-wa-worker depois do findGroupInfos): base sem evento e sem contato, @lid com phoneNumber, admin,
  -- número da conta
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':gup1', jsonb_build_object('event', 'groups.upsert', 'instance', v_i1,
    'data', jsonb_build_array(jsonb_build_object('id', v_g1, 'subject', 'MW teste B4.2b',
      'participants', jsonb_build_array(
        jsonb_build_object('id', v_pe || '@s.whatsapp.net', 'admin', null),
        jsonb_build_object('id', v_lid1, 'phoneNumber', v_pf || '@s.whatsapp.net', 'admin', 'admin'),
        jsonb_build_object('id', v_lid2),
        jsonb_build_object('id', v_p1 || '@s.whatsapp.net', 'admin', 'superadmin'),
        to_jsonb(v_pg || '@s.whatsapp.net'),
        to_jsonb(v_pg || '@s.whatsapp.net'))))), now() + interval '2 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select g.id into v_gid1 from manywolf.wa_groups g where g.wa_account_id = v_a1 and g.group_jid = v_g1;
  if v_res->>'result' is distinct from 'processed'
     or exists (select 1 from manywolf.wa_group_participants gp where gp.group_id = v_gid1)
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_gid1) is not null
     or (select g.subject from manywolf.wa_groups g where g.id = v_gid1) is distinct from 'MW teste B4.2b'
     or (select count(*) from manywolf.jobs j
         where j.kind = 'wa_group_members' and j.workspace_id = v_w1 and j.status = 'pending'
           and j.payload = jsonb_build_object('wa_account_id', v_a1, 'group_id', v_gid1)) <> 1 then
    raise exception 'FALHOU 2: groups.upsert gravou membros ou não enfileirou o job %', v_res;
  end if;
  v_res := manywolf.apply_wa_group_members(v_gid1, now() + interval '1 minute',
    (select e.payload->'data'->0->'participants' from manywolf.webhook_events e where e.id = v_e), true);
  if v_res is distinct from jsonb_build_object('result', 'applied', 'upserted', 5, 'left', 0)
     or (select count(*) from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.workspace_id = v_w1 and gp.is_base and gp.joined_at is null
           and gp.left_at is null and gp.contact_id is null and gp.changed_at = now() + interval '1 minute') <> 5
     or exists (select 1 from manywolf.wa_group_events ge where ge.group_id = v_gid1)
     or exists (select 1 from manywolf.contact_channels cc
                where cc.workspace_id = v_w1 and cc.external_id in (v_pe, v_pf, v_pg, v_p1))
     or (select gp.phone from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid1) is distinct from v_pf
     or (select gp.phone from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid2) is not null
     or (select count(*) from manywolf.wa_group_participants gp where gp.group_id = v_gid1 and gp.is_admin) <> 2
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_gid1) is distinct from true
     or (select g.self_is_admin from manywolf.wa_groups g where g.id = v_gid1) is distinct from true
     or (select g.subject from manywolf.wa_groups g where g.id = v_gid1) is distinct from 'MW teste B4.2b' then
    raise exception 'FALHOU 2b: membros pela apply_wa_group_members %', v_res;
  end if;

  -- 3) group-participants.update: @lid sem phoneNumber no participants, telefone pelo participantsData; saída
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':add', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'add',
      'participants', jsonb_build_array(jsonb_build_object('id', v_lid3)),
      'participantsData', jsonb_build_array(
        jsonb_build_object('jid', jsonb_build_object('id', v_lid3, 'phoneNumber', v_ph || '@s.whatsapp.net'))))),
    now() + interval '3 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select ge.phone from manywolf.wa_group_events ge where ge.webhook_event_id = v_e and ge.action = 'add') is distinct from v_ph
     or (select ge.contact_id from manywolf.wa_group_events ge where ge.webhook_event_id = v_e) is null
     or (select gp.phone from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid3 and not gp.is_base
           and gp.joined_at = now() + interval '3 minutes') is distinct from v_ph then
    raise exception 'FALHOU 3: @lid pelo participantsData';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':remove', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'remove',
      'participants', jsonb_build_array(jsonb_build_object('id', v_pe || '@s.whatsapp.net')))),
    now() + interval '4 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);

  -- 4) snapshots do groups.upsert (B4.2c5): nem o mais velho nem o mais novo que a saída reativam (participants não
  -- são lidos), nenhum evento e o job de membros do grupo não duplica
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':gup-velho', jsonb_build_object('event', 'groups.upsert', 'instance', v_i1,
    'data', jsonb_build_array(jsonb_build_object('id', v_g1,
      'participants', jsonb_build_array(jsonb_build_object('id', v_pe || '@s.whatsapp.net'),
        jsonb_build_object('id', v_p1 || '@s.whatsapp.net', 'admin', 'superadmin'))))),
    now() + interval '3 minutes 30 seconds')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select gp.left_at from manywolf.wa_group_participants gp
      where gp.group_id = v_gid1 and gp.participant_jid = v_pe || '@s.whatsapp.net') is distinct from now() + interval '4 minutes' then
    raise exception 'FALHOU 4: snapshot velho reativou';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':gup-novo', jsonb_build_object('event', 'groups.upsert', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1,
      'participants', jsonb_build_array(jsonb_build_object('id', v_pe || '@s.whatsapp.net'),
        jsonb_build_object('id', v_p1 || '@s.whatsapp.net', 'admin', 'superadmin')))),
    now() + interval '5 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select gp.left_at from manywolf.wa_group_participants gp
      where gp.group_id = v_gid1 and gp.participant_jid = v_pe || '@s.whatsapp.net') is distinct from now() + interval '4 minutes'
     or (select count(*) from manywolf.wa_group_events ge where ge.group_id = v_gid1) <> 2
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU 4: snapshot novo reativou ou duplicou o job';
  end if;
  -- a seção 6 confere a sincronização como antes da B4.2c5: g1 sem job de membros e sem leitura de membros registrada
  delete from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w1;
  update manywolf.wa_groups g set members_synced_at = null where g.id = v_gid1;

  -- 5) promote e demote só com is_admin, sem evento; desconhecido entra como base; número da conta
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':promote', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'promote',
      'participants', jsonb_build_array(jsonb_build_object('id', v_lid2), jsonb_build_object('id', v_lid4)))),
    now() + interval '6 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':demote', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'demote', 'participants', jsonb_build_array(v_lid1))),
    now() + interval '6 minutes 10 seconds')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed' or v_res->>'reason' is not null
     or (select gp.is_admin from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid2) is distinct from true
     or (select gp.is_admin from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid1) is distinct from false
     or (select count(*) from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid4 and gp.is_base and gp.is_admin
           and gp.joined_at is null and gp.left_at is null) <> 1
     or (select count(*) from manywolf.wa_group_events ge where ge.group_id = v_gid1) <> 2 then
    raise exception 'FALHOU 5: promote e demote %', v_res;
  end if;
  -- fora de ordem: demote novo processado antes do promote velho; o velho não muda nada e não dá erro
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':demote-novo', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'demote', 'participants', jsonb_build_array(v_lid2))),
    now() + interval '6 minutes 40 seconds')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':promote-velho', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'promote', 'participants', jsonb_build_array(v_lid2))),
    now() + interval '6 minutes 20 seconds')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or (select count(*) from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_lid2 and gp.is_admin = false
           and gp.admin_event_at = now() + interval '6 minutes 40 seconds') <> 1 then
    raise exception 'FALHOU 5: promote velho depois do demote novo %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':demote-eu', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'demote', 'participants', jsonb_build_array(v_p1 || '@s.whatsapp.net'))),
    now() + interval '7 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select g.self_is_admin from manywolf.wa_groups g where g.id = v_gid1) is distinct from false
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_gid1) is distinct from true then
    raise exception 'FALHOU 5: demote do número da conta';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':promote-eu-velho', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'promote', 'participants', jsonb_build_array(v_p1 || '@s.whatsapp.net'))),
    now() + interval '6 minutes 50 seconds')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select g.self_is_admin from manywolf.wa_groups g where g.id = v_gid1) is distinct from false
     or (select gp.is_admin from manywolf.wa_group_participants gp
         where gp.group_id = v_gid1 and gp.participant_jid = v_p1 || '@s.whatsapp.net') is distinct from false then
    raise exception 'FALHOU 5: promote velho do número da conta';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':remove-eu', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'remove', 'participants', jsonb_build_array(v_p1 || '@s.whatsapp.net'))),
    now() + interval '8 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select g.self_is_member from manywolf.wa_groups g where g.id = v_gid1) is distinct from false then
    raise exception 'FALHOU 5: remove do número da conta';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':add-eu', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'add', 'participants', jsonb_build_array(v_p1 || '@s.whatsapp.net'))),
    now() + interval '9 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select g.self_is_member from manywolf.wa_groups g where g.id = v_gid1) is distinct from true
     or (select g.self_is_admin from manywolf.wa_groups g where g.id = v_gid1) is distinct from false
     or (select count(*) from manywolf.wa_group_events ge where ge.group_id = v_gid1) <> 4 then
    raise exception 'FALHOU 5: add do número da conta';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':modify', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g1, 'action', 'modify', 'participants', jsonb_build_array(v_lid2))),
    now() + interval '9 minutes 30 seconds')
  returning id into v_e;
  if manywolf.ingest_wa_event(v_e)->>'reason' is distinct from 'modify' then
    raise exception 'FALHOU 5: modify';
  end if;
  -- g3 nasce pelo evento (fora da lista da sincronização da seção 6)
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':g3', jsonb_build_object('event', 'group-participants.update', 'instance', v_i1,
    'data', jsonb_build_object('id', v_g3, 'action', 'add', 'participants', jsonb_build_array(v_pg || '@s.whatsapp.net'))),
    now() + interval '10 minutes')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  select g.id into v_gid3 from manywolf.wa_groups g where g.wa_account_id = v_a1 and g.group_jid = v_g3;

  -- 6) apply_wa_group_sync: campos, item repetido e inválido ignorados, grupo fora da lista, jobs de membros
  v_res := manywolf.apply_wa_group_sync(v_a1, jsonb_build_array(
    jsonb_build_object('id', v_g1, 'subject', 'MW teste B4.2b', 'size', 10, 'announce', true,
      'pictureUrl', 'https://pps.whatsapp.net/v/foto.jpg?oe=1'),
    jsonb_build_object('id', v_g2, 'subject', ' Grupo 2 ', 'size', 3, 'announce', 'x', 'pictureUrl', 'http://inseguro'),
    jsonb_build_object('id', v_g1, 'subject', 'MW teste B4.2b', 'size', 10),
    jsonb_build_object('id', 'x', 'subject', 'inválido'),
    to_jsonb('texto'::text)));
  select g.id into v_gid2 from manywolf.wa_groups g where g.wa_account_id = v_a1 and g.group_jid = v_g2;
  if v_res is distinct from jsonb_build_object('result', 'applied', 'groups', 2, 'total', 2, 'left', 1, 'member_jobs', 2)
     or (select count(*) from manywolf.wa_groups g
         where g.id = v_gid1 and g.size = 10 and g.announce and g.picture_url = 'https://pps.whatsapp.net/v/foto.jpg?oe=1'
           and g.self_is_member and g.synced_at = now() and g.members_synced_at is null) <> 1
     or (select count(*) from manywolf.wa_groups g
         where g.id = v_gid2 and g.workspace_id = v_w1 and g.subject = 'Grupo 2' and g.size = 3 and g.announce is null
           and g.picture_url is null and g.self_is_member) <> 1
     or (select count(*) from manywolf.wa_groups g
         where g.id = v_gid3 and g.self_is_member = false and g.self_is_admin = false) <> 1
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a1) <> 3
     or (select count(*) from manywolf.jobs j
         where j.kind = 'wa_group_members' and j.workspace_id = v_w1 and j.status = 'pending'
           and j.payload->>'wa_account_id' = v_a1::text and j.payload->>'group_id' in (v_gid1::text, v_gid2::text)) <> 2 then
    raise exception 'FALHOU 6: sincronização %', v_res;
  end if;
  v_res := manywolf.apply_wa_group_sync(v_a1, jsonb_build_array(
    jsonb_build_object('id', v_g1, 'size', 10), jsonb_build_object('id', v_g2, 'size', 3)));
  if v_res is distinct from jsonb_build_object('result', 'applied', 'groups', 2, 'total', 2, 'left', 0, 'member_jobs', 0)
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a1) <> 3
     or (select g.subject from manywolf.wa_groups g where g.id = v_gid1) is distinct from 'MW teste B4.2b'
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w1) <> 2 then
    raise exception 'FALHOU 6: repetição da sincronização %', v_res;
  end if;
  -- lista vazia (ou sem grupo válido) da Evolution: nenhum grupo muda, nenhum job
  select string_agg(g::text, ',' order by g.id)
    into v_snap
  from manywolf.wa_groups g where g.wa_account_id = v_a1;
  select count(*) into v_n from manywolf.jobs j where j.workspace_id = v_w1;
  -- cada chamada antes do IF que lê o resultado (o IF é um comando só e lê com o snapshot de antes da chamada)
  v_res := jsonb_build_array(manywolf.apply_wa_group_sync(v_a1, '[]'::jsonb));
  v_res := v_res || jsonb_build_array(
    manywolf.apply_wa_group_sync(v_a1, jsonb_build_array(jsonb_build_object('id', 'x'), to_jsonb('y'::text))));
  if v_res is distinct from jsonb_build_array(jsonb_build_object('result', 'empty_ignored'),
       jsonb_build_object('result', 'empty_ignored'))
     or (select string_agg(g::text, ',' order by g.id)
         from manywolf.wa_groups g where g.wa_account_id = v_a1) is distinct from v_snap
     or (select count(*) from manywolf.jobs j where j.workspace_id = v_w1) <> v_n then
    raise exception 'FALHOU 6: lista vazia mudou grupos';
  end if;

  -- 500 com mais membros e aviso (conta de w2)
  select r.wa_account_id, r.evolution_instance into v_a2, v_i2 from manywolf.start_wa_connection(v_w2, null) r;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open-w2', jsonb_build_object('event', 'connection.update', 'instance', v_i2,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p2 || '@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  v_res := manywolf.apply_wa_group_sync(v_a2, (
    select jsonb_agg(jsonb_build_object('id', '1300' || lpad(i::text, 9, '0') || '@g.us', 'size', i))
    from generate_series(1, 501) i));
  if v_res is distinct from jsonb_build_object('result', 'applied', 'groups', 500, 'total', 501, 'left', 0, 'member_jobs', 500)
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a2) <> 500
     or (select min(g.size) from manywolf.wa_groups g where g.wa_account_id = v_a2) <> 2
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w2 and n.kind = 'wa_groups_truncated' and n.user_id is null
           and n.body = 'O número participa de mais de 500 grupos. Só os 500 com mais membros foram sincronizados.') <> 1 then
    raise exception 'FALHOU 6: teto de 500 %', v_res;
  end if;

  -- conta fora de connected não grava; erros
  select r.wa_account_id into v_a3 from manywolf.start_wa_connection(v_w1, null) r;
  v_res := manywolf.apply_wa_group_sync(v_a3, jsonb_build_array(jsonb_build_object('id', v_g2)));
  if v_res is distinct from jsonb_build_object('result', 'account_disconnected')
     or exists (select 1 from manywolf.wa_groups g where g.wa_account_id = v_a3) then
    raise exception 'FALHOU 6: conta pending_qr';
  end if;
  begin
    perform manywolf.apply_wa_group_sync(gen_random_uuid(), '[]'::jsonb);
    raise exception 'FALHOU 6: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.apply_wa_group_sync(v_a1, '{}'::jsonb);
    raise exception 'FALHOU 6: lista que não é array';
  exception when sqlstate '22023' then null;
  end;

  -- 7) apply_wa_group_members em g2: dois lotes da mesma leitura; base sem evento nem contato; último lote com o número
  v_t := now() - interval '10 minutes';
  v_res := manywolf.apply_wa_group_members(v_gid2, v_t, jsonb_build_array(
    jsonb_build_object('id', v_pe || '@s.whatsapp.net', 'isAdmin', true),
    jsonb_build_object('id', v_lid1, 'phoneNumber', v_pf || '@s.whatsapp.net', 'isAdmin', false)), false);
  if v_res is distinct from jsonb_build_object('result', 'applied', 'upserted', 2, 'left', 0)
     or (select g.members_synced_at from manywolf.wa_groups g where g.id = v_gid2) is not null then
    raise exception 'FALHOU 7: primeiro lote %', v_res;
  end if;
  v_res := manywolf.apply_wa_group_members(v_gid2, v_t, jsonb_build_array(
    jsonb_build_object('id', v_lid2),
    jsonb_build_object('id', v_p1 || '@s.whatsapp.net', 'isSuperAdmin', true)), true);
  if v_res is distinct from jsonb_build_object('result', 'applied', 'upserted', 2, 'left', 0)
     or (select count(*) from manywolf.wa_group_participants gp
         where gp.group_id = v_gid2 and gp.workspace_id = v_w1 and gp.is_base and gp.joined_at is null
           and gp.left_at is null and gp.contact_id is null and gp.changed_at = v_t) <> 4
     or (select gp.phone from manywolf.wa_group_participants gp
         where gp.group_id = v_gid2 and gp.participant_jid = v_lid1) is distinct from v_pf
     or (select count(*) from manywolf.wa_group_participants gp where gp.group_id = v_gid2 and gp.is_admin) <> 2
     or exists (select 1 from manywolf.wa_group_events ge where ge.group_id = v_gid2)
     or (select count(*) from manywolf.wa_groups g
         where g.id = v_gid2 and g.members_synced_at = now() and g.self_is_member and g.self_is_admin) <> 1 then
    raise exception 'FALHOU 7: último lote %', v_res;
  end if;
  -- leitura seguinte: quem não veio sai com evento remove vindo da sincronização (B11; o número da conta também); admin
  -- do retorno
  v_res := manywolf.apply_wa_group_members(v_gid2, now(), jsonb_build_array(
    jsonb_build_object('id', v_pe || '@s.whatsapp.net'), jsonb_build_object('id', v_lid2)), true);
  if v_res is distinct from jsonb_build_object('result', 'applied', 'upserted', 2, 'left', 2)
     or (select count(*) from manywolf.wa_group_participants gp
         where gp.group_id = v_gid2 and gp.left_at = now() and gp.participant_jid in (v_lid1, v_p1 || '@s.whatsapp.net')) <> 2
     or (select gp.is_admin from manywolf.wa_group_participants gp
         where gp.group_id = v_gid2 and gp.participant_jid = v_pe || '@s.whatsapp.net') is distinct from false
     or (select count(*) from manywolf.wa_group_events ge
         where ge.group_id = v_gid2 and ge.action = 'remove' and ge.webhook_event_id is null) <> 2
     or exists (select 1 from manywolf.wa_group_events ge where ge.group_id = v_gid2 and ge.action = 'add')
     or (select count(*) from manywolf.wa_groups g
         where g.id = v_gid2 and g.self_is_member = false and g.self_is_admin = false) <> 1 then
    raise exception 'FALHOU 7: saída pela sincronização %', v_res;
  end if;
  -- g1: as linhas têm evento mais novo que a leitura (received_at no futuro): lista vazia não tira ninguém
  select count(*) into v_n from manywolf.wa_group_participants gp where gp.group_id = v_gid1 and gp.left_at is null;
  v_res := manywolf.apply_wa_group_members(v_gid1, now(), '[]'::jsonb, true);
  if v_res is distinct from jsonb_build_object('result', 'applied', 'upserted', 0, 'left', 0)
     or (select count(*) from manywolf.wa_group_participants gp where gp.group_id = v_gid1 and gp.left_at is null) <> v_n
     or (select count(*) from manywolf.wa_groups g
         where g.id = v_gid1 and g.self_is_member and g.self_is_admin = false and g.members_synced_at = now()) <> 1 then
    raise exception 'FALHOU 7: evento mais novo que a leitura %', v_res;
  end if;
  begin
    perform manywolf.apply_wa_group_members(v_gid2, now(),
      (select jsonb_agg(jsonb_build_object('id', i::text || '@lid')) from generate_series(1, 501) i), false);
    raise exception 'FALHOU 7: lote de 501';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.apply_wa_group_members(v_gid2, now() + interval '2 minutes', '[]'::jsonb, true);
    raise exception 'FALHOU 7: leitura no futuro';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.apply_wa_group_members(gen_random_uuid(), now(), '[]'::jsonb, true);
    raise exception 'FALHOU 7: grupo inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 8) perfil, instância apagada e manutenção
  v_res := jsonb_build_array(manywolf.set_wa_profile_name(v_a1, '  Loja Teste  '));
  v_res := v_res || jsonb_build_array(manywolf.set_wa_profile_name(v_a3, 'Outra'));
  if v_res is distinct from '[true, false]'::jsonb
     or (select a.profile_name from manywolf.wa_accounts a where a.id = v_a1) is distinct from 'Loja Teste'
     or (select a.profile_name from manywolf.wa_accounts a where a.id = v_a3) is not null then
    raise exception 'FALHOU 8: set_wa_profile_name';
  end if;
  begin
    perform manywolf.set_wa_profile_name(v_a1, ' ');
    raise exception 'FALHOU 8: nome vazio';
  exception when sqlstate '22023' then null;
  end;
  -- a4: pending_qr parado há 2 dias expira (qr_expired, sem número); a5: qr_expired de 1 h, ainda não
  select r.wa_account_id into v_a4 from manywolf.start_wa_connection(v_w2, null) r;
  select r.wa_account_id into v_a5 from manywolf.start_wa_connection(v_w2, null) r;
  update manywolf.wa_accounts a
  set status = 'disconnected', status_reason = 'qr_expired', status_event_at = now() - interval '2 days' where a.id = v_a4;
  update manywolf.wa_accounts a
  set status = 'disconnected', status_reason = 'qr_expired', status_event_at = now() - interval '1 hour' where a.id = v_a5;
  -- sem os jobs do open (a chave de 5 min da meia-noite UTC coincide com a do dia)
  delete from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a1);
  perform manywolf.enqueue_wa_maintenance();
  if (select count(*) from manywolf.jobs j
      where j.payload = jsonb_build_object('wa_account_id', v_a1) and j.status = 'pending') <> 1
     or (select count(*) from manywolf.jobs j
         where j.payload = jsonb_build_object('wa_account_id', v_a1) and j.status = 'pending' and j.kind = 'wa_group_sync'
           and j.dedupe_key like '%T00:00') <> 1
     or (select count(*) from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a2)) <> 2
     or (select count(*) from manywolf.jobs j
         where j.payload = jsonb_build_object('wa_account_id', v_a4) and j.kind = 'wa_instance_cleanup'
           and j.workspace_id = v_w2 and j.status = 'pending') <> 1
     or exists (select 1 from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a5))
     or exists (select 1 from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a3)) then
    raise exception 'FALHOU 8: manutenção';
  end if;
  select count(*) into v_n from manywolf.jobs j where j.payload->>'wa_account_id' in (v_a1::text, v_a2::text, v_a4::text);
  perform manywolf.enqueue_wa_maintenance();
  if (select count(*) from manywolf.jobs j where j.payload->>'wa_account_id' in (v_a1::text, v_a2::text, v_a4::text)) <> v_n then
    raise exception 'FALHOU 8: manutenção repetida';
  end if;
  v_res := jsonb_build_array(manywolf.mark_wa_instance_deleted(v_a4));
  v_res := v_res || jsonb_build_array(manywolf.mark_wa_instance_deleted(v_a4));
  v_res := v_res || jsonb_build_array(manywolf.mark_wa_instance_deleted(v_a1));
  if v_res is distinct from '[true, false, false]'::jsonb
     or (select a.evolution_deleted_at from manywolf.wa_accounts a where a.id = v_a4) is distinct from now() then
    raise exception 'FALHOU 8: mark_wa_instance_deleted';
  end if;
  update manywolf.jobs j set status = 'done' where j.payload = jsonb_build_object('wa_account_id', v_a4);
  perform manywolf.enqueue_wa_maintenance();
  if (select count(*) from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a4)) <> 1 then
    raise exception 'FALHOU 8: limpeza depois de apagada';
  end if;

  -- 9) request_wa_group_sync pelo usuário do teste: P0002 → 42501 → 22023; 1 por número a cada 5 min
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  foreach v_role in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    begin
      perform manywolf.request_wa_group_sync(v_a1);
      raise exception 'FALHOU 9: % pediu sincronização', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  delete from manywolf.jobs j where j.payload = jsonb_build_object('wa_account_id', v_a1);
  set local role authenticated;
  begin
    perform manywolf.request_wa_group_sync(v_a2);
    raise exception 'FALHOU 9: número de outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.request_wa_group_sync(gen_random_uuid());
    raise exception 'FALHOU 9: número inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.request_wa_group_sync(v_a3);
    raise exception 'FALHOU 9: número não conectado';
  exception when sqlstate '22023' then null;
  end;
  v_ok := manywolf.request_wa_group_sync(v_a1);
  if not v_ok or manywolf.request_wa_group_sync(v_a1) then
    raise exception 'FALHOU 9: pedido e repetição';
  end if;
  reset role;
  if (select count(*) from manywolf.jobs j
      where j.payload = jsonb_build_object('wa_account_id', v_a1) and j.kind = 'wa_group_sync' and j.status = 'pending'
        and j.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU 9: job do pedido';
  end if;
  -- job concluído na mesma janela de 5 min: ainda false
  update manywolf.jobs j set status = 'done' where j.payload = jsonb_build_object('wa_account_id', v_a1);
  set local role authenticated;
  if manywolf.request_wa_group_sync(v_a1) then
    raise exception 'FALHOU 9: segundo pedido na janela';
  end if;
  -- leitura das colunas novas pelo membro; coluna oculta
  if (select count(g.id) from manywolf.wa_groups g where g.workspace_id = v_w1 and g.self_is_member is not null) <> 3
     or (select count(gp.group_id) from manywolf.wa_group_participants gp where gp.workspace_id = v_w1 and gp.is_base) <> 9 then
    raise exception 'FALHOU 9: leitura do membro';
  end if;
  begin
    select a.evolution_deleted_at into v_t from manywolf.wa_accounts a where a.id = v_a1;
    raise exception 'FALHOU 9: evolution_deleted_at visível';
  exception when insufficient_privilege then null;
  end;
  reset role;

  -- 10) permissões e versões
  if has_function_privilege('authenticated', 'manywolf.apply_wa_group_sync(uuid, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.set_wa_profile_name(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.mark_wa_instance_deleted(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.enqueue_wa_maintenance()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.enqueue_wa_job(uuid, text, uuid, jsonb, interval)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_participant_phone(jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.request_wa_group_sync(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.apply_wa_group_sync(uuid, jsonb)', 'execute')
     or has_function_privilege('service_role', 'manywolf.enqueue_wa_job(uuid, text, uuid, jsonb, interval)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.request_wa_group_sync(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.apply_wa_group_sync(uuid, jsonb)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.set_wa_profile_name(uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.mark_wa_instance_deleted(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.enqueue_wa_maintenance()', 'execute')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'evolution_deleted_at', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_groups', 'self_is_member', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_participants', 'is_base', 'SELECT') then
    raise exception 'FALHOU 10: permissões';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'enqueue_wa_job', 'apply_wa_group_sync',
      'apply_wa_group_members', 'set_wa_profile_name', 'mark_wa_instance_deleted', 'enqueue_wa_maintenance',
      'request_wa_group_sync')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 8 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('ingest_wa_event', 'enqueue_wa_job', 'apply_wa_group_sync', 'apply_wa_group_members',
                      'set_wa_profile_name', 'mark_wa_instance_deleted', 'enqueue_wa_maintenance', 'request_wa_group_sync',
                      'wa_participant_phone', 'wa_participant_is_admin')) <> 10 then
    raise exception 'FALHOU 10: versões';
  end if;

  raise exception 'OK: open enfileira perfil e sincronização com o workspace da conta e limpa evolution_deleted_at, repetição e segundo open na janela sem job novo; groups.upsert grava o grupo e 1 job de membros sem participante e a apply_wa_group_members com a mesma lista grava 5 membros base sem evento e sem contato, @lid com phoneNumber, jid repetido uma vez, admins e o número da conta como membro admin; @lid sem phoneNumber com telefone pelo participantsData e contato na entrada; snapshots do groups.upsert não reativam nem duplicam o job; promote e demote só com is_admin e sem evento, desconhecido entra como base, promote velho depois de demote novo sem efeito (também do número da conta), demote, remove e add do número da conta mudam self_is_admin e self_is_member, modify ignorado; apply_wa_group_sync com tamanho, announce, foto https, nome aparado, item repetido e inválido ignorados, grupo fora da lista sem o número, 2 jobs de membros e repetição sem duplicar, lista vazia ou sem grupo válido empty_ignored sem mudar grupo nem job, 500 com mais membros e 1 aviso, conta pending_qr sem gravar, inexistente P0002 e lista inválida 22023; apply_wa_group_members em dois lotes da mesma leitura com base sem evento nem contato, telefone do @lid, admins e o número da conta no último lote, leitura seguinte tira quem não veio sem evento, linha com evento mais novo intacta, lote de 501 e leitura no futuro 22023, grupo inexistente P0002; set_wa_profile_name só em connected e nome vazio 22023; enqueue_wa_maintenance com sincronização diária, perfil sem nome, limpeza só de qr_expired há mais de 24 h, repetição sem job novo e nada depois de apagada; mark_wa_instance_deleted uma vez e só em disconnected; request_wa_group_sync com viewer e agent 42501, outro workspace e inexistente P0002, não conectado 22023, editor enfileira uma vez por janela; colunas novas visíveis ao membro, evolution_deleted_at oculta, permissões e versões passaram (rollback proposital)';
end
$$;
