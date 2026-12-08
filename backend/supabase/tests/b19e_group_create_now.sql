-- Grupo avulso (B19e, 20270145120000). Antes dela: PENDENTE. Depois:
-- a) papéis: fora do workspace P0002; número de outro workspace P0002; viewer e agent 42501;
-- b) apoio obrigatório: nenhum, os dois juntos, a própria conta e o telefone igual ao do número: 22023 sem criar nada;
-- c) trava: closed e test (nome fora de "MW teste") recusam sem criar; test com "MW teste" cria;
-- d) nome exato: a linha com o nome aparado e sem numeração, posição 1, creating e o job wa_group_create; a resposta só
--    com o id; a claim cria com o nome exato e o apoio, promovido a admin;
-- e) por número: uma criação por vez; 60 min entre tentativas; teto de 5 em 24 h somando automáticos e avulsos (e o
--    automático conta o avulso);
-- f) o avulso fora: wa_rotation_list, wa_rotation_get, wa_rotation_save, wa_rotation_pause, link de entrada, campanha e
--    lançamento; wa_rotation_advance não mexe nele; run_wa_rotations adota o unknown, mas sem convite de 30 min nem
--    contagem;
-- g) wa_group_create_get: estado, grupo_id e convite_ok (todo papel), nunca o jid nem o convite; id de grupo
--    automático P0002;
-- h) versões e privilégios.
-- Montagem como postgres; as RPCs do front como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_base text := '5511' || lpad((floor(random() * 1e7))::int::text, 7, '0');
  v_tel constant text := '+55 (11) 91234-5678';
  c_params constant jsonb := '{"janela": {"inicio": "09:00", "fim": "21:00"}, "fases": {"aquecimento": {"mensagens": 3,
    "enquetes_min": 1}, "antes_da_live": {"mensagens": 2, "enquetes_min": 1}, "dia_da_live": {"mensagens": 4,
    "enquetes_min": 0}, "oferta": {"mensagens": 2, "enquetes_min": 0}}, "antes_da_live_dias": 1,
    "contagem_min": [180, 60, 15], "marcar_todos_max": 2}';
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_wa1 uuid; v_wa2 uuid; v_sup uuid; v_other uuid;
  v_g1 uuid; v_ga uuid; v_gb uuid;
  v_auto uuid; v_av uuid; v_av2 uuid; v_av3 uuid; v_rg uuid; v_rg2 uuid; v_x uuid;
  v_r jsonb; v_e text; v_n int; v_jobs int;
