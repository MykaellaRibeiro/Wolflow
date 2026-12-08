-- Achados do Codex da B19e (B19f, 20270147120000). Antes dela: PENDENTE. Depois:
-- a) wa_group_create_now pega o lock do número antes de ler conta, apoio, foto e trava (smoke estrutural: a corrida com
--    duas conexões não roda aqui, como no b3_8 e no b10f) e só uma vez;
-- b) com o lock do número segurado nesta transação (a outra criação) e a mudança feita "na espera" (conta
--    desconectada, apoio desconectado, trava fechada): erro, sem linha em wa_rotations, sem grupo reservado e sem job;
-- c) run_wa_rotations com 25 avulsos prontos ou que falharam e 1 unknown: o laço só lê e trava o avulso pendente
--    (smoke estrutural) e adota o unknown; os prontos não mudam nem ganham job;
-- d) aviso de falha do avulso com tipo e texto próprios (apply_wa_group_created e unknown que desiste no run); o do
--    grupo automático igual a antes;
-- e) versões.
-- Montagem como postgres; as RPCs do front como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_base text := '5511' || lpad((floor(random() * 1e7))::int::text, 7, '0');
  c_fail_auto constant text :=
    'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.';
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid;
  v_wa1 uuid; v_wa2 uuid; v_wa3 uuid; v_sup uuid; v_sup2 uuid; v_wb uuid; v_supb uuid; v_wc uuid; v_supc uuid;
  v_src text; v_lock int; v_e text; v_n int; v_seen timestamptz;
  v_auto uuid; v_pend uuid; v_rgp uuid; v_g uuid; v_rot uuid; v_rg uuid; v_tk uuid;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_group_create_now' and p.prosrc like '%B19f%') then
    raise exception 'PENDENTE: achados do Codex da B19e ainda não aplicados (antes da 20270147120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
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
  v_wa3 := pg_temp.acc(v_w1, v_base || '3');
  v_sup := pg_temp.acc(v_w1, v_base || '8');
  v_sup2 := pg_temp.acc(v_w1, v_base || '9');
  v_wb := pg_temp.acc(v_w2, v_base || '4');
  v_supb := pg_temp.acc(v_w2, v_base || '5');
  v_wc := pg_temp.acc(v_w3, v_base || '6');
  v_supc := pg_temp.acc(v_w3, v_base || '7');

  -- a) o lock do número antes de ler conta, apoio, foto e trava, e uma vez só
  select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'wa_group_create_now';
  v_lock := strpos(v_src, 'pg_advisory_xact_lock(');
  if v_lock = 0
     or (char_length(v_src) - char_length(replace(v_src, 'pg_advisory_xact_lock(', ''))) / 22 <> 1
     or v_lock > strpos(v_src, 'from manywolf.wa_accounts')
     or v_lock > strpos(v_src, 'from manywolf.flow_assets')
     or v_lock > strpos(v_src, 'from manywolf.wa_group_create_gate')
     or v_lock > strpos(v_src, 'from manywolf.wa_rotation_groups') then
    raise exception 'FALHOU a: o lock do número não vem antes das conferências';
  end if;

  -- b) a outra criação segura o lock dos 3 números; a mudança acontece "na espera"
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_group_create:' || x::text, 0))
  from unnest(array[v_wa1, v_wa2, v_wa3]) x;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_wa1;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_sup2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste A', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa2, 'MW teste B', null, null, null, null, v_sup2, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.wa_group_create_gate g set mode = 'closed' where g.id;
  set local role authenticated;
  begin perform manywolf.wa_group_create_now(v_w1, v_wa3, 'MW teste C', null, null, null, null, v_sup, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  reset role;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;
  if v_e is distinct from '22023 O número precisa estar conectado.|'
       || '22023 Escolha um 2º número conectado para entrar nos grupos novos como admin.|'
       || '22023 A criação de grupos pelo WolFlow está desligada pela Wolf.|'
     or exists (select 1 from manywolf.wa_rotations r where r.workspace_id = v_w1)
     or exists (select 1 from manywolf.wa_rotation_groups rg where rg.workspace_id = v_w1)
     or exists (select 1 from manywolf.jobs j where j.kind = 'wa_group_create' and j.workspace_id = v_w1) then
    raise exception 'FALHOU b: mudança na espera do lock: %', v_e;
  end if;

  -- c) run: 25 avulsos prontos ou que falharam ficam de fora; o unknown e o automático entram
  with r as (
    insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
    select v_w2, v_wb, v_supb, 'Avulso ' || i, manywolf.wa_rotation_code(), 'avulso' from generate_series(1, 25) i
    returning id, name_base)
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state,
    attempt_at, invite_code, invite_checked_at)
  select v_w2, r.id, v_wb, 1, r.name_base,
    case when r.name_base like '%5' then 'failed' else 'ready' end,
    now() - interval '3 days', 'AbCdEfGhIjKlMnOpQrSt12', now() - interval '2 days'
  from r;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
  values (v_w2, v_wb, v_supb, 'MW teste Pendente', manywolf.wa_rotation_code(), 'avulso') returning id into v_pend;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at)
  values (v_w2, v_pend, v_wb, 1, 'MW teste Pendente', 'unknown', now() - interval '10 minutes') returning id into v_rgp;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w2, v_wb, v_tag || 'p@g.us', 'MW teste Pendente', true, true) returning id into v_g;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code)
  values (v_w2, v_wb, v_supb, 'MW teste Auto', manywolf.wa_rotation_code()) returning id into v_auto;
  select max(r.updated_at) into v_seen from manywolf.wa_rotations r where r.workspace_id = v_w2 and r.kind = 'avulso'
    and r.id <> v_pend;
  perform manywolf.run_wa_rotations();
  -- smoke estrutural (a trava de linha da mesma transação não aparece no xmax): o laço do run filtra o avulso pelo
  -- tipo e pelo estado pendente antes do 1º "for update"
  select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'run_wa_rotations';
  v_lock := strpos(v_src, 'for v_id in select r.id from manywolf.wa_rotations r');
  if v_lock = 0
     or strpos(substr(v_src, v_lock, 300), 'where r.kind = ''rotation'' or exists') = 0
     or strpos(substr(v_src, v_lock, 300), 'rg.state in (''creating'', ''unknown'')') = 0
     or strpos(v_src, 'for update') < v_lock then
    raise exception 'FALHOU c1: o laço do run_wa_rotations não filtra o avulso pendente';
  end if;
  if (select rg.state || '|' || coalesce(rg.group_id::text, '') from manywolf.wa_rotation_groups rg where rg.id = v_rgp)
        is distinct from 'creating|' || v_g::text
     or exists (select 1 from manywolf.wa_rotations r where r.workspace_id = v_w2 and r.kind = 'avulso'
                and r.id <> v_pend and r.updated_at > v_seen)
     or (select count(*) from manywolf.wa_rotation_groups rg join manywolf.wa_rotations r on r.id = rg.rotation_id
         where r.workspace_id = v_w2 and r.kind = 'avulso' and r.id <> v_pend and rg.state in ('ready', 'failed')) <> 25
     or exists (select 1 from manywolf.jobs j join manywolf.wa_rotation_groups rg on rg.id::text = j.payload->>'rotation_group_id'
                join manywolf.wa_rotations r on r.id = rg.rotation_id
                where r.workspace_id = v_w2 and r.kind = 'avulso' and r.id <> v_pend) then
    raise exception 'FALHOU c2: run_wa_rotations com os avulsos prontos e o pendente';
  end if;

  -- d1) apply: falha do avulso com tipo e texto próprios
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
  values (v_w3, v_wc, v_supc, 'MW teste Falha', manywolf.wa_rotation_code(), 'avulso') returning id into v_rot;
  v_tk := gen_random_uuid();
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at,
    create_token)
  values (v_w3, v_rot, v_wc, 1, 'MW teste Falha', 'creating', now(), v_tk) returning id into v_rg;
  -- a apply antes, num comando só dela: a leitura do aviso no mesmo comando não veria o que ela gravou
  v_e := manywolf.apply_wa_group_created(v_rg, v_w3, v_tk, 'failed', null, 'http_500');
  if v_e is distinct from 'failed'
     or (select string_agg(n.kind || ': ' || n.body, ' | ' order by n.kind) from manywolf.notifications n
         where n.workspace_id = v_w3)
        is distinct from 'wa_group_create_failed: Não foi possível criar o grupo "MW teste Falha". Confira o número e o '
          || 'número de apoio e tente de novo.' then
    raise exception 'FALHOU d1: aviso do avulso na apply: %', (select string_agg(n.kind || ': ' || n.body, ' | ')
      from manywolf.notifications n where n.workspace_id = v_w3);
  end if;
  -- d2) apply: falha do automático igual a antes
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code)
  values (v_w3, v_wc, v_supc, 'MW teste Auto', manywolf.wa_rotation_code()) returning id into v_rot;
  v_tk := gen_random_uuid();
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at,
    create_token)
  values (v_w3, v_rot, v_wc, 1, 'MW teste Auto 1', 'creating', now(), v_tk) returning id into v_rg;
  v_e := manywolf.apply_wa_group_created(v_rg, v_w3, v_tk, 'failed', null, 'http_500');
  if v_e is distinct from 'failed'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w3
                    and n.kind = 'wa_rotation_create_failed' and n.body = c_fail_auto) then
    raise exception 'FALHOU d2: aviso do automático na apply mudou';
  end if;
  -- d3) run: o unknown do avulso que desiste (2ª sincronização sem o grupo) avisa com o texto do avulso
  delete from manywolf.notifications n where n.workspace_id = v_w3;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
  values (v_w3, v_wc, v_supc, 'MW teste Some', manywolf.wa_rotation_code(), 'avulso') returning id into v_rot;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state, attempt_at,
    unknown_syncs, sync_seen_at)
  values (v_w3, v_rot, v_wc, 1, 'MW teste Some', 'unknown', now() - interval '2 hours', 1, now() - interval '1 hour')
  returning id into v_rg;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin,
    synced_at)
  values (v_w3, v_wc, v_tag || 's@g.us', 'Outro grupo', true, true, now());
  perform manywolf.run_wa_rotations();
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg) is distinct from 'failed'
     or (select string_agg(n.kind || ': ' || n.body, ' | ' order by n.kind) from manywolf.notifications n
         where n.workspace_id = v_w3)
        is distinct from 'wa_group_create_failed: Não foi possível criar o grupo "MW teste Some". Confira o número e o '
          || 'número de apoio e tente de novo.' then
    raise exception 'FALHOU d3: aviso do avulso no run: %', (select string_agg(n.kind || ': ' || n.body, ' | ')
      from manywolf.notifications n where n.workspace_id = v_w3);
  end if;

  -- e) versões
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_group_create_now', 'run_wa_rotations', 'apply_wa_group_created') and p.prosecdef) <> 3 then
    raise exception 'FALHOU e: versões';
  end if;

  raise exception 'OK: B19f: lock do número antes das conferências; mudança na espera do lock recusa sem linha, sem grupo e sem job; run só lê e trava o avulso pendente e adota o unknown; aviso de falha do avulso com tipo e texto próprios na apply e no run, o do automático igual (rollback proposital)';
end
$$;
