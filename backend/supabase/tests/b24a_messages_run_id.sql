-- Leitura de messages.run_id pelo front (B24a, 20270146120000). Antes dela: PENDENTE. Depois:
-- a) authenticated tem SELECT exatamente nas 12 colunas de antes (20260924182200:251 e 20260929200000:63) e em run_id;
-- b) membro do workspace A lê o run_id das mensagens de A;
-- c) membro do workspace B lê 0 mensagens de A (pela conversa, pelo workspace e pelo run_id);
-- d) a messages segue na publicação supabase_realtime como antes: 1 linha, sem lista de colunas, sem filtro de linha,
--    replica identity default.
-- Montagem como postgres; as leituras como authenticated guardam o resultado; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u1 uuid; v_u2 uuid;
  v_wa uuid; v_wb uuid; v_acc uuid; v_ct uuid; v_cv uuid; v_f uuid; v_v uuid; v_t uuid; v_run uuid;
  -- as 12 colunas de antes e run_id
  v_cols_expected text[] := array['attachments', 'body', 'conversation_id', 'created_at', 'direction', 'error_message',
    'id', 'media_type', 'sent_at', 'sent_by', 'status', 'workspace_id', 'run_id'];
  v_cols text[];
  v_cols_extra text[];
  v_cols_missing text[];
  v_a_n int; v_a_run int; v_a_null int;
  v_b_conv int; v_b_ws int; v_b_run int;
  v_n int;
  v_graph constant jsonb := jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi')),
      jsonb_build_object('id', 'm2', 'type', 'send_message', 'data', jsonb_build_object('text', 'o material'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1'),
      jsonb_build_object('id', 'e2', 'source', 'm1', 'target', 'm2')));
begin
  if not has_column_privilege('authenticated', 'manywolf.messages', 'run_id', 'SELECT') then
    raise exception 'PENDENTE: leitura de messages.run_id pelo front ainda não aplicada (antes da 20270146120000)';
  end if;

  -- a) SELECT de authenticated em messages: as colunas de antes e run_id, nenhuma outra
  select coalesce(array_agg(distinct cp.column_name::text), '{}') into v_cols
  from information_schema.column_privileges cp
  where cp.table_schema = 'manywolf' and cp.table_name = 'messages' and cp.grantee = 'authenticated'
    and cp.privilege_type = 'SELECT';
  v_cols_extra := array(select unnest(v_cols) except select unnest(v_cols_expected) order by 1);
  v_cols_missing := array(select unnest(v_cols_expected) except select unnest(v_cols) order by 1);
  if cardinality(v_cols_extra) > 0 or cardinality(v_cols_missing) > 0 then
    raise exception 'FALHOU a: SELECT de authenticated em messages: a mais %, faltando %', v_cols_extra, v_cols_missing;
  end if;

  -- montagem: u1 membro de A, u2 membro de B; em A, o fluxo de comentário, 1 run e 2 mensagens (uma do run, pending,
  -- e uma sem run)
  select u.id into v_u1 from auth.users u order by u.created_at, u.id limit 1;
  select u.id into v_u2 from auth.users u order by u.created_at, u.id offset 1 limit 1;
  if v_u2 is null then raise exception 'FALHOU: o teste precisa de 2 usuários em auth.users'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_wa') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_wb') returning id into v_wb;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wa, v_u1, 'viewer'), (v_wb, v_u2, 'viewer');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_wa, v_tag || '_ig', 'connected')
  returning id into v_acc;
  v_ct := manywolf.upsert_ig_contact(v_wa, v_tag || '_c', 'c');
  v_cv := manywolf.upsert_ig_conversation(v_wa, v_acc, v_ct);
  insert into manywolf.flows (workspace_id, name, status) values (v_wa, 'fluxo b24a', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_wa, v_f, 1, v_graph)
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_wa, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_run := (manywolf.start_flow_run(v_t, v_ct, v_tag || '_cm')->>'run_id')::uuid;
  update manywolf.flow_runs set status = 'waiting_input', current_node_id = 'm2' where id = v_run;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, run_id, node_id, sent_at)
  values (v_wa, v_cv, 'outbound', 'o material', 'pending', 'instagram', v_run, 'm2', null),
         (v_wa, v_cv, 'outbound', 'manual', 'sent', 'instagram', null, null, now());

  -- b) membro de A
  perform set_config('request.jwt.claims', json_build_object('sub', v_u1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    select count(*), count(*) filter (where m.run_id = v_run and m.status = 'pending'), count(*) filter (where m.run_id is null)
    into v_a_n, v_a_run, v_a_null
    from manywolf.messages m where m.conversation_id = v_cv;
  exception when insufficient_privilege then
    v_a_n := -1;
  end;
  -- c) membro de B
  perform set_config('request.jwt.claims', json_build_object('sub', v_u2, 'role', 'authenticated')::text, true);
  begin
    select count(*) into v_b_conv from manywolf.messages m where m.conversation_id = v_cv;
    select count(*) into v_b_ws from manywolf.messages m where m.workspace_id = v_wa;
    select count(*) into v_b_run from manywolf.messages m where m.run_id = v_run;
  exception when insufficient_privilege then
    v_b_conv := -1;
  end;
  reset role;

  if v_a_n = -1 then raise exception 'FALHOU b: membro de A sem leitura de run_id (42501)'; end if;
  if (v_a_n, v_a_run, v_a_null) is distinct from (2, 1, 1) then
    raise exception 'FALHOU b: membro de A leu % mensagens, % com o run, % sem run', v_a_n, v_a_run, v_a_null;
  end if;
  if v_b_conv = -1 then raise exception 'FALHOU c: membro de B sem leitura (42501)'; end if;
  if (v_b_conv, v_b_ws, v_b_run) is distinct from (0, 0, 0) then
    raise exception 'FALHOU c: membro de B leu mensagens de A (conversa %, workspace %, run %)', v_b_conv, v_b_ws,
      v_b_run;
  end if;

  -- d) publicação do Realtime como antes
  select count(*) into v_n from pg_catalog.pg_publication_tables t
  where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf' and t.tablename = 'messages';
  if v_n <> 1 then raise exception 'FALHOU d: messages % vezes na supabase_realtime', v_n; end if;
  select count(*) into v_n from pg_catalog.pg_publication_rel r join pg_catalog.pg_publication p on p.oid = r.prpubid
  where p.pubname = 'supabase_realtime' and r.prrelid = 'manywolf.messages'::regclass and r.prattrs is null
    and r.prqual is null;
  if v_n <> 1 then raise exception 'FALHOU d: messages com lista de colunas ou filtro de linha na supabase_realtime'; end if;
  if (select c.relreplident from pg_catalog.pg_class c where c.oid = 'manywolf.messages'::regclass) <> 'd' then
    raise exception 'FALHOU d: replica identity da messages diferente de default';
  end if;

  raise exception 'OK: B24a: SELECT de authenticated nas 12 colunas de antes e em run_id, membro de A lê o run_id das mensagens de A, membro de B lê 0 de A, publicação do Realtime igual (rollback proposital)';
end
$$;