begin
  if not exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
                 and c.table_name = 'wa_rotations' and c.column_name = 'kind') then
    raise exception 'PENDENTE: grupo avulso ainda não aplicado (antes da 20270145120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  create function pg_temp.acc(p_ws uuid, p_phone text) returns uuid language plpgsql as $f$
  declare v_id uuid;
  begin
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
      status_event_at)
    values (p_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', p_phone, now() - interval '1 day',
      now() - interval '1 day')
    returning id into v_id;
    return v_id;
  end
  $f$;
  v_wa1 := pg_temp.acc(v_w1, v_base || '1');
  v_wa2 := pg_temp.acc(v_w1, v_base || '2');
  v_sup := pg_temp.acc(v_w1, v_base || '9');
  v_other := pg_temp.acc(v_w2, v_base || '3');
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'MW teste Turma 1', true, true) returning id into v_g1;

  -- a) papéis
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_group_create_now(v_w2, v_other, 'MW teste A', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_now(v_w1, v_other, 'MW teste A', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  if v_e is distinct from 'P0002 Workspace não encontrado.|P0002 Número de WhatsApp não encontrado.|'
       || repeat('42501 Só admin e editor criam grupos.|', 2) then
    raise exception 'FALHOU a: papéis: %', v_e;
  end if;

  -- b) apoio obrigatório
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, null, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, v_sup, v_tel);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, v_wa1, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, null, '+' || v_base || '1');
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, '   ', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  if v_e is distinct from '22023 Escolha um 2º número conectado para entrar nos grupos novos como admin.|'
       || '22023 Escolha só um número de apoio: um número conectado ou um telefone.|'
       || '22023 Escolha um 2º número conectado para entrar nos grupos novos como admin.|'
       || '22023 O telefone de apoio precisa ser diferente do número que cria o grupo.|'
       || '22023 O nome tem de 1 a 90 caracteres.|'
     or exists (select 1 from manywolf.wa_rotations r where r.workspace_id = v_w1) then
    raise exception 'FALHOU b: apoio: %', v_e;
  end if;

  -- c) trava
  update manywolf.wa_group_create_gate g set mode = 'closed' where g.id;
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.wa_group_create_gate g set mode = 'test' where g.id;
  set local role authenticated;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'Turma VIP', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  if v_e is distinct from '22023 A criação de grupos pelo WolFlow está desligada pela Wolf.|'
       || '22023 Com a criação em teste, o nome do grupo precisa começar com "MW teste".|'
     or exists (select 1 from manywolf.wa_rotations r where r.workspace_id = v_w1) then
    raise exception 'FALHOU c: trava: %', v_e;
  end if;

  -- d) nome exato (com a trava em test e o nome "MW teste")
  set local role authenticated;
  v_r := manywolf.wa_group_create_now(v_w1, v_wa1, '  MW teste VIP  ', 'Regras do grupo', null, true, false, null, v_tel);
  reset role;
  v_av := (v_r->>'id')::uuid;
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_av;
  if v_r - 'id' <> '{}'::jsonb or v_av is null
     or (select r.kind || '|' || r.name_base || '|' || r.status || '|' || coalesce(r.support_phone, '') || '|'
                || coalesce(r.support_account_id::text, '') || '|' || r.only_admins_send || '|' || r.only_admins_edit
         from manywolf.wa_rotations r where r.id = v_av)
        is distinct from 'avulso|MW teste VIP|active|5511912345678||true|false'
     or (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_av) <> 1
     or (select rg.position || '|' || rg.subject || '|' || rg.state || '|' || (rg.group_id is null)
         from manywolf.wa_rotation_groups rg where rg.id = v_rg) is distinct from '1|MW teste VIP|creating|true'
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_create' and j.status = 'pending'
         and j.payload = jsonb_build_object('wa_account_id', v_wa1, 'rotation_group_id', v_rg)) <> 1 then
    raise exception 'FALHOU d1: criação: %', v_r;
  end if;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  if v_r - 'token' is distinct from jsonb_build_object('result', 'create', 'subject', 'MW teste VIP',
       'description', 'Regras do grupo', 'participants', jsonb_build_array('5511912345678'), 'promote', true) then
    raise exception 'FALHOU d2: claim: %', v_r;
  end if;

  -- e) por número: uma por vez (a tentativa acima ainda sem resultado), 60 min e o teto de 5
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'Turma B', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.wa_rotation_groups rg set state = 'failed', attempt_at = now() - interval '30 minutes'
  where rg.id = v_rg;
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.rotation_group_id = v_rg
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '30 minutes' from d;
  end if;
  set local role authenticated;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'Turma B', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  if v_e is distinct from '22023 Este número já está criando um grupo. Espere ele ficar pronto.|'
       || '22023 Espere 60 minutos entre um grupo novo e outro neste número.|'
     or (select count(*) from manywolf.wa_rotations r where r.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU e1: uma por vez e 60 min: %', v_e;
  end if;
  update manywolf.wa_rotation_groups rg set attempt_at = now() - interval '61 minutes' where rg.id = v_rg;
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.rotation_group_id = v_rg
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '61 minutes' from d;
  end if;
  set local role authenticated;
  v_av2 := (manywolf.wa_group_create_now(v_w1, v_wa1, 'Turma B', null, null, null, null, v_sup, null)->>'id')::uuid;
  reset role;
  if v_av2 is null then
    raise exception 'FALHOU e2: depois de 60 min não criou';
  end if;
  -- teto de 5 no número 2: 3 tentativas do automático e 2 de avulsos em 24 h
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, daily_max, entry_code)
  values (v_w1, v_wa2, v_sup, 'MW teste Auto', 5, manywolf.wa_rotation_code()) returning id into v_auto;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at)
  select v_w1, v_auto, v_wa2, i, 'MW teste Auto ' || i, 'failed', now() - make_interval(hours => i + 1)
  from generate_series(1, 3) i;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
  values (v_w1, v_wa2, v_sup, 'Avulso 1', manywolf.wa_rotation_code(), 'avulso') returning id into v_x;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at)
  values (v_w1, v_x, v_wa2, 1, 'Avulso 1', 'failed', now() - interval '5 hours');
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
  values (v_w1, v_wa2, v_sup, 'Avulso 2', manywolf.wa_rotation_code(), 'avulso') returning id into v_av3;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at)
  values (v_w1, v_av3, v_wa2, 1, 'Avulso 2', 'failed', now() - interval '6 hours');
  -- auditoria 14/11 (quando já no banco): as 5 tentativas também na tabela das tentativas (é dela que o teto conta)
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select rg.workspace_id, rg.wa_account_id, rg.id, rg.attempt_at from manywolf.wa_rotation_groups rg
    where rg.wa_account_id = v_wa2 and rg.attempt_at is not null;
  end if;
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_group_create_now(v_w1, v_wa2, 'Turma C', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  if v_e is distinct from '22023 Este número já criou 5 grupos nas últimas 24 horas. Tente de novo amanhã.|'
     or manywolf.wa_rotation_request_create(v_auto) is distinct from 'daily' then
    raise exception 'FALHOU e3: teto de 5 somado: %', v_e;
  end if;
  delete from manywolf.wa_rotations r where r.id = v_av3;
  -- auditoria 14/11 (quando já no banco): apagar o avulso não apaga a tentativa: o teto continua 5; a mais velha passa
  -- de 24 h e libera
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    set local role authenticated;
    v_e := '';
    begin perform manywolf.wa_group_create_now(v_w1, v_wa2, 'Turma C', null, null, null, null, v_sup, null);
    exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
    reset role;
    if v_e is distinct from '22023 Este número já criou 5 grupos nas últimas 24 horas. Tente de novo amanhã.|' then
      raise exception 'FALHOU e3b: o avulso apagado liberou o teto: %', v_e;
    end if;
  end if;
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.wa_account_id = v_wa2 and t.attempted_at < now() - interval '5 hours 30 minutes'
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '25 hours' from d;
  end if;
  set local role authenticated;
  v_r := manywolf.wa_group_create_now(v_w1, v_wa2, 'Turma C', null, null, null, null, v_sup, null);
  reset role;
  if v_r->>'id' is null then
    raise exception 'FALHOU e4: com 4 em 24 h não criou';
  end if;

  -- f) o avulso fora das listas, do link, da campanha e do lançamento
  update manywolf.wa_launch_manuals set is_active = false where is_active;
  insert into manywolf.wa_launch_manuals (version, body, params, is_active)
  values ((select coalesce(max(m.version), 0) + 1 from manywolf.wa_launch_manuals m),
    'Manual neutro de teste.', c_params, true);
  set local role authenticated;
  v_r := manywolf.wa_rotation_list(v_w1);
  v_e := '';
  begin perform manywolf.wa_rotation_get(v_w1, v_av);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, v_av, v_wa1, v_sup, 'MW teste X', null, null, null, null, 1000, 80, 3,
      null, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_rotation_pause(v_w1, v_av, true);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w1, 'name', 'Camp ' || v_tag,
      'wa_account_id', v_wa1, 'group_ids', jsonb_build_array(v_g1), 'steps', '[]'::jsonb, 'rotation_id', v_av), null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.request_ai_wa_launch(v_w1, v_wa1, array[v_g1], 'Material do lançamento.', current_date,
      (now() + interval '3 days')::timestamp, 'https://exemplo.com/live', 'direto', v_av);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  if v_r::text like '%' || v_av::text || '%' or v_r::text like '%' || v_av2::text || '%'
     or v_r::text not like '%' || v_auto::text || '%'
     or v_e is distinct from repeat('P0002 Grupo automático não encontrado.|', 5) then
    raise exception 'FALHOU f1: avulso nas RPCs do grupo automático: % %', v_e, v_r;
  end if;
  if manywolf.open_wa_entry_link((select r.entry_code from manywolf.wa_rotations r where r.id = v_av), false)
       is distinct from jsonb_build_object('result', 'not_found')
     or manywolf.open_wa_entry_link((select r.entry_code from manywolf.wa_rotations r where r.id = v_auto), false)->>'result'
       = 'not_found' then
    raise exception 'FALHOU f2: link de entrada do avulso';
  end if;
  -- advance: o avulso pronto não vira grupo da vez nem pede o próximo
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || 'a@g.us', 'MW teste VIP', true, true) returning id into v_ga;
  update manywolf.wa_rotation_groups rg
  set state = 'ready', group_id = v_ga, invite_code = 'AbCdEfGhIjKlMnOpQrSt12', invite_checked_at = now() - interval '2 hours',
      send_rule_done_at = now(), edit_rule_done_at = now(), ready_at = now()
  where rg.id = v_rg;
  perform manywolf.wa_rotation_advance(v_av);
  if (select r.status || '|' || coalesce(r.current_position::text, '') from manywolf.wa_rotations r where r.id = v_av)
       is distinct from 'active|'
     or (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg) is distinct from 'ready'
     or (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_av) <> 1 then
    raise exception 'FALHOU f3: advance mexeu no avulso';
  end if;
  -- run: adota o unknown do avulso 2, sem convite de 30 min nem contagem dos avulsos
  select rg.id into v_rg2 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_av2;
  update manywolf.wa_rotation_groups rg
  set state = 'unknown', attempt_at = now() - interval '10 minutes', sync_seen_at = null, unknown_syncs = 0
  where rg.id = v_rg2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || 'b@g.us', 'Turma B', true, true) returning id into v_gb;
  -- os jobs da criação ficam feitos e com a chave trocada (a de 1 min pode ser igual à de 5 min do run)
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':feito'
  where j.status = 'pending' and j.payload->>'rotation_group_id' in (v_rg::text, v_rg2::text);
  perform manywolf.run_wa_rotations();
  select count(*) into v_jobs from manywolf.jobs j
  where j.status = 'pending' and ((j.kind = 'wa_group_create' and j.payload->>'rotation_group_id' = v_rg::text)
    or (j.kind = 'wa_group_members' and j.payload->>'group_id' in (v_ga::text, v_gb::text)));
  if (select rg.state || '|' || coalesce(rg.group_id::text, '') from manywolf.wa_rotation_groups rg where rg.id = v_rg2)
       is distinct from 'creating|' || v_gb::text
     or not exists (select 1 from manywolf.jobs j where j.status = 'pending' and j.kind = 'wa_group_create'
                    and j.payload->>'rotation_group_id' = v_rg2::text)
     or v_jobs <> 0 then
    raise exception 'FALHOU f4: run_wa_rotations com o avulso (jobs indevidos: %)', v_jobs;
  end if;

  -- g) o estado do avulso, para todo papel, sem jid nem convite
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_r := manywolf.wa_group_create_get(v_w1, v_av);
  v_e := '';
  begin perform manywolf.wa_group_create_get(v_w1, v_auto);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_get(v_w2, v_av);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  if v_r is distinct from jsonb_build_object('estado', 'ready', 'grupo_id', v_ga, 'convite_ok', true)
     or v_r::text like '%AbCdEfGh%' or v_r::text like '%@g.us%'
     or v_e is distinct from 'P0002 Grupo não encontrado.|P0002 Workspace não encontrado.|' then
    raise exception 'FALHOU g: estado do avulso: % %', v_r, v_e;
  end if;

  -- h) versões e privilégios
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('wa_rotation_list', 'wa_rotation_get', 'wa_rotation_save',
    'wa_rotation_pause', 'wa_rotation_advance', 'run_wa_rotations', 'open_wa_entry_link', 'wa_group_campaign_save_as',
    'request_ai_wa_launch', 'wa_group_create_now', 'wa_group_create_get');
  if v_n <> 11
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_create_now' and p.prosecdef)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_create_get' and p.prosecdef)
     or not has_function_privilege('authenticated',
       'manywolf.wa_group_create_now(uuid, uuid, text, text, uuid, boolean, boolean, uuid, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_group_create_get(uuid, uuid)', 'execute')
     or has_function_privilege('anon',
       'manywolf.wa_group_create_now(uuid, uuid, text, text, uuid, boolean, boolean, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_group_create_get(uuid, uuid)', 'execute') then
    raise exception 'FALHOU h: versões (%) ou privilégios', v_n;
  end if;

  raise exception 'OK: B19e: papéis, apoio obrigatório e trava closed e test recusam sem criar; o avulso nasce com o nome exato, posição 1 e o job, e a claim cria com o apoio; uma criação por vez, 60 min e teto de 5 em 24 h somando automáticos e avulsos; o avulso fica fora das listas, do link, da campanha e do lançamento, o advance não mexe nele e o run adota o unknown sem convite nem contagem; o estado sai sem jid nem convite; versões e privilégios (rollback proposital)';
end
$$;
