-- Apagar modelo de e-mail (B29, 20270168120000). Antes dela: PENDENTE. Depois:
-- 1) modelo em campanha agendada, enviando ou pausada: email_template_archive recusa (22023) com o nome da campanha
--    e nada muda (o modelo segue na lista e na escolha);
-- 2) modelo só em campanha já enviada (done) ou em rascunho, e o da campanha que trocou de modelo: arquiva; some da email_templates_list (a lista
--    e a escolha da campanha nova) e do email_template_get; a campanha enviada continua legível, com o conteúdo enviado
--    pela email_campaign_content (o snapshot do agendamento: assunto, pré-cabeçalho e HTML);
-- 3) outro workspace: P0002 e nada muda; viewer e agent: 42501 e nada muda; repetir devolve false;
-- 4) email_campaign_content: membro de qualquer papel lê; de outro workspace e campanha sem envio (rascunho) P0002;
-- 5) versões, atributos e privilégios (as duas só para authenticated).
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_w uuid; v_w2 uuid;
  v_t1 uuid; v_t2 uuid; v_t3 uuid; v_t4 uuid; v_t5 uuid; v_tf uuid;
  v_c1 uuid; v_c2 uuid; v_cf uuid;
  v_st text; v_err text; v_ok boolean; v_l jsonb; v_x jsonb; v_n int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_template_archive' and p.prosrc like '%B29:%') then
    raise exception 'PENDENTE: apagar modelo de e-mail ainda não aplicado (antes da 20270168120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  create function pg_temp.t(p_w uuid, p_u uuid, p_name text) returns uuid language sql as $f$
    insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
    values (p_w, p_name, 'html', '<p>' || p_name || '</p>', '<p>' || p_name || '</p>', p_name, p_u, p_u) returning id
  $f$;
  v_t1 := pg_temp.t(v_w, v_u, 'Modelo agendado');
  v_t2 := pg_temp.t(v_w, v_u, 'Modelo enviado');
  v_t3 := pg_temp.t(v_w, v_u, 'Modelo rascunho');
  v_t4 := pg_temp.t(v_w, v_u, 'Modelo pausado');
  v_t5 := pg_temp.t(v_w, v_u, 'Modelo novo');
  v_tf := pg_temp.t(v_w2, v_u, 'Modelo de fora');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w, 'Black Friday', v_t1, 'Oferta', 'scheduled', now() + interval '1 day') returning id into v_c1;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, preheader, status, scheduled_at,
    started_at, finished_at)
  values (v_w, 'Boas-vindas', v_t2, 'Bem-vindo', 'Que bom ter você', 'done', now() - interval '2 days',
    now() - interval '2 days', now() - interval '1 day') returning id into v_c2;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    preheader, from_name, from_local, company_address)
  values (v_c2, v_w, v_t2, '<p>Conteúdo enviado</p>', 'Conteúdo enviado', '{}', 'Bem-vindo', 'Que bom ter você', 'Loja',
    'contato', 'Rua 1, 10');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, status)
  values (v_w, 'Rascunho', v_t3, 'draft');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, pause_reason,
    paused_at)
  values (v_w, 'Pausada', v_t4, 'Oi', 'paused', now() - interval '1 hour', 'manual', now());
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w2, 'De fora', v_tf, 'Oi', 'done', now() - interval '1 day') returning id into v_cf;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address)
  values (v_cf, v_w2, v_tf, '<p>de fora</p>', 'de fora', '{}', 'Oi', 'Loja', 'contato', 'Rua 1, 10');

  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);

  -- 1) agendada e pausada recusam com o nome da campanha; nada muda
  set local role authenticated;
  begin
    perform manywolf.email_template_archive(v_t1);
    raise exception 'FALHOU 1: o modelo da campanha agendada foi apagado';
  exception when sqlstate '22023' then
    get stacked diagnostics v_err = message_text;
  end;
  reset role;
  if v_err <> 'Este modelo está na campanha ''Black Friday'', que ainda vai ser enviada. Troque o modelo dela antes de apagar.' then
    raise exception 'FALHOU 1: mensagem: %', v_err;
  end if;
  set local role authenticated;
  begin
    perform manywolf.email_template_archive(v_t4);
    raise exception 'FALHOU 1: o modelo da campanha pausada foi apagado';
  exception when sqlstate '22023' then null;
  end;
  reset role;
  select count(*) into v_n from manywolf.email_templates t where t.id in (v_t1, v_t4) and t.deleted_at is null and t.revision = 1;
  if v_n <> 2 then raise exception 'FALHOU 1: o modelo recusado mudou'; end if;
  -- a campanha que ainda vai sair troca de modelo: agora apaga
  update manywolf.email_campaigns c set template_id = v_t5 where c.id = v_c1;

  -- 2) enviada, rascunho e a que trocou de modelo: arquivam; somem da lista e do get; a enviada continua legível
  set local role authenticated;
  if not manywolf.email_template_archive(v_t2) or not manywolf.email_template_archive(v_t1)
     or not manywolf.email_template_archive(v_t3) then
    raise exception 'FALHOU 2: não arquivou';
  end if;
  v_l := manywolf.email_templates_list(v_w, null);
  if exists (select 1 from jsonb_array_elements(v_l->'items') i where (i->>'id')::uuid in (v_t1, v_t2, v_t3))
     or not exists (select 1 from jsonb_array_elements(v_l->'items') i where (i->>'id')::uuid = v_t5) then
    raise exception 'FALHOU 2: lista depois de apagar: %', v_l;
  end if;
  begin
    perform manywolf.email_template_get(v_t2);
    raise exception 'FALHOU 2: o modelo apagado ainda abre';
  exception when sqlstate 'P0002' then null;
  end;
  v_x := manywolf.email_campaign_content(v_c2);
  reset role;
  if v_x is distinct from jsonb_build_object('subject', 'Bem-vindo', 'preheader', 'Que bom ter você',
       'html', '<p>Conteúdo enviado</p>') then
    raise exception 'FALHOU 2: conteúdo enviado: %', v_x;
  end if;
  select c.status = 'done' and c.template_id = v_t2 into v_ok from manywolf.email_campaigns c where c.id = v_c2;
  if not v_ok then raise exception 'FALHOU 2: a campanha enviada mudou'; end if;

  -- 3) repetir: false; outro workspace: P0002; viewer e agent: 42501; nada muda
  set local role authenticated;
  if manywolf.email_template_archive(v_t2) then raise exception 'FALHOU 3: repetir arquivou de novo'; end if;
  begin
    perform manywolf.email_template_archive(v_tf);
    raise exception 'FALHOU 3: apagou modelo de outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  reset role;
  foreach v_st in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_st where m.workspace_id = v_w and m.user_id = v_u;
    set local role authenticated;
    begin
      perform manywolf.email_template_archive(v_t5);
      raise exception 'FALHOU 3: % apagou', v_st;
    exception when sqlstate '42501' then null;
    end;
    -- 4) todo membro lê o conteúdo enviado
    if manywolf.email_campaign_content(v_c2)->>'html' <> '<p>Conteúdo enviado</p>' then
      raise exception 'FALHOU 4: % não leu o conteúdo enviado', v_st;
    end if;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  select count(*) into v_n from manywolf.email_templates t where t.id in (v_t5, v_tf) and t.deleted_at is null;
  if v_n <> 2 then raise exception 'FALHOU 3: modelo de fora ou do viewer mudou'; end if;

  -- 4) conteúdo: de outro workspace e campanha sem envio (sem snapshot): P0002
  set local role authenticated;
  begin
    perform manywolf.email_campaign_content(v_cf);
    raise exception 'FALHOU 4: leu o conteúdo de outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.email_campaign_content(v_c1);
    raise exception 'FALHOU 4: campanha sem envio devolveu conteúdo';
  exception when sqlstate 'P0002' then null;
  end;
  reset role;

  -- 5) versões, atributos e privilégios
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_template_archive', 'email_campaign_content') and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 2 or (select count(*) from pg_catalog.pg_proc p
                  where p.proname in ('email_template_archive', 'email_campaign_content')) <> 2 then
    raise exception 'FALHOU 5: versões ou atributos: %', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.email_template_archive(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_content(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_template_archive(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_content(uuid)', 'execute') then
    raise exception 'FALHOU 5: privilégios';
  end if;

  raise exception 'OK: B29: modelo em campanha agendada ou pausada não apaga (22023 com o nome da campanha) e nada muda; trocado o modelo, apaga; enviado e rascunho arquivam e somem da lista e do get; a campanha enviada continua legível com o conteúdo enviado; repetir false; outro workspace P0002; viewer e agent 42501; versões e privilégios (rollback proposital)';
end
$$;
