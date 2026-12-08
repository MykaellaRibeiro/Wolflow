-- Sino de avisos (B3.26, 20261102120000). Antes dela: nada a conferir. Depois:
-- 1) admin, editor, agent e viewer de w1 marcam, cada um, o seu aviso (1 cada);
-- 2) com o aviso pessoal dele, o pessoal de outro usuário em w1, o de w2 e um inexistente na mesma chamada: só o dele
--    passa a lido (1); os outros ficam intactos; repetir devolve 0; 100 ids aceitos;
-- 3) vazio, nulo e 101 ids → 22023 "Escolha de 1 a 100 avisos."; não membro (w2), workspace inexistente, workspace
--    nulo e sem JWT → P0002 "Workspace não encontrado."; P0002 antes de 22023;
-- 4) mark_all_notifications_read só dos visíveis (do workspace ou dele, não lidos); repetir 0; não membro P0002;
-- 5) notify_workspace: outro aviso do mesmo kind só depois de marcar como lido;
-- 6) UPDATE direto recusado para authenticated e anon (42501, nada gravado); anon chamando a RPC 42501;
-- 7) notifications na publicação supabase_realtime com REPLICA IDENTITY DEFAULT; nenhum UPDATE de tabela ou coluna
--    para authenticated e anon; só authenticated executa as 2 RPCs; uma versão de cada, SECURITY DEFINER com
--    search_path vazio.
-- Chamada e leitura sempre em comandos separados (a leitura no mesmo comando vê o estado de antes). Dois usuários que já
-- existem em auth.users: o 1º é o membro (o papel muda por seção); o 2º só é dono de um aviso pessoal.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_other uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_role text;
  v_roles text[] := array['admin', 'editor', 'agent', 'viewer'];
  v_ids uuid[];
  v_id uuid;
  v_mine uuid;
  v_others uuid;
  v_ws2 uuid;
  v_n integer;
  v_expected integer;
  v_err text;
  v_code text;
  v_ok boolean;
  v_name text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'mark_notifications_read') then
    raise exception 'PENDENTE: sino de avisos ainda não aplicado (antes da 20261102120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at, u.id limit 1;
  select u.id into v_other from auth.users u where u.id <> v_user order by u.created_at, u.id limit 1;
  if v_user is null or v_other is null then raise exception 'FALHOU: são precisos 2 usuários em auth.users'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  -- avisos de w1: 4 do workspace (um por papel), o pessoal dele e o pessoal do outro; 1 de w2
  select array_agg(gen_random_uuid()) into v_ids from generate_series(1, 4);
  insert into manywolf.notifications (id, workspace_id, kind, body)
  select x, v_w1, v_tag || '_papel', 'aviso' from unnest(v_ids) x;
  insert into manywolf.notifications (workspace_id, user_id, kind, body) values (v_w1, v_user, v_tag || '_meu', 'meu')
    returning id into v_mine;
  insert into manywolf.notifications (workspace_id, user_id, kind, body)
    values (v_w1, v_other, v_tag || '_outro', 'do outro') returning id into v_others;
  insert into manywolf.notifications (workspace_id, kind, body) values (v_w2, v_tag || '_w2', 'de w2')
    returning id into v_ws2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) cada papel marca o seu
  for i in 1 .. 4 loop
    v_role := v_roles[i];
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    v_n := manywolf.mark_notifications_read(v_w1, array[v_ids[i]]);
    reset role;
    select n.read_at is not null into v_ok from manywolf.notifications n where n.id = v_ids[i];
    if v_n is distinct from 1 or v_ok is distinct from true then
      raise exception 'FALHOU 1: % marcou %, lido %', v_role, v_n, v_ok;
    end if;
  end loop;

  -- 2) só o que ele pode ler; repetir 0; 100 ids aceitos
  set local role authenticated;
  v_n := manywolf.mark_notifications_read(v_w1, array[v_mine, v_others, v_ws2, gen_random_uuid()]);
  reset role;
  if v_n is distinct from 1 then raise exception 'FALHOU 2: marcou % (esperado 1, só o pessoal dele)', v_n; end if;
  if (select n.read_at from manywolf.notifications n where n.id = v_mine) is null
     or (select n.read_at from manywolf.notifications n where n.id = v_others) is not null
     or (select n.read_at from manywolf.notifications n where n.id = v_ws2) is not null then
    raise exception 'FALHOU 2: o dele não marcado, ou o do outro usuário ou o de w2 marcado';
  end if;
  set local role authenticated;
  v_n := manywolf.mark_notifications_read(v_w1, array[v_mine, v_ids[1]]);
  reset role;
  if v_n is distinct from 0 then raise exception 'FALHOU 2: repetir devolveu %', v_n; end if;
  insert into manywolf.notifications (workspace_id, kind, body) values (v_w1, v_tag || '_cem', 'cem') returning id into v_id;
  set local role authenticated;
  v_n := manywolf.mark_notifications_read(v_w1,
    array(select gen_random_uuid() from generate_series(1, 99)) || v_id);
  reset role;
  if v_n is distinct from 1 then raise exception 'FALHOU 2: 100 ids marcaram % (esperado 1)', v_n; end if;

  -- 3) quantidade e membro
  foreach v_name in array array['vazio', 'nulo', '101'] loop
    v_err := null;
    begin
      set local role authenticated;
      perform manywolf.mark_notifications_read(v_w1, case v_name
        when 'vazio' then '{}'::uuid[]
        when 'nulo' then null::uuid[]
        else array(select gen_random_uuid() from generate_series(1, 101)) end);
      raise exception 'FALHOU 3: % aceito', v_name;
    exception when sqlstate '22023' then
      get stacked diagnostics v_err = message_text;
    end;
    reset role;
    if v_err is distinct from 'Escolha de 1 a 100 avisos.' then
      raise exception 'FALHOU 3: %: texto %', v_name, v_err;
    end if;
  end loop;
  foreach v_name in array array['não membro', 'inexistente', 'nulo', 'P0002 antes de 22023', 'sem JWT'] loop
    v_err := null;
    if v_name = 'sem JWT' then
      perform set_config('request.jwt.claims', '{}', true);
    end if;
    begin
      set local role authenticated;
      perform manywolf.mark_notifications_read(case v_name
          when 'não membro' then v_w2 when 'inexistente' then gen_random_uuid() when 'nulo' then null::uuid
          when 'P0002 antes de 22023' then v_w2 else v_w1 end,
        case when v_name = 'P0002 antes de 22023' then '{}'::uuid[] else array[v_ws2] end);
      raise exception 'FALHOU 3: % aceito', v_name;
    exception when sqlstate 'P0002' then
      get stacked diagnostics v_err = message_text;
    end;
    reset role;
    perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
    if v_err is distinct from 'Workspace não encontrado.' then
      raise exception 'FALHOU 3: %: texto %', v_name, v_err;
    end if;
  end loop;
  if (select n.read_at from manywolf.notifications n where n.id = v_ws2) is not null then
    raise exception 'FALHOU 3: o aviso de w2 foi marcado';
  end if;

  -- 4) mark_all só dos visíveis
  insert into manywolf.notifications (workspace_id, kind, body) values (v_w1, v_tag || '_a1', 'a1'), (v_w1, v_tag || '_a2', 'a2');
  insert into manywolf.notifications (workspace_id, user_id, kind, body) values (v_w1, v_user, v_tag || '_meu2', 'meu 2'),
    (v_w1, v_other, v_tag || '_outro2', 'do outro 2');
  select count(*) into v_expected from manywolf.notifications n
  where n.workspace_id = v_w1 and n.read_at is null and (n.user_id is null or n.user_id = v_user);
  set local role authenticated;
  v_n := manywolf.mark_all_notifications_read(v_w1);
  reset role;
  if v_n is distinct from v_expected or v_expected <> 3 then
    raise exception 'FALHOU 4: mark_all marcou % (esperado %, e 3)', v_n, v_expected;
  end if;
  if exists (select 1 from manywolf.notifications n
             where n.workspace_id = v_w1 and n.read_at is null and (n.user_id is null or n.user_id = v_user))
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1 and n.user_id = v_other
         and n.read_at is null) <> 2
     or (select n.read_at from manywolf.notifications n where n.id = v_ws2) is not null then
    raise exception 'FALHOU 4: sobrou visível não lido, ou marcou pessoal do outro usuário ou aviso de w2';
  end if;
  set local role authenticated;
  v_n := manywolf.mark_all_notifications_read(v_w1);
  reset role;
  if v_n is distinct from 0 then raise exception 'FALHOU 4: repetir mark_all devolveu %', v_n; end if;
  v_err := null;
  begin
    set local role authenticated;
    perform manywolf.mark_all_notifications_read(v_w2);
    raise exception 'FALHOU 4: mark_all de não membro aceito';
  exception when sqlstate 'P0002' then
    get stacked diagnostics v_err = message_text;
  end;
  reset role;
  if v_err is distinct from 'Workspace não encontrado.' or
     (select n.read_at from manywolf.notifications n where n.id = v_ws2) is not null then
    raise exception 'FALHOU 4: mark_all de não membro: % (o de w2 tem de ficar não lido)', v_err;
  end if;

  -- 5) notify_workspace: o mesmo kind volta só depois de lido
  if manywolf.notify_workspace(v_w1, v_tag || '_k', 'aviso k') is distinct from true then
    raise exception 'FALHOU 5: 1º notify_workspace não criou';
  end if;
  if manywolf.notify_workspace(v_w1, v_tag || '_k', 'aviso k') is distinct from false then
    raise exception 'FALHOU 5: 2º notify_workspace criou com um não lido do mesmo kind';
  end if;
  set local role authenticated;
  v_n := manywolf.mark_all_notifications_read(v_w1);
  reset role;
  if v_n is distinct from 1 or manywolf.notify_workspace(v_w1, v_tag || '_k', 'aviso k') is distinct from true then
    raise exception 'FALHOU 5: depois de marcar (%), o notify_workspace não criou o próximo', v_n;
  end if;

  -- 6) UPDATE direto recusado; anon não executa a RPC
  foreach v_role in array array['authenticated', 'anon'] loop
    v_code := null;
    begin
      execute format('set local role %I', v_role);
      update manywolf.notifications n set read_at = now() where n.id = v_others;
      raise exception 'FALHOU 6: UPDATE direto de % aceito', v_role;
    exception when insufficient_privilege then
      get stacked diagnostics v_code = returned_sqlstate;
    end;
    reset role;
    if v_code is distinct from '42501' then raise exception 'FALHOU 6: UPDATE direto de %: %', v_role, v_code; end if;
  end loop;
  v_code := null;
  begin
    set local role anon;
    perform manywolf.mark_all_notifications_read(v_w1);
    raise exception 'FALHOU 6: anon executou a RPC';
  exception when insufficient_privilege then
    get stacked diagnostics v_code = returned_sqlstate;
  end;
  reset role;
  if v_code is distinct from '42501' or
     (select n.read_at from manywolf.notifications n where n.id = v_others) is not null then
    raise exception 'FALHOU 6: anon (%) ou o UPDATE direto gravou', v_code;
  end if;

  -- 7) catálogo
  if not exists (select 1 from pg_catalog.pg_publication_tables t
                 where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf' and t.tablename = 'notifications')
     or (select c.relreplident from pg_catalog.pg_class c where c.oid = 'manywolf.notifications'::regclass) <> 'd' then
    raise exception 'FALHOU 7: notifications fora da publicação supabase_realtime ou sem REPLICA IDENTITY DEFAULT';
  end if;
  if has_any_column_privilege('authenticated', 'manywolf.notifications', 'UPDATE')
     or has_any_column_privilege('anon', 'manywolf.notifications', 'UPDATE') then
    raise exception 'FALHOU 7: authenticated ou anon com UPDATE em notifications';
  end if;
  foreach v_name in array array['manywolf.mark_notifications_read(uuid, uuid[])',
      'manywolf.mark_all_notifications_read(uuid)'] loop
    if not has_function_privilege('authenticated', v_name, 'execute')
       or has_function_privilege('anon', v_name, 'execute')
       or has_function_privilege('service_role', v_name, 'execute') then
      raise exception 'FALHOU 7: permissão de %', v_name;
    end if;
  end loop;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('mark_notifications_read', 'mark_all_notifications_read')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
           and p.prorettype = 'pg_catalog.int4'::pg_catalog.regtype
           and ((p.proname = 'mark_notifications_read'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_ids uuid[]')
             or (p.proname = 'mark_all_notifications_read'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid'))) <> 2 then
    raise exception 'FALHOU 7: versões, assinatura, retorno ou atributos das RPCs do sino';
  end if;

  raise exception 'OK: B3.26: admin, editor, agent e viewer marcam (1 cada); só o pessoal dele passa a lido, o pessoal de outro usuário e o de w2 ficam intactos; repetir 0; 100 ids aceitos; vazio, nulo e 101 → 22023 "Escolha de 1 a 100 avisos."; não membro, inexistente, nulo e sem JWT → P0002, antes de 22023; mark_all só dos visíveis (3), repetir 0, não membro P0002; notify_workspace cria o mesmo kind só depois de lido; UPDATE direto recusado (42501) para authenticated e anon, anon não executa a RPC; notifications na supabase_realtime com REPLICA IDENTITY DEFAULT; só authenticated executa; uma versão de cada';
end
$$;
