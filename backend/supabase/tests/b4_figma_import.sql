-- Importação do Figma por link (B4, 20261229120000). Antes dela: PENDENTE. Depois: request_figma_import na ordem
-- P0002 (nulo, não membro) → 42501 (agent, viewer) → 22023 "Link do Figma inválido. Copie o link do frame." (http,
-- outro domínio, figma.com.evil.com, board, proto, sem node-id, chave curta, espaço, nulo, vazio, mais de 2.048) →
-- 53400 (20 pedidos na última hora por workspace); links válidos (/design e /file, com e sem www, node-id com -, : e
-- %3A, com e sem nome, com outros parâmetros e fragmento) gravam file_key e node_id certos e o job figma_import na
-- mesma transação; claim_figma_import só daquele pedido; finish_figma_import só com o job dono, salva o modelo
-- (blocks, ator = quem pediu) e marca done na mesma transação, e repetir devolve o mesmo modelo; órfão (job dead ou
-- sem job) vira failed com o texto genérico; modelo apagado deixa o pedido sem template_id; RLS (membro lê o do próprio
-- workspace, ninguém grava direto); grants, versões, atributos; cron mw-email-figma; email_template_save sem mudança.
-- Usa 2 usuários que já existem em auth.users. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_u2 uuid;
  v_w1 uuid; v_w2 uuid; v_wa uuid; v_wv uuid;
  v_id uuid; v_id2 uuid; v_orf1 uuid; v_orf2 uuid; v_vivo uuid; v_tpl uuid;
  v_job manywolf.jobs;
  v_c jsonb;
  v_e jsonb := '{}'::jsonb;
  v_ids jsonb := '{}'::jsonb;
  v_n int;
  v_key text := 'AbCdEfGhIj12';
  v_base text;
  v_bad text := '22023 Link do Figma inválido. Copie o link do frame.';
  v_nf text := 'P0002 Workspace não encontrado.';
  v_role text := '42501 Só admin e editor podem editar modelos de e-mail.';
  v_cap text := '53400 Muitas importações nesta hora. Tente de novo mais tarde.';
  v_gen text := 'Não foi possível importar agora. Tente de novo em alguns minutos.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'request_figma_import') then
    raise exception 'PENDENTE: importação do Figma ainda não aplicada (antes da 20261229120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null and btrim(u.email) <> '' order by u.created_at limit 1;
  select u.id into v_u2 from auth.users u where u.email is not null and btrim(u.email) <> '' and u.id <> v_u
  order by u.created_at limit 1;
  if v_u is null or v_u2 is null then raise exception 'FALHOU: precisa de 2 usuários com e-mail em auth.users'; end if;
  v_base := 'https://www.figma.com/design/' || v_key || '/Nome';

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_wa') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_wv') returning id into v_wv;
  insert into manywolf.memberships (workspace_id, user_id, role) values
    (v_w1, v_u, 'editor'), (v_wa, v_u, 'agent'), (v_wv, v_u, 'viewer'), (v_w2, v_u2, 'admin');
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);

  -- 1) recusas, na ordem P0002 → 42501 → 22023, como authenticated; nenhuma grava
  set local role authenticated;
  for v_c in select * from jsonb_array_elements(jsonb_build_array(
    jsonb_build_object('k', 'nulo', 'w', null, 'u', v_base || '?node-id=1-2'),
    jsonb_build_object('k', 'de_fora', 'w', v_w2, 'u', v_base || '?node-id=1-2'),
    jsonb_build_object('k', 'agent_link_ruim', 'w', v_wa, 'u', 'http://evil'),
    jsonb_build_object('k', 'viewer', 'w', v_wv, 'u', v_base || '?node-id=1-2'),
    jsonb_build_object('k', 'http', 'w', v_w1, 'u', 'http://www.figma.com/design/' || v_key || '/Nome?node-id=1-2'),
    jsonb_build_object('k', 'outro_dominio', 'w', v_w1, 'u', 'https://evil.com/design/' || v_key || '/x?node-id=1-2'),
    jsonb_build_object('k', 'sufixo', 'w', v_w1, 'u', 'https://figma.com.evil.com/design/' || v_key || '/x?node-id=1-2'),
    jsonb_build_object('k', 'embutido', 'w', v_w1, 'u', 'https://evil.com/?u=' || v_base || '?node-id=1-2'),
    jsonb_build_object('k', 'board', 'w', v_w1, 'u', 'https://www.figma.com/board/' || v_key || '/x?node-id=1-2'),
    jsonb_build_object('k', 'proto', 'w', v_w1, 'u', 'https://www.figma.com/proto/' || v_key || '/x?node-id=1-2'),
    jsonb_build_object('k', 'sem_node', 'w', v_w1, 'u', v_base),
    jsonb_build_object('k', 'node_ruim', 'w', v_w1, 'u', v_base || '?node-id=a-b'),
    jsonb_build_object('k', 'chave_curta', 'w', v_w1, 'u', 'https://www.figma.com/design/Abc123/x?node-id=1-2'),
    jsonb_build_object('k', 'espaco', 'w', v_w1, 'u', v_base || '?node-id=1-2 '),
    jsonb_build_object('k', 'vazio', 'w', v_w1, 'u', ''),
    jsonb_build_object('k', 'nulo_link', 'w', v_w1, 'u', null),
    jsonb_build_object('k', 'longo', 'w', v_w1, 'u', v_base || repeat('a', 2100) || '?node-id=1-2')
  )) loop
    begin
      perform manywolf.request_figma_import((v_c ->> 'w')::uuid, v_c ->> 'u');
      v_e := v_e || jsonb_build_object(v_c ->> 'k', 'ok');
    exception when others then v_e := v_e || jsonb_build_object(v_c ->> 'k', sqlstate || ' ' || sqlerrm);
    end;
  end loop;
  reset role;
  if v_e is distinct from jsonb_build_object('nulo', v_nf, 'de_fora', v_nf, 'agent_link_ruim', v_role, 'viewer', v_role,
       'http', v_bad, 'outro_dominio', v_bad, 'sufixo', v_bad, 'embutido', v_bad, 'board', v_bad, 'proto', v_bad,
       'sem_node', v_bad, 'node_ruim', v_bad, 'chave_curta', v_bad, 'espaco', v_bad, 'vazio', v_bad, 'nulo_link', v_bad,
       'longo', v_bad)
     or exists (select 1 from manywolf.email_template_imports i where i.workspace_id in (v_w1, v_w2, v_wa, v_wv)) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) links válidos: file_key e node_id certos, pedido pending e o job na mesma transação
  set local role authenticated;
  for v_c in select * from jsonb_array_elements(jsonb_build_array(
    jsonb_build_object('k', 'design_www', 'u', v_base || '?node-id=12-34', 'n', '12:34'),
    jsonb_build_object('k', 'file_sem_www', 'u', 'https://figma.com/file/' || v_key || '/Nome?t=abc&node-id=1%3A2', 'n', '1:2'),
    jsonb_build_object('k', 'sem_nome', 'u', 'https://www.figma.com/design/' || v_key || '?node-id=5-6', 'n', '5:6'),
    jsonb_build_object('k', 'dois_pontos', 'u', v_base || '?node-id=7:8&t=xyz#fim', 'n', '7:8')
  )) loop
    v_ids := v_ids || jsonb_build_object(v_c ->> 'k',
      jsonb_build_object('id', manywolf.request_figma_import(v_w1, v_c ->> 'u'), 'n', v_c ->> 'n'));
  end loop;
  reset role;
  for v_c in select value from jsonb_each(v_ids) loop
    if not exists (select 1 from manywolf.email_template_imports i
                   where i.id = (v_c ->> 'id')::uuid and i.workspace_id = v_w1 and i.file_key = v_key
                     and i.node_id = v_c ->> 'n' and i.status = 'pending' and i.created_by = v_u
                     and i.template_id is null and i.fallback_layers = '[]'::jsonb and i.finished_at is null)
       or not exists (select 1 from manywolf.jobs j
                      where j.dedupe_key = 'figma_import:' || (v_c ->> 'id') and j.kind = 'figma_import'
                        and j.workspace_id = v_w1 and j.status = 'pending' and j.max_attempts = 5
                        and j.payload = jsonb_build_object('import_id', (v_c ->> 'id')::uuid)) then
      raise exception 'FALHOU 2: pedido ou job %', v_c;
    end if;
  end loop;
  v_id := (v_ids -> 'design_www' ->> 'id')::uuid;
  v_id2 := (v_ids -> 'sem_nome' ->> 'id')::uuid;

  -- 3) teto: 4 desta hora + 16 diretos = 20; o 21º recusa; os de 2 h atrás não contam; outro workspace livre
  insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id, created_by, created_at)
  select v_w1, v_base || '?node-id=1-1', v_key, '1:1', v_u, now() - interval '10 minutes' from generate_series(1, 16);
  insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id, created_by, created_at)
  select v_w1, v_base || '?node-id=1-1', v_key, '1:1', v_u, now() - interval '2 hours' from generate_series(1, 5);
  set local role authenticated;
  v_e := '{}'::jsonb;
  begin
    perform manywolf.request_figma_import(v_w1, v_base || '?node-id=9-9');
    v_e := v_e || '{"vinte_e_um": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('vinte_e_um', sqlstate || ' ' || sqlerrm);
  end;
  reset role;
  if v_e is distinct from jsonb_build_object('vinte_e_um', v_cap) then
    raise exception 'FALHOU 3: teto %', v_e;
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.request_figma_import(v_w2, v_base || '?node-id=9-9');
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);

  -- 4) claim só daquele pedido; a 2ª vez, nada
  select * into v_job from manywolf.claim_figma_import(v_id);
  if v_job.id is null or v_job.status <> 'running' or v_job.attempts <> 1 or v_job.claim_token is null
     or v_job.dedupe_key <> 'figma_import:' || v_id
     or exists (select 1 from manywolf.claim_figma_import(v_id))
     or (select count(*) from manywolf.jobs j where j.kind = 'figma_import' and j.status = 'running'
         and j.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU 4: claim';
  end if;

  -- 5) finish: job de outro pedido ou token errado recusam; o dono salva o modelo e marca done; repetir devolve o mesmo
  update manywolf.email_template_imports i set status = 'running' where i.id in (v_id, v_id2);
  v_e := '{}'::jsonb;
  begin
    perform manywolf.finish_figma_import(v_id, v_job.id, gen_random_uuid(), 'Prova', '<mjml></mjml>', '<p>x</p>', 'x',
      '{}'::text[], '[]'::jsonb);
    v_e := v_e || '{"token": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('token', sqlstate);
  end;
  begin
    perform manywolf.finish_figma_import(v_id2, v_job.id, v_job.claim_token, 'Prova', '<mjml></mjml>', '<p>x</p>', 'x',
      '{}'::text[], '[]'::jsonb);
    v_e := v_e || '{"outro_pedido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_pedido', sqlstate);
  end;
  if v_e is distinct from '{"token": "42501", "outro_pedido": "42501"}'::jsonb then
    raise exception 'FALHOU 5: dono %', v_e;
  end if;
  v_tpl := manywolf.finish_figma_import(v_id, v_job.id, v_job.claim_token, 'Prova Figma',
    '<mjml><mj-body><mj-section><mj-column><mj-text>Oi {{first_name}}</mj-text></mj-column></mj-section></mj-body></mjml>',
    '<p>Oi {{first_name}}</p>', 'Oi {{first_name}}', array['first_name'],
    '[{"nome": "camada", "motivo": "fora da convenção"}]'::jsonb);
  if v_tpl is null
     or manywolf.finish_figma_import(v_id, v_job.id, v_job.claim_token, 'Outro', '<mjml></mjml>', '<p>y</p>', 'y',
          '{}'::text[], '[]'::jsonb) is distinct from v_tpl
     or (select count(*) from manywolf.email_templates t where t.workspace_id = v_w1) <> 1
     or not exists (select 1 from manywolf.email_templates t
                    where t.id = v_tpl and t.workspace_id = v_w1 and t.kind = 'blocks' and t.name = 'Prova Figma'
                      and t.created_by = v_u and t.html = '<p>Oi {{first_name}}</p>' and t.variables = array['first_name'])
     or not exists (select 1 from manywolf.email_template_imports i
                    where i.id = v_id and i.status = 'done' and i.template_id = v_tpl and i.finished_at is not null
                      and i.error_message is null
                      and i.fallback_layers = '[{"nome": "camada", "motivo": "fora da convenção"}]'::jsonb) then
    raise exception 'FALHOU 5: finish';
  end if;

  -- 6) órfãos: job dead e sem job viram failed com o texto genérico; com job vivo, fica
  insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id, created_by, created_at)
  values (v_w2, v_base || '?node-id=1-1', v_key, '1:1', v_u2, now() - interval '3 hours') returning id into v_orf1;
  insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id, created_by, created_at, status)
  values (v_w2, v_base || '?node-id=1-1', v_key, '1:1', v_u2, now() - interval '3 hours', 'running')
  returning id into v_orf2;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts)
  values (v_w2, 'figma_import', jsonb_build_object('import_id', v_orf2), 'figma_import:' || v_orf2, 'dead', 5);
  select i.id into v_vivo from manywolf.email_template_imports i
  where i.workspace_id = v_w2 and i.status = 'pending' and i.created_at > now() - interval '1 minute';
  v_n := manywolf.fail_orphan_figma_imports();
  if not exists (select 1 from manywolf.email_template_imports i
                 where i.id = v_orf1 and i.status = 'failed' and i.error_message = v_gen and i.finished_at is not null)
     or not exists (select 1 from manywolf.email_template_imports i
                    where i.id = v_orf2 and i.status = 'failed' and i.error_message = v_gen)
     or not exists (select 1 from manywolf.email_template_imports i where i.id = v_vivo and i.status = 'pending')
     or v_n < 2 then
    raise exception 'FALHOU 6: órfãos (%)', v_n;
  end if;

  -- 7) modelo apagado: o pedido fica sem template_id, no mesmo workspace
  delete from manywolf.email_templates t where t.id = v_tpl;
  if not exists (select 1 from manywolf.email_template_imports i
                 where i.id = v_id and i.template_id is null and i.workspace_id = v_w1 and i.status = 'done') then
    raise exception 'FALHOU 7: modelo apagado';
  end if;

  -- 8) RLS: o membro lê só os do próprio workspace; ninguém grava direto
  set local role authenticated;
  select count(*) into v_n from manywolf.email_template_imports i where i.workspace_id in (v_w1, v_w2);
  v_e := '{}'::jsonb;
  begin
    insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id)
    values (v_w1, v_base || '?node-id=1-1', v_key, '1:1');
    v_e := v_e || '{"insert": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('insert', sqlstate);
  end;
  begin
    update manywolf.email_template_imports i set status = 'done' where i.id = v_id2;
    v_e := v_e || '{"update": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('update', sqlstate);
  end;
  reset role;
  if v_n <> (select count(*) from manywolf.email_template_imports i where i.workspace_id = v_w1)
     or v_e is distinct from '{"insert": "42501", "update": "42501"}'::jsonb then
    raise exception 'FALHOU 8: RLS (% visíveis) %', v_n, v_e;
  end if;

  -- 9) grants, uma versão de cada, atributos; cron; email_template_save igual
  if not has_function_privilege('authenticated', 'manywolf.request_figma_import(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.request_figma_import(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_figma_import(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.claim_figma_import(uuid)', 'execute')
     or has_function_privilege('authenticated',
          'manywolf.finish_figma_import(uuid, bigint, uuid, text, text, text, text, text[], jsonb)', 'execute')
     or not has_function_privilege('service_role',
          'manywolf.finish_figma_import(uuid, bigint, uuid, text, text, text, text, text[], jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.fail_orphan_figma_imports()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.fail_orphan_figma_imports()', 'execute')
     or has_table_privilege('authenticated', 'manywolf.email_template_imports', 'insert')
     or not has_table_privilege('authenticated', 'manywolf.email_template_imports', 'select')
     or has_table_privilege('anon', 'manywolf.email_template_imports', 'select') then
    raise exception 'FALHOU 9: grants';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('request_figma_import', 'claim_figma_import', 'finish_figma_import', 'fail_orphan_figma_imports')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 4
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('request_figma_import', 'claim_figma_import', 'finish_figma_import',
                             'fail_orphan_figma_imports')) <> 4
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_template_save'
           -- B42 (20270179120000): o papel pelo actor_has_role e a empresa arquivada (workspace_archived)
           and md5(replace(p.prosrc, E'\r\n', E'\n')) in ('af3c4cd308eadd62f72aa1bd2023b2d4',
                                                         'd48dabe9096bae06d828f52c748ab885')) <> 1
     or not exists (select 1 from cron.job c
                    where c.jobname = 'mw-email-figma' and c.schedule = '10 seconds'
                      and c.command like '%/functions/v1/mw-email-figma%' and c.command like '%mw_cron_secret%') then
    raise exception 'FALHOU 9: versões, atributos, email_template_save ou cron';
  end if;

  raise exception 'OK: B4: request_figma_import com P0002 e 42501 antes do link, 13 links inválidos recusados sem gravar, 4 válidos com file_key e node_id certos e o job na mesma transação, teto de 20 por hora por workspace; claim só do pedido; finish só do job dono, modelo blocks com o ator e done juntos, repetir devolve o mesmo; órfãos failed com o texto genérico; modelo apagado deixa o pedido sem template_id; RLS e grants; versões e atributos; cron mw-email-figma; email_template_save igual (rollback proposital)';
end
$$;
