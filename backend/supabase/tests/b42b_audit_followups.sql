-- Seguimento da auditoria da B38, B39 e B40 (B42b, 20270180120000). Antes dela: PENDENTE. Depois:
-- a) verificação da equipe vale 90 dias: vencida não é equipe (is_wolf_staff), a membership da equipe não vale
--    (actor_has_role), o pedido de apagar empresa (B40) dá 42501 e o código volta a ser emitido;
-- b) workspaces_list: para quem não é equipe, a membership da equipe que não vale mais some e a direta fica;
-- c) W096: empresa apagada deixa o endereço atual e o antigo reservados: workspace_slug de outra empresa com o mesmo
--    nome pula, workspace_slug_set recusa ("Este endereço já é de outra empresa.") e o link pelo endereço morto é null;
-- d) W097: staff_list (sem equipe 42501) com nome, e-mail e estado; staff_block grava o histórico; staff_unblock (sem
--    motivo 22023, quem não está bloqueado 22023) tira o bloqueio e a verificação e grava o histórico;
-- d2) W084: no 3º código travado a confirmação bloqueia (blocked, com o histórico); o código anulado pela
--    wolf_staff_code_void (e-mail que falhou) não confirma;
-- e) W093: a constraint aceita skipped_test_gate e a claim grava esse motivo na trava de teste (o comportamento do envio
--    pulado está no b4_2e1_wa_group_broadcasts);
-- f) catálogo: 1 versão, SECURITY DEFINER e search_path vazio; as 2 novas para authenticated; as tabelas novas com RLS,
--    sem privilégio para authenticated e sem FK.
-- Usa 2 usuários @wolfgestao.com que já existem em auth.users; tudo é desfeito no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_users uuid[];
  u_a uuid; u_b uuid; e_a text; e_b text;
  w_1 uuid; w_2 uuid; w_dead uuid; w_new uuid;
  v_r jsonb; v_e text; v_i int; v_id uuid; v_tok uuid := gen_random_uuid(); v_slug_old text; v_slug_cur text;
