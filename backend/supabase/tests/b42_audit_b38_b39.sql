-- Correções da auditoria sobre a B38 e a B39 (B42, 20270179120000). Antes dela: PENDENTE. Depois:
-- a) W083: membership 'staff' vale com a equipe verificada; bloqueada, sem verificação ou com o login trocado para outro
--    domínio não vale (has_role, actor_has_role, current_workspace_ids); a 'direct' segue igual. staff_block: sem
--    equipe 42501, o próprio 22023, sem motivo 22023; feliz bloqueia, apaga só as 'staff' e registra cada uma;
-- b) W084: código de 8 dígitos; ct_equal; 30 códigos na hora no projeto: global_limit com o alerta (domínio e hash, sem
--    o e-mail); 3 códigos travados em 24 h: cooldown;
-- c) W085: o membro da empresa arquivada recebe 42501 "Esta empresa está arquivada." com hint workspace_archived nas
--    RPCs que liam memberships direto; actor_workspace_access ok, workspace_archived e none (também a equipe sem
--    verificação);
-- d) W086: a renovação do token do Instagram enfileira a conta da empresa arquivada;
-- e) W087: public_link_guard: o 1º clique do IP no link conta, o 2º no mesmo bloco é repeat, outro link não; 30 não
--    encontrados: blocked; hash fora do formato não grava;
-- f) W089: o código antigo primeiro na abertura; renomear com o formato do código recusa (nome_reservado); o nome livre
--    pula o formato;
-- g) W091: 3 trocas do endereço em 30 dias e a 4ª recusa; 5 renomes do link no dia e o 6º recusa (limite_trocas);
-- h) catálogo: 1 versão, SECURITY DEFINER e search_path vazio; staff_block para authenticated; o acesso e os links só
--    service_role; as tabelas novas com RLS e sem privilégio para authenticated; o cron mw-public-link-prune.
-- Usa 2 usuários @wolfgestao.com que já existem em auth.users (e muda o e-mail de um dentro do bloco); tudo é desfeito
-- no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_users uuid[];
  u_a uuid; u_b uuid; e_a text; e_b text;
  w_1 uuid; w_2 uuid; w_arch uuid;
  v_r jsonb; v_e text; v_h text; v_n int; v_code text;
  v_acc uuid; v_wa uuid; v_rot uuid; v_i int; v_slug text;
  v_g uuid; v_bc uuid; v_send bigint; v_code2 text;
  v_ip text := md5(v_tag); v_ip2 text := md5(v_tag || 'x');
