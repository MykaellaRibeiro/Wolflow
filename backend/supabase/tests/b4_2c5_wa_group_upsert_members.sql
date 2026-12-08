-- groups.upsert sem membros (B4.2c5, 20261105120000). Antes dela: nada a conferir. Depois: groups.upsert com
-- participants no envelope (o próprio número como superadmin, outro número, @lid com phoneNumber) grava o grupo sem
-- nenhum participante, sem entrada e saída, sem ativar o grupo e com 1 job wa_group_members; o mesmo evento de novo é
-- already_done e um evento novo do mesmo grupo não duplica o job; renomeado para fora do prefixo (como o mw-wa-worker
-- marca), um evento antigo com o nome antigo reprocessado não grava participante nem job novo; com o job já rodado
-- (outra janela), o próximo groups.upsert enfileira de novo; grupo ativo não é desligado nem ganha membro por
-- participants sem o número da conta. Cada chamada num comando e a leitura no seguinte (o subselect do mesmo comando
-- lê o snapshot de antes da chamada). Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text := '5592' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_other text := '5591' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_jid text := '17' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') || '@g.us';
  v_lid text := '5' || lpad((floor(random() * 1e14))::bigint::text, 14, '0') || '@lid';
  v_members jsonb;
  v_w uuid;
  v_a uuid;
  v_i text;
  v_e bigint;
  v_res jsonb;
  v_g uuid;
  v_ok boolean;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event'
               and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'a3af552937167fd7f7255f9c4af6249a') then
    raise exception 'OK: groups.upsert sem membros ainda não aplicado (antes da 20261105120000)';
  end if;
  v_members := jsonb_build_array(
    jsonb_build_object('id', v_phone || '@s.whatsapp.net', 'admin', 'superadmin'),
    to_jsonb(v_other || '@s.whatsapp.net'),
    jsonb_build_object('id', v_lid, 'phoneNumber', v_other || '@s.whatsapp.net', 'admin', 'admin'));

  -- 0) conta connected pelo open
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  select r.wa_account_id, r.evolution_instance into v_a, v_i from manywolf.start_wa_connection(v_w, null) r;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open', jsonb_build_object('event', 'connection.update', 'instance', v_i,
    'data', jsonb_build_object('state', 'open', 'wuid', v_phone || '@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select a.status from manywolf.wa_accounts a where a.id = v_a) is distinct from 'connected' then
    raise exception 'FALHOU 0: conta connected';
  end if;

  -- 1) groups.upsert com participants: grupo e nome gravados, nenhum participante, grupo não ativado, 1 job de membros
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up1', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_object('id', v_jid, 'subject', 'MW teste B4.2c5', 'participants', v_members)),
    now() + interval '2 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select g.id into v_g from manywolf.wa_groups g where g.wa_account_id = v_a and g.group_jid = v_jid;
  if v_res->>'result' is distinct from 'processed' or v_res->>'reason' is not null
     or v_g is null
     or (select g.subject from manywolf.wa_groups g where g.id = v_g) is distinct from 'MW teste B4.2c5'
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g) is not null
     or (select g.self_is_admin from manywolf.wa_groups g where g.id = v_g) is not null
     or exists (select 1 from manywolf.wa_group_participants gp where gp.group_id = v_g)
     or exists (select 1 from manywolf.wa_group_events ge where ge.group_id = v_g)
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w)
     or (select count(*) from manywolf.jobs j
         where j.kind = 'wa_group_members' and j.workspace_id = v_w and j.status = 'pending'
           and j.payload = jsonb_build_object('wa_account_id', v_a, 'group_id', v_g)) <> 1
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU 1: groups.upsert com participants %', v_res;
  end if;

  -- 2) o mesmo evento de novo: already_done; um evento novo do mesmo grupo (reenvio com outro corpo): sem job novo
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'already_done'
     or exists (select 1 from manywolf.wa_group_participants gp where gp.group_id = v_g)
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU 2: repetição %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up2', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_array(jsonb_build_object('id', v_jid, 'subject', 'MW teste B4.2c5', 'participants', v_members))),
    now() + interval '3 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or exists (select 1 from manywolf.wa_group_participants gp where gp.group_id = v_g)
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU 2b: evento novo do mesmo grupo duplicou o job ou gravou membro %', v_res;
  end if;

  -- 3) renomeado para fora do prefixo (o mw-wa-worker zera o nome em cache); evento antigo, ainda pendente, com o nome
  -- antigo e participants, reprocessado: nenhum participante e nenhum job novo
  v_ok := manywolf.mark_wa_group_out_of_filter(v_g, v_w);
  if not v_ok or (select g.subject from manywolf.wa_groups g where g.id = v_g) is not null then
    raise exception 'FALHOU 3: nome zerado pela worker';
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':velho', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_object('id', v_jid, 'subject', 'MW teste B4.2c5', 'participants', v_members)),
    now() + interval '30 seconds')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or exists (select 1 from manywolf.wa_group_participants gp where gp.group_id = v_g)
     or exists (select 1 from manywolf.wa_group_events ge where ge.group_id = v_g)
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g) is not null
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU 3: evento antigo reprocessado depois da renomeação %', v_res;
  end if;

  -- 4) job já rodado, em outra janela de 5 min (dedupe_key trocada): o próximo groups.upsert enfileira de novo
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':rodado'
  where j.kind = 'wa_group_members' and j.workspace_id = v_w;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up3', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_object('id', v_jid, 'subject', 'MW teste B4.2c5', 'participants', v_members)),
    now() + interval '4 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or exists (select 1 from manywolf.wa_group_participants gp where gp.group_id = v_g)
     or (select count(*) from manywolf.jobs j
         where j.kind = 'wa_group_members' and j.workspace_id = v_w and j.status = 'pending'
           and j.payload = jsonb_build_object('wa_account_id', v_a, 'group_id', v_g)) <> 1 then
    raise exception 'FALHOU 4: depois do job rodado, groups.upsert não enfileirou de novo %', v_res;
  end if;

  -- 5) grupo ativo pela worker (apply_wa_group_members com o número da conta); groups.upsert com participants sem o
  -- número e com um membro novo: não desliga o grupo nem grava o membro
  v_res := manywolf.apply_wa_group_members(v_g, now(),
    jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net', 'admin', 'superadmin')), true);
  if v_res->>'result' is distinct from 'applied'
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g) is distinct from true
     or (select count(*) from manywolf.wa_group_participants gp where gp.group_id = v_g) <> 1 then
    raise exception 'FALHOU 5: grupo ativo pela worker %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up4', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_object('id', v_jid, 'subject', 'MW teste B4.2c5',
      'participants', jsonb_build_array(to_jsonb(v_other || '@s.whatsapp.net')))),
    now() + interval '5 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' is distinct from 'processed'
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g) is distinct from true
     or (select g.self_is_admin from manywolf.wa_groups g where g.id = v_g) is distinct from true
     or (select count(*) from manywolf.wa_group_participants gp where gp.group_id = v_g) <> 1
     or exists (select 1 from manywolf.wa_group_participants gp
                where gp.group_id = v_g and gp.participant_jid = v_other || '@s.whatsapp.net') then
    raise exception 'FALHOU 5b: groups.upsert mexeu em grupo ativo %', v_res;
  end if;

  raise exception 'OK: B4.2c5: groups.upsert com participants grava o grupo sem participante, sem entrada, sem contato e sem ativar, com 1 job de membros; repetição already_done e evento novo do mesmo grupo sem job duplicado; evento antigo com o nome antigo reprocessado depois da renomeação sem participante nem job novo; com o job rodado, enfileira de novo; grupo ativo pela worker não é desligado nem ganha membro pelo groups.upsert (rollback proposital)';
end
$$;
