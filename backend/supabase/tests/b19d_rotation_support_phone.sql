-- Número de apoio por telefone no grupo automático (B19d, 20270135120000). Antes dela: PENDENTE. Depois:
-- a) wa_rotation_save: conta e telefone juntos, nenhum dos dois, telefone igual ao do número principal e formato
--    inválido: 22023 sem salvar; telefone válido (+55, com espaço, parêntese e hífen) salva só os dígitos; editar sem
--    mandar apoio mantém o telefone; trocar para conta limpa o telefone e voltar grava de novo;
-- b) o detalhe mostra só apoio_tipo e apoio_final (4 últimos dígitos); o telefone fora das RPCs do front, dos erros e
--    dos avisos; sem privilégio na coluna para authenticated e anon;
-- c) a reserva sai e a claim (service_role) cria com o telefone, promovido a admin;
-- d) recusa http_400 com o telefone de apoio: failed com o código e o aviso claro; outro código, ou grupo automático
--    com conta de apoio: o aviso de antes;
-- e) conta e telefone juntos na tabela: recusado; apagar o grupo automático apaga o telefone;
-- f) versões e privilégios.
-- Montagem como postgres; as RPCs do front como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_tel constant text := '+55 (11) 91234-5678';
  v_dig constant text := '5511912345678';
  v_user uuid;
  v_w1 uuid;
  v_wa1 uuid; v_wa3 uuid; v_sup uuid;
  v_g1 uuid; v_g3 uuid;
  v_rot uuid; v_rot3 uuid; v_rg uuid; v_rg3 uuid;
  v_r jsonb; v_e text; v_out text; v_bad text; v_n int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_create' and p.prosrc like '%B19d%') then
    raise exception 'PENDENTE: número de apoio por telefone ainda não aplicado (antes da 20270135120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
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
  v_wa1 := pg_temp.acc(v_w1, '5511987650001');
  v_wa3 := pg_temp.acc(v_w1, '5511987650003');
  v_sup := pg_temp.acc(v_w1, '5511987654321');
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'MW teste Turma 1', true, true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa3, v_tag || '3@g.us', 'MW teste Conta 1', true, true) returning id into v_g3;

  -- a) o apoio no save
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  for v_bad, v_rot in values
      (v_tel, v_sup),                      -- os dois juntos
      (null, null),                        -- nenhum
      ('', null),                          -- vazio é nenhum
      ('+55 11 98765-0001', null),         -- igual ao número principal
      ('11912345678', null),               -- sem +55
      ('+5511123', null),                  -- curto
      ('+1 415 555 0000', null),           -- fora do Brasil
      ('+55 01 91234-5678', null),         -- DDD com 0
      ('+55 11 91234-5678 ramal', null)    -- texto
  loop
    begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, v_rot, 'MW teste Turma', null, null, null, null, 50, 80,
        3, null, v_bad); v_e := v_e || 'aceito|';
    exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  end loop;
  v_r := manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 50, 80, 3, v_g1,
    v_tel);
  v_rot := (v_r->>'id')::uuid;
  v_out := v_r::text || manywolf.wa_rotation_get(v_w1, v_rot)::text || manywolf.wa_rotation_list(v_w1)::text;
  v_r := manywolf.wa_rotation_get(v_w1, v_rot);
  reset role;
  if v_e is distinct from '22023 Escolha só um número de apoio: um número conectado ou um telefone.|'
       || repeat('22023 Escolha um 2º número conectado para entrar nos grupos novos como admin.|', 2)
       || '22023 O telefone de apoio precisa ser diferente do número do grupo automático.|'
       || repeat('22023 Digite o telefone de apoio com +55, DDD e número, por exemplo +55 11 91234-5678.|', 5) then
    raise exception 'FALHOU a1: apoio no save: %', v_e;
  end if;
  if (select count(*) from manywolf.wa_rotations r where r.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU a2: save recusado gravou';
  end if;
  if (select r.support_phone is distinct from v_dig or r.support_account_id is not null
      from manywolf.wa_rotations r where r.id = v_rot) then
    raise exception 'FALHOU a3: telefone não gravado só com os dígitos';
  end if;

  -- b) o detalhe só com o tipo e os 4 finais
  if v_r->>'apoio_tipo' is distinct from 'telefone' or v_r->>'apoio_final' is distinct from '5678'
     or v_r->'support_account_id' is distinct from 'null'::jsonb then
    raise exception 'FALHOU b1: apoio no detalhe: tipo %, final %', v_r->>'apoio_tipo', v_r->>'apoio_final';
  end if;

  -- a) edição: sem mandar apoio mantém o telefone; trocar para conta limpa; voltar grava
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.wa_rotation_save(v_w1, v_rot, v_wa1, null, 'MW teste Turma', 'editado', null, null, null, 50, 80, 3,
    null);
  reset role;
  v_e := (select r.support_phone from manywolf.wa_rotations r where r.id = v_rot);
  set local role authenticated;
  perform manywolf.wa_rotation_save(v_w1, v_rot, v_wa1, v_sup, 'MW teste Turma', null, null, null, null, 50, 80, 3, null,
    null);
  v_r := manywolf.wa_rotation_get(v_w1, v_rot);
  v_out := v_out || v_r::text;
  reset role;
  if v_e is distinct from v_dig then
    raise exception 'FALHOU a4: editar sem mandar apoio não manteve o telefone';
  end if;
  if (select r.support_phone is not null or r.support_account_id is distinct from v_sup
      from manywolf.wa_rotations r where r.id = v_rot)
     or v_r->>'apoio_tipo' is distinct from 'conta' or v_r->>'apoio_final' is distinct from '4321' then
    raise exception 'FALHOU a5: troca para conta: tipo %, final %', v_r->>'apoio_tipo', v_r->>'apoio_final';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.wa_rotation_save(v_w1, v_rot, v_wa1, null, 'MW teste Turma', null, null, null, null, 50, 80, 3, null,
    v_tel);
  -- o grupo automático com conta de apoio (para o aviso de antes em d)
  v_rot3 := (manywolf.wa_rotation_save(v_w1, null, v_wa3, v_sup, 'MW teste Conta', null, null, null, null, 50, 80, 3,
    v_g3)->>'id')::uuid;
  v_out := v_out || manywolf.wa_rotation_get(v_w1, v_rot)::text || manywolf.wa_rotation_list(v_w1)::text;
  reset role;
  if (select r.support_phone is distinct from v_dig or r.support_account_id is not null
      from manywolf.wa_rotations r where r.id = v_rot) then
    raise exception 'FALHOU a6: voltar para telefone';
  end if;

  -- b) telefone fora das RPCs do front e dos erros; sem privilégio na coluna
  if v_out like '%' || substr(v_dig, 3) || '%' or v_out like '%91234%' then
    raise exception 'FALHOU b2: telefone numa RPC do front';
  end if;
  if has_column_privilege('authenticated', 'manywolf.wa_rotations', 'support_phone', 'select')
     or has_column_privilege('anon', 'manywolf.wa_rotations', 'support_phone', 'select')
     or has_column_privilege('authenticated', 'manywolf.wa_rotations', 'support_phone', 'update') then
    raise exception 'FALHOU b3: coluna do telefone com privilégio para o front';
  end if;
  -- só as 5 funções da B19d tocam no telefone, e das que o front chama só a save (que recebe) e o detalhe (4 finais)
  select string_agg(p.proname, ',' order by p.proname) into v_e
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosrc like '%support_phone%';
  -- B19e: a wa_group_create_now (quando já está no banco) também recebe o telefone, como a save, e nunca o devolve
  -- auditoria 14/11: a run_wa_rotations só apaga o telefone do avulso (nenhum grant ao front)
  v_out := 'apply_wa_group_created,claim_wa_group_create,'
    || case when exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                         where n.nspname = 'manywolf' and p.proname = 'run_wa_rotations'
                           and p.prosrc like '%auditoria 14/11%')
            then 'run_wa_rotations,' else '' end
    || case when exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                         where n.nspname = 'manywolf' and p.proname = 'wa_group_create_now')
            then 'wa_group_create_now,' else '' end
    || 'wa_rotation_get,wa_rotation_request_create,wa_rotation_save';
  if v_e is distinct from v_out
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.prosrc like '%support_phone%'
                  and p.proname not in ('wa_rotation_save', 'wa_rotation_get', 'wa_group_create_now')
                  and (has_function_privilege('authenticated', p.oid, 'execute')
                       or has_function_privilege('anon', p.oid, 'execute'))) then
    raise exception 'FALHOU b4: funções com o telefone: %', v_e;
  end if;

  -- c) a reserva sai e o create leva o telefone, promovido a admin
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 1;
  perform manywolf.apply_wa_rotation_step(v_rg, v_w1, 'invite', 'AbCdEfGhIjKlMnOpQrStU1');
  perform manywolf.wa_rotation_after_count(v_g1, v_w1, 40);
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 2;
  if v_rg is null then raise exception 'FALHOU c1: com o telefone de apoio, aos 80%% não reservou a Turma 2'; end if;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  if v_r - 'token' is distinct from jsonb_build_object('result', 'create', 'subject', 'MW teste Turma 2',
       'description', null, 'participants', jsonb_build_array(v_dig), 'promote', true) then
    raise exception 'FALHOU c2: create sem o telefone: %', v_r->>'result';
  end if;

  -- d) recusa http_400 com o telefone de apoio: failed com o código e o aviso claro
  delete from manywolf.notifications n where n.workspace_id = v_w1;
  v_e := manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_400');
  if v_e is distinct from 'failed'
     or (select rg.state || ' ' || rg.error_code from manywolf.wa_rotation_groups rg where rg.id = v_rg)
        is distinct from 'failed http_400'
     or (select string_agg(n.kind || ': ' || n.body, '|') from manywolf.notifications n where n.workspace_id = v_w1)
        is distinct from 'wa_rotation_support_phone: O número de apoio não tem WhatsApp ou recusou o grupo.' then
    raise exception 'FALHOU d1: recusa com o telefone: %', v_e;
  end if;
  -- outro código: o aviso de antes
  update manywolf.wa_rotation_groups rg set attempt_at = now() - interval '2 hours' where rg.id = v_rg;
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.rotation_group_id = v_rg
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '2 hours' from d;
  end if;
  delete from manywolf.notifications n where n.workspace_id = v_w1;
  if manywolf.wa_rotation_request_create(v_rot) <> 'reserved' then raise exception 'FALHOU d2: nova reserva'; end if;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  perform manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_500');
  if (select string_agg(n.kind, '|') from manywolf.notifications n where n.workspace_id = v_w1)
     is distinct from 'wa_rotation_create_failed' then
    raise exception 'FALHOU d3: outro código com o telefone';
  end if;
  -- grupo automático com conta de apoio: http_400 dá o aviso de antes
  select rg.id into v_rg3 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot3 and rg.position = 1;
  perform manywolf.apply_wa_rotation_step(v_rg3, v_w1, 'invite', 'AbCdEfGhIjKlMnOpQrStU3');
  perform manywolf.wa_rotation_after_count(v_g3, v_w1, 40);
  select rg.id into v_rg3 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot3 and rg.position = 2;
  v_r := manywolf.claim_wa_group_create(v_rg3, v_w1);
  delete from manywolf.notifications n where n.workspace_id = v_w1;
  perform manywolf.apply_wa_group_created(v_rg3, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_400');
  if v_r->'participants' is distinct from '["5511987654321"]'::jsonb
     or (select string_agg(n.kind, '|') from manywolf.notifications n where n.workspace_id = v_w1)
        is distinct from 'wa_rotation_create_failed' then
    raise exception 'FALHOU d4: grupo automático com conta de apoio: %', v_r->>'result';
  end if;
  -- o telefone fora de todos os avisos
  if exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.body like '%91234%') then
    raise exception 'FALHOU d5: telefone num aviso';
  end if;

  -- e) conta e telefone juntos na tabela: recusado; apagar o grupo automático apaga o telefone
  begin
    update manywolf.wa_rotations r set support_account_id = v_sup where r.id = v_rot;
    v_e := 'aceito';
  exception when check_violation then v_e := 'recusado'; end;
  if v_e <> 'recusado' then raise exception 'FALHOU e1: conta e telefone juntos aceitos'; end if;
  delete from manywolf.wa_rotations r where r.id = v_rot;
  if exists (select 1 from manywolf.wa_rotations r where r.support_phone = v_dig) then
    raise exception 'FALHOU e2: telefone ficou depois de apagar o grupo automático';
  end if;

  -- f) versões e privilégios
  select count(*)::int into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('wa_rotation_save', 'wa_rotation_request_create',
    'claim_wa_group_create', 'apply_wa_group_created', 'wa_rotation_get');
  if v_n <> 5
     or to_regprocedure('manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid)') is not null
     or not has_function_privilege('authenticated', 'manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid, text)', 'execute')
     or not (select p.prosecdef and p.proconfig = array['search_path=""'] from pg_catalog.pg_proc p
             where p.oid = 'manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid, text)'::regprocedure)
     or not has_function_privilege('service_role', 'manywolf.claim_wa_group_create(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_wa_group_create(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.apply_wa_group_created(uuid, uuid, uuid, text, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.apply_wa_group_created(uuid, uuid, uuid, text, text, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_rotation_get(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_rotation_get(uuid, uuid)', 'execute') then
    raise exception 'FALHOU f: versões ou privilégios (% de 5)', v_n;
  end if;

  raise exception 'OK: B19d: telefone de apoio no save (os dois, nenhum, igual ao principal e 5 formatos inválidos: 22023 sem salvar; válido grava só os dígitos; editar sem apoio mantém; troca para conta e volta); detalhe só com o tipo e os 4 finais; telefone fora das RPCs do front, dos erros, dos avisos e sem privilégio na coluna; reserva e create com o telefone promovido a admin; http_400 com o telefone: failed e aviso claro, outro código e conta de apoio com o aviso de antes; os dois juntos na tabela recusado; apagar leva o telefone; versões e privilégios (rollback proposital)';
end
$$;
