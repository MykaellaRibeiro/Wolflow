-- Rascunho de fluxo por IA (B6, 20261209120000). Antes dela: PENDENTE. Depois: o pedido (admin e editor) grava o draft
-- pending e o job ai_flow_draft juntos; agent e viewer 42501; workspace de que não é membro P0002; roteiro acima de
-- 8.000, vazio, post sem media_id e tipo desconhecido 22023; post de outro workspace P0002. Membro lê só os drafts do
-- seu workspace. A claim do mesmo draft 2 vezes: só 1 pega. A create_ai_draft_flow (só service_role) recusa claim_token
-- errado, cria o fluxo em rascunho (draft, sem versão, created_by do draft) e liga o flow_id; repetir não cria 2
-- fluxos. aceitar e descartar só nas transições permitidas, admin e editor. Privilégios, uma versão de cada, SECURITY
-- DEFINER com search_path vazio, e o cron mw-flow-ai a cada 10 s com o segredo do Vault. As RPCs do front rodam como
-- authenticated; as de serviço, como postgres (dono). Cada chamada guarda o resultado numa variável; a leitura vem no
-- comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a1 uuid; v_a2 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid; v_dx uuid;
  v_job record;
  v_f1 uuid; v_f2 uuid;
  v_ok boolean;
  v_n int;
  v_e jsonb := '{}'::jsonb;
  v_row record;
  v_graph jsonb := '{"schema_version": 1, "nodes": [], "edges": []}'::jsonb;