begin
  if to_regclass('manywolf.workspace_slug_tombstones') is null then
    raise exception 'PENDENTE: seguimento da auditoria da B38, B39 e B40 ainda não aplicado (antes da 20270180120000)';
  end if;
  select array_agg(x.id order by x.created_at, x.id) into v_users
  from (select u.id, u.created_at from auth.users u where manywolf.wolf_staff_email_ok(u.email)
        order by u.created_at, u.id limit 2) x;
  if coalesce(cardinality(v_users), 0) < 2 then
    raise exception 'FALHOU: precisa de 2 usuários @wolfgestao.com em auth.users';
  end if;
  u_a := v_users[1]; u_b := v_users[2];
  select lower(btrim(u.email)) into e_a from auth.users u where u.id = u_a;
  select lower(btrim(u.email)) into e_b from auth.users u where u.id = u_b;
  delete from manywolf.wolf_staff_codes c where c.user_id = any (v_users);
  insert into manywolf.wolf_staff as s (user_id, email, verified_at) values (u_a, e_a, now()), (u_b, e_b, now())
  on conflict (user_id) do update set email = excluded.email, verified_at = now(), blocked_at = null;
  insert into manywolf.workspaces (name) values (v_tag || ' 1') returning id into w_1;
  insert into manywolf.workspaces (name) values (v_tag || ' 2') returning id into w_2;
  insert into manywolf.memberships (workspace_id, user_id, role, source) values
    (w_1, u_b, 'admin', 'staff'), (w_2, u_b, 'admin', 'direct');

  -- a) 90 dias
  update manywolf.wolf_staff s set verified_at = now() - interval '91 days' where s.user_id = u_b;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if manywolf.is_wolf_staff() then raise exception 'FALHOU a1: verificação vencida é equipe'; end if;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_1, v_tag || ' 1');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '42501 Acesso só para a equipe Wolf.' then raise exception 'FALHOU a2: %', v_e; end if;
  -- b) a membership da equipe some da lista; a direta fica
  if exists (select 1 from manywolf.workspaces_list(v_tag, false) l where l.id = w_1)
     or not exists (select 1 from manywolf.workspaces_list(v_tag, false) l where l.id = w_2) then
    raise exception 'FALHOU b1: lista com a membership vencida ou sem a direta';
  end if;
  reset role;
  if manywolf.actor_has_role(u_b, w_1, array['admin']) or not manywolf.actor_has_role(u_b, w_2, array['admin']) then
    raise exception 'FALHOU a3: membership da equipe vencida vale ou a direta caiu';
  end if;
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if v_r ->> 'status' <> 'sent' then raise exception 'FALHOU a4: vencida não recebe código: %', v_r - 'code'; end if;
  update manywolf.wolf_staff s set verified_at = now() - interval '89 days' where s.user_id = u_b;
  if not manywolf.actor_has_role(u_b, w_1, array['admin'])
     or (manywolf.wolf_staff_code_issue(u_b) ->> 'status') <> 'verified' then
    raise exception 'FALHOU a5: 89 dias não vale';
  end if;
  update manywolf.wolf_staff s set verified_at = now(), blocked_at = now() where s.user_id = u_b;
  set local role authenticated;
  if exists (select 1 from manywolf.workspaces_list(v_tag, false) l where l.id = w_1) then
    raise exception 'FALHOU b2: lista com a membership da equipe bloqueada';
  end if;
  reset role;
  update manywolf.wolf_staff s set blocked_at = null where s.user_id = u_b;

  -- c) W096: o endereço da empresa apagada fica reservado
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Morta', now()) returning id into w_dead;
  v_slug_old := manywolf.workspace_slug(w_dead);
  update manywolf.workspace_slugs s set is_current = false where s.workspace_id = w_dead;
  v_slug_cur := v_tag || '-morta-atual';
  insert into manywolf.workspace_slugs (slug, workspace_id) values (v_slug_cur, w_dead);
  update manywolf.workspaces w set delete_requested_at = now() where w.id = w_dead;
  insert into manywolf.workspace_deletions (workspace_id, workspace_name, requested_by, status, claim_token, locked_at,
    attempts, steps)
  values (w_dead, v_tag || ' Morta', u_a, 'running', v_tok, now(), 1, jsonb_build_object(
    'whatsapp', jsonb_build_object('status', 'ok'), 'instagram', jsonb_build_object('status', 'ok'),
    'email', jsonb_build_object('status', 'ok'), 'storage', jsonb_build_object('status', 'ok')))
  returning id into v_id;
  v_r := manywolf.workspace_deletion_finish(v_id, v_tok);
  if (v_r ->> 'workspace')::int <> 1
     or (select count(*) from manywolf.workspace_slug_tombstones t where t.slug in (v_slug_old, v_slug_cur)) <> 2
     or exists (select 1 from manywolf.workspace_slugs s where s.slug in (v_slug_old, v_slug_cur)) then
    raise exception 'FALHOU c1: os endereços não ficaram reservados: %', v_r;
  end if;
  insert into manywolf.workspaces (name) values (v_tag || ' Morta') returning id into w_new;
  if manywolf.workspace_slug(w_new) = v_slug_old then raise exception 'FALHOU c2: o endereço da apagada voltou'; end if;
  if manywolf.open_wa_link_by_name(v_slug_cur, 'qualquer-nome', true) is not null
     or manywolf.open_wa_entry_by_name(v_slug_old, 'qualquer-nome', true) ->> 'result' <> 'not_found' then
    raise exception 'FALHOU c3: link pelo endereço da apagada';
  end if;
  insert into manywolf.memberships (workspace_id, user_id, role) values (w_new, u_a, 'admin');
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.workspace_slug_set(w_new, v_slug_cur);
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Este endereço já é de outra empresa.' then raise exception 'FALHOU c4: %', v_e; end if;

  -- d) W097 (u_a é equipe verificada)
  if not exists (select 1 from manywolf.staff_list() l where l.user_id = u_a and l.email = e_a and l.estado = 'verificado')
     or not exists (select 1 from manywolf.staff_list() l where l.user_id = u_b and l.estado = 'verificado')
     or exists (select 1 from manywolf.staff_list() l where l.email !~ '^[^@[:space:]]+@wolfgestao\.com$') then
    raise exception 'FALHOU d1: staff_list';
  end if;
  v_e := null;
  begin
    perform manywolf.staff_unblock(u_b, 'teste');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Esta pessoa não está bloqueada.' then raise exception 'FALHOU d2: %', v_e; end if;
  perform manywolf.staff_block(u_b, 'saiu');
  if not exists (select 1 from manywolf.staff_list() l where l.user_id = u_b and l.estado = 'bloqueado') then
    raise exception 'FALHOU d3: bloqueada fora da lista ou com outro estado';
  end if;
  v_e := null;
  begin
    perform manywolf.staff_unblock(u_b, '  ');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Escreva o motivo do desbloqueio (até 200 caracteres).' then
    raise exception 'FALHOU d4: %', v_e;
  end if;
  v_r := manywolf.staff_unblock(u_b, 'voltou');
  reset role;
  if v_r <> jsonb_build_object('user_id', u_b, 'desbloqueado', true)
     or (select s.blocked_at is not null or s.verified_at is not null from manywolf.wolf_staff s where s.user_id = u_b)
     or (select string_agg(e.action || ':' || e.reason, ',' order by e.id) from manywolf.wolf_staff_events e
         where e.user_id = u_b and e.actor_id = u_a and e.created_at >= now()) <> 'block:saiu,unblock:voltou' then
    raise exception 'FALHOU d5: desbloqueio ou histórico: %', v_r;
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.staff_list();
  exception when others then v_e := sqlstate;
  end;
  reset role;
  if v_e is distinct from '42501' then raise exception 'FALHOU d6: staff_list sem equipe: %', v_e; end if;

  -- d2) W084: no 3º código travado (desde o último acerto ou desbloqueio) a confirmação bloqueia; o código cujo e-mail
  -- falhou é anulado e não confirma
  delete from manywolf.wolf_staff_codes c where c.user_id = u_b;
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, attempts, created_at)
  select u_b, repeat('a', 64), now() - interval '1 minute', 5, clock_timestamp() from generate_series(1, 2);
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if v_r ->> 'status' <> 'sent' then raise exception 'FALHOU d7: a espera de 24 h ainda vale: %', v_r - 'code'; end if;
  v_e := case when v_r ->> 'code' = '00000000' then '11111111' else '00000000' end;
  for v_i in 1..4 loop
    if (manywolf.wolf_staff_code_confirm(u_b, v_e) ->> 'status') <> 'wrong' then raise exception 'FALHOU d8: %', v_i; end if;
  end loop;
  v_r := manywolf.wolf_staff_code_confirm(u_b, v_e);
  if v_r <> '{"status": "blocked", "restantes": 0}'::jsonb
     or (select s.blocked_at is null or s.blocked_by is not null from manywolf.wolf_staff s where s.user_id = u_b)
     or not exists (select 1 from manywolf.wolf_staff_events e where e.user_id = u_b and e.action = 'block'
                    and e.actor_id is null) then
    raise exception 'FALHOU d9: o 3º travado não bloqueou: %', v_r;
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.staff_unblock(u_b, 'errou o código');
  reset role;
  delete from manywolf.wolf_staff_codes c where c.user_id = u_b;
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if v_r ->> 'status' <> 'sent' or not manywolf.wolf_staff_code_void(u_b) or manywolf.wolf_staff_code_void(u_b)
     or (manywolf.wolf_staff_code_confirm(u_b, v_r ->> 'code') ->> 'status') <> 'expired'
     or (select s.verified_at from manywolf.wolf_staff s where s.user_id = u_b) is not null then
    raise exception 'FALHOU d10: o código anulado confirmou: %', v_r - 'code';
  end if;

  -- e) W093
  if not exists (select 1 from pg_catalog.pg_constraint c where c.conrelid = 'manywolf.wa_group_broadcast_sends'::regclass
                 and c.conname = 'wa_group_broadcast_sends_error_check'
                 and pg_catalog.pg_get_constraintdef(c.oid) like '%skipped_test_gate%')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_send'
                      and p.prosrc like '%then ''skipped_test_gate''%' and p.prosrc not like '%then ''out_of_filter''%') then
    raise exception 'FALHOU e1: skipped_test_gate';
  end if;

  -- f) catálogo
  if exists (select 1 from unnest(array['staff_unblock', 'staff_list', 'is_wolf_staff', 'wolf_staff_user_ok',
        'workspaces_list', 'workspace_deletion_finish', 'workspace_slug', 'workspace_slug_set', 'staff_block',
        'claim_wa_group_send', 'wolf_staff_code_issue', 'wolf_staff_code_confirm']) f(n)
      where (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
             where s.nspname = 'manywolf' and p.proname = f.n) <> 1
         or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
                        where s.nspname = 'manywolf' and p.proname = f.n and p.prosecdef
                          and p.proconfig = array['search_path=""'])) then
    raise exception 'FALHOU f1: versão, SECURITY DEFINER ou search_path';
  end if;
  if not has_function_privilege('authenticated', 'manywolf.staff_unblock(uuid, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.staff_list()', 'execute')
     or has_function_privilege('anon', 'manywolf.staff_list()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wolf_staff_code_void(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wolf_staff_code_void(uuid)', 'execute')
     or exists (select 1 from unnest(array['workspace_slug_tombstones', 'wolf_staff_events']) t(n)
                where has_table_privilege('authenticated', 'manywolf.' || t.n, 'select')
                   or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = ('manywolf.' || t.n)::regclass)
                   or exists (select 1 from pg_catalog.pg_constraint c
                              where c.conrelid = ('manywolf.' || t.n)::regclass and c.contype = 'f')) then
    raise exception 'FALHOU f2: grants, RLS ou FK';
  end if;

  raise exception 'OK: B42b (20270180120000): verificação da equipe vale 90 dias (também ao apagar empresa); a lista esconde a membership da equipe que não vale; o endereço da empresa apagada fica reservado; staff_list, staff_unblock e o histórico; skipped_test_gate';
end
$$;
