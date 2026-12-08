-- Anexos no publish pelo banco (B3.20c, 20261110120000). Antes dela: PENDENTE. Depois, a publish_flow_version chamada
-- direto como service_role (sem passar pela mw-flow-publish):
-- 1) recusa com 22023 e o texto exato, sem gravar versão: arquivo de outro workspace, inexistente, não enviado, de kind
--    diferente do type, attachments que não é lista e item fora do formato;
-- 2) publica com arquivo do workspace, enviado e do mesmo kind; e o grafo sem anexo continua publicando;
-- 3) mesma assinatura e retorno, uma versão só, SECURITY DEFINER com search_path vazio e só service_role executa.
-- Chamada e leitura sempre em comandos separados. O usuário é um que já existe em auth.users, editor de w1.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_flow uuid;
  v_rev bigint;
  v_ok uuid := gen_random_uuid();
  v_pending uuid := gen_random_uuid();
  v_video uuid := gen_random_uuid();
  v_other uuid := gen_random_uuid();
  v_trigger jsonb;
  v_case text;
  v_attachments jsonb;
  v_err text;
  v_n int;
  v_version int;
  v_name text := 'manywolf.publish_flow_version(uuid, uuid, jsonb, bigint)';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'publish_flow_version'
                   and position('B3.20c' in p.prosrc) > 0) then
    raise exception 'PENDENTE: anexos conferidos no publish ainda não aplicados (antes da 20261110120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;
  insert into manywolf.flows (workspace_id, name) values (v_w1, v_tag || ' fluxo') returning id into v_flow;
  select f.draft_revision into v_rev from manywolf.flows f where f.id = v_flow;
  -- arquivos: imagem enviada, imagem não enviada e vídeo enviado em w1; imagem enviada em w2
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  values
    (v_ok, v_w1, 'image', 'image/png', 100, md5(v_tag || '1') || md5(v_tag || '1b'), 'a.png',
      v_w1::text || '/' || v_ok::text || '.png', v_user, now()),
    (v_pending, v_w1, 'image', 'image/png', 100, md5(v_tag || '2') || md5(v_tag || '2b'), 'b.png',
      v_w1::text || '/' || v_pending::text || '.png', v_user, null),
    (v_video, v_w1, 'video', 'video/mp4', 100, md5(v_tag || '3') || md5(v_tag || '3b'), 'c.mp4',
      v_w1::text || '/' || v_video::text || '.mp4', v_user, now()),
    (v_other, v_w2, 'image', 'image/png', 100, md5(v_tag || '4') || md5(v_tag || '4b'), 'd.png',
      v_w2::text || '/' || v_other::text || '.png', v_user, now());
  v_trigger := jsonb_build_object('id', 't1', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment',
    'ig_account_id', v_acc, 'keywords', jsonb_build_array('oi'), 'match_mode', 'contains'));

  -- 1) recusas: 22023 com o texto exato e nenhuma versão gravada
  foreach v_case in array array['outro workspace', 'inexistente', 'não enviado', 'tipo diferente', 'não é lista',
      'item fora do formato'] loop
    v_attachments := case v_case
      when 'outro workspace' then jsonb_build_array(jsonb_build_object('type', 'image', 'asset_id', v_other))
      when 'inexistente' then jsonb_build_array(jsonb_build_object('type', 'image', 'asset_id', gen_random_uuid()))
      when 'não enviado' then jsonb_build_array(jsonb_build_object('type', 'image', 'asset_id', v_pending))
      when 'tipo diferente' then jsonb_build_array(jsonb_build_object('type', 'image', 'asset_id', v_video))
      when 'não é lista' then jsonb_build_object('type', 'image', 'asset_id', v_ok)
      else jsonb_build_array(jsonb_build_object('type', 'image', 'asset_id', 'nao-e-uuid'))
    end;
    v_err := null;
    begin
      set local role service_role;
      perform manywolf.publish_flow_version(v_flow, v_user, jsonb_build_object('schema_version', 1,
        'nodes', jsonb_build_array(v_trigger, jsonb_build_object('id', 'm1', 'type', 'send_message',
          'data', jsonb_build_object('attachments', v_attachments))),
        'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 't1', 'target', 'm1'))), v_rev);
      raise exception 'FALHOU 1: publish com anexo (%) aceito', v_case;
    exception when sqlstate '22023' then
      get stacked diagnostics v_err = message_text;
    end;
    reset role;
    if v_err is distinct from 'O fluxo usa um anexo que não existe neste workspace, não terminou de enviar ou é de outro tipo.' then
      raise exception 'FALHOU 1: % com o texto %', v_case, v_err;
    end if;
  end loop;
  select count(*) into v_n from manywolf.flow_versions fv where fv.flow_id = v_flow;
  if v_n <> 0 or (select f.active_version_id from manywolf.flows f where f.id = v_flow) is not null then
    raise exception 'FALHOU 1: recusa gravou versão (% versões)', v_n;
  end if;

  -- 2) arquivo certo publica; grafo sem anexo continua publicando
  set local role service_role;
  select p.version into v_version from manywolf.publish_flow_version(v_flow, v_user, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(v_trigger, jsonb_build_object('id', 'm1', 'type', 'send_message',
      'data', jsonb_build_object('attachments', jsonb_build_array(jsonb_build_object('type', 'image', 'asset_id', v_ok))))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 't1', 'target', 'm1'))), v_rev) p;
  reset role;
  select count(*) into v_n from manywolf.flow_versions fv where fv.flow_id = v_flow;
  if v_version is distinct from 1 or v_n <> 1 then
    raise exception 'FALHOU 2: arquivo certo não publicou (versão %, % versões)', v_version, v_n;
  end if;
  set local role service_role;
  select p.version into v_version from manywolf.publish_flow_version(v_flow, v_user, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(v_trigger, jsonb_build_object('id', 'm1', 'type', 'send_message',
      'data', jsonb_build_object('text', 'Oi'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 't1', 'target', 'm1'))), v_rev) p;
  reset role;
  select count(*) into v_n from manywolf.flow_versions fv where fv.flow_id = v_flow;
  if v_version is distinct from 2 or v_n <> 2 then
    raise exception 'FALHOU 2: grafo sem anexo não publicou (versão %, % versões)', v_version, v_n;
  end if;

  -- 3) assinatura, retorno, atributos e permissões
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'publish_flow_version') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'publish_flow_version'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_flow_id uuid, p_user_id uuid, p_graph jsonb, p_expected_revision bigint'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(version_id uuid, version integer)'
         and p.prosecdef and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role', v_name, 'execute')
     or has_function_privilege('anon', v_name, 'execute')
     or has_function_privilege('authenticated', v_name, 'execute') then
    raise exception 'FALHOU 3: assinatura, retorno, atributos ou permissões da publish_flow_version mudaram';
  end if;

  raise exception 'OK: B3.20c: publish_flow_version direta recusa com 22023 e o texto exato, sem gravar versão, anexo de outro workspace, inexistente, não enviado, de tipo diferente, attachments que não é lista e item fora do formato; publica com o arquivo certo e sem anexo; mesma assinatura e retorno, uma versão, SECURITY DEFINER e só service_role';
end
$$;
