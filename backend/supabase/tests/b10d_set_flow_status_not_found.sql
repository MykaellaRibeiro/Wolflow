-- set_flow_status: P0002 x 42501 (B10d, 20261223120000). Antes dela: PENDENTE. Depois: fluxo que não existe, fluxo
-- apagado e fluxo de workspace de que o usuário não é membro dão P0002 "Fluxo não encontrado."; membro sem papel admin ou
-- editor (viewer, agent) dá 42501; editor muda o status. Mesma assinatura, 1 versão, SECURITY DEFINER com search_path
-- vazio, só authenticated executa (anon não). As chamadas rodam como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_f1 uuid; v_f2 uuid; v_fdel uuid;
  v_e jsonb := '{}'::jsonb;
  v_row record;
  v_r text;
  v_n int;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'set_flow_status' and p.prosrc like '%Fluxo não encontrado.%'
  ) then
    raise exception 'PENDENTE: P0002 do set_flow_status ainda não aplicado (antes da 20261223120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem, como postgres: w1 (o usuário é editor) com f1 e um fluxo apagado; w2 sem o usuário, com f2
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.flows (workspace_id, name) values (v_w1, v_tag || '_f1') returning id into v_f1;
  insert into manywolf.flows (workspace_id, name) values (v_w2, v_tag || '_f2') returning id into v_f2;
  insert into manywolf.flows (workspace_id, name) values (v_w1, v_tag || '_fdel') returning id into v_fdel;
  delete from manywolf.flows f where f.id = v_fdel;

  -- 1) inexistente, apagado e de outro workspace: P0002; viewer e agent no workspace: 42501
  for v_row in select * from (values
    ('inexistente', gen_random_uuid(), 'editor'),
    ('apagado', v_fdel, 'editor'),
    ('outro_ws', v_f2, 'editor'),
    ('viewer', v_f1, 'viewer'),
    ('agent', v_f1, 'agent')
  ) as r(caso, fluxo, papel) loop
    update manywolf.memberships set role = v_row.papel where workspace_id = v_w1 and user_id = v_user;
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
      set local role authenticated;
      perform manywolf.set_flow_status(v_row.fluxo, 'paused');
      reset role;
      v_e := v_e || jsonb_build_object(v_row.caso, 'ACEITO');
    exception when others then
      reset role;
      v_e := v_e || jsonb_build_object(v_row.caso, sqlstate || ' ' || sqlerrm);
    end;
  end loop;
  if v_e is distinct from jsonb_build_object(
      'inexistente', 'P0002 Fluxo não encontrado.',
      'apagado', 'P0002 Fluxo não encontrado.',
      'outro_ws', 'P0002 Fluxo não encontrado.',
      'viewer', '42501 Sem permissão para este fluxo.',
      'agent', '42501 Sem permissão para este fluxo.') then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) editor muda o status
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.set_flow_status(v_f1, 'paused');
  reset role;
  if v_r is distinct from 'paused' or (select f.status from manywolf.flows f where f.id = v_f1) is distinct from 'paused' then
    raise exception 'FALHOU 2: editor não mudou o status (%)', v_r;
  end if;

  -- 3) 1 versão, SECURITY DEFINER com search_path vazio, authenticated executa e anon não
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'set_flow_status' and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'set_flow_status') <> 1
     or not has_function_privilege('authenticated', 'manywolf.set_flow_status(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.set_flow_status(uuid, text)', 'execute') then
    raise exception 'FALHOU 3: versões ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B10d: fluxo inexistente, apagado e de outro workspace dão P0002 "Fluxo não encontrado."; viewer e agent dão 42501; editor muda o status; 1 versão, SECURITY DEFINER, search_path vazio, authenticated sim e anon não passaram (rollback proposital)';
end
$$;
