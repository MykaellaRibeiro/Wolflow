-- Modelos de e-mail e imagens (B5.3b): email_template_access (viewer e agent 42501; não membro, nulo e inexistente
-- P0002), email_templates_list (50 por página, cursor estável, cursor inválido 22023, arquivado fora, vizinho P0002),
-- email_template_get (conteúdo inteiro; arquivado e vizinho P0002), email_template_archive (viewer 42501, true, de
-- novo false, revisão + 1), email_template_save (created, saved, revisão concorrente com conflict sem mudar nada,
-- kind fixo, gone para arquivado e vizinho, actor viewer ou de fora 42501, validações 22023, ordem P0002 → 42501 →
-- 22023), email_asset_reserve (new com path <id>.<ext>, dedupe pelo sha256, mesmo sha256 em outro workspace, teto de
-- 200 MB, 1 MB e tipo 22023), email_asset_mark_uploaded, RLS e colunas, sem escrita direta e sem DELETE, bucket
-- mw-email-assets público sem policy em storage.objects, permissões e versões. B5.3b2 (20261020120000):
-- email_asset_mark_uploaded com p_actor (admin e editor marcam; viewer, membership removida e ator nulo 42501, o mesmo
-- erro da reserva; workspace inexistente P0002; workspace cruzado recusado), arquivado fora da leitura direta,
-- deleted_at, created_by e updated_by fora do SELECT de authenticated, índice completo de workspace_id, uma versão de
-- cada função.
-- Chamada e leitura sempre em comandos separados (a leitura no mesmo comando vê o estado de antes). O usuário é um
-- que já existe em auth.users: admin de w1 e w4, e o papel de cada seção em w1; w2 é de outro workspace.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w4 uuid;
  v_t1 uuid; v_t2 uuid; v_tw2 uuid; v_tarch uuid;
  v_st text; v_id uuid; v_rev int; v_path text; v_up boolean;
  v_a1 uuid; v_a1_path text;
  v_page1 jsonb; v_page2 jsonb;
  v_got jsonb;
  v_role text;
  v_name text;
  v_n int;
  v_ok boolean;
  -- B34 (20270174120000): o teto da imagem é 5 MB depois dela, 1 MB antes
  v_teto int;
  v_err text;
  v_sha text := repeat('ab', 32);
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin'), (v_w4, v_user, 'admin');
  -- modelo do vizinho w2 (o usuário não é membro)
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w2, 'vizinho', 'html', '<p>w2</p>', '<p>w2</p>', 'w2', v_user, v_user) returning id into v_tw2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) access: viewer e agent 42501; admin e editor passam; não membro, nulo e inexistente P0002
  foreach v_role in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    begin
      perform manywolf.email_template_access(v_w1);
      raise exception 'FALHOU 1: % passou no access', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  foreach v_role in array array['editor', 'admin'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    if manywolf.email_template_access(v_w1) is distinct from v_w1 then
      raise exception 'FALHOU 1: % não passou no access', v_role;
    end if;
    reset role;
  end loop;
  set local role authenticated;
  foreach v_id in array array[v_w2, null, gen_random_uuid()] loop
    begin
      perform manywolf.email_template_access(v_id);
      raise exception 'FALHOU 1: access de workspace % passou', coalesce(v_id::text, 'nulo');
    exception when no_data_found then null;
    end;
  end loop;
  reset role;

  -- 2) save pela Edge (service_role): created; saved com revisão + 1; revisão concorrente vira conflict sem mudar nada
  set local role service_role;
  select s.status, s.id, s.revision into v_st, v_t1, v_rev
  from manywolf.email_template_save(v_w1, v_user, null, null, '  Boas-vindas  ', 'blocks', '<mjml></mjml>',
    '<p>Olá</p>', 'Olá', array['first_name', 'custom.plano']) s;
  reset role;
  if v_st is distinct from 'created' or v_rev is distinct from 1
     or (select t.name from manywolf.email_templates t where t.id = v_t1) is distinct from 'Boas-vindas'
     or (select t.created_by from manywolf.email_templates t where t.id = v_t1) is distinct from v_user then
    raise exception 'FALHOU 2: created esperado, obtido % e revisão %', v_st, v_rev;
  end if;
  set local role service_role;
  select s.status, s.revision into v_st, v_rev
  from manywolf.email_template_save(v_w1, v_user, v_t1, 1, 'Boas-vindas', 'blocks', '<mjml>1</mjml>', '<p>1</p>', '1',
    array['first_name']) s;
  reset role;
  if v_st is distinct from 'saved' or v_rev is distinct from 2 then
    raise exception 'FALHOU 2: saved com revisão 2 esperado, obtido % e %', v_st, v_rev;
  end if;
  -- a 2ª edição concorrente ainda tem a revisão 1
  set local role service_role;
  select s.status, s.revision into v_st, v_rev
  from manywolf.email_template_save(v_w1, v_user, v_t1, 1, 'Outro nome', 'blocks', '<mjml>2</mjml>', '<p>2</p>', '2',
    '{}'::text[]) s;
  reset role;
  if v_st is distinct from 'conflict' or v_rev is distinct from 2
     or (select t.html || '|' || t.name || '|' || t.revision from manywolf.email_templates t where t.id = v_t1)
        is distinct from '<p>1</p>|Boas-vindas|2' then
    raise exception 'FALHOU 2: conflict sem mudança esperado, obtido % e revisão %', v_st, v_rev;
  end if;

  -- 3) save: kind fixo 22023; id do vizinho com o workspace w1 gone; revisão obrigatória 22023; actor viewer, de fora
  -- e nulo 42501; workspace inexistente P0002 antes de tudo; validações 22023; viewer com nome inválido dá 42501
  set local role service_role;
  begin
    perform manywolf.email_template_save(v_w1, v_user, v_t1, 2, 'x', 'html', 's', 'h', 't', '{}');
    raise exception 'FALHOU 3: kind trocado aceito';
  exception when invalid_parameter_value then null;
  end;
  select s.status into v_st from manywolf.email_template_save(v_w1, v_user, v_tw2, 1, 'x', 'html', 's', 'h', 't', '{}') s;
  if v_st is distinct from 'gone' then raise exception 'FALHOU 3: id do vizinho deu %', v_st; end if;
  begin
    perform manywolf.email_template_save(v_w1, v_user, v_t1, null, 'x', 'blocks', 's', 'h', 't', '{}');
    raise exception 'FALHOU 3: sem revisão aceito';
  exception when invalid_parameter_value then null;
  end;
  foreach v_id in array array[gen_random_uuid(), null] loop
    begin
      perform manywolf.email_template_save(v_w1, v_id, null, null, 'x', 'blocks', 's', 'h', 't', '{}');
      raise exception 'FALHOU 3: actor % aceito', coalesce(v_id::text, 'nulo');
    exception when insufficient_privilege then null;
    end;
  end loop;
  begin
    perform manywolf.email_template_save(gen_random_uuid(), null, null, null, E'a\nb', 'x', null, null, null, null);
    raise exception 'FALHOU 3: workspace inexistente aceito';
  exception when no_data_found then null;
  end;
  foreach v_name in array array['', E'Nome\nquebrado', E'Nome\rquebrado', repeat('n', 121)] loop
    begin
      perform manywolf.email_template_save(v_w1, v_user, null, null, v_name, 'html', 's', 'h', 't', '{}');
      raise exception 'FALHOU 3: nome % aceito', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform manywolf.email_template_save(v_w1, v_user, null, null, 'x', 'svg', 's', 'h', 't', '{}');
    raise exception 'FALHOU 3: kind svg aceito';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.email_template_save(v_w1, v_user, null, null, 'x', 'html', 's', repeat('a', 1048577), 't', '{}');
    raise exception 'FALHOU 3: html acima de 1 MB aceito';
  exception when invalid_parameter_value then null;
  end;
  foreach v_name in array array['nome_errado', 'custom.', 'custom.a b', 'custom.{x}', '{{first_name}}'] loop
    begin
      perform manywolf.email_template_save(v_w1, v_user, null, null, 'x', 'html', 's', 'h', 't', array[v_name]);
      raise exception 'FALHOU 3: variável % aceita', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform manywolf.email_template_save(v_w1, v_user, null, null, 'x', 'html', 's', 'h', 't',
      array(select 'email' from generate_series(1, 101)));
    raise exception 'FALHOU 3: 101 variáveis aceitas';
  exception when invalid_parameter_value then null;
  end;
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role service_role;
  begin
    perform manywolf.email_template_save(v_w1, v_user, null, null, '', 'x', null, null, null, null);
    raise exception 'FALHOU 3: viewer aceito';
  exception when insufficient_privilege then null;
  end;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;

  -- 4) lista: 52 modelos ativos em w1 (v_t1 + 51), 50 na 1ª página e 2 na 2ª, sem repetir; arquivado fora
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  select v_w1, 'lote ' || i, 'html', '<p>' || i || '</p>', '<p>' || i || '</p>', i::text, v_user, v_user
  from generate_series(1, 51) as i;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by, deleted_at)
  values (v_w1, 'arquivado', 'html', 'a', 'a', 'a', v_user, v_user, now()) returning id into v_tarch;
  set local role authenticated;
  v_page1 := manywolf.email_templates_list(v_w1);
  v_page2 := manywolf.email_templates_list(v_w1, v_page1->>'next_cursor');
  reset role;
  if jsonb_array_length(v_page1->'items') <> 50 or v_page1->>'next_cursor' is null
     or jsonb_array_length(v_page2->'items') <> 2 or v_page2->'next_cursor' <> 'null'::jsonb
     or (select count(distinct x->>'id') from jsonb_array_elements((v_page1->'items') || (v_page2->'items')) x) <> 52
     or exists (select 1 from jsonb_array_elements((v_page1->'items') || (v_page2->'items')) x
                where x->>'id' = v_tarch::text or x ? 'source' or x ? 'html' or not x ? 'html_bytes')
     or not exists (select 1 from jsonb_array_elements((v_page1->'items') || (v_page2->'items')) x
                    where x->>'id' = v_t1::text and x->>'revision' = '2' and x->>'html_bytes' = '8'
                      and x->'variables' = '["first_name"]'::jsonb) then
    raise exception 'FALHOU 4: paginação, arquivado ou campos da lista';
  end if;
  set local role authenticated;
  foreach v_name in array array['zz', encode(convert_to('nada|nada', 'UTF8'), 'hex')] loop
    begin
      perform manywolf.email_templates_list(v_w1, v_name);
      raise exception 'FALHOU 4: cursor % aceito', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  foreach v_id in array array[v_w2, null] loop
    begin
      perform manywolf.email_templates_list(v_id);
      raise exception 'FALHOU 4: lista de % aceita', coalesce(v_id::text, 'nulo');
    exception when no_data_found then null;
    end;
  end loop;
  reset role;

  -- 5) get: conteúdo inteiro para o viewer; vizinho, arquivado, nulo e inexistente P0002
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_got := manywolf.email_template_get(v_t1);
  foreach v_id in array array[v_tw2, v_tarch, null, gen_random_uuid()] loop
    begin
      perform manywolf.email_template_get(v_id);
      raise exception 'FALHOU 5: get de % aceito', coalesce(v_id::text, 'nulo');
    exception when no_data_found then null;
    end;
  end loop;
  reset role;
  if v_got->>'source' is distinct from '<mjml>1</mjml>' or v_got->>'html' is distinct from '<p>1</p>'
     or v_got->>'text' is distinct from '1' or v_got->>'kind' is distinct from 'blocks'
     or v_got->>'revision' is distinct from '2' or v_got->>'workspace_id' is distinct from v_w1::text then
    raise exception 'FALHOU 5: get %', v_got;
  end if;

  -- 6) archive: viewer e agent 42501; vizinho P0002; editor true, revisão + 1; de novo false; save depois = gone
  foreach v_role in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    begin
      perform manywolf.email_template_archive(v_t1);
      raise exception 'FALHOU 6: % arquivou', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin
    perform manywolf.email_template_archive(v_tw2);
    raise exception 'FALHOU 6: arquivou o vizinho';
  exception when no_data_found then null;
  end;
  v_ok := manywolf.email_template_archive(v_t1);
  reset role;
  if v_ok is distinct from true
     or (select t.revision from manywolf.email_templates t where t.id = v_t1) is distinct from 3
     or (select t.deleted_at from manywolf.email_templates t where t.id = v_t1) is null
     or (select t.deleted_at from manywolf.email_templates t where t.id = v_tw2) is not null then
    raise exception 'FALHOU 6: archive esperado true com revisão 3';
  end if;
  set local role authenticated;
  v_ok := manywolf.email_template_archive(v_t1);
  reset role;
  set local role service_role;
  select s.status into v_st from manywolf.email_template_save(v_w1, v_user, v_t1, 3, 'x', 'blocks', 's', 'h', 't', '{}') s;
  reset role;
  if v_ok is distinct from false or v_st is distinct from 'gone' then
    raise exception 'FALHOU 6: 2º archive % e save do arquivado %', v_ok, v_st;
  end if;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;

  -- 7) imagens: new com path <id>.png; mesmo sha256 = existing com o mesmo id; outro workspace com o mesmo sha256 é
  -- outra linha; mark_uploaded true e uploaded no existing; workspace cruzado recusado (w4, onde o usuário é admin,
  -- devolve false sem marcar; w2, de outro, 42501)
  set local role service_role;
  select s.status, s.id, s.path, s.uploaded into v_st, v_a1, v_a1_path, v_up
  from manywolf.email_asset_reserve(v_w1, v_user, v_sha, 'image/png', 1000) s;
  reset role;
  if v_st is distinct from 'new' or v_up is distinct from false or v_a1_path is distinct from v_a1::text || '.png'
     or position(v_w1::text in v_a1_path) > 0 then
    raise exception 'FALHOU 7: new esperado com path <id>.png, obtido % e %', v_st, v_a1_path;
  end if;
  set local role service_role;
  select s.status, s.id, s.uploaded into v_st, v_id, v_up from manywolf.email_asset_reserve(v_w1, v_user, v_sha, 'image/png', 1000) s;
  reset role;
  if v_st is distinct from 'existing' or v_id is distinct from v_a1 or v_up is distinct from false then
    raise exception 'FALHOU 7: dedupe esperado existing com o mesmo id, obtido %', v_st;
  end if;
  set local role service_role;
  v_ok := manywolf.email_asset_mark_uploaded(v_w4, v_user, v_a1);
  reset role;
  if v_ok is distinct from false or (select a.uploaded_at from manywolf.email_assets a where a.id = v_a1) is not null then
    raise exception 'FALHOU 7: mark_uploaded com o workspace de outra imagem deu %', v_ok;
  end if;
  set local role service_role;
  begin
    perform manywolf.email_asset_mark_uploaded(v_w2, v_user, v_a1);
    raise exception 'FALHOU 7: mark_uploaded em workspace de outro aceito';
  exception when insufficient_privilege then null;
  end;
  v_ok := manywolf.email_asset_mark_uploaded(v_w1, v_user, v_a1);
  reset role;
  set local role service_role;
  select s.status, s.uploaded into v_st, v_up from manywolf.email_asset_reserve(v_w1, v_user, v_sha, 'image/png', 1000) s;
  select s.status, s.id, s.path into v_name, v_id, v_path
  from manywolf.email_asset_reserve(v_w4, v_user, v_sha, 'image/jpeg', 1000) s;
  reset role;
  if v_ok is distinct from true or v_st is distinct from 'existing' or v_up is distinct from true
     or v_name is distinct from 'new' or v_id = v_a1 or v_path is distinct from v_id::text || '.jpg'
     or (select count(*) from manywolf.email_assets a where a.sha256 = v_sha and a.workspace_id in (v_w1, v_w4)) <> 2 then
    raise exception 'FALHOU 7: uploaded, ou mesmo sha256 em outro workspace (%, %)', v_name, v_path;
  end if;

  -- 8) teto de 200 MB em w4: 199 imagens de 1 MB mais a jpeg de 1000 B; a próxima de 1 MB é quota e nada é gravado,
  -- mas o sha256 que já existe continua existing; 1 MB + 1 e tipo fora da lista 22023; viewer 42501
  insert into manywolf.email_assets (id, workspace_id, sha256, content_type, bytes, path, created_by, uploaded_at)
  select g.id, v_w4, md5(g.i || 'a') || md5(g.i || 'b'), 'image/png', 1048576, g.id::text || '.png', v_user, now()
  from (select gen_random_uuid() as id, i from generate_series(1, 199) as i) g;
  set local role service_role;
  select s.status, s.id into v_st, v_id from manywolf.email_asset_reserve(v_w4, v_user, repeat('cd', 32), 'image/gif', 1048576) s;
  select s.status into v_name from manywolf.email_asset_reserve(v_w4, v_user, v_sha, 'image/jpeg', 1000) s;
  reset role;
  if v_st is distinct from 'quota' or v_id is not null or v_name is distinct from 'existing'
     or exists (select 1 from manywolf.email_assets a where a.workspace_id = v_w4 and a.sha256 = repeat('cd', 32)) then
    raise exception 'FALHOU 8: teto esperado quota sem gravar, obtido % e %', v_st, v_name;
  end if;
  set local role service_role;
  select s.status into v_st from manywolf.email_asset_reserve(v_w4, v_user, repeat('ef', 32), 'image/gif', 1048576 - 1000) s;
  v_teto := case when exists (select 1 from pg_catalog.pg_constraint c
                                where c.conrelid = 'manywolf.email_assets'::regclass
                                  and c.conname = 'email_assets_bytes_check'
                                  and pg_catalog.pg_get_constraintdef(c.oid) like '%5242880%')
                 then 5242880 else 1048576 end;
  begin
    perform manywolf.email_asset_reserve(v_w1, v_user, repeat('01', 32), 'image/png', v_teto + 1);
    raise exception 'FALHOU 8: imagem acima do teto aceita';
  exception when invalid_parameter_value then null;
  end;
  foreach v_name in array array['image/svg+xml', 'image/webp', 'text/html'] loop
    begin
      perform manywolf.email_asset_reserve(v_w1, v_user, repeat('01', 32), v_name, 100);
      raise exception 'FALHOU 8: tipo % aceito', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform manywolf.email_asset_reserve(v_w1, v_user, 'ABC', 'image/png', 100);
    raise exception 'FALHOU 8: sha256 inválido aceito';
  exception when invalid_parameter_value then null;
  end;
  reset role;
  if v_st is distinct from 'new' then raise exception 'FALHOU 8: a que cabe exatamente no teto deu %', v_st; end if;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role service_role;
  begin
    perform manywolf.email_asset_reserve(v_w1, v_user, repeat('02', 32), 'image/png', 100);
    raise exception 'FALHOU 8: viewer reservou imagem';
  exception when insufficient_privilege then null;
  end;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;

  -- 8b) mark_uploaded (B5.3b2): editor marca; viewer 42501; sem membership o mesmo erro da reserva; workspace
  -- inexistente P0002 antes do ator; ator nulo 42501
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role service_role;
  v_ok := manywolf.email_asset_mark_uploaded(v_w1, v_user, v_a1);
  reset role;
  if v_ok is distinct from true then raise exception 'FALHOU 8b: editor não marcou (%)', v_ok; end if;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role service_role;
  begin
    perform manywolf.email_asset_mark_uploaded(v_w1, v_user, v_a1);
    raise exception 'FALHOU 8b: viewer marcou imagem';
  exception when insufficient_privilege then null;
  end;
  reset role;
  delete from manywolf.memberships m where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role service_role;
  begin
    perform manywolf.email_asset_reserve(v_w1, v_user, repeat('05', 32), 'image/png', 100);
    v_err := 'reserva aceita';
  exception when others then v_err := sqlstate;
  end;
  begin
    perform manywolf.email_asset_mark_uploaded(v_w1, v_user, v_a1);
    v_name := 'marcou';
  exception when others then v_name := sqlstate;
  end;
  begin
    perform manywolf.email_asset_mark_uploaded(gen_random_uuid(), null, v_a1);
    v_role := 'marcou';
  exception when others then v_role := sqlstate;
  end;
  begin
    perform manywolf.email_asset_mark_uploaded(v_w1, null, v_a1);
    v_path := 'marcou';
  exception when others then v_path := sqlstate;
  end;
  reset role;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  if v_err is distinct from '42501' or v_name is distinct from v_err or v_role is distinct from 'P0002'
     or v_path is distinct from '42501' then
    raise exception 'FALHOU 8b: sem membership reserva % e mark %; inexistente %; ator nulo %', v_err, v_name, v_role, v_path;
  end if;

  -- 9) RLS e colunas: o viewer lê os seus não arquivados (51: v_t1 e v_tarch arquivados ficam fora, B5.3b2), não os
  -- do vizinho; seleciona só as colunas da email_template_get, sem deleted_at, created_by e updated_by (B5.3b2); sem
  -- escrita direta e sem DELETE para authenticated e service_role; checks do path e do tamanho valem também para o dono
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  select count(*) into v_n from manywolf.email_templates t where t.workspace_id in (v_w1, v_w2);
  if v_n <> 51 or exists (select 1 from manywolf.email_templates t where t.workspace_id = v_w2)
     or exists (select 1 from manywolf.email_templates t where t.id in (v_t1, v_tarch)) then
    reset role;
    raise exception 'FALHOU 9: RLS de email_templates (% linhas, arquivado ou vizinho visível)', v_n;
  end if;
  perform t.id, t.workspace_id, t.name, t.kind, t.source, t.html, t.text, t.variables, t.revision, t.created_at,
    t.updated_at from manywolf.email_templates t limit 1;
  perform a.id, a.workspace_id, a.sha256, a.content_type, a.bytes, a.path, a.created_at, a.uploaded_at
    from manywolf.email_assets a limit 1;
  v_err := '';
  begin perform t.deleted_at from manywolf.email_templates t limit 1; v_err := v_err || 'deleted_at ';
  exception when insufficient_privilege then null; end;
  begin perform t.created_by from manywolf.email_templates t limit 1; v_err := v_err || 'created_by ';
  exception when insufficient_privilege then null; end;
  begin perform t.updated_by from manywolf.email_templates t limit 1; v_err := v_err || 'updated_by ';
  exception when insufficient_privilege then null; end;
  begin perform count(*) from manywolf.email_templates t where t.deleted_at is not null; v_err := v_err || 'where ';
  exception when insufficient_privilege then null; end;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  if v_err <> '' then raise exception 'FALHOU 9: coluna de auditoria selecionável: %', v_err; end if;
  set local role authenticated;
  v_err := '';
  begin update manywolf.email_templates t set name = 'x' where t.id = v_t1; v_err := v_err || 'upd_t ';
  exception when insufficient_privilege then null; end;
  begin insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
    values (v_w1, 'x', 'html', 's', 'h', 't', v_user, v_user); v_err := v_err || 'ins_t ';
  exception when insufficient_privilege then null; end;
  begin delete from manywolf.email_assets a where a.id = v_a1; v_err := v_err || 'del_a ';
  exception when insufficient_privilege then null; end;
  begin delete from manywolf.email_templates t where t.id = v_t1; v_err := v_err || 'del_t ';
  exception when insufficient_privilege then null; end;
  reset role;
  set local role service_role;
  begin delete from manywolf.email_assets a where a.id = v_a1; v_err := v_err || 'svc_del_a ';
  exception when insufficient_privilege then null; end;
  begin update manywolf.email_assets a set bytes = 1 where a.id = v_a1; v_err := v_err || 'svc_upd_a ';
  exception when insufficient_privilege then null; end;
  begin insert into manywolf.email_assets (workspace_id, sha256, content_type, bytes, path, created_by)
    values (v_w1, repeat('03', 32), 'image/png', 1, 'x.png', v_user); v_err := v_err || 'svc_ins_a ';
  exception when insufficient_privilege then null; end;
  begin truncate manywolf.email_assets; v_err := v_err || 'svc_trunc_a ';
  exception when insufficient_privilege then null; end;
  reset role;
  if v_err <> '' or not exists (select 1 from manywolf.email_assets a where a.id = v_a1) then
    raise exception 'FALHOU 9: escrita direta aceita: %', v_err;
  end if;
  begin
    insert into manywolf.email_assets (workspace_id, sha256, content_type, bytes, path, created_by)
    values (v_w1, repeat('04', 32), 'image/png', 1, v_w1::text || '/x.png', v_user);
    raise exception 'FALHOU 9: path fora do formato aceito';
  exception when check_violation then null;
  end;

  -- 10) bucket público, com o teto (1 MB; 5 MB desde a B34), 3 tipos; nenhuma policy de storage.objects cita o bucket; authenticated e anon não gravam
  if not exists (select 1 from storage.buckets b where b.id = 'mw-email-assets' and b.public
                 and b.file_size_limit = v_teto and b.allowed_mime_types = array['image/png', 'image/jpeg', 'image/gif'])
     or exists (select 1 from pg_policies p where p.schemaname = 'storage'
                and (coalesce(p.qual, '') || coalesce(p.with_check, '')) like '%mw-email-assets%') then
    raise exception 'FALHOU 10: bucket';
  end if;
  v_err := '';
  set local role authenticated;
  begin insert into storage.objects (bucket_id, name) values ('mw-email-assets', 'intruso.png'); v_err := v_err || 'auth ';
  exception when others then null; end;
  reset role;
  set local role anon;
  begin insert into storage.objects (bucket_id, name) values ('mw-email-assets', 'intruso-anon.png'); v_err := v_err || 'anon ';
  exception when others then null; end;
  reset role;
  if v_err <> '' then raise exception 'FALHOU 10: gravou no bucket: %', v_err; end if;

  -- 11) permissões e versões
  foreach v_name in array array['manywolf.email_template_access(uuid)', 'manywolf.email_templates_list(uuid, text)',
      'manywolf.email_template_get(uuid)', 'manywolf.email_template_archive(uuid)'] loop
    if not has_function_privilege('authenticated', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute')
       or has_function_privilege('service_role', v_name, 'execute') then
      raise exception 'FALHOU 11: permissão de %', v_name;
    end if;
  end loop;
  foreach v_name in array array['manywolf.email_template_save(uuid, uuid, uuid, int, text, text, text, text, text, text[])',
      'manywolf.email_asset_reserve(uuid, uuid, text, text, int)', 'manywolf.email_asset_mark_uploaded(uuid, uuid, uuid)'] loop
    if not has_function_privilege('service_role', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute')
       or has_function_privilege('authenticated', v_name, 'execute') then
      raise exception 'FALHOU 11: permissão de %', v_name;
    end if;
  end loop;
  if has_function_privilege('authenticated', 'manywolf.email_template_variables_ok(text[])', 'execute')
     or has_function_privilege('anon', 'manywolf.email_template_variables_ok(text[])', 'execute')
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('email_template_access', 'email_templates_list',
           'email_template_get', 'email_template_archive', 'email_template_save', 'email_asset_reserve',
           'email_asset_mark_uploaded')
           and p.prosecdef and p.proconfig = array['search_path=""']) <> 7
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and (p.proname like 'email\_template%' or p.proname like 'email\_asset%')) <> 8
     or (select count(distinct p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and (p.proname like 'email\_template%' or p.proname like 'email\_asset%')) <> 8
     or not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_asset_mark_uploaded'
                      and pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_actor uuid, p_id uuid')
     or not exists (select 1 from pg_indexes i where i.schemaname = 'manywolf' and i.tablename = 'email_templates'
                    and i.indexname = 'email_templates_workspace_idx'
                    and i.indexdef like '%USING btree (workspace_id)' and i.indexdef not like '% WHERE %')
     or (select count(*) from information_schema.column_privileges c
         where c.table_schema = 'manywolf' and c.table_name = 'email_templates' and c.grantee = 'authenticated'
           and c.privilege_type = 'SELECT') <> 11
     or has_column_privilege('authenticated', 'manywolf.email_templates', 'deleted_at', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_templates', 'insert')
     or has_table_privilege('service_role', 'manywolf.email_assets', 'delete')
     or has_table_privilege('anon', 'manywolf.email_templates', 'select') then
    raise exception 'FALHOU 11: versões ou privilégios de tabela';
  end if;

  raise exception 'OK: B5.3b: access com viewer e agent 42501 e não membro, nulo e inexistente P0002; save created, saved com revisão + 1, revisão concorrente em conflict sem mudar nada, kind fixo, vizinho e arquivado gone, actor de fora 42501, workspace inexistente P0002 primeiro, nomes, tipo, 1 MB e variáveis 22023, viewer 42501; lista com 50 + 2 sem repetir, sem source e html, arquivado fora, cursor inválido 22023, vizinho P0002; get inteiro para o viewer, vizinho e arquivado P0002; archive com viewer e agent 42501, vizinho P0002, true com revisão + 1, de novo false; imagens com path <id>.<ext> sem o workspace, dedupe pelo sha256, outro workspace em linha própria, mark_uploaded, teto de 200 MB com quota sem gravar e o exato aceito, 1 MB, tipo e sha256 22023, viewer 42501; RLS, colunas, sem escrita direta nem DELETE, check do path; bucket público sem policy e sem gravação de authenticated e anon; B5.3b2: mark_uploaded com ator (admin e editor marcam; viewer, sem membership e ator nulo 42501 como a reserva; inexistente P0002; workspace cruzado recusado), arquivado fora da leitura direta, deleted_at, created_by e updated_by fora do SELECT, índice completo de workspace_id, uma versão de cada função; permissões e versões passaram (rollback proposital)';
end
$$;
