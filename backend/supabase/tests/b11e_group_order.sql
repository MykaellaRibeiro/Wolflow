-- Correções do Codex na B11d (B11e, 20270117120000). Antes dela: PENDENTE. Depois:
-- a) a é membro; a sincronização de T10 não vê a e é processada antes do webhook add de a com received_at = T10, sem
--    sincronização depois: histórico add@10,remove@10 e a fora (a sincronização fica depois do webhook no instante);
-- b) a ordem inversa com b: o webhook add de T20 é processado antes da sincronização de T20 que não vê b: histórico
--    remove@20 e b fora;
-- c) ticket (wa_sync_ticket) com o horário do banco, como o received_at dos webhooks: c1) o remove de w recebido 1 s
--    depois do ticket vale mais que a foto lida a partir do ticket (w fora, sem add da sincronização); c2) o add de y
--    recebido 2 s antes do ticket perde para a foto sem y (y fora). Com o relógio da Edge atrasado 5 s (o horário
--    antigo), c2 ficaria com y dentro; adiantado 5 s, c1 ficaria com w dentro;
-- d) linha antiga (changed_pos nulo) vale como a posição da sincronização: o remove de x no mesmo instante perde;
-- e) changed_pos: o do webhook em quem o webhook mudou, o da sincronização (máximo) em quem ela mudou;
-- f) versões, atributos e grants da ingest_wa_event, da apply_wa_group_members e da wa_sync_ticket (só service_role).
-- Em todo caso o histórico (na ordem occurred_at, posição) termina na ação que bate com o estado.
-- Tudo como postgres (dono) numa transação desfeita no fim.
do $$
declare
  c_max constant bigint := 9223372036854775807;
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_wa1 uuid; v_inst text := 'mw-' || gen_random_uuid();
  v_pa text;
  v_g uuid; v_gj text;
  v_s timestamptz := now() - interval '50 minutes';
  v_t0 timestamptz;
  v_id bigint;
  v_events text;
  v_left boolean;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_sync_ticket') then
    raise exception 'PENDENTE: posição da última mudança e ticket da sincronização ainda não aplicados (antes da 20270117120000)';
  end if;

  -- 0) montagem: conta conectada; G já sincronizado com a, b, w, x e o próprio número
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', v_inst, 'connected', v_pa, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa1;
  v_gj := v_tag || '@g.us';
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj, 'G', true) returning id into v_g;
  perform manywolf.apply_wa_group_members(v_g, v_s, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'w@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'x@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);

  -- a) sincronização de T10 sem a, processada primeiro; o add de a em T10 chega depois
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '10 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'w@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'x@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':aadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'a@s.whatsapp.net'))), v_s + interval '10 minutes')
  returning id into v_id;
  perform manywolf.ingest_wa_event(v_id);
  select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                    order by e.occurred_at, coalesce(e.webhook_event_id, c_max))
  into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g and e.participant_jid = v_tag || 'a@s.whatsapp.net';
  select p.left_at is not null into v_left from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid = v_tag || 'a@s.whatsapp.net';
  if v_events is distinct from 'add@10,remove@10' or v_left is distinct from true then
    raise exception 'FALHOU a: histórico de a % e fora %; esperado add@10,remove@10 e fora', v_events, v_left;
  end if;

  -- b) ordem inversa: o add de b em T20 processado antes da sincronização de T20 sem b
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':badd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'b@s.whatsapp.net'))), v_s + interval '20 minutes')
  returning id into v_id;
  perform manywolf.ingest_wa_event(v_id);
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '20 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'w@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'x@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                    order by e.occurred_at, coalesce(e.webhook_event_id, c_max))
  into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g and e.participant_jid = v_tag || 'b@s.whatsapp.net';
  select p.left_at is not null into v_left from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid = v_tag || 'b@s.whatsapp.net';
  if v_events is distinct from 'remove@20' or v_left is distinct from true then
    raise exception 'FALHOU b: histórico de b % e fora %; esperado remove@20 e fora', v_events, v_left;
  end if;

  -- c) ticket: o horário do banco (o mesmo relógio do received_at); y entra 2 s antes do ticket; w sai 1 s depois;
  -- a foto, lida a partir do ticket, tem w e não tem y
  v_t0 := manywolf.wa_sync_ticket();
  if v_t0 is distinct from now() then
    raise exception 'FALHOU c: o ticket % não é o horário do banco %', v_t0, now();
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':yadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'y@s.whatsapp.net'))), v_t0 - interval '2 seconds')
  returning id into v_id;
  perform manywolf.ingest_wa_event(v_id);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':wrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'w@s.whatsapp.net'))), v_t0 + interval '1 second')
  returning id into v_id;
  perform manywolf.ingest_wa_event(v_id);
  perform manywolf.apply_wa_group_members(v_g, v_t0, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'w@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'x@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  select string_agg(e.action, ',' order by e.occurred_at, coalesce(e.webhook_event_id, c_max)) into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g and e.participant_jid = v_tag || 'w@s.whatsapp.net';
  select p.left_at is not null into v_left from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid = v_tag || 'w@s.whatsapp.net';
  if v_events is distinct from 'remove' or v_left is distinct from true then
    raise exception 'FALHOU c1: histórico de w % e fora %; esperado remove e fora (o webhook depois do ticket vale)',
      v_events, v_left;
  end if;
  select string_agg(e.action, ',' order by e.occurred_at, coalesce(e.webhook_event_id, c_max)) into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g and e.participant_jid = v_tag || 'y@s.whatsapp.net';
  select p.left_at is not null into v_left from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid = v_tag || 'y@s.whatsapp.net';
  if v_events is distinct from 'add,remove' or v_left is distinct from true then
    raise exception 'FALHOU c2: histórico de y % e fora %; esperado add,remove e fora (a foto depois do ticket vale)',
      v_events, v_left;
  end if;

  -- d) x com changed_pos nulo (linha de antes da B11e) mudada em T40; o remove de x no mesmo instante perde
  update manywolf.wa_group_participants p set changed_at = v_s + interval '40 minutes', changed_pos = null
  where p.group_id = v_g and p.participant_jid = v_tag || 'x@s.whatsapp.net';
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':xrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'x@s.whatsapp.net'))), v_s + interval '40 minutes')
  returning id into v_id;
  perform manywolf.ingest_wa_event(v_id);
  if (select p.left_at from manywolf.wa_group_participants p
      where p.group_id = v_g and p.participant_jid = v_tag || 'x@s.whatsapp.net') is not null then
    raise exception 'FALHOU d: changed_pos nulo não valeu como a posição da sincronização (x saiu)';
  end if;

  -- e) posição gravada: a pelo webhook que perdeu fica com a da sincronização; w com a do seu webhook; z, linha nova
  -- pelo promote, com a do promote
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':zpro', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj, 'action', 'promote',
      'participants', jsonb_build_array(v_tag || 'z@s.whatsapp.net'))), v_s + interval '45 minutes')
  returning id into v_id;
  perform manywolf.ingest_wa_event(v_id);
  if (select p.changed_pos from manywolf.wa_group_participants p
      where p.group_id = v_g and p.participant_jid = v_tag || 'z@s.whatsapp.net') is distinct from v_id
     or (select p.changed_pos from manywolf.wa_group_participants p
      where p.group_id = v_g and p.participant_jid = v_tag || 'a@s.whatsapp.net') is distinct from c_max
     or (select p.changed_pos from manywolf.wa_group_participants p
         where p.group_id = v_g and p.participant_jid = v_tag || 'w@s.whatsapp.net') is distinct from
        (select e.id from manywolf.webhook_events e where e.event_id = v_tag || ':wrem') then
    raise exception 'FALHOU e: changed_pos da sincronização ou do webhook';
  end if;

  -- f) versões, atributos e grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'apply_wa_group_members', 'wa_sync_ticket')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'apply_wa_group_members', 'wa_sync_ticket')
           and p.proconfig = array['search_path=""']) <> 3
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members' and p.prosecdef)
     or not has_function_privilege('service_role', 'manywolf.wa_sync_ticket()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_sync_ticket()', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_sync_ticket()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or not has_function_privilege('service_role',
       'manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)', 'execute')
     or has_function_privilege('authenticated',
       'manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)', 'execute') then
    raise exception 'FALHOU f: versões, atributos ou grants';
  end if;

  raise exception 'OK: B11e: sincronização e webhook no mesmo instante, nas duas ordens, terminam com o histórico e o estado iguais (a sincronização depois); webhook depois do ticket vale mais que a foto e foto depois do webhook vale mais que ele; changed_pos nulo vale como a sincronização; versões e grants (rollback proposital)';
end
$$;