begin
  if to_regclass('manywolf.ai_flow_drafts') is null then
    raise exception 'PENDENTE: rascunho por IA ainda não aplicado (antes da 20261209120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- 0) montagem, como postgres: w1 (o usuário é editor) com conta e post; w2 sem o usuário, com conta, post e um draft
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, username) values (v_w1, v_tag || '_u1', v_tag)
  returning id into v_a1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, username) values (v_w2, v_tag || '_u2', v_tag)
  returning id into v_a2;
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, media_type, caption)
  values (v_w1, v_a1, v_tag || '_m1', 'IMAGE', 'Legenda de teste');
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, media_type, caption)
  values (v_w2, v_a2, v_tag || '_m2', 'IMAGE', 'Outra legenda');
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text) values (v_w2, 'roteiro', 'roteiro de w2')
  returning id into v_dx;

  -- 1) pedidos válidos: editor (roteiro e post) e admin (roteiro)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_d1 := manywolf.request_ai_flow_draft(v_w1, 'roteiro', null, '  Comenta GUIA que eu te mando o material  ');
  v_d2 := manywolf.request_ai_flow_draft(v_w1, 'post', v_tag || '_m1', null);
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_d3 := manywolf.request_ai_flow_draft(v_w1, 'roteiro', null, repeat('a', 8000));
  reset role;
  select count(*) into v_n from manywolf.ai_flow_drafts d
  where d.id in (v_d1, v_d2, v_d3) and d.workspace_id = v_w1 and d.status = 'pending' and d.created_by = v_user;
  select count(*) filter (where j.kind = 'ai_flow_draft' and j.status = 'pending' and j.workspace_id = v_w1
                          and j.payload = jsonb_build_object('draft_id', d.id) and j.attempts = 0) as jobs,
         count(*) filter (where d.source_type = 'post' and d.media_id = v_tag || '_m1' and d.source_text is null) as post,
         count(*) filter (where d.source_type = 'roteiro' and d.source_text = 'Comenta GUIA que eu te mando o material')
           as aparado
    into v_row
  from manywolf.ai_flow_drafts d join manywolf.jobs j on j.dedupe_key = 'ai_flow_draft:' || d.id
  where d.id in (v_d1, v_d2, v_d3);
  if v_n <> 3 or v_row.jobs <> 3 or v_row.post <> 1 or v_row.aparado <> 1 then
    raise exception 'FALHOU 1: drafts e jobs juntos (% drafts, %)', v_n, row_to_json(v_row);
  end if;

  -- 2) recusas: agent e viewer 42501; outro workspace P0002; origem inválida 22023; post de outro workspace P0002
  for v_row in select * from (values ('agent'), ('viewer')) as r(role) loop
    update manywolf.memberships set role = v_row.role where workspace_id = v_w1 and user_id = v_user;
    begin
      set local role authenticated;
      perform manywolf.request_ai_flow_draft(v_w1, 'roteiro', null, 'texto');
      reset role;
      v_e := v_e || jsonb_build_object(v_row.role, 'ACEITO');
    exception when others then
      v_e := v_e || jsonb_build_object(v_row.role, sqlstate);
    end;
  end loop;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  begin
    set local role authenticated;
    perform manywolf.request_ai_flow_draft(v_w2, 'roteiro', null, 'texto');
    reset role;
    v_e := v_e || '{"outro": "ACEITO"}';
  exception when others then
    v_e := v_e || jsonb_build_object('outro', sqlstate);
  end;
  for v_row in select * from (values
    ('acima', 'roteiro', null::text, repeat('a', 8001)),
    ('vazio', 'roteiro', null, '   '),
    ('sem_media', 'post', null, null),
    ('tipo', 'video', null, 'texto'),
    ('post_e_texto', 'post', v_tag || '_m1', 'texto'),
    ('post_outro', 'post', v_tag || '_m2', null)
  ) as r(caso, tipo, media, texto) loop
    begin
      set local role authenticated;
      perform manywolf.request_ai_flow_draft(v_w1, v_row.tipo, v_row.media, v_row.texto);
      reset role;
      v_e := v_e || jsonb_build_object(v_row.caso, 'ACEITO');
    exception when others then
      v_e := v_e || jsonb_build_object(v_row.caso, sqlstate);
    end;
  end loop;
  if v_e is distinct from '{"agent": "42501", "viewer": "42501", "outro": "P0002", "acima": "22023", "vazio": "22023",
      "sem_media": "22023", "tipo": "22023", "post_e_texto": "22023", "post_outro": "P0002"}'::jsonb then
    raise exception 'FALHOU 2: recusas %', v_e;
  end if;
  select count(*) into v_n from manywolf.ai_flow_drafts d where d.workspace_id = v_w1;
  if v_n <> 3 then raise exception 'FALHOU 2: recusa gravou draft (% em w1)', v_n; end if;

  -- 3) RLS: o membro lê os 3 de w1 e nenhum de w2
  set local role authenticated;
  select count(*) filter (where d.workspace_id = v_w1) as w1, count(*) filter (where d.workspace_id = v_w2) as w2
    into v_row
  from manywolf.ai_flow_drafts d where d.workspace_id in (v_w1, v_w2);
  reset role;
  if v_row.w1 <> 3 or v_row.w2 <> 0 or (select count(*) from manywolf.ai_flow_drafts d where d.id = v_dx) <> 1 then
    raise exception 'FALHOU 3: RLS %', row_to_json(v_row);
  end if;

  -- 4) claim do mesmo draft 2 vezes: só a 1ª pega; o draft de outro job não é pego
  select * into v_job from manywolf.claim_ai_flow_draft(v_d1);
  select count(*) into v_n from manywolf.claim_ai_flow_draft(v_d1);
  if v_job.id is null or v_job.status <> 'running' or v_job.attempts <> 1 or v_job.claim_token is null or v_n <> 0
     or v_job.dedupe_key <> 'ai_flow_draft:' || v_d1 then
    raise exception 'FALHOU 4: claim % (2ª: %)', row_to_json(v_job), v_n;
  end if;
  select count(*) into v_n from manywolf.jobs j where j.dedupe_key = 'ai_flow_draft:' || v_d2 and j.status = 'pending';
  if v_n <> 1 then raise exception 'FALHOU 4: claim mexeu no job de outro draft'; end if;

  -- 5) create_ai_draft_flow: claim_token errado 42501; o draft precisa estar em geração; cria o rascunho e liga o
  -- fluxo; repetir devolve o mesmo fluxo
  begin
    perform manywolf.create_ai_draft_flow(v_d1, v_job.id, gen_random_uuid(), 'Rascunho IA: teste', v_graph, 10, 20);
    v_e := '{"token": "ACEITO"}';
  exception when others then
    v_e := jsonb_build_object('token', sqlstate);
  end;
  begin
    perform manywolf.create_ai_draft_flow(v_d1, v_job.id, v_job.claim_token, 'Rascunho IA: teste', v_graph, 10, 20);
    v_e := v_e || '{"pending": "ACEITO"}';
  exception when others then
    v_e := v_e || jsonb_build_object('pending', sqlstate);
  end;
  update manywolf.ai_flow_drafts set status = 'running' where id = v_d1;
  v_f1 := manywolf.create_ai_draft_flow(v_d1, v_job.id, v_job.claim_token, '  Rascunho IA: teste  ', v_graph, 10, 20);
  v_f2 := manywolf.create_ai_draft_flow(v_d1, v_job.id, v_job.claim_token, 'Outro nome', v_graph, 99, 99);
  select f.workspace_id = v_w1 as ws, f.status, f.name, f.created_by = v_user as dono, f.active_version_id,
         f.draft_graph = v_graph as grafo,
         (select count(*) from manywolf.flow_versions fv where fv.flow_id = f.id) as versoes,
         (select count(*) from manywolf.flows x where x.workspace_id = v_w1) as fluxos,
         d.status as draft, d.flow_id = f.id as ligado, d.tokens_in, d.tokens_out, d.finished_at is not null as fim
    into v_row
  from manywolf.flows f join manywolf.ai_flow_drafts d on d.id = v_d1
  where f.id = v_f1;
  if v_e is distinct from '{"token": "42501", "pending": "22023"}'::jsonb or v_f2 is distinct from v_f1
     or not v_row.ws or v_row.status <> 'draft' or v_row.name <> 'Rascunho IA: teste' or not v_row.dono
     or v_row.active_version_id is not null or not v_row.grafo or v_row.versoes <> 0 or v_row.fluxos <> 1
     or v_row.draft <> 'done' or not v_row.ligado or v_row.tokens_in <> 10 or v_row.tokens_out <> 20 or not v_row.fim then
    raise exception 'FALHOU 5: % %', v_e, row_to_json(v_row);
  end if;

  -- 6) aceitar e descartar: accepted do done (true, depois false); discarded do accepted 22023; accepted do pending
  -- 22023; discarded do pending true; viewer 42501; draft de outro workspace P0002; estado inválido 22023
  v_e := '{}'::jsonb;
  set local role authenticated;
  v_ok := manywolf.set_ai_flow_draft_status(v_d1, 'accepted');
  v_e := v_e || jsonb_build_object('aceito', v_ok);
  v_ok := manywolf.set_ai_flow_draft_status(v_d1, 'accepted');
  v_e := v_e || jsonb_build_object('de_novo', v_ok);
  v_ok := manywolf.set_ai_flow_draft_status(v_d2, 'discarded');
  v_e := v_e || jsonb_build_object('descartado', v_ok);
  reset role;
  for v_row in select * from (values
    ('aceito_para_descartado', v_d1, 'discarded', 'editor'),
    ('pendente_para_aceito', v_d3, 'accepted', 'editor'),
    ('estado', v_d3, 'done', 'editor'),
    ('outro_ws', v_dx, 'discarded', 'editor'),
    ('viewer', v_d3, 'discarded', 'viewer')
  ) as r(caso, draft, estado, papel) loop
    update manywolf.memberships set role = v_row.papel where workspace_id = v_w1 and user_id = v_user;
    begin
      set local role authenticated;
      perform manywolf.set_ai_flow_draft_status(v_row.draft, v_row.estado);
      reset role;
      v_e := v_e || jsonb_build_object(v_row.caso, 'ACEITO');
    exception when others then
      v_e := v_e || jsonb_build_object(v_row.caso, sqlstate);
    end;
  end loop;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  select count(*) filter (where d.id = v_d1 and d.status = 'accepted') + count(*) filter (where d.id = v_d2
           and d.status = 'discarded') + count(*) filter (where d.id = v_d3 and d.status = 'pending')
    into v_n
  from manywolf.ai_flow_drafts d where d.id in (v_d1, v_d2, v_d3);
  if v_e is distinct from '{"aceito": true, "de_novo": false, "descartado": true, "aceito_para_descartado": "22023",
      "pendente_para_aceito": "22023", "estado": "22023", "outro_ws": "P0002", "viewer": "42501"}'::jsonb or v_n <> 3 then
    raise exception 'FALHOU 6: % (% estados certos)', v_e, v_n;
  end if;

  -- 7) privilégios, uma versão de cada, SECURITY DEFINER com search_path vazio; cron mw-flow-ai a cada 10 s com o
  -- segredo do Vault
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
    and p.proname in ('request_ai_flow_draft', 'set_ai_flow_draft_status', 'claim_ai_flow_draft', 'create_ai_draft_flow');
  if v_n <> 4
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('request_ai_flow_draft', 'set_ai_flow_draft_status',
           'claim_ai_flow_draft', 'create_ai_draft_flow')) <> 4
     or not has_function_privilege('authenticated', 'manywolf.request_ai_flow_draft(uuid, text, text, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.set_ai_flow_draft_status(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_ai_flow_draft(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.request_ai_flow_draft(uuid, text, text, text)', 'execute')
     or has_function_privilege('authenticated',
          'manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.claim_ai_flow_draft(uuid)', 'execute')
     or not has_function_privilege('service_role',
          'manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.ai_flow_drafts', 'insert')
     or has_table_privilege('authenticated', 'manywolf.ai_flow_drafts', 'update')
     or not has_table_privilege('authenticated', 'manywolf.ai_flow_drafts', 'select') then
    raise exception 'FALHOU 7: versões ou privilégios (%)', v_n;
  end if;
  select count(*) into v_n from cron.job c
  where c.jobname = 'mw-flow-ai' and c.schedule = '10 seconds' and c.active
    and c.command like '%/functions/v1/mw-flow-ai%'
    and c.command like '%vault.decrypted_secrets where name = ''mw_cron_secret''%';
  if v_n <> 1 then raise exception 'FALHOU 7: cron mw-flow-ai (%)', v_n; end if;

  raise exception 'OK: B6: pedido de admin e editor grava draft e job juntos; agent e viewer 42501, outro workspace P0002, roteiro acima de 8.000, vazio, post sem media_id, tipo desconhecido e post com texto 22023, post de outro workspace P0002; membro lê só o seu workspace; claim do mesmo draft 2 vezes pega 1; create_ai_draft_flow recusa claim_token errado e draft fora de geração, cria o fluxo em rascunho sem versão com o created_by do draft e liga o flow_id, repetir devolve o mesmo fluxo; aceitar e descartar só nas transições permitidas; privilégios, uma versão de cada, SECURITY DEFINER e cron de 10 s com o segredo do Vault passaram (rollback proposital)';
end
$$;