begin
  if to_regclass('manywolf.public_name_changes') is null then
    raise exception 'PENDENTE: correções da auditoria da B38 e da B39 ainda não aplicadas (antes da 20270179120000)';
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
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Arq', now()) returning id into w_arch;
  insert into manywolf.memberships (workspace_id, user_id, role, source) values
    (w_1, u_b, 'admin', 'staff'), (w_2, u_b, 'admin', 'direct'), (w_arch, u_b, 'admin', 'direct'),
    (w_1, u_a, 'admin', 'direct');

  -- a) W083
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if not manywolf.has_role(w_1, array['admin']) or not manywolf.has_role(w_2, array['admin'])
     or not exists (select 1 from manywolf.current_workspace_ids() x where x = w_1) then
    raise exception 'FALHOU a1: equipe verificada sem acesso';
  end if;
  reset role;
  update manywolf.wolf_staff s set verified_at = null where s.user_id = u_b;
  set local role authenticated;
  if manywolf.has_role(w_1, array['admin']) or not manywolf.has_role(w_2, array['admin'])
     or exists (select 1 from manywolf.current_workspace_ids() x where x = w_1) then
    raise exception 'FALHOU a2: sem verificação: staff vale ou direct caiu';
  end if;
  reset role;
  update manywolf.wolf_staff s set verified_at = now(), blocked_at = now() where s.user_id = u_b;
  if manywolf.actor_has_role(u_b, w_1, array['admin']) or not manywolf.actor_has_role(u_b, w_2, array['admin']) then
    raise exception 'FALHOU a3: bloqueada: staff vale ou direct caiu';
  end if;
  update manywolf.wolf_staff s set blocked_at = null where s.user_id = u_b;
  update auth.users u set email = 'troca-' || v_tag || '@outro.com.br' where u.id = u_b;
  if manywolf.actor_has_role(u_b, w_1, array['admin']) or not manywolf.actor_has_role(u_b, w_2, array['admin']) then
    raise exception 'FALHOU a4: login em outro domínio: staff vale ou direct caiu';
  end if;
  update auth.users u set email = e_b where u.id = u_b;
  if not manywolf.actor_has_role(u_b, w_1, array['admin']) then raise exception 'FALHOU a5: acesso não voltou'; end if;

  -- staff_block
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  update manywolf.wolf_staff s set blocked_at = now() where s.user_id = u_a;
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.staff_block(u_b, 'teste');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_e is distinct from '42501 Acesso só para a equipe Wolf.' then raise exception 'FALHOU a6: %', v_e; end if;
  update manywolf.wolf_staff s set blocked_at = null where s.user_id = u_a;
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.staff_block(u_a, 'teste');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Você não pode bloquear o próprio acesso.' then raise exception 'FALHOU a7: %', v_e; end if;
  v_e := null;
  begin
    perform manywolf.staff_block(u_b, '   ');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Escreva o motivo do bloqueio (até 200 caracteres).' then
    raise exception 'FALHOU a8: %', v_e;
  end if;
  v_r := manywolf.staff_block(u_b, 'saiu da equipe');
  reset role;
  if (v_r ->> 'memberships_removidas')::int <> 1
     or exists (select 1 from manywolf.memberships m where m.user_id = u_b and m.source = 'staff')
     or (select count(*) from manywolf.memberships m where m.user_id = u_b and m.source = 'direct') < 2
     or (select s.blocked_at is null or s.blocked_reason <> 'saiu da equipe' or s.blocked_by <> u_a
         from manywolf.wolf_staff s where s.user_id = u_b)
     or not exists (select 1 from manywolf.workspace_access_log l where l.workspace_id = w_1 and l.user_id = u_a
                    and l.action = 'staff_block' and l.target_user_id = u_b) then
    raise exception 'FALHOU a9: %', v_r;
  end if;
  update manywolf.wolf_staff s set blocked_at = null, blocked_reason = null, blocked_by = null where s.user_id = u_b;

  -- b) W084
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if v_r ->> 'status' <> 'verified' then raise exception 'FALHOU b0: %', v_r - 'code'; end if;
  update manywolf.wolf_staff s set verified_at = null where s.user_id = u_b;
  v_r := manywolf.wolf_staff_code_issue(u_b);
  v_code := v_r ->> 'code';
  if v_r ->> 'status' <> 'sent' or v_code !~ '^[0-9]{8}$' then raise exception 'FALHOU b1: %', v_r - 'code'; end if;
  v_e := null;
  begin
    perform manywolf.wolf_staff_code_confirm(u_b, '123456');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Digite os 8 números do código.' then raise exception 'FALHOU b2: %', v_e; end if;
  if (manywolf.wolf_staff_code_confirm(u_b, v_code) ->> 'status') <> 'verified' then raise exception 'FALHOU b3'; end if;
  if not manywolf.ct_equal('abc', 'abc') or manywolf.ct_equal('abc', 'abd') or manywolf.ct_equal('abc', 'abcd')
     or manywolf.ct_equal(null, null) or manywolf.ct_equal('', 'a') then
    raise exception 'FALHOU b4: ct_equal';
  end if;
  -- 3 travados nas últimas 24 h: cooldown. B42b (20270180120000): a espera saiu (no 3º travado a confirmação bloqueia;
  -- teste no b42b_audit_followups)
  update manywolf.wolf_staff s set verified_at = null where s.user_id = u_b;
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, attempts, created_at)
  select u_b, repeat('a', 64), now() - interval '1 hour', 5, now() - make_interval(hours => 2 + g) from generate_series(1, 3) g;
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if to_regclass('manywolf.wolf_staff_events') is null
     and (v_r ->> 'status' <> 'cooldown' or (v_r ->> 'until')::timestamptz < now() + interval '20 hours') then
    raise exception 'FALHOU b5: %', v_r - 'code';
  end if;
  delete from manywolf.wolf_staff_codes c where c.user_id = u_b;
  -- 30 códigos na hora no projeto: global_limit e o alerta sem o e-mail
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, created_at)
  select u_a, repeat('b', 64), now() - interval '1 minute', now() - interval '5 minutes' from generate_series(1, 30);
  v_n := (select count(*) from manywolf.wolf_staff_alerts);
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if v_r ->> 'status' <> 'global_limit' or v_r ? 'code' or v_r ->> 'email_domain' <> 'wolfgestao.com'
     or v_r ->> 'email_hash' !~ '^[0-9a-f]{16}$' or (select count(*) from manywolf.wolf_staff_alerts) <> v_n + 1
     or exists (select 1 from manywolf.wolf_staff_alerts a where a.email_domain like '%@%' or a.email_hash = e_b) then
    raise exception 'FALHOU b6: %', v_r;
  end if;
  delete from manywolf.wolf_staff_codes c where c.user_id = any (v_users);
  update manywolf.wolf_staff s set verified_at = now() where s.user_id = u_b;

  -- c) W085
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := null; v_h := null;
  begin
    perform manywolf.request_ai_flow_draft(w_arch, 'roteiro', null, 'roteiro de teste');
  exception when others then
    get stacked diagnostics v_h = pg_exception_hint;
    v_e := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_e is distinct from '42501 Esta empresa está arquivada.' or v_h is distinct from 'workspace_archived' then
    raise exception 'FALHOU c1: % (%)', v_e, v_h;
  end if;
  v_e := null; v_h := null;
  begin
    perform manywolf.email_asset_reserve(w_arch, u_b, repeat('c', 64), 'image/png', 10);
  exception when others then
    get stacked diagnostics v_h = pg_exception_hint;
    v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '42501 Esta empresa está arquivada.' or v_h is distinct from 'workspace_archived' then
    raise exception 'FALHOU c2: % (%)', v_e, v_h;
  end if;
  if manywolf.actor_workspace_access(u_b, w_2) <> '{"status": "ok", "role": "admin"}'::jsonb
     or manywolf.actor_workspace_access(u_b, w_arch) <> '{"status": "workspace_archived"}'::jsonb
     or manywolf.actor_workspace_access(u_a, w_2) <> '{"status": "none"}'::jsonb then
    raise exception 'FALHOU c3: actor_workspace_access';
  end if;
  insert into manywolf.memberships (workspace_id, user_id, role, source) values (w_1, u_b, 'admin', 'staff');
  update manywolf.wolf_staff s set verified_at = null where s.user_id = u_b;
  if manywolf.actor_workspace_access(u_b, w_1) <> '{"status": "none"}'::jsonb then
    raise exception 'FALHOU c4: equipe sem verificação passou';
  end if;
  update manywolf.wolf_staff s set verified_at = now() where s.user_id = u_b;

  -- d) W086: a renovação do token também na empresa arquivada
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (w_arch, v_tag || '_ig', 'connected', now() + interval '2 days', now() - interval '2 days') returning id into v_acc;
  perform manywolf.enqueue_ig_token_refresh();
  if not exists (select 1 from manywolf.jobs j where j.kind = 'ig_token_refresh'
                 and j.payload ->> 'ig_account_id' = v_acc::text) then
    raise exception 'FALHOU d1: a conta da empresa arquivada não renova';
  end if;

  -- e) W087
  if manywolf.public_link_guard(v_ip, 'l:' || v_tag) <> '{"blocked": false, "repeat": false}'::jsonb
     or manywolf.public_link_guard(v_ip, 'l:' || v_tag) <> '{"blocked": false, "repeat": true}'::jsonb
     or manywolf.public_link_guard(v_ip, 'g:' || v_tag) <> '{"blocked": false, "repeat": false}'::jsonb
     or manywolf.public_link_guard(v_ip2, 'l:' || v_tag) <> '{"blocked": false, "repeat": false}'::jsonb
     or manywolf.public_link_guard(v_ip, null) <> '{"blocked": false, "repeat": false}'::jsonb then
    raise exception 'FALHOU e1: repetição por IP';
  end if;
  for v_i in 1..30 loop perform manywolf.public_link_miss(v_ip); end loop;
  perform manywolf.public_link_miss('1.2.3.4');
  if manywolf.public_link_guard(v_ip, 'c:' || v_tag) <> '{"blocked": true, "repeat": false}'::jsonb
     or (manywolf.public_link_guard(v_ip2, null) ->> 'blocked')::boolean
     or manywolf.public_link_guard('1.2.3.4', 'x') <> '{"blocked": false, "repeat": false}'::jsonb
     or exists (select 1 from manywolf.public_link_misses x where x.ip_hash !~ '^[0-9a-f]{32}$') then
    raise exception 'FALHOU e2: 30 não encontrados';
  end if;

  -- f) W089 e g) W091 (u_a admin direct de w_1)
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (w_1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '55819' || lpad((floor(random() * 1e8))::bigint::text, 8, '0'),
    now(), now()) returning id into v_wa;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (w_1, v_wa, 'Turma B42', manywolf.wa_rotation_code()) returning id into v_rot;
  if not manywolf.public_name_reserved('abcde12345') or not manywolf.public_name_reserved('abcdef123456')
     or manywolf.public_name_reserved('abcde-1234') or manywolf.public_name_reserved('abcde1234')
     or manywolf.public_name_free('l', w_1, 'abcde12345') <> 'abcde12345-2' then
    raise exception 'FALHOU f1: formato reservado';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := null; v_h := null;
  begin
    perform manywolf.public_link_rename('g', v_rot, 'Turma12345');
  exception when others then
    get stacked diagnostics v_h = pg_exception_hint;
    v_e := sqlstate;
  end;
  if v_e is distinct from '22023' or v_h is distinct from 'nome_reservado' then
    raise exception 'FALHOU f2: % (%)', v_e, v_h;
  end if;
  for v_i in 1..5 loop
    perform manywolf.public_link_rename('g', v_rot, 'turma b42 v' || v_i);
  end loop;
  -- o mesmo nome não conta
  perform manywolf.public_link_rename('g', v_rot, 'turma b42 v5');
  v_e := null; v_h := null;
  begin
    perform manywolf.public_link_rename('g', v_rot, 'turma b42 v6');
  exception when others then
    get stacked diagnostics v_h = pg_exception_hint;
    v_e := sqlstate;
  end;
  if v_e is distinct from '53400' or v_h is distinct from 'limite_trocas' then
    raise exception 'FALHOU g1: 6º renome: % (%)', v_e, v_h;
  end if;
  v_slug := (manywolf.workspace_slug_get(w_1) ->> 'slug');
  for v_i in 1..3 loop
    perform manywolf.workspace_slug_set(w_1, v_tag || '-loja-' || v_i);
  end loop;
  perform manywolf.workspace_slug_set(w_1, v_tag || '-loja-3');
  v_e := null; v_h := null;
  begin
    perform manywolf.workspace_slug_set(w_1, v_tag || '-loja-4');
  exception when others then
    get stacked diagnostics v_h = pg_exception_hint;
    v_e := sqlstate;
  end;
  reset role;
  if v_e is distinct from '53400' or v_h is distinct from 'limite_trocas' then
    raise exception 'FALHOU g2: 4ª troca do endereço: % (%)', v_e, v_h;
  end if;
  -- o código antigo primeiro: o nome igual ao código de outro link abre o do código
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (w_1, v_wa, v_tag || '@g.us', 'G', true) returning id into v_g;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (w_1, v_wa, '5581900000000', 'done', now(), 'Veja', 1) returning id into v_bc;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (w_1, v_bc, v_g, 'text', 1) returning id into v_send;
  v_code := lower(substr(md5(v_tag || 'c'), 1, 10));
  v_code2 := lower(substr(md5(v_tag || 'd'), 1, 10));
  insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
  values (v_code, w_1, v_bc, v_g, v_send, 1, 'https://exemplo.com.br/pelo-codigo'),
         (v_code2, w_1, v_bc, v_g, v_send, 2, 'https://exemplo.com.br/pelo-nome');
  insert into manywolf.public_links (kind, workspace_id, name, broadcast_id, position, link_code)
  values ('l', w_1, v_code, v_bc, 2, v_code2);
  v_slug := manywolf.workspace_slug(w_1);
  if manywolf.open_wa_link_by_name(v_slug, v_code, true) is distinct from 'https://exemplo.com.br/pelo-codigo' then
    raise exception 'FALHOU f3: o nome no formato do código não abriu pelo código';
  end if;

  -- h) catálogo
  if exists (select 1 from unnest(array['wolf_staff_user_ok', 'staff_block', 'workspace_archived_guard',
        'actor_workspace_access', 'public_link_guard', 'public_link_miss', 'has_role', 'actor_has_role',
        'current_workspace_ids', 'wolf_staff_code_issue', 'wolf_staff_code_confirm', 'request_ai_flow_draft',
        'public_link_rename', 'workspace_slug_set', 'open_wa_link_by_name']) f(n)
      where (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
             where s.nspname = 'manywolf' and p.proname = f.n) <> 1
         or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
                        where s.nspname = 'manywolf' and p.proname = f.n and p.prosecdef
                          and p.proconfig = array['search_path=""'])) then
    raise exception 'FALHOU h1: versão, SECURITY DEFINER ou search_path';
  end if;
  if not has_function_privilege('authenticated', 'manywolf.staff_block(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.staff_block(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.actor_workspace_access(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.actor_workspace_access(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.public_link_guard(text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.public_link_guard(text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.workspace_archived_guard(uuid, uuid)', 'execute')
     or exists (select 1 from unnest(array['wolf_staff_alerts', 'public_link_hits', 'public_link_misses',
                  'public_name_changes']) t(n)
                where has_table_privilege('authenticated', 'manywolf.' || t.n, 'select')
                   or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = ('manywolf.' || t.n)::regclass))
     or not exists (select 1 from cron.job j where j.jobname = 'mw-public-link-prune'
                    and j.command like '%public_link_hits%' and j.command like '%public_link_misses%') then
    raise exception 'FALHOU h2: grants, RLS ou cron';
  end if;

  raise exception 'OK: B42 (20270179120000): equipe só verificada, bloqueio apaga as memberships da equipe; código de 8 com teto do projeto e 24 h depois de 3 travados; arquivada com workspace_archived; token do Instagram renova no arquivado; clique repetido por IP e 429; código antigo primeiro e nome reservado; limites de troca';
end
$$;
