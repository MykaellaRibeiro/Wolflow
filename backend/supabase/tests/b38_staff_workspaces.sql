-- Equipe Wolf e contas de clientes (B38, 20270176120000). Antes dela: PENDENTE. Depois:
-- a) wolf_staff_email_ok: só <algo>@wolfgestao.com (caixa e espaços das pontas não importam; subdomínio, .com.br, dois @
--    e nulo não);
-- b) is_wolf_staff: @wolfgestao.com sem linha ou sem verificar não é; verificado é; bloqueado não é; e-mail do login
--    diferente do verificado não é; outro domínio nunca (nem entra em wolf_staff);
-- c) código (wolf_staff_code_issue / _confirm, como service_role): 6 dígitos, só o hash gravado; errado 4x = wrong com
--    as restantes, a 5ª trava (locked) e o certo depois também; código novo e certo = verificado; já verificado não
--    gera código; formato errado 22023; 4º código na hora 53400; vencido = expired; sem código = no_code; bloqueado e
--    outro domínio 42501;
-- d) contas: quem não é equipe leva 42501 em criar, entrar, renomear, arquivar e restaurar; criar grava created_by, me
--    põe admin (source staff) e registra; nome de 1 a 80, sem repetir (caixa e acento) entre os ativos, fuso válido; a
--    lista dá DONO para quem criou e EQUIPE WOLF para os outros (e para o workspace sem created_by), com busca sem
--    acento; o membro comum vê só os dele, com o papel; entrar põe admin com source staff uma vez e registra cada
--    entrada; renomear confere o nome;
-- e) arquivar: pausa disparos e campanhas de WhatsApp (archived), campanhas de e-mail (archived, também a pausada por
--    teto), grupos automáticos e fluxos (gatilhos desligados), encerra a execução e falha a mensagem e a resposta
--    pública na fila; o membro perde o acesso (has_role, actor_has_role, RLS); entrar dá P0002; link de entrada
--    indisponível sem contar clique; link público do cliente nulo; claim_jobs não pega o job dele (o wa_process_event
--    sim); email_send_allowed archived e a claim do lote pausa; email_sender_next, run_wa_group_campaigns,
--    run_wa_rotations, enqueue_ig_media_sync e enqueue_ig_token_refresh pulam; publish_flow_version 42501. Restaurar:
--    acesso de volta e tudo continua pausado; nome repetido entre os ativos recusa;
-- f) isolamento: o membro comum não vê nem entra no workspace de que não é membro;
-- g) catálogo: 1 versão, SECURITY DEFINER e search_path vazio nas RPCs novas; o código só para service_role; as
--    tabelas novas sem privilégio para authenticated e com RLS; memberships.source padrão 'direct'.
-- Usa 3 usuários @wolfgestao.com que já existem em auth.users (e 1 de outro domínio, se houver); tudo é desfeito no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  -- B42 (20270179120000): código de 8 dígitos e a renovação do token do Instagram também no arquivado
  v_b42 boolean := to_regclass('manywolf.public_name_changes') is not null;
  v_fmt text;
  v_users uuid[];
  u_a uuid; u_b uuid; u_c uuid; u_d uuid;
  e_a text; e_b text;
  v_r jsonb; v_e text; v_n int; v_b boolean;
  v_code text; v_code2 text; v_wrong text; v_i int;
  v_wa_ws uuid; v_w_x uuid; v_w_c uuid; v_ws uuid; v_w_new uuid;
  v_acc uuid; v_acc_x uuid; v_ct uuid; v_cv uuid; v_f uuid; v_v uuid; v_t uuid; v_run uuid; v_tok uuid := gen_random_uuid();
  v_job bigint; v_job_arch bigint; v_job_x bigint; v_job_wa bigint;
  v_m_run uuid; v_m_manual uuid; v_pr uuid;
  v_wa uuid; v_g uuid; v_camp uuid; v_step uuid; v_bc uuid; v_bc2 uuid;
  v_em1 uuid; v_em2 uuid; v_rot uuid; v_rg_new uuid; v_code_entry text; v_hash text;
  v_phone text := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  v_ids bigint[];
  v_clicks int;
