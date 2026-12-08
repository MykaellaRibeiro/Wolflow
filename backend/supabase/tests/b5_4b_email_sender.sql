-- Lease e fila do mw-email-sender (B5.4b, 20261115120000). Antes dela: PENDENTE. Depois: o lease é de um dono só
-- (outro dono recusado; o mesmo renova; vencido passa a outro; só o dono solta; entradas inválidas 22023);
-- email_sender_next devolve uma campanha por workspace, na ordem do rodízio (sem lote antes, depois o último lote mais
-- antigo), com start para agendada e vencida e claim para sending e para paused por quota de um dia anterior no fuso,
-- e o nome do workspace; fora: agendada no futuro, paused manual, paused por quota de hoje, done, draft; p_limit de 1 a
-- 50; só service_role executa; a tabela do lease sem grant; uma versão de cada, SECURITY DEFINER e search_path vazio.
-- O banco é compartilhado: o resultado do next é filtrado pelas campanhas criadas aqui. O lease real é zerado no
-- começo (a transação é desfeita no fim). Cada chamada guarda o resultado numa variável; a leitura vem no comando
-- seguinte. As chamadas rodam como service_role; a montagem e as leituras, como postgres.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid; v_w3 uuid; v_w4 uuid;
  c_a uuid; c_b uuid; c_c uuid; c_d uuid; c_e uuid; c_f uuid; c_g uuid; c_h uuid; c_i uuid; c_j uuid;
  v_ids uuid[];
  v_o1 uuid := gen_random_uuid();
  v_o2 uuid := gen_random_uuid();
  v_r jsonb; v_r2 jsonb;
  v_l jsonb := '[]'::jsonb;
  v_e jsonb := '{}'::jsonb;
  v_n int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_sender_next') then
    raise exception 'PENDENTE: lease e fila do mw-email-sender ainda não aplicados (antes da 20261115120000)';
  end if;

  -- 0) montagem, como postgres. w1 (São Paulo): A agendada no futuro, B sending com último lote há 10 min, C sending
  -- com lote há 1 min, D paused manual, E done, F draft. w2: G agendada e vencida. w3 (Tóquio): I paused por quota de
  -- hoje, J sending sem lote. w4 (Tóquio): H paused por quota de ontem
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Sao_Paulo') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w3', 'Asia/Tokyo') returning id into v_w3;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w4', 'Asia/Tokyo') returning id into v_w4;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at)
  values (v_w1, 'A', 'scheduled', now() + interval '1 hour') returning id into c_a;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, started_at)
  values (v_w1, 'B', 'sending', now() - interval '1 day', now() - interval '1 day') returning id into c_b;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, started_at)
  values (v_w1, 'C', 'sending', now() - interval '2 days', now() - interval '2 days') returning id into c_c;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, pause_reason, paused_at)
  values (v_w1, 'D', 'paused', now() - interval '1 day', 'manual', now() - interval '1 day') returning id into c_d;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, finished_at)
  values (v_w1, 'E', 'done', now() - interval '1 day', now()) returning id into c_e;
  insert into manywolf.email_campaigns (workspace_id, name) values (v_w1, 'F') returning id into c_f;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at)
  values (v_w2, 'G', 'scheduled', now() - interval '1 hour') returning id into c_g;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, pause_reason, paused_at)
  values (v_w4, 'H', 'paused', now() - interval '2 days', 'quota', now() - interval '1 day') returning id into c_h;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, pause_reason, paused_at)
  values (v_w3, 'I', 'paused', now() - interval '4 days', 'quota', now()) returning id into c_i;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at, started_at)
  values (v_w3, 'J', 'sending', now() - interval '3 hours', now() - interval '3 hours') returning id into c_j;
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key, state, claimed_at)
  values
    (c_b, 1, v_w1, v_tag || '-b1', 'sent', now() - interval '10 minutes'),
    (c_c, 1, v_w1, v_tag || '-c1', 'sent', now() - interval '20 minutes'),
    (c_c, 2, v_w1, v_tag || '-c2', 'sent', now() - interval '1 minute');
  v_ids := array[c_a, c_b, c_c, c_d, c_e, c_f, c_g, c_h, c_i, c_j];

  -- 1) fila: H (sem lote, agendada há 2 dias), J (sem lote, há 3 h), G (sem lote, há 1 h), B (lote há 10 min); C fica
  -- atrás de B no w1 (lote mais novo); A, D, E, F e I fora
  set local role service_role;
  v_r := manywolf.email_sender_next(50);
  v_r2 := manywolf.email_sender_next(1);
  reset role;
  select coalesce(jsonb_agg(x.v order by x.o), '[]'::jsonb) into v_l
  from jsonb_array_elements(v_r) with ordinality x(v, o)
  where (x.v->>'campaign_id')::uuid = any (v_ids);
  if v_l is distinct from jsonb_build_array(
       jsonb_build_object('campaign_id', c_h, 'action', 'claim', 'workspace_name', v_tag || '_w4'),
       jsonb_build_object('campaign_id', c_j, 'action', 'claim', 'workspace_name', v_tag || '_w3'),
       jsonb_build_object('campaign_id', c_g, 'action', 'start', 'workspace_name', v_tag || '_w2'),
       jsonb_build_object('campaign_id', c_b, 'action', 'claim', 'workspace_name', v_tag || '_w1'))
     or jsonb_typeof(v_r2) <> 'array' or jsonb_array_length(v_r2) <> 1 then
    raise exception 'FALHOU 1: fila % (limite 1: %)', v_l, v_r2;
  end if;

  -- 2) depois de um lote novo em B, C (lote há 1 min) passa à frente no w1
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key, state, claimed_at)
  values (c_b, 2, v_w1, v_tag || '-b2', 'sending', now());
  set local role service_role;
  v_r := manywolf.email_sender_next(50);
  reset role;
  select coalesce(jsonb_agg(x.v->>'campaign_id' order by x.o), '[]'::jsonb) into v_l
  from jsonb_array_elements(v_r) with ordinality x(v, o)
  where (x.v->>'campaign_id')::uuid = any (array[c_b, c_c]);
  if v_l is distinct from jsonb_build_array(c_c) then
    raise exception 'FALHOU 2: rodízio no workspace %', v_l;
  end if;

  -- 3) lease: o1 pega; o2 recusado; o1 renova; o2 não solta o do o1; vencido passa ao o2; o2 solta
  update manywolf.email_sender_lease set owner = null, lease_until = null;
  set local role service_role;
  v_l := jsonb_build_array(
    manywolf.email_sender_lease(v_o1, 60), manywolf.email_sender_lease(v_o2, 60), manywolf.email_sender_lease(v_o1, 60),
    manywolf.email_sender_release(v_o2));
  reset role;
  if v_l is distinct from '[true, false, true, false]'::jsonb
     or not exists (select 1 from manywolf.email_sender_lease l where l.owner = v_o1
                    and l.lease_until = now() + interval '60 seconds') then
    raise exception 'FALHOU 3: lease %', v_l;
  end if;
  update manywolf.email_sender_lease set lease_until = now() - interval '1 second';
  set local role service_role;
  v_l := jsonb_build_array(manywolf.email_sender_lease(v_o2, 30), manywolf.email_sender_lease(v_o1, 30),
    manywolf.email_sender_release(v_o2), manywolf.email_sender_release(v_o2));
  reset role;
  if v_l is distinct from '[true, false, true, false]'::jsonb
     or not exists (select 1 from manywolf.email_sender_lease l where l.owner is null and l.lease_until is null)
     or (select count(*) from manywolf.email_sender_lease) <> 1 then
    raise exception 'FALHOU 3: lease vencido e release %', v_l;
  end if;

  -- 4) entradas inválidas: 22023, sem mudar o lease
  set local role service_role;
  begin perform manywolf.email_sender_lease(null, 60); v_e := v_e || '{"dono_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dono_nulo', sqlstate); end;
  begin perform manywolf.email_sender_lease(v_o1, 0); v_e := v_e || '{"zero": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('zero', sqlstate); end;
  begin perform manywolf.email_sender_lease(v_o1, 121); v_e := v_e || '{"121": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('121', sqlstate); end;
  begin perform manywolf.email_sender_lease(v_o1, null); v_e := v_e || '{"segundos_nulos": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('segundos_nulos', sqlstate); end;
  begin perform manywolf.email_sender_release(null); v_e := v_e || '{"release_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('release_nulo', sqlstate); end;
  begin perform manywolf.email_sender_next(0); v_e := v_e || '{"limite_0": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('limite_0', sqlstate); end;
  begin perform manywolf.email_sender_next(51); v_e := v_e || '{"limite_51": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('limite_51', sqlstate); end;
  begin perform manywolf.email_sender_next(null); v_e := v_e || '{"limite_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('limite_nulo', sqlstate); end;
  reset role;
  if v_e is distinct from '{"dono_nulo": "22023", "zero": "22023", "121": "22023", "segundos_nulos": "22023",
       "release_nulo": "22023", "limite_0": "22023", "limite_51": "22023", "limite_nulo": "22023"}'::jsonb
     or not exists (select 1 from manywolf.email_sender_lease l where l.owner is null) then
    raise exception 'FALHOU 4: entradas inválidas %', v_e;
  end if;

  -- 5) privilégios: só service_role executa; a tabela do lease sem grant; authenticated chamando: 42501
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_sender_lease(v_o1, 60); v_e := v_e || '{"lease": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lease', sqlstate); end;
  begin perform manywolf.email_sender_next(1); v_e := v_e || '{"next": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('next', sqlstate); end;
  reset role;
  select count(*) into v_n
  from unnest(array['anon', 'authenticated', 'service_role']) r,
       unnest(array['manywolf.email_sender_lease(uuid, integer)', 'manywolf.email_sender_release(uuid)',
                    'manywolf.email_sender_next(integer)']) f
  where has_function_privilege(r, f, 'execute') <> (r = 'service_role');
  if v_e is distinct from '{"lease": "42501", "next": "42501"}'::jsonb or v_n <> 0
     or has_table_privilege('service_role', 'manywolf.email_sender_lease', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_sender_lease', 'select')
     or has_table_privilege('service_role', 'manywolf.email_sender_lease', 'update') then
    raise exception 'FALHOU 5: privilégios % (%)', v_e, v_n;
  end if;

  -- 6) uma versão de cada, SECURITY DEFINER e search_path vazio
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_sender_lease', 'email_sender_release', 'email_sender_next')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 3 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('email_sender_lease', 'email_sender_release', 'email_sender_next')) <> 3 then
    raise exception 'FALHOU 6: versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: B5.4b: fila com uma campanha por workspace no rodízio (sem lote antes, depois o último lote mais antigo), start e claim, quota de ontem no fuso entra e a de hoje não, agendada no futuro, manual, done e draft fora, limite de 1 a 50; lease de um dono só (outro recusado, o mesmo renova, vencido passa, só o dono solta), entradas inválidas 22023; só service_role executa; tabela sem grant; uma versão de cada, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
