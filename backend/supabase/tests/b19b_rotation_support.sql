-- Número de apoio obrigatório no grupo automático (B19b, 20270129120000). Antes dela: PENDENTE. Depois:
-- a) wa_rotation_save: sem apoio, apoio igual ao principal, de outro workspace, desconectado ou removido: 22023 com o
--    texto do apoio; com apoio conectado, salva;
-- b) grupo automático salvo sem apoio (de antes da B19b): aos 80% não reserva ('support'), avisa o admin e o link
--    continua no grupo da vez;
-- c) o create leva o telefone do apoio e promove a admin;
-- d) apoio desconectado depois: a reserva não sai e a claim de uma posição já reservada não cria (sem gravar a
--    tentativa), com aviso;
-- e) o telefone do apoio nunca sai nas RPCs do front; f) versões e privilégios.
-- Montagem como postgres; as RPCs do front como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_wa1 uuid; v_sup uuid; v_off uuid; v_gone uuid; v_wa2 uuid;
  v_g1 uuid;
  v_rot uuid; v_old uuid; v_code text; v_rg uuid;
  v_r jsonb; v_e text; v_out text; i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_create' and p.prosrc like '%B19b%') then
    raise exception 'PENDENTE: número de apoio obrigatório ainda não aplicado (antes da 20270129120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  create function pg_temp.acc(p_ws uuid, p_status text) returns uuid language plpgsql as $f$
  declare v_id uuid;
  begin
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
      status_event_at)
    values (p_ws, 'evolution', 'mw-' || gen_random_uuid(), p_status,
      '5599' || lpad((floor(random() * 1e9))::bigint::text, 9, '0'), now() - interval '1 day', now() - interval '1 day')
    returning id into v_id;
    return v_id;
  end
  $f$;
  v_wa1 := pg_temp.acc(v_w1, 'connected');
  v_sup := pg_temp.acc(v_w1, 'connected');
  v_off := pg_temp.acc(v_w1, 'disconnected');
  v_gone := pg_temp.acc(v_w1, 'connected');
  update manywolf.wa_accounts a set removed_at = now() where a.id = v_gone;
  v_wa2 := pg_temp.acc(v_w2, 'connected');
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'MW teste Turma 1', true, true) returning id into v_g1;

  -- a) o apoio no save
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  foreach v_rot in array array[null, v_wa1, v_wa2, v_off, v_gone]::uuid[] loop
    begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, v_rot, 'MW teste Turma', null, null, null, null, 50, 80, 3,
        null); v_e := v_e || 'aceito|';
    exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  end loop;
  v_r := manywolf.wa_rotation_save(v_w1, null, v_wa1, v_sup, 'MW teste Turma', null, null, null, null, 50, 80, 3, v_g1);
  v_out := manywolf.wa_rotation_get(v_w1, (v_r->>'id')::uuid)::text || manywolf.wa_rotation_list(v_w1)::text;
  reset role;
  if v_e is distinct from repeat('22023 Escolha um 2º número conectado para entrar nos grupos novos como admin.|', 5) then
    raise exception 'FALHOU a1: apoio no save: %', v_e;
  end if;
  v_rot := (v_r->>'id')::uuid;
  v_code := v_r->>'entry_code';
  if (select r.support_account_id from manywolf.wa_rotations r where r.id = v_rot) is distinct from v_sup then
    raise exception 'FALHOU a2: apoio não gravado';
  end if;

  -- e) o telefone do apoio nunca sai nas RPCs do front
  if exists (select 1 from manywolf.wa_accounts a where a.workspace_id = v_w1 and v_out like '%' || a.phone || '%') then
    raise exception 'FALHOU e1: telefone numa RPC do front';
  end if;

  -- c) o create leva o apoio, promovido a admin
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 1;
  perform manywolf.apply_wa_rotation_step(v_rg, v_w1, 'invite', 'AbCdEfGhIjKlMnOpQrStU1');
  perform manywolf.wa_rotation_after_count(v_g1, v_w1, 40);
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 2;
  if v_rg is null then raise exception 'FALHOU c1: com o apoio, aos 80%% não reservou a Turma 2'; end if;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  if v_r - 'token' is distinct from jsonb_build_object('result', 'create', 'subject', 'MW teste Turma 2', 'description', null,
       'participants', jsonb_build_array((select a.phone from manywolf.wa_accounts a where a.id = v_sup)),
       'promote', true) then
    raise exception 'FALHOU c2: create sem o apoio: %', v_r - 'token' - 'participants';
  end if;

  -- b) grupo automático de antes da B19b (sem apoio): aos 80% não reserva, avisa e o link segue no grupo da vez
  update manywolf.wa_rotations r set support_account_id = null where r.id = v_rot;
  delete from manywolf.wa_rotation_groups rg where rg.id = v_rg;
  delete from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_support';
  for i in 1 .. 3 loop v_r := manywolf.open_wa_entry_link(v_code, false); end loop;
  if exists (select 1 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 2)
     or manywolf.wa_rotation_request_create(v_rot) <> 'support'
     or v_r->>'url' is distinct from 'https://chat.whatsapp.com/AbCdEfGhIjKlMnOpQrStU1'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_support') then
    raise exception 'FALHOU b1: grupo automático sem apoio: %', v_r->>'result';
  end if;

  -- d) apoio desconectado depois: não reserva; a posição já reservada não cria (sem gravar a tentativa)
  update manywolf.wa_rotations r set support_account_id = v_sup where r.id = v_rot;
  -- auditoria 14/11: o relógio anda 2 h (a tentativa da posição 1 conta mesmo com o grupo apagado em b)
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.workspace_id = v_w1
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '2 hours' from d;
  end if;
  perform manywolf.wa_rotation_request_create(v_rot);
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 2;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_sup;
  delete from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_support';
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  if v_rg is null or v_r is distinct from '{"result": "idle", "reason": "support"}'::jsonb
     or (select rg.attempt_at from manywolf.wa_rotation_groups rg where rg.id = v_rg) is not null
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_support') then
    raise exception 'FALHOU d1: claim com o apoio desconectado: %', v_r;
  end if;
  delete from manywolf.wa_rotation_groups rg where rg.id = v_rg;
  if manywolf.wa_rotation_request_create(v_rot) <> 'support'
     or exists (select 1 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 2) then
    raise exception 'FALHOU d2: reservou com o apoio desconectado';
  end if;

  -- f) versões e privilégios (as mesmas da B19)
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_rotation_save', 'wa_rotation_request_create', 'claim_wa_group_create')) <> 3
     -- a B19d acrescenta p_support_phone (text) no fim: vale a assinatura que existir
     or not has_function_privilege('authenticated', coalesce(to_regprocedure('manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid, text)'), to_regprocedure('manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid)')), 'execute')
     or has_function_privilege('service_role', coalesce(to_regprocedure('manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid, text)'), to_regprocedure('manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid)')), 'execute')
     or not has_function_privilege('service_role', 'manywolf.claim_wa_group_create(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_wa_group_create(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_rotation_request_create(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_rotation_request_create(uuid)', 'execute') then
    raise exception 'FALHOU f: versões ou privilégios';
  end if;

  raise exception 'OK: B19b: apoio obrigatório no save (sem, igual ao principal, de outro workspace, desconectado ou removido: 22023); grupo automático sem apoio não reserva, avisa e o link segue; o create leva o apoio promovido a admin; apoio desconectado não reserva nem cria, com aviso; telefone fora das RPCs do front; versões e privilégios (rollback proposital)';
end
$$;
