-- Links rastreados nos envios de grupo e entradas e saídas pela sincronização (B11, 20270103120000). Antes dela:
-- PENDENTE. Depois: register_wa_links (só service_role) recusa entrada inválida (22023: vazio, mais de 5, esquema fora de
-- http/https, acima de 2048, espaço) e envio que não é desta tentativa (42501: outro token, outro status); devolve 1
-- código de 10 letras e dígitos por link, na ordem, e repetir devolve os mesmos; open_wa_link grava o clique (de pessoa
-- ou de robô) e devolve o destino gravado; código inexistente ou fora do formato: null e nada gravado. wa_link_report
-- (membro): P0002 do workspace antes do P0002 do disparo; por link e por grupo, só cliques de pessoa. kpis_overview:
-- links_rastreados = cliques de pessoa no período, só do workspace. apply_wa_group_members: na 1ª sincronização completa
-- todo mundo é base, sem evento; depois, quem entra (novo ou de volta) vira não base com evento add e quem some, evento
-- remove (webhook_event_id nulo); nada repete sobre linha que a ingest já gravou; o wa_group_report conta esses
-- eventos. Grants, RLS, versões e atributos. As chamadas rodam como postgres (dono), menos as do membro.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_wa1 uuid; v_wa2 uuid;
  v_pa text;
  v_g1 uuid; v_g2 uuid; v_g3 uuid; v_g4 uuid;
  v_b1 uuid; v_b2 uuid;
  v_s1 bigint; v_s2 bigint; v_s3 bigint; v_s4 bigint;
  v_t1 uuid := gen_random_uuid(); v_t2 uuid := gen_random_uuid(); v_t3 uuid := gen_random_uuid();
  v_u1 text := 'https://exemplo.com.br/oferta?x=1&y=2';
  v_u2 text := 'http://exemplo.com.br/b';
  v_c text[]; v_c2 text[]; v_c3 text[];
  v_e jsonb := '{}'::jsonb;
  v_r text; v_r2 text; v_r3 text;
  v_x jsonb; v_k jsonb;
  v_n int;
  v_ts timestamptz;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'register_wa_links') then
    raise exception 'PENDENTE: links rastreados e entradas pela sincronização ainda não aplicados (antes da 20270103120000)';
  end if;

  -- 0) montagem: membro (viewer) só no w1; 2 grupos com disparo no w1 e 1 no w2; envios em sending com token
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  -- B16: sem UTM no workspace do teste (aqui se prova o clique e o redirecionamento; só com a tabela no banco)
  if to_regclass('manywolf.workspace_utm') is not null then
    execute 'insert into manywolf.workspace_utm (workspace_id, enabled) values ($1, false)' using v_w1;
  end if;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_pa, now(), now()) returning id into v_wa1;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected',
          '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0'), now(), now()) returning id into v_wa2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_tag || '2@g.us', 'G2', true) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_wa2, v_tag || '3@g.us', 'G3', true) returning id into v_g3;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa1, v_pa, 'sending', now(), 'Veja ' || v_u1, 2) returning id into v_b1;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w2, v_wa2, v_pa, 'sending', now(), 'Veja ' || v_u1, 1) returning id into v_b2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_b1, v_g1, 'text', 1, 'sending', v_t1, now()) returning id into v_s1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w1, v_b1, v_g2, 'text', 2, 'sending', v_t2, now()) returning id into v_s2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w2, v_b2, v_g3, 'text', 1, 'sending', v_t3, now()) returning id into v_s3;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status)
  values (v_w1, v_b1, v_g1, 'media', 1, 'pending') returning id into v_s4;

  -- 1) register: entradas inválidas 22023; envio de outra tentativa ou fora de sending 42501; nada gravado
  begin perform manywolf.register_wa_links(null, v_t1, array[v_u1]); v_e := v_e || '{"envio_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('envio_nulo', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, null, array[v_u1]); v_e := v_e || '{"token_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('token_nulo', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, null); v_e := v_e || '{"lista_nula": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_nula', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, array[]::text[]); v_e := v_e || '{"vazia": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('vazia', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, array[v_u1, v_u1, v_u1, v_u1, v_u1, v_u1]); v_e := v_e || '{"seis": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('seis', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, array['javascript:alert(1)']); v_e := v_e || '{"javascript": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('javascript', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, array['ftp://exemplo.com.br/a']); v_e := v_e || '{"ftp": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ftp', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, array['https://exemplo.com.br/' || repeat('a', 2030)]); v_e := v_e || '{"longo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('longo', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t1, array['https://exemplo.com.br/a b']); v_e := v_e || '{"espaco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('espaco', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s1, v_t2, array[v_u1]); v_e := v_e || '{"outro_token": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_token', sqlstate); end;
  begin perform manywolf.register_wa_links(v_s4, v_t1, array[v_u1]); v_e := v_e || '{"pendente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('pendente', sqlstate); end;
  if v_e is distinct from '{"envio_nulo": "22023", "token_nulo": "22023", "lista_nula": "22023", "vazia": "22023",
       "seis": "22023", "javascript": "22023", "ftp": "22023", "longo": "22023", "espaco": "22023",
       "outro_token": "42501", "pendente": "42501"}'::jsonb
     or exists (select 1 from manywolf.wa_tracked_links l where l.send_id in (v_s1, v_s2, v_s3, v_s4)) then
    raise exception 'FALHOU 1: entradas %', v_e;
  end if;

  -- 2) register: 1 código por link, na ordem; repetir devolve os mesmos; a linha copia workspace, disparo e grupo
  v_c := manywolf.register_wa_links(v_s1, v_t1, array[v_u1, v_u2]);
  v_c2 := manywolf.register_wa_links(v_s1, v_t1, array[v_u1, v_u2]);
  v_c3 := manywolf.register_wa_links(v_s2, v_t2, array[v_u1, v_u2]);
  if cardinality(v_c) <> 2 or v_c[1] !~ '^[A-Za-z0-9]{10}$' or v_c[2] !~ '^[A-Za-z0-9]{10}$' or v_c[1] = v_c[2]
     or v_c2 is distinct from v_c or cardinality(v_c3) <> 2 or v_c3[1] = v_c[1]
     or (select count(*) from manywolf.wa_tracked_links l
         where l.send_id = v_s1 and l.workspace_id = v_w1 and l.broadcast_id = v_b1 and l.group_id = v_g1) <> 2
     or (select l.target_url from manywolf.wa_tracked_links l where l.code = v_c[1]) is distinct from v_u1
     or (select l.position from manywolf.wa_tracked_links l where l.code = v_c[2]) is distinct from 2::smallint then
    raise exception 'FALHOU 2: códigos % % %', v_c, v_c2, v_c3;
  end if;
  perform manywolf.register_wa_links(v_s3, v_t3, array[v_u1]);

  -- 3) open: grava o clique e devolve o destino gravado; inexistente ou fora do formato: null e nada gravado
  v_r := manywolf.open_wa_link(v_c[1], false);
  v_r2 := manywolf.open_wa_link(v_c[1], true);
  v_r3 := manywolf.open_wa_link(v_c3[1], false);
  if v_r is distinct from v_u1 or v_r2 is distinct from v_u1 or v_r3 is distinct from v_u1
     or manywolf.open_wa_link('ZZZZZZZZZZ', false) is not null
     or manywolf.open_wa_link('curto', false) is not null
     or manywolf.open_wa_link(null, false) is not null
     or manywolf.open_wa_link(v_c[2], null) is not null
     or (select count(*) from manywolf.wa_link_clicks k where k.workspace_id = v_w1) <> 3
     or (select count(*) from manywolf.wa_link_clicks k where k.code = v_c[1] and k.is_bot) <> 1 then
    raise exception 'FALHOU 3: open % % %', v_r, v_r2, v_r3;
  end if;
  -- clique de pessoa no w2: não pode aparecer no w1
  perform manywolf.open_wa_link((select l.code from manywolf.wa_tracked_links l where l.send_id = v_s3), false);
  -- now() é o fim do período do KPI (exclusivo) na mesma transação: os cliques ficam 1 min antes
  update manywolf.wa_link_clicks set clicked_at = now() - interval '1 minute' where workspace_id in (v_w1, v_w2);

  -- 4) relatório e KPI pelo membro (só cliques de pessoa, só do workspace)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_x := manywolf.wa_link_report(v_w1, v_b1);
  v_k := manywolf.kpis_overview(v_w1, 7);
  begin perform manywolf.wa_link_report(v_w2, v_b2); v_r := 'ok';
  exception when others then v_r := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.wa_link_report(v_w1, v_b2); v_r2 := 'ok';
  exception when others then v_r2 := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.wa_link_report(v_w1, null); v_r3 := 'ok';
  exception when others then v_r3 := sqlstate || ' ' || sqlerrm; end;
  reset role;
  if v_x is distinct from jsonb_build_object('links', jsonb_build_array(
       jsonb_build_object('position', 1, 'url', v_u1, 'clicks', 2, 'groups', jsonb_build_array(
         jsonb_build_object('group_id', v_g1, 'subject', 'G1', 'clicks', 1),
         jsonb_build_object('group_id', v_g2, 'subject', 'G2', 'clicks', 1))),
       jsonb_build_object('position', 2, 'url', v_u2, 'clicks', 0, 'groups', jsonb_build_array(
         jsonb_build_object('group_id', v_g1, 'subject', 'G1', 'clicks', 0),
         jsonb_build_object('group_id', v_g2, 'subject', 'G2', 'clicks', 0)))))
     or (v_k -> 'whatsapp' ->> 'links_rastreados')::int is distinct from 2 then
    raise exception 'FALHOU 4: relatório % kpi %', v_x, v_k -> 'whatsapp';
  end if;
  if v_r is distinct from 'P0002 Workspace não encontrado.' or v_r2 is distinct from 'P0002 Disparo não encontrado.'
     or v_r3 is distinct from 'P0002 Disparo não encontrado.' then
    raise exception 'FALHOU 4b: erros % | % | %', v_r, v_r2, v_r3;
  end if;

  -- 5) sincronização: 1ª completa (2 lotes) sem evento; depois entrada, saída e volta com evento; nada repetido sobre a
  -- linha que a ingest já gravou; o wa_group_report conta os eventos
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_tag || '4@g.us', 'G4', true) returning id into v_g4;
  v_ts := now() - interval '1 hour';
  perform manywolf.apply_wa_group_members(v_g4, v_ts, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net')), false);
  perform manywolf.apply_wa_group_members(v_g4, v_ts, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  if exists (select 1 from manywolf.wa_group_events e where e.group_id = v_g4)
     or (select count(*) from manywolf.wa_group_participants p where p.group_id = v_g4 and p.is_base) <> 3 then
    raise exception 'FALHOU 5: 1ª sincronização gerou evento ou deixou alguém fora da base';
  end if;
  -- 2ª: c entra, b sai
  perform manywolf.apply_wa_group_members(v_g4, v_ts + interval '10 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'c@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  if (select count(*) from manywolf.wa_group_events e where e.group_id = v_g4) <> 2
     or not exists (select 1 from manywolf.wa_group_events e
                    where e.group_id = v_g4 and e.participant_jid = v_tag || 'c@s.whatsapp.net' and e.action = 'add'
                      and e.webhook_event_id is null and e.workspace_id = v_w1
                      and e.occurred_at = v_ts + interval '10 minutes')
     or not exists (select 1 from manywolf.wa_group_events e
                    where e.group_id = v_g4 and e.participant_jid = v_tag || 'b@s.whatsapp.net' and e.action = 'remove'
                      and e.webhook_event_id is null)
     or (select p.is_base from manywolf.wa_group_participants p
         where p.group_id = v_g4 and p.participant_jid = v_tag || 'c@s.whatsapp.net') is distinct from false then
    raise exception 'FALHOU 5b: entrada e saída pela sincronização';
  end if;
  -- 3ª: b volta (add); a ingest já gravou d (com evento do webhook) e a saída de c (com evento): nada repete
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, is_base, changed_at)
  values (v_w1, v_g4, v_tag || 'd@s.whatsapp.net', false, v_ts + interval '15 minutes');
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, action, occurred_at)
  values (v_w1, v_g4, (floor(random() * 1e12))::bigint, v_tag || 'd@s.whatsapp.net', 'add', v_ts + interval '15 minutes'),
         (v_w1, v_g4, (floor(random() * 1e12))::bigint, v_tag || 'c@s.whatsapp.net', 'remove', v_ts + interval '15 minutes');
  update manywolf.wa_group_participants set left_at = v_ts + interval '15 minutes', changed_at = v_ts + interval '15 minutes'
  where group_id = v_g4 and participant_jid = v_tag || 'c@s.whatsapp.net';
  perform manywolf.apply_wa_group_members(v_g4, v_ts + interval '20 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'd@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  if (select count(*) from manywolf.wa_group_events e where e.group_id = v_g4) <> 5
     or (select count(*) from manywolf.wa_group_events e
         where e.group_id = v_g4 and e.participant_jid = v_tag || 'b@s.whatsapp.net' and e.action = 'add') <> 1
     or (select count(*) from manywolf.wa_group_events e
         where e.group_id = v_g4 and e.participant_jid = v_tag || 'd@s.whatsapp.net') <> 1
     or (select count(*) from manywolf.wa_group_events e
         where e.group_id = v_g4 and e.participant_jid = v_tag || 'c@s.whatsapp.net') <> 2
     -- B11b: quem volta sai da base; quem é base e nunca saiu continua base
     or (select p.is_base from manywolf.wa_group_participants p
         where p.group_id = v_g4 and p.participant_jid = v_tag || 'b@s.whatsapp.net') is distinct from false
     or (select p.is_base from manywolf.wa_group_participants p
         where p.group_id = v_g4 and p.participant_jid = v_tag || 'a@s.whatsapp.net') is distinct from true then
    raise exception 'FALHOU 5c: volta pela sincronização, base de quem voltou ou evento repetido sobre a linha da ingest (% eventos)',
      (select count(*) from manywolf.wa_group_events e where e.group_id = v_g4);
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_x := manywolf.wa_group_report(v_w1, current_date - 1, current_date + 1, array[v_g4]);
  reset role;
  if (v_x -> 'groups' -> 0 ->> 'joins')::int is distinct from 3 or (v_x -> 'groups' -> 0 ->> 'leaves')::int is distinct from 2 then
    raise exception 'FALHOU 5d: relatório de grupos %', v_x -> 'groups' -> 0 - 'days';
  end if;

  -- 6) privilégios, RLS, versões e atributos
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
    and p.proname in ('register_wa_links', 'open_wa_link', 'wa_link_report', 'kpis_overview', 'apply_wa_group_members');
  if v_n <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('register_wa_links', 'open_wa_link', 'wa_link_report', 'kpis_overview', 'apply_wa_group_members')) <> 5
     or not has_function_privilege('service_role', 'manywolf.register_wa_links(bigint, uuid, text[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.register_wa_links(bigint, uuid, text[])', 'execute')
     or has_function_privilege('anon', 'manywolf.register_wa_links(bigint, uuid, text[])', 'execute')
     or not has_function_privilege('service_role', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.open_wa_link(text, boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_link_report(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_link_report(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.kpis_overview(uuid, int)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)', 'execute')
     or has_any_column_privilege('authenticated', 'manywolf.wa_tracked_links', 'select')
     or has_any_column_privilege('anon', 'manywolf.wa_tracked_links', 'select')
     or has_any_column_privilege('authenticated', 'manywolf.wa_link_clicks', 'select')
     or has_any_column_privilege('anon', 'manywolf.wa_link_clicks', 'select')
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.wa_tracked_links'::regclass)
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.wa_link_clicks'::regclass)
     or (select a.attnotnull from pg_catalog.pg_attribute a
         where a.attrelid = 'manywolf.wa_group_events'::regclass and a.attname = 'webhook_event_id') then
    raise exception 'FALHOU 6: privilégios, RLS, versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: B11: register com entradas inválidas 22023 e outra tentativa 42501; 1 código por link, na ordem, idempotente; open grava o clique e devolve o destino gravado, inexistente null; relatório e KPI só com cliques de pessoa do workspace; P0002 do workspace antes do disparo; 1ª sincronização sem evento; entrada, saída e volta com evento; nada repetido sobre a ingest; wa_group_report conta; grants, RLS, versões e atributos (rollback proposital)';
end
$$;
