-- set_flow_status com fluxo apagado e texto da falha da IA (B10d2, 20261226120000). Antes dela: PENDENTE. Depois:
-- fluxo apagado pela delete_flow (soft delete, deleted_at) dá P0002 "Fluxo não encontrado." para qualquer status e
-- qualquer papel; arquivado sem apagar segue 22023; editor muda o status de fluxo vivo; o papel é conferido antes do
-- "for update"; a fail_orphan_ai_flow_drafts grava o texto do 03-FLUXO. As duas com 1 versão, SECURITY DEFINER e
-- search_path vazio; set_flow_status só authenticated (anon não); fail_orphan_ai_flow_drafts só service_role. As
-- chamadas do usuário rodam como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_text text := 'Não foi possível gerar. Tente de novo ou monte manualmente.';
  v_user uuid;
  v_w uuid;
  v_f uuid; v_farq uuid; v_fdel uuid; v_draft uuid;
  v_e jsonb := '{}'::jsonb;
  v_row record;
  v_r text;
  v_src text;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'set_flow_status' and p.prosrc like '%deleted_at%'
  ) then
    raise exception 'PENDENTE: fluxo apagado no set_flow_status ainda não aplicado (antes da 20261226120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem, como postgres: o usuário é editor do workspace, com um fluxo vivo, um arquivado e um a apagar
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'editor');
  insert into manywolf.flows (workspace_id, name) values (v_w, v_tag || '_f') returning id into v_f;
  insert into manywolf.flows (workspace_id, name) values (v_w, v_tag || '_farq') returning id into v_farq;
  insert into manywolf.flows (workspace_id, name) values (v_w, v_tag || '_fdel') returning id into v_fdel;

  -- apagar como no produto: o editor arquiva e chama a delete_flow (deleted_at)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.set_flow_status(v_farq, 'archived');
  perform manywolf.set_flow_status(v_fdel, 'archived');
  v_r := manywolf.delete_flow(v_fdel)::text;
  reset role;
  if v_r is distinct from 'true' or (select f.deleted_at from manywolf.flows f where f.id = v_fdel) is null then
    raise exception 'FALHOU 0: delete_flow não apagou o fluxo (%)', v_r;
  end if;

  -- 1) apagado: P0002 para todo status e todo papel; arquivado sem apagar: 22023
  for v_row in select * from (values
    ('apagado_active', v_fdel, 'active', 'editor'),
    ('apagado_paused', v_fdel, 'paused', 'editor'),
    ('apagado_archived', v_fdel, 'archived', 'editor'),
    ('apagado_invalido', v_fdel, 'xyz', 'editor'),
    ('apagado_admin', v_fdel, 'paused', 'admin'),
    ('apagado_viewer', v_fdel, 'paused', 'viewer'),
    ('arquivado', v_farq, 'paused', 'editor')
  ) as r(caso, fluxo, status, papel) loop
    update manywolf.memberships set role = v_row.papel where workspace_id = v_w and user_id = v_user;
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
      set local role authenticated;
      perform manywolf.set_flow_status(v_row.fluxo, v_row.status);
      reset role;
      v_e := v_e || jsonb_build_object(v_row.caso, 'ACEITO');
    exception when others then
      reset role;
      v_e := v_e || jsonb_build_object(v_row.caso, sqlstate || ' ' || sqlerrm);
    end;
  end loop;
  if v_e is distinct from jsonb_build_object(
      'apagado_active', 'P0002 Fluxo não encontrado.',
      'apagado_paused', 'P0002 Fluxo não encontrado.',
      'apagado_archived', 'P0002 Fluxo não encontrado.',
      'apagado_invalido', 'P0002 Fluxo não encontrado.',
      'apagado_admin', 'P0002 Fluxo não encontrado.',
      'apagado_viewer', 'P0002 Fluxo não encontrado.',
      'arquivado', '22023 Fluxo arquivado não pode mudar de status.') then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) editor muda o status do fluxo vivo
  update manywolf.memberships set role = 'editor' where workspace_id = v_w and user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.set_flow_status(v_f, 'paused');
  reset role;
  if v_r is distinct from 'paused' or (select f.status from manywolf.flows f where f.id = v_f) is distinct from 'paused' then
    raise exception 'FALHOU 2: editor não mudou o status (%)', v_r;
  end if;

  -- 3) o papel é conferido antes do "for update" (quem não é membro não trava a linha)
  select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'set_flow_status';
  if strpos(v_src, 'for update') = 0 or strpos(v_src, 'has_role') = 0
     or strpos(v_src, 'for update') < strpos(v_src, 'has_role') then
    raise exception 'FALHOU 3: o "for update" vem antes da checagem do papel';
  end if;

  -- 4) draft sem job: a fail_orphan_ai_flow_drafts grava o texto do 03-FLUXO
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'sem job', 'pending') returning id into v_draft;
  perform manywolf.fail_orphan_ai_flow_drafts();
  if (select d.status || ':' || d.error_message from manywolf.ai_flow_drafts d where d.id = v_draft)
     is distinct from 'failed:' || v_text then
    raise exception 'FALHOU 4: texto da falha do draft órfão';
  end if;

  -- 5) 1 versão de cada, SECURITY DEFINER com search_path vazio e os mesmos grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('set_flow_status', 'fail_orphan_ai_flow_drafts')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('set_flow_status', 'fail_orphan_ai_flow_drafts')
           and p.prosecdef and p.proconfig = array['search_path=""']) <> 2
     or not has_function_privilege('authenticated', 'manywolf.set_flow_status(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.set_flow_status(uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.fail_orphan_ai_flow_drafts()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.fail_orphan_ai_flow_drafts()', 'execute')
     or has_function_privilege('anon', 'manywolf.fail_orphan_ai_flow_drafts()', 'execute') then
    raise exception 'FALHOU 5: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B10d2: fluxo apagado pela delete_flow dá P0002 "Fluxo não encontrado." para todo status e papel; arquivado segue 22023; editor muda o status; papel antes do for update; draft órfão com o texto do 03-FLUXO; 1 versão, SECURITY DEFINER, search_path vazio e grants iguais passaram (rollback proposital)';
end
$$;
