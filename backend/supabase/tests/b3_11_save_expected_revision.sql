-- Revisão esperada no save do rascunho (B3.11, 20261119120000). Antes dela: PENDENTE. Depois, pelo editor (authenticated,
-- como a mw-flow-save chama): sem a revisão grava como antes; com a revisão atual grava e soma 1; com uma revisão velha
-- ou maior que a atual recusa com PT409 (B3.11b, 20261121120000; antes era 40001) e não grava (lido depois, em outro comando); arquivado e não membro como antes;
-- uma versão só, assinatura, atributos e grants. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_f1 uuid;
  v_ga jsonb := '{"schema_version": 1, "nodes": [], "edges": [], "marca": "a"}'::jsonb;
  v_gb jsonb := '{"schema_version": 1, "nodes": [], "edges": [], "marca": "b"}'::jsonb;
  v_gc jsonb := '{"schema_version": 1, "nodes": [], "edges": [], "marca": "c"}'::jsonb;
  v_rev bigint;
  v_graph jsonb;
  v_err text;
  v_n int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'save_flow_draft'
                   and pg_catalog.pg_get_function_identity_arguments(p.oid) like '%p_expected_revision bigint') then
    raise exception 'PENDENTE: revisão esperada no save do rascunho ainda não aplicada (antes da 20261119120000)';
  end if;

  -- usuário já existente (não cria em auth.users); vira editor em w1
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_f1 := manywolf.create_flow(v_w1, 'Fluxo revisão esperada');

  -- 1. sem a revisão (2 argumentos, como os chamadores antigos): grava e soma 1
  select s.draft_revision into v_rev from manywolf.save_flow_draft(v_f1, v_ga) s;
  if v_rev is distinct from 1 then raise exception 'FALHOU 1: sem a revisão devolveu %', v_rev; end if;

  -- 2. com a revisão atual: grava e soma 1
  select s.draft_revision into v_rev from manywolf.save_flow_draft(v_f1, v_gb, 1) s;
  if v_rev is distinct from 2 then raise exception 'FALHOU 2: com a revisão certa devolveu %', v_rev; end if;

  -- 3. com a revisão velha (a outra aba ainda na 1) e com uma maior que a atual: PT409, nada gravado
  foreach v_n in array array[1, 0, 99] loop
    v_err := null;
    begin
      perform manywolf.save_flow_draft(v_f1, v_gc, v_n);
    exception when sqlstate 'PT409' then
      v_err := sqlerrm;
    end;
    if v_err is distinct from 'O rascunho foi alterado em outra aba ou por outra pessoa.' then
      raise exception 'FALHOU 3: revisão % deu %', v_n, coalesce(v_err, 'sucesso');
    end if;
  end loop;
  select f.draft_revision, f.draft_graph into v_rev, v_graph from manywolf.flows f where f.id = v_f1;
  if v_rev is distinct from 2 or v_graph is distinct from v_gb then
    raise exception 'FALHOU 3: a recusa mudou o rascunho (revisão %, marca %)', v_rev, v_graph->>'marca';
  end if;

  -- 4. com a revisão atual de novo: grava; e sem a revisão continua gravando como antes
  select s.draft_revision into v_rev from manywolf.save_flow_draft(v_f1, v_gc, 2) s;
  if v_rev is distinct from 3 then raise exception 'FALHOU 4: com a revisão 2 devolveu %', v_rev; end if;
  select s.draft_revision into v_rev from manywolf.save_flow_draft(v_f1, v_ga, null) s;
  if v_rev is distinct from 4 then raise exception 'FALHOU 4: com revisão nula devolveu %', v_rev; end if;
  select f.draft_graph into v_graph from manywolf.flows f where f.id = v_f1;
  if v_graph is distinct from v_ga then raise exception 'FALHOU 4: rascunho final %', v_graph->>'marca'; end if;

  -- 5. não membro: 42501 antes da revisão (mesmo com a revisão certa)
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  v_err := null;
  begin
    perform manywolf.save_flow_draft(v_f1, v_gb, 4);
  exception when sqlstate '42501' then
    v_err := 'negado';
  end;
  if v_err is distinct from 'negado' then raise exception 'FALHOU 5: não membro salvou'; end if;

  -- 6. arquivado: 22023 antes da revisão (mesmo com a revisão certa)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  perform manywolf.set_flow_status(v_f1, 'archived');
  v_err := null;
  begin
    perform manywolf.save_flow_draft(v_f1, v_gb, 4);
  exception when sqlstate '22023' then
    v_err := sqlerrm;
  end;
  if v_err is distinct from 'Fluxo arquivado não pode ser editado.' then
    raise exception 'FALHOU 6: arquivado deu %', coalesce(v_err, 'sucesso');
  end if;
  reset role;

  -- 7. uma versão só, assinatura, retorno, atributos e grants iguais aos de antes (authenticated; anon sem)
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'save_flow_draft';
  if v_n <> 1 or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'save_flow_draft'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_flow_id uuid, p_graph jsonb, p_expected_revision bigint'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(updated_at timestamp with time zone, draft_revision bigint)'
         and p.prosecdef and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 7: versões ou atributos (% versões)', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.save_flow_draft(uuid, jsonb, bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.save_flow_draft(uuid, jsonb, bigint)', 'execute') then
    raise exception 'FALHOU 7: grants';
  end if;

  raise exception 'OK: sem a revisão grava como antes, com a revisão atual grava e soma 1, com revisão velha ou maior recusa com PT409 sem gravar, não membro e arquivado como antes, versões, atributos e grants passaram (rollback proposital)';
end
$$;
