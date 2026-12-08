-- Conflito de revisão com PT409 (B3.11b, 20261121120000). Antes dela: PENDENTE. Depois: o save com revisão velha (pelo
-- editor, authenticated, como a mw-flow-save chama) e o publish com revisão velha (service_role, como a mw-flow-publish
-- chama) recusam com PT409 e as mensagens de antes, nunca 40001 (que o PostgREST repete sozinho), e não gravam (lido
-- depois, em outro comando); nenhuma das duas tem 40001 nem 40P01 no corpo; uma versão de cada, assinaturas, atributos
-- e grants de antes. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_f1 uuid;
  v_ga jsonb := '{"schema_version": 1, "nodes": [], "edges": [], "marca": "a"}'::jsonb;
  v_gb jsonb := '{"schema_version": 1, "nodes": [], "edges": [], "marca": "b"}'::jsonb;
  v_rev bigint;
  v_graph jsonb;
  v_state text;
  v_err text;
  v_n int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname in ('save_flow_draft', 'publish_flow_version')
                   and position('PT409' in p.prosrc) > 0) then
    raise exception 'PENDENTE: conflito de revisão com PT409 ainda não aplicado (antes da 20261121120000)';
  end if;

  -- usuário já existente (não cria em auth.users); vira editor em w1; fluxo na revisão 1
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_f1 := manywolf.create_flow(v_w1, 'Fluxo PT409');
  select s.draft_revision into v_rev from manywolf.save_flow_draft(v_f1, v_ga) s;
  if v_rev is distinct from 1 then raise exception 'FALHOU 0: preparo devolveu revisão %', v_rev; end if;

  -- 1. save com a revisão velha (0) e com uma maior (5): PT409 e a mensagem de antes; qualquer outro código é FALHOU
  foreach v_n in array array[0, 5] loop
    v_state := null;
    begin
      perform manywolf.save_flow_draft(v_f1, v_gb, v_n);
    exception when others then
      v_state := sqlstate;
      v_err := sqlerrm;
    end;
    if v_state is distinct from 'PT409' or v_err is distinct from 'O rascunho foi alterado em outra aba ou por outra pessoa.' then
      raise exception 'FALHOU 1: save com revisão % deu %', v_n, coalesce(v_state, 'sucesso');
    end if;
  end loop;
  reset role;

  -- 2. publish com a revisão velha (0), pela service_role: PT409 e a mensagem de antes
  set local role service_role;
  v_state := null;
  begin
    perform manywolf.publish_flow_version(v_f1, v_user, v_gb, 0);
  exception when others then
    v_state := sqlstate;
    v_err := sqlerrm;
  end;
  if v_state is distinct from 'PT409' or v_err is distinct from 'o rascunho mudou' then
    raise exception 'FALHOU 2: publish com revisão velha deu %', coalesce(v_state, 'sucesso');
  end if;
  reset role;

  -- 3. nada gravado pelas recusas: revisão 1, rascunho a, nenhuma versão
  select f.draft_revision, f.draft_graph into v_rev, v_graph from manywolf.flows f where f.id = v_f1;
  if v_rev is distinct from 1 or v_graph is distinct from v_ga
     or exists (select 1 from manywolf.flow_versions fv where fv.flow_id = v_f1) then
    raise exception 'FALHOU 3: a recusa gravou (revisão %, marca %)', v_rev, v_graph->>'marca';
  end if;

  -- 4. nenhuma das duas com 40001 ou 40P01 no corpo; uma versão de cada; assinaturas e atributos de antes
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('save_flow_draft', 'publish_flow_version')
               and (position('40001' in p.prosrc) > 0 or position('40P01' in p.prosrc) > 0)) then
    raise exception 'FALHOU 4: 40001 ou 40P01 no corpo da save ou da publish';
  end if;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  join pg_catalog.pg_language l on l.oid = p.prolang
  where n.nspname = 'manywolf' and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
    and p.proconfig = array['search_path=""']
    and ((p.proname = 'save_flow_draft'
          and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_flow_id uuid, p_graph jsonb, p_expected_revision bigint'
          and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(updated_at timestamp with time zone, draft_revision bigint)')
      or (p.proname = 'publish_flow_version'
          and pg_catalog.pg_get_function_identity_arguments(p.oid)
            = 'p_flow_id uuid, p_user_id uuid, p_graph jsonb, p_expected_revision bigint'
          and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(version_id uuid, version integer)'));
  if v_n <> 2 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('save_flow_draft', 'publish_flow_version')) <> 2 then
    raise exception 'FALHOU 4: versões, assinaturas ou atributos (% conferem)', v_n;
  end if;

  -- 5. grants de antes: save só authenticated (anon sem); publish só service_role (authenticated e anon sem)
  if not has_function_privilege('authenticated', 'manywolf.save_flow_draft(uuid, jsonb, bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.save_flow_draft(uuid, jsonb, bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.publish_flow_version(uuid, uuid, jsonb, bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.publish_flow_version(uuid, uuid, jsonb, bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.publish_flow_version(uuid, uuid, jsonb, bigint)', 'execute') then
    raise exception 'FALHOU 5: grants';
  end if;

  raise exception 'OK: save e publish com revisão velha recusam com PT409 e as mensagens de antes sem gravar, sem 40001 nem 40P01 no corpo, versões, atributos e grants de antes (rollback proposital)';
end
$$;
