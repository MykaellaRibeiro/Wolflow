-- 1 run por comentário ou DM no workspace, qualquer gatilho (B10b, 20261213120000). Antes dela: PENDENTE. Depois: 2
-- gatilhos de fluxos diferentes no mesmo comentário, o 2º devolve o run do 1º (created false, reason null) e fica 1
-- run; o 1º termina e o 2º gatilho no retry devolve o mesmo run; chamar de novo não duplica; DM também 1 run por
-- source_ref; gravar direto um 2º run no mesmo source_ref dá 23505; índice único criado; 1 versão da start_flow_run,
-- SECURITY DEFINER com search_path vazio. Tudo como postgres (dono); o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_acc uuid;
  v_c1 uuid;
  v_c2 uuid;
  v_ta uuid; v_tb uuid; v_tc uuid; v_td uuid;
  v_ra uuid; v_rc uuid;
  v_r jsonb;
  v_n int;
  v_e text;
begin
  if to_regclass('manywolf.flow_runs_workspace_source_key') is null then
    raise exception 'PENDENTE: 1 run por source_ref ainda não aplicado (antes da 20261213120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_ig') returning id into v_acc;
  v_c1 := manywolf.upsert_ig_contact(v_w, v_tag || '_c1', 'c1');
  v_c2 := manywolf.upsert_ig_contact(v_w, v_tag || '_c2', 'c2');

  -- fluxo publicado direto nas tabelas, ativo: devolve o gatilho da versão
  create function pg_temp.mw_flow(p_w uuid, p_acc uuid, p_kind text) returns uuid
  language plpgsql as $f$
  declare v_f uuid; v_v uuid; v_t uuid;
  begin
    insert into manywolf.flows (workspace_id, name, status) values (p_w, 'fluxo teste', 'active') returning id into v_f;
    insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
    values (p_w, v_f, 1, jsonb_build_object('schema_version', 1,
      'nodes', jsonb_build_array(
        jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', p_kind)),
        jsonb_build_object('id', 'r1', 'type', 'public_reply', 'data', jsonb_build_object('variants',
          jsonb_build_array('oi')))),
      'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'r1'))))
    returning id into v_v;
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
    values (p_w, v_f, v_v, p_kind, p_acc, true) returning id into v_t;
    update manywolf.flows set active_version_id = v_v where id = v_f;
    return v_t;
  end $f$;
  v_ta := pg_temp.mw_flow(v_w, v_acc, 'ig_comment');
  v_tb := pg_temp.mw_flow(v_w, v_acc, 'ig_comment');
  v_tc := pg_temp.mw_flow(v_w, v_acc, 'ig_dm_keyword');
  v_td := pg_temp.mw_flow(v_w, v_acc, 'ig_dm_keyword');

  -- 1) 2 gatilhos de fluxos diferentes no mesmo comentário: o 2º devolve o run do 1º
  v_r := manywolf.start_flow_run(v_ta, v_c1, v_tag || '_comentario');
  v_ra := (v_r->>'run_id')::uuid;
  if v_ra is null or v_r->>'created' is distinct from 'true' then raise exception 'FALHOU 1: %', v_r; end if;
  v_r := manywolf.start_flow_run(v_tb, v_c1, v_tag || '_comentario');
  if (v_r->>'run_id')::uuid is distinct from v_ra or v_r->>'created' is distinct from 'false'
     or v_r->'reason' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 1: o 2º gatilho devolveu %', v_r;
  end if;

  -- 2) o 1º termina e o 2º gatilho passa a casar no retry: o mesmo run (1 run = 1 resposta pública por nó)
  update manywolf.flow_runs set status = 'completed', finished_at = now() where id = v_ra;
  v_r := manywolf.start_flow_run(v_tb, v_c1, v_tag || '_comentario');
  if (v_r->>'run_id')::uuid is distinct from v_ra or v_r->>'created' is distinct from 'false'
     or v_r->'reason' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 2: o retry com o 2º gatilho devolveu %', v_r;
  end if;

  -- 3) chamar de novo, pelos 2 gatilhos, não duplica
  perform manywolf.start_flow_run(v_ta, v_c1, v_tag || '_comentario');
  perform manywolf.start_flow_run(v_tb, v_c1, v_tag || '_comentario');
  select count(*) into v_n from manywolf.flow_runs r where r.workspace_id = v_w and r.source_ref = v_tag || '_comentario';
  if v_n <> 1 then raise exception 'FALHOU 3: % runs no mesmo comentário', v_n; end if;

  -- 4) DM: também 1 run por source_ref
  v_r := manywolf.start_flow_run(v_tc, v_c2, v_tag || '_mid');
  v_rc := (v_r->>'run_id')::uuid;
  if v_rc is null or v_r->>'created' is distinct from 'true' then raise exception 'FALHOU 4: %', v_r; end if;
  update manywolf.flow_runs set status = 'completed', finished_at = now() where id = v_rc;
  v_r := manywolf.start_flow_run(v_td, v_c2, v_tag || '_mid');
  select count(*) into v_n from manywolf.flow_runs r where r.workspace_id = v_w and r.source_ref = v_tag || '_mid';
  if (v_r->>'run_id')::uuid is distinct from v_rc or v_n <> 1 then
    raise exception 'FALHOU 4: DM com 2 gatilhos devolveu % (% runs)', v_r, v_n;
  end if;

  -- 5) o banco garante: um 2º run gravado direto no mesmo source_ref dá 23505
  begin
    insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
      current_node_id)
    select t.workspace_id, t.flow_version_id, t.id, v_c1, v_tag || '_comentario', 'running', 'gatilho'
    from manywolf.flow_triggers t where t.id = v_tb;
    v_e := 'ACEITO';
  exception when unique_violation then
    v_e := sqlstate;
  end;
  if v_e is distinct from '23505' then raise exception 'FALHOU 5: 2º run direto no mesmo source_ref: %', v_e; end if;

  -- 6) índice único em (workspace_id, source_ref); 1 versão da start_flow_run, SECURITY DEFINER, search_path vazio
  select count(*) into v_n
  from pg_catalog.pg_index i
  join pg_catalog.pg_class c on c.oid = i.indexrelid
  join pg_catalog.pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'manywolf' and c.relname = 'flow_runs_workspace_source_key' and i.indisunique
    and pg_catalog.pg_get_indexdef(i.indexrelid) like '%(workspace_id, source_ref)%';
  if v_n <> 1 then raise exception 'FALHOU 6: índice único (%)', v_n; end if;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'start_flow_run' and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'start_flow_run') <> 1 then
    raise exception 'FALHOU 6: versões da start_flow_run (%)', v_n;
  end if;

  raise exception 'OK: B10b: 2 gatilhos no mesmo comentário devolvem o mesmo run; o retry com o 2º gatilho depois do 1º terminar também; chamar de novo não duplica; DM 1 run por source_ref; 2º run direto dá 23505; índice único, 1 versão, SECURITY DEFINER e search_path vazio passaram (rollback proposital)';
end
$$;