begin
  if to_regclass('manywolf.wolf_staff') is null then
    raise exception 'PENDENTE: equipe Wolf e contas de clientes ainda não aplicadas (antes da 20270176120000)';
  end if;
  select array_agg(x.id order by x.created_at, x.id) into v_users
  from (select u.id, u.created_at from auth.users u where manywolf.wolf_staff_email_ok(u.email)
        order by u.created_at, u.id limit 3) x;
  if coalesce(cardinality(v_users), 0) < 3 then
    raise exception 'FALHOU: precisa de 3 usuários @wolfgestao.com em auth.users';
  end if;
  u_a := v_users[1]; u_b := v_users[2]; u_c := v_users[3];
  select lower(btrim(u.email)) into e_a from auth.users u where u.id = u_a;
  select lower(btrim(u.email)) into e_b from auth.users u where u.id = u_b;
  select u.id into u_d from auth.users u
  where u.email is not null and btrim(u.email) <> '' and not manywolf.wolf_staff_email_ok(u.email)
  order by u.created_at, u.id limit 1;
  delete from manywolf.wolf_staff_codes c where c.user_id = any (v_users);
  delete from manywolf.wolf_staff s where s.user_id = any (v_users);

  -- a) a regra do e-mail
  if not manywolf.wolf_staff_email_ok(' Ana@WolfGestao.COM ') then raise exception 'FALHOU a1: caixa e espaços'; end if;
  if manywolf.wolf_staff_email_ok('ana@wolfgestao.com.br') or manywolf.wolf_staff_email_ok('ana@x.wolfgestao.com')
     or manywolf.wolf_staff_email_ok('a@b@wolfgestao.com') or manywolf.wolf_staff_email_ok('@wolfgestao.com')
     or manywolf.wolf_staff_email_ok('ana@wolfgestao,com') or manywolf.wolf_staff_email_ok('ana wolfgestao.com')
     or manywolf.wolf_staff_email_ok(null) is distinct from false then
    raise exception 'FALHOU a2: domínio parecido aceito';
  end if;

  -- b) is_wolf_staff
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if manywolf.is_wolf_staff() then raise exception 'FALHOU b1: sem linha é equipe'; end if;
  reset role;
  insert into manywolf.wolf_staff (user_id, email) values (u_a, e_a);
  set local role authenticated;
  if manywolf.is_wolf_staff() then raise exception 'FALHOU b2: sem verificar é equipe'; end if;
  reset role;
  update manywolf.wolf_staff s set verified_at = now() where s.user_id = u_a;
  set local role authenticated;
  if not manywolf.is_wolf_staff() then raise exception 'FALHOU b3: verificado não é equipe'; end if;
  reset role;
  update manywolf.wolf_staff s set blocked_at = now() where s.user_id = u_a;
  set local role authenticated;
  if manywolf.is_wolf_staff() then raise exception 'FALHOU b4: bloqueado é equipe'; end if;
  reset role;
  update manywolf.wolf_staff s set blocked_at = null, email = 'outro-' || v_tag || '@wolfgestao.com' where s.user_id = u_a;
  set local role authenticated;
  if manywolf.is_wolf_staff() then raise exception 'FALHOU b5: e-mail verificado diferente do login é equipe'; end if;
  reset role;
  update manywolf.wolf_staff s set email = e_a where s.user_id = u_a;
  if u_d is not null then
    v_e := null;
    begin
      insert into manywolf.wolf_staff (user_id, email, verified_at)
      select u.id, lower(btrim(u.email)), now() from auth.users u where u.id = u_d;
    exception when check_violation then v_e := 'recusado';
    end;
    if v_e is distinct from 'recusado' then raise exception 'FALHOU b6: outro domínio entrou em wolf_staff'; end if;
    perform set_config('request.jwt.claims', json_build_object('sub', u_d, 'role', 'authenticated')::text, true);
    set local role authenticated;
    if manywolf.is_wolf_staff() then raise exception 'FALHOU b7: outro domínio é equipe'; end if;
    reset role;
  end if;

  -- c) código
  v_r := manywolf.wolf_staff_code_issue(u_b);
  v_code := v_r ->> 'code';
  v_fmt := case when v_b42 then '12345678' else '123456' end;
  if v_r ->> 'status' <> 'sent' or v_code !~ (case when v_b42 then '^[0-9]{8}$' else '^[0-9]{6}$' end)
     or v_r ->> 'email' <> e_b then
    raise exception 'FALHOU c1: %', v_r - 'code';
  end if;
  if not exists (select 1 from manywolf.wolf_staff_codes c where c.user_id = u_b
                 and c.code_hash = manywolf.wolf_staff_code_hash(u_b, v_code))
     or exists (select 1 from manywolf.wolf_staff_codes c where c.code_hash = v_code)
     or (select string_agg(a.attname::text, ',' order by a.attname) from pg_catalog.pg_attribute a
         where a.attrelid = 'manywolf.wolf_staff_codes'::regclass and a.attnum > 0 and not a.attisdropped)
        <> 'attempts,code_hash,created_at,expires_at,id,used_at,user_id'
     or (select s.verified_at from manywolf.wolf_staff s where s.user_id = u_b) is not null then
    raise exception 'FALHOU c2: o código gravado ou a verificação antes da hora';
  end if;
  v_wrong := case when v_code = repeat('0', length(v_code)) then repeat('1', length(v_code)) else repeat('0', length(v_code)) end;
  for v_i in 1..4 loop
    v_r := manywolf.wolf_staff_code_confirm(u_b, v_wrong);
    if v_r ->> 'status' <> 'wrong' or (v_r ->> 'restantes')::int <> 5 - v_i then
      raise exception 'FALHOU c3: tentativa %: %', v_i, v_r;
    end if;
  end loop;
  v_r := manywolf.wolf_staff_code_confirm(u_b, v_wrong);
  if v_r ->> 'status' <> 'locked' or (v_r ->> 'restantes')::int <> 0 then raise exception 'FALHOU c4: %', v_r; end if;
  v_r := manywolf.wolf_staff_code_confirm(u_b, v_code);
  if v_r ->> 'status' <> 'locked' then raise exception 'FALHOU c5: certo depois de travar: %', v_r; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if manywolf.is_wolf_staff() then raise exception 'FALHOU c6: travado é equipe'; end if;
  reset role;
  v_r := manywolf.wolf_staff_code_issue(u_b);
  v_code2 := v_r ->> 'code';
  if v_r ->> 'status' <> 'sent' then raise exception 'FALHOU c7: %', v_r - 'code'; end if;
  begin
    perform manywolf.wolf_staff_code_confirm(u_b, '12a456');
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> '22023 Digite os ' || (case when v_b42 then '8' else '6' end) || ' números do código.' then
    raise exception 'FALHOU c8: %', v_e;
  end if;
  v_r := manywolf.wolf_staff_code_confirm(u_b, v_code2);
  if v_r ->> 'status' <> 'verified' then raise exception 'FALHOU c9: %', v_r; end if;
  set local role authenticated;
  if not manywolf.is_wolf_staff() then raise exception 'FALHOU c10: verificado pelo código não é equipe'; end if;
  reset role;
  v_r := manywolf.wolf_staff_code_issue(u_b);
  if v_r ->> 'status' <> 'verified' or v_r ? 'code'
     or (select count(*) from manywolf.wolf_staff_codes c where c.user_id = u_b) <> 2 then
    raise exception 'FALHOU c11: já verificado gerou código: %', v_r - 'code';
  end if;
  -- 3 por hora (u_c), o 4º recusa; o 3º vencido
  for v_i in 1..3 loop
    v_r := manywolf.wolf_staff_code_issue(u_c);
    if v_r ->> 'status' <> 'sent' then raise exception 'FALHOU c12: código %: %', v_i, v_r - 'code'; end if;
  end loop;
  v_code := v_r ->> 'code';
  begin
    perform manywolf.wolf_staff_code_issue(u_c);
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> '53400 Limite de 3 códigos por hora atingido. Tente de novo mais tarde.' then
    raise exception 'FALHOU c13: %', v_e;
  end if;
  if (select count(*) from manywolf.wolf_staff_codes c where c.user_id = u_c and c.expires_at > now()) <> 1 then
    raise exception 'FALHOU c14: o código anterior continua valendo';
  end if;
  update manywolf.wolf_staff_codes c set expires_at = now() - interval '1 second'
  where c.user_id = u_c and c.code_hash = manywolf.wolf_staff_code_hash(u_c, v_code);
  v_r := manywolf.wolf_staff_code_confirm(u_c, v_code);
  if v_r ->> 'status' <> 'expired' then raise exception 'FALHOU c15: vencido: %', v_r; end if;
  update manywolf.wolf_staff s set verified_at = null where s.user_id = u_a;
  v_r := manywolf.wolf_staff_code_confirm(u_a, v_fmt);
  if v_r ->> 'status' <> 'no_code' then raise exception 'FALHOU c16: sem código: %', v_r; end if;
  update manywolf.wolf_staff s set verified_at = now() where s.user_id = u_a;
  update manywolf.wolf_staff s set blocked_at = now() where s.user_id = u_b;
  for v_i in 1..2 loop
    begin
      if v_i = 1 then perform manywolf.wolf_staff_code_issue(u_b); else perform manywolf.wolf_staff_code_confirm(u_b, v_fmt); end if;
      v_e := 'aceito';
    exception when others then v_e := sqlstate || ' ' || sqlerrm;
    end;
    if v_e <> '42501 Acesso só para a equipe Wolf.' then raise exception 'FALHOU c17: bloqueado (%): %', v_i, v_e; end if;
  end loop;
  update manywolf.wolf_staff s set blocked_at = null where s.user_id = u_b;
  for v_i in 1..2 loop
    begin
      perform manywolf.wolf_staff_code_issue(case when v_i = 1 then u_d else null end);
      v_e := 'aceito';
    exception when others then v_e := sqlstate || ' ' || sqlerrm;
    end;
    if v_e <> '42501 Acesso só para a equipe Wolf.' then raise exception 'FALHOU c18: outro domínio ou nulo: %', v_e; end if;
  end loop;

  -- d) contas: u_a e u_b são equipe; u_c (@wolfgestao.com sem verificar) é membro comum
  insert into manywolf.workspaces (name) values (v_tag || '_x') returning id into v_w_x;
  insert into manywolf.workspaces (name) values (v_tag || '_c') returning id into v_w_c;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w_c, u_c, 'editor');
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  set local role authenticated;
  for v_i in 1..5 loop
    begin
      case v_i
        when 1 then perform manywolf.workspace_create('Loja ' || v_tag);
        when 2 then perform manywolf.workspace_enter(v_w_x);
        when 3 then perform manywolf.workspace_rename(v_w_c, 'Outro ' || v_tag);
        when 4 then perform manywolf.workspace_archive(v_w_c);
        else perform manywolf.workspace_restore(v_w_c);
      end case;
      v_e := 'aceito';
    exception when others then v_e := sqlstate || ' ' || sqlerrm;
    end;
    if v_e <> '42501 Acesso só para a equipe Wolf.' then raise exception 'FALHOU d1: não equipe (%): %', v_i, v_e; end if;
  end loop;
  reset role;

  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.workspace_create('  Loja Ação ' || v_tag || ' ');
  v_wa_ws := (v_r ->> 'id')::uuid;
  if v_r ->> 'name' <> 'Loja Ação ' || v_tag or v_r ->> 'timezone' <> 'America/Sao_Paulo' then
    raise exception 'FALHOU d2: %', v_r;
  end if;
  for v_i in 1..5 loop
    begin
      case v_i
        when 1 then perform manywolf.workspace_create('LOJA ACAO ' || upper(v_tag));
        when 2 then perform manywolf.workspace_create('   ');
        when 3 then perform manywolf.workspace_create(repeat('x', 81));
        when 4 then perform manywolf.workspace_create('Nome' || chr(10) || v_tag);
        else perform manywolf.workspace_create('Fuso ' || v_tag, 'Marte/Base');
      end case;
      v_e := 'aceito';
    exception when others then v_e := sqlstate || ' ' || sqlerrm;
    end;
    if v_e <> (case v_i when 1 then '23505 Já existe uma empresa ativa com esse nome.'
                        when 5 then '22023 Fuso horário inválido.'
                        else '22023 O nome da empresa deve ter de 1 a 80 caracteres.' end) then
      raise exception 'FALHOU d3: nome ou fuso (%): %', v_i, v_e;
    end if;
  end loop;
  if (select count(*) from manywolf.workspaces_list('acao ' || v_tag) l where l.id = v_wa_ws and l.label = 'DONO') <> 1
     or (select l.label from manywolf.workspaces_list(v_tag) l where l.id = v_w_x) <> 'EQUIPE WOLF'
     or (select count(*) from manywolf.workspaces_list(v_tag) l) <> 3
     or exists (select 1 from manywolf.workspaces_list(v_tag, true) l) then
    raise exception 'FALHOU d4: lista da equipe';
  end if;
  begin
    perform manywolf.workspaces_list(repeat('a', 101));
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> '22023 A busca aceita até 100 caracteres.' then raise exception 'FALHOU d5: %', v_e; end if;
  reset role;
  if (select w.created_by from manywolf.workspaces w where w.id = v_wa_ws) is distinct from u_a
     or (select m.role || '/' || m.source from manywolf.memberships m where m.workspace_id = v_wa_ws and m.user_id = u_a)
        is distinct from 'admin/staff'
     or (select count(*) from manywolf.workspace_access_log l where l.workspace_id = v_wa_ws and l.user_id = u_a
         and l.action = 'create') <> 1
     or (select m.source from manywolf.memberships m where m.workspace_id = v_w_c and m.user_id = u_c) <> 'direct'
     or (select w.created_by from manywolf.workspaces w where w.id = v_w_x) is not null then
    raise exception 'FALHOU d6: criação gravada errada';
  end if;

  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if (select l.label from manywolf.workspaces_list(v_tag) l where l.id = v_wa_ws) <> 'EQUIPE WOLF' then
    raise exception 'FALHOU d7: outro da equipe vê DONO';
  end if;
  for v_i in 1..2 loop
    v_r := manywolf.workspace_enter(v_wa_ws);
    if v_r ->> 'role' <> 'admin' then raise exception 'FALHOU d8: entrar %: %', v_i, v_r; end if;
  end loop;
  begin
    perform manywolf.workspace_enter(gen_random_uuid());
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> 'P0002 Empresa não encontrada.' then raise exception 'FALHOU d9: %', v_e; end if;
  v_r := manywolf.workspace_rename(v_wa_ws, 'Nova ' || v_tag);
  if v_r ->> 'name' <> 'Nova ' || v_tag then raise exception 'FALHOU d10: %', v_r; end if;
  perform manywolf.workspace_rename(v_wa_ws, 'Nova ' || v_tag);
  begin
    perform manywolf.workspace_rename(v_wa_ws, upper(v_tag) || '_X');
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> '23505 Já existe uma empresa ativa com esse nome.' then raise exception 'FALHOU d11: %', v_e; end if;
  reset role;
  if (select count(*) from manywolf.memberships m where m.workspace_id = v_wa_ws and m.user_id = u_b
      and m.role = 'admin' and m.source = 'staff') <> 1
     or (select count(*) from manywolf.workspace_access_log l where l.workspace_id = v_wa_ws and l.user_id = u_b
         and l.action = 'enter') <> 2
     or (select count(*) from manywolf.workspace_access_log l where l.workspace_id = v_wa_ws and l.action = 'rename') <> 1 then
    raise exception 'FALHOU d12: entrada ou nome no registro';
  end if;

  -- membro comum: só os dele, com o papel (f: isolamento)
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if (select count(*) from manywolf.workspaces_list(v_tag) l) <> 1
     or (select l.label from manywolf.workspaces_list(v_tag) l where l.id = v_w_c) <> 'editor'
     or manywolf.has_role(v_wa_ws, array['admin', 'editor', 'agent', 'viewer'])
     or exists (select 1 from manywolf.workspaces w where w.id in (v_wa_ws, v_w_x))
     or not exists (select 1 from manywolf.workspaces w where w.id = v_w_c) then
    raise exception 'FALHOU f1: membro comum vê workspace dos outros';
  end if;
  reset role;

  -- e) arquivar: montagem do workspace v_ws (u_c admin) como postgres
  insert into manywolf.workspaces (name) values (v_tag || '_arq') returning id into v_ws;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_ws, u_c, 'admin');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_ws, v_tag || '_ig', 'connected', now() + interval '2 days', now() - interval '2 days') returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_w_x, v_tag || '_igx', 'connected', now() + interval '2 days', now() - interval '2 days') returning id into v_acc_x;
  v_ct := manywolf.upsert_ig_contact(v_ws, v_tag || '_c', 'c');
  v_cv := manywolf.upsert_ig_conversation(v_ws, v_acc, v_ct);
  insert into manywolf.flows (workspace_id, name, status) values (v_ws, 'fluxo b38', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_ws, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_ws, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_run := (manywolf.start_flow_run(v_t, v_ct, v_tag || '_cm')->>'run_id')::uuid;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
  values (v_ws, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_b38:' || v_run, 'running', v_tok, now())
  returning id into v_job;
  perform manywolf.acquire_run(v_run, v_job, v_tok);
  perform manywolf.advance_run(v_run, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok);
  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body)
  values (v_ws, v_run, 'msg1', v_tag || '_cm', 'oi') returning id into v_pr;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, run_id)
  values (v_ws, v_cv, 'outbound', 'oi', 'pending', v_run) returning id into v_m_run;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, sent_by)
  values (v_ws, v_cv, 'outbound', 'manual', 'pending', u_c) returning id into v_m_manual;

  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_wa;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_ws, v_wa, v_tag || '1@g.us', 'G1', true) returning id into v_g;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_ws, v_wa, 'C1', array[v_g], 'running') returning id into v_camp;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_ws, v_wa, v_phone, 'sending', now(), 'Veja', 1) returning id into v_bc;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_ws, v_bc, v_g, 'text', 1);
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_ws, v_camp, now() - interval '1 minute', 'text', 'Oi', v_bc);
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_ws, v_wa, v_phone, 'scheduled', now() + interval '1 day', 'Depois', 1) returning id into v_bc2;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_ws, 'Enviando', 'Assunto', 'sending', now(), now()) returning id into v_em1;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at, pause_reason, paused_at)
  values (v_ws, 'Teto', 'Assunto', 'paused', now() - interval '3 days', now() - interval '3 days', 'quota',
    now() - interval '2 days') returning id into v_em2;
  v_code_entry := manywolf.wa_rotation_code();
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_ws, v_wa, 'MW teste Turma', v_code_entry) returning id into v_rot;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, group_id, state,
    invite_code, members)
  values (v_ws, v_rot, v_wa, 1, 'MW teste Turma 1', v_g, 'current', 'AbCdEfGhIjKlMnOp', 10);
  v_hash := encode(sha256(convert_to(v_tag || '_link', 'UTF8')), 'hex');
  insert into manywolf.wa_results_links (workspace_id, campaign_id, token_hash, expires_at)
  values (v_ws, v_camp, v_hash, now() + interval '1 day');
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_ws, v_tag || '_k', '{}'::jsonb, v_tag || ':arq') returning id into v_job_arch;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_w_x, v_tag || '_k', '{}'::jsonb, v_tag || ':x') returning id into v_job_x;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_ws, 'wa_process_event', '{}'::jsonb, v_tag || ':wa') returning id into v_job_wa;

  -- antes: o membro vê, o link abre
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if not manywolf.has_role(v_ws, array['admin']) or not exists (select 1 from manywolf.contacts c where c.workspace_id = v_ws)
     or not exists (select 1 from manywolf.workspaces_list(v_tag) l where l.id = v_ws and l.label = 'admin') then
    raise exception 'FALHOU e1: membro sem acesso antes de arquivar';
  end if;
  reset role;
  v_r := manywolf.open_wa_entry_link(v_code_entry, false);
  if v_r ->> 'result' <> 'redirect' then raise exception 'FALHOU e2: link de entrada antes: %', v_r; end if;
  if (manywolf.wa_results_link_open(v_hash) ->> 'status') is distinct from 'ok' then
    raise exception 'FALHOU e3: link do cliente antes';
  end if;

  -- arquivar (u_b)
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.workspace_archive(v_ws);
  if (v_r ->> 'ja_arquivada')::boolean or v_r -> 'pausados' <> jsonb_build_object('wa_disparos', 2, 'wa_campanhas', 1,
      'grupos_automaticos', 1, 'email_campanhas', 2, 'fluxos', 1, 'execucoes', 1, 'mensagens', 2,
      'respostas_publicas', 1) then
    raise exception 'FALHOU e4: %', v_r;
  end if;
  if not (manywolf.workspace_archive(v_ws) ->> 'ja_arquivada')::boolean then raise exception 'FALHOU e5: 2º arquivar'; end if;
  begin
    perform manywolf.workspace_enter(v_ws);
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> 'P0002 Esta empresa está arquivada.' then raise exception 'FALHOU e6: %', v_e; end if;
  if exists (select 1 from manywolf.workspaces_list(v_tag) l where l.id = v_ws)
     or not exists (select 1 from manywolf.workspaces_list(v_tag, true) l where l.id = v_ws and l.archived_at is not null) then
    raise exception 'FALHOU e7: lista dos arquivados';
  end if;
  reset role;
  if (select b.status || '/' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bc) <> 'paused/archived'
     or (select b.status || '/' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bc2) <> 'paused/archived'
     or (select c.status from manywolf.wa_group_campaigns c where c.id = v_camp) <> 'paused'
     or (select r.status from manywolf.wa_rotations r where r.id = v_rot) <> 'paused'
     or exists (select 1 from manywolf.email_campaigns c where c.id in (v_em1, v_em2)
                and (c.status <> 'paused' or c.pause_reason <> 'archived'))
     or (select f.status from manywolf.flows f where f.id = v_f) <> 'paused'
     or (select t.active from manywolf.flow_triggers t where t.id = v_t)
     or (select r.status from manywolf.flow_runs r where r.id = v_run) <> 'expired'
     or exists (select 1 from manywolf.messages m where m.id in (v_m_run, v_m_manual)
                and (m.status <> 'failed' or m.error_code <> 'workspace_archived'))
     or (select p.status from manywolf.public_replies p where p.id = v_pr) <> 'failed'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_ws and n.body like '%arquivada%')
     or (select count(*) from manywolf.workspace_access_log l where l.workspace_id = v_ws and l.action = 'archive') <> 1 then
    raise exception 'FALHOU e8: o que roda não pausou';
  end if;

  -- arquivado: sem acesso
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if manywolf.has_role(v_ws, array['admin']) or v_ws in (select manywolf.current_workspace_ids())
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_ws)
     or exists (select 1 from manywolf.workspaces w where w.id = v_ws) then
    raise exception 'FALHOU e9: membro com acesso ao arquivado';
  end if;
  reset role;
  if manywolf.actor_has_role(u_c, v_ws, array['admin']) then raise exception 'FALHOU e10: actor_has_role'; end if;
  -- links
  select coalesce(sum(k.clicks), 0) into v_clicks from manywolf.wa_entry_link_clicks k where k.rotation_id = v_rot;
  v_r := manywolf.open_wa_entry_link(v_code_entry, false);
  if v_r ->> 'result' <> 'unavailable'
     or (select coalesce(sum(k.clicks), 0) from manywolf.wa_entry_link_clicks k where k.rotation_id = v_rot) <> v_clicks then
    raise exception 'FALHOU e11: link de entrada do arquivado: %', v_r;
  end if;
  if manywolf.wa_results_link_open(v_hash) is not null then raise exception 'FALHOU e12: link do cliente abriu'; end if;
  -- claims e crons
  select array_agg(j.id) into v_ids from manywolf.claim_jobs(array[v_tag || '_k', 'wa_process_event'], 50, 50) j;
  if v_job_arch = any (v_ids) or not v_job_x = any (v_ids) or not v_job_wa = any (v_ids)
     or (select j.status from manywolf.jobs j where j.id = v_job_arch) <> 'pending' then
    raise exception 'FALHOU e13: claim_jobs do arquivado';
  end if;
  if manywolf.email_send_allowed(v_ws, true) <> 'archived' or manywolf.email_send_allowed(v_ws, false) <> 'archived' then
    raise exception 'FALHOU e14: email_send_allowed';
  end if;
  update manywolf.email_campaigns c set status = 'sending', pause_reason = null, paused_at = null where c.id = v_em1;
  if exists (select 1 from jsonb_array_elements(manywolf.email_sender_next(50)) x where x ->> 'campaign_id' = v_em1::text) then
    raise exception 'FALHOU e15: email_sender_next pegou o arquivado';
  end if;
  v_r := manywolf.email_campaign_claim_batch(v_em1);
  if v_r <> '{"status": "paused", "reason": "archived"}'::jsonb
     or (select c.status || '/' || c.pause_reason from manywolf.email_campaigns c where c.id = v_em1) <> 'paused/archived' then
    raise exception 'FALHOU e16: claim do lote: %', v_r;
  end if;
  update manywolf.wa_group_campaigns c set status = 'running' where c.id = v_camp;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
  values (v_ws, v_camp, now(), 'text', 'Agora') returning id into v_step;
  perform manywolf.run_wa_group_campaigns();
  if (select s.broadcast_id from manywolf.wa_group_campaign_steps s where s.id = v_step) is not null then
    raise exception 'FALHOU e17: run_wa_group_campaigns criou disparo no arquivado';
  end if;
  update manywolf.wa_group_campaigns c set status = 'paused' where c.id = v_camp;
  update manywolf.wa_rotations r set status = 'active' where r.id = v_rot;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject)
  values (v_ws, v_rot, v_wa, 2, 'MW teste Turma 2') returning id into v_rg_new;
  perform manywolf.run_wa_rotations();
  if exists (select 1 from manywolf.jobs j where j.kind = 'wa_group_create' and j.payload ->> 'rotation_group_id' = v_rg_new::text) then
    raise exception 'FALHOU e18: run_wa_rotations enfileirou o arquivado';
  end if;
  update manywolf.wa_rotations r set status = 'paused' where r.id = v_rot;
  perform manywolf.enqueue_ig_media_sync();
  perform manywolf.enqueue_ig_token_refresh();
  if exists (select 1 from manywolf.jobs j
             where (j.kind = 'ig_media_sync' or (j.kind = 'ig_token_refresh' and not v_b42))
               and j.payload ->> 'ig_account_id' = v_acc::text)
     or (v_b42 and (select count(*) from manywolf.jobs j where j.kind = 'ig_token_refresh'
                    and j.payload ->> 'ig_account_id' = v_acc::text) <> 1)
     or (select count(*) from manywolf.jobs j where j.kind in ('ig_media_sync', 'ig_token_refresh')
         and j.payload ->> 'ig_account_id' = v_acc_x::text) <> 2 then
    raise exception 'FALHOU e19: crons do Instagram';
  end if;
  begin
    perform manywolf.publish_flow_version(v_f, u_c, '{}'::jsonb,
      (select f.draft_revision from manywolf.flows f where f.id = v_f));
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  -- B42: o membro da arquivada recebe o erro amigável (workspace_archived)
  if v_e <> (case when v_b42 then '42501 Esta empresa está arquivada.' else '42501 Sem permissão para este fluxo.' end) then
    raise exception 'FALHOU e20: publicar no arquivado: %', v_e;
  end if;

  -- restaurar: acesso de volta, tudo pausado
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.workspace_restore(v_ws);
  perform manywolf.workspace_restore(v_ws);
  reset role;
  if (select w.archived_at from manywolf.workspaces w where w.id = v_ws) is not null
     or (select count(*) from manywolf.workspace_access_log l where l.workspace_id = v_ws and l.action = 'restore') <> 1
     or (select b.status from manywolf.wa_group_broadcasts b where b.id = v_bc) <> 'paused'
     or (select c.status from manywolf.wa_group_campaigns c where c.id = v_camp) <> 'paused'
     or (select r.status from manywolf.wa_rotations r where r.id = v_rot) <> 'paused'
     or (select c.status from manywolf.email_campaigns c where c.id = v_em2) <> 'paused'
     or (select f.status from manywolf.flows f where f.id = v_f) <> 'paused'
     or (select t.active from manywolf.flow_triggers t where t.id = v_t)
     or (select r.status from manywolf.flow_runs r where r.id = v_run) <> 'expired'
     or manywolf.email_send_allowed(v_ws, false) = 'archived'
     or (manywolf.wa_results_link_open(v_hash) ->> 'status') is distinct from 'ok' then
    raise exception 'FALHOU e21: restaurar religou ou não voltou';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if not manywolf.has_role(v_ws, array['admin']) then raise exception 'FALHOU e22: membro sem acesso depois de restaurar'; end if;
  reset role;
  -- nome repetido ao restaurar
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.workspace_archive(v_w_x);
  -- o nome da arquivada fica livre entre os ativos
  v_w_new := (manywolf.workspace_create(upper(v_tag) || '_X') ->> 'id')::uuid;
  begin
    perform manywolf.workspace_restore(v_w_x);
    v_e := 'aceito';
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e <> '23505 Já existe uma empresa ativa com esse nome. Renomeie esta antes de restaurar.' then
    raise exception 'FALHOU e23: %', v_e;
  end if;
  reset role;

  -- g) catálogo
  if exists (select 1 from unnest(array['is_wolf_staff', 'wolf_staff_code_issue', 'wolf_staff_code_confirm',
        'workspaces_list', 'workspace_create', 'workspace_enter', 'workspace_rename', 'workspace_archive',
        'workspace_restore']) f(n)
      where (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
             where s.nspname = 'manywolf' and p.proname = f.n) <> 1
         or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
                        where s.nspname = 'manywolf' and p.proname = f.n and p.prosecdef
                          and p.proconfig = array['search_path=""'])) then
    raise exception 'FALHOU g1: versão, SECURITY DEFINER ou search_path';
  end if;
  if has_function_privilege('authenticated', 'manywolf.wolf_staff_code_issue(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wolf_staff_code_confirm(uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wolf_staff_code_issue(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.workspaces_list(text, boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.workspace_archive(uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wolf_staff', 'select')
     or has_table_privilege('authenticated', 'manywolf.wolf_staff_codes', 'select')
     or has_table_privilege('authenticated', 'manywolf.workspace_access_log', 'select')
     or exists (select 1 from pg_catalog.pg_class c where c.oid in ('manywolf.wolf_staff'::regclass,
                'manywolf.wolf_staff_codes'::regclass, 'manywolf.workspace_access_log'::regclass) and not c.relrowsecurity)
     or (select a.column_default from information_schema.columns a where a.table_schema = 'manywolf'
         and a.table_name = 'memberships' and a.column_name = 'source') <> '''direct''::text' then
    raise exception 'FALHOU g2: grants, RLS ou padrão';
  end if;

  raise exception 'OK: B38 (20270176120000): equipe Wolf só verificada; código com hash, 5 tentativas e 3 por hora; contas com DONO e EQUIPE WOLF; arquivar pausa tudo e tira o acesso; claims e crons pulam; restaurar volta pausado';
end
$$;
