-- Audiência só de e-mail na campanha nova (B28, 20270167120000). Antes dela: PENDENTE. Depois:
-- 1) email_audience_tags devolve só as tags com pelo menos 1 contato que receberia o e-mail (e-mail válido, com o
--    consentimento do mesmo e-mail, fora da lista de bloqueio e da revisão da L.19), com a contagem desses contatos;
--    tag só de Instagram (contato sem e-mail), só de bloqueado ou só sem consentimento não aparece;
-- 2) a contagem é a mesma do público da campanha (email_campaign_audience com a tag, veredito eligible);
-- 3) outro workspace: não aparece na lista e chamar com ele dá P0002; viewer e agent 42501; nulo P0002;
-- 4) a lista CSV da campanha: sem a marcação do consentimento, start_contact_import recusa (22023) e nada muda; com a
--    marcação e a origem "importação CSV", a importação começa e guarda a origem;
-- 5) versões, atributos e privilégios (só authenticated executa).
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_w uuid; v_w2 uuid; v_imp uuid; v_imp2 uuid;
  v_t_ok uuid; v_t_ig uuid; v_t_blk uuid; v_t_semc uuid; v_t_rev uuid; v_t_mix uuid; v_t_w2 uuid;
  v_c uuid; v_l jsonb; v_n int; v_st text; v_terms text; v_sha text; v_err text;
  v_ok boolean;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_audience_tags') then
    raise exception 'PENDENTE: audiência de e-mail ainda não aplicada (antes da 20270167120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding)
  values (v_w, v_u, 'lista.csv', repeat('b', 64), 10, 1, '{"email": 0}'::jsonb, 'utf-8') returning id into v_imp;

  insert into manywolf.tags (workspace_id, name) values (v_w, 'clientes') returning id into v_t_ok;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lead-ai-drop') returning id into v_t_ig;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'so-bloqueados') returning id into v_t_blk;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'sem-consentimento') returning id into v_t_semc;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'em-revisao') returning id into v_t_rev;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'mista') returning id into v_t_mix;
  insert into manywolf.tags (workspace_id, name) values (v_w2, 'de-fora') returning id into v_t_w2;

  -- pg_temp.c: contato com e-mail (ou sem), consentimento do mesmo e-mail, bloqueio e revisão, nas tags dadas
  create function pg_temp.c(p_w uuid, p_imp uuid, p_u uuid, p_email text, p_consent boolean, p_blocked boolean,
    p_review boolean, p_tags uuid[]) returns uuid language plpgsql as $f$
  declare v uuid;
  begin
    insert into manywolf.contacts (workspace_id, email, email_review_at, email_review_import_id)
    values (p_w, p_email, case when p_review then now() end, case when p_review then p_imp end) returning id into v;
    if p_consent then
      insert into manywolf.contact_email_consents (workspace_id, contact_id, import_id, source, granted_by, granted_at,
        terms_version, terms_sha256, email)
      values (p_w, v, p_imp, 'importação CSV', p_u, now(), 'v1', repeat('c', 64), p_email);
    end if;
    if p_blocked then
      insert into manywolf.email_suppressions (workspace_id, email, reason) values (p_w, p_email, 'unsubscribed')
      on conflict do nothing;
    end if;
    insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) select p_w, v, t from unnest(p_tags) t;
    return v;
  end $f$;

  -- clientes: 2 que recebem, 1 bloqueado, 1 sem consentimento, 1 em revisão e 1 sem e-mail (Instagram)
  perform pg_temp.c(v_w, v_imp, v_u, v_tag || '1@exemplo.com', true, false, false, array[v_t_ok, v_t_mix]);
  perform pg_temp.c(v_w, v_imp, v_u, v_tag || '2@exemplo.com', true, false, false, array[v_t_ok]);
  perform pg_temp.c(v_w, v_imp, v_u, v_tag || '3@exemplo.com', true, true, false, array[v_t_ok, v_t_blk]);
  perform pg_temp.c(v_w, v_imp, v_u, v_tag || '4@exemplo.com', false, false, false, array[v_t_ok, v_t_semc]);
  perform pg_temp.c(v_w, v_imp, v_u, v_tag || '5@exemplo.com', true, false, true, array[v_t_ok, v_t_rev]);
  perform pg_temp.c(v_w, v_imp, v_u, null, false, false, false, array[v_t_ok, v_t_ig, v_t_mix]);
  -- consentimento de outro e-mail (o contato trocou de e-mail): não conta
  v_c := pg_temp.c(v_w, v_imp, v_u, v_tag || '6@exemplo.com', false, false, false, array[v_t_semc]);
  insert into manywolf.contact_email_consents (workspace_id, contact_id, import_id, source, granted_by, granted_at,
    terms_version, terms_sha256, email)
  values (v_w, v_c, v_imp, 'importação CSV', v_u, now(), 'v1', repeat('c', 64), v_tag || 'antigo@exemplo.com');
  -- outro workspace: um contato que receberia, na tag de lá
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding)
  values (v_w2, v_u, 'lista.csv', repeat('b', 64), 10, 1, '{"email": 0}'::jsonb, 'utf-8') returning id into v_imp2;
  perform pg_temp.c(v_w2, v_imp2, v_u, v_tag || '9@exemplo.com', true, false, false, array[v_t_w2]);

  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_l := manywolf.email_audience_tags(v_w);
  reset role;

  -- 1) só clientes (2) e mista (1), pelo nome; nada de Instagram, bloqueado, sem consentimento, revisão ou de fora
  if v_l is distinct from jsonb_build_array(
       jsonb_build_object('id', v_t_ok, 'name', 'clientes', 'contatos', 2),
       jsonb_build_object('id', v_t_mix, 'name', 'mista', 'contatos', 1)) then
    raise exception 'FALHOU 1: lista de tags: %', v_l;
  end if;

  -- 2) a contagem é a do público da campanha com a tag
  select count(*) into v_n from manywolf.email_campaign_audience(v_w, array[v_t_ok], null) a where a.verdict = 'eligible';
  if v_n <> 2 then raise exception 'FALHOU 2: público da campanha com a tag clientes: %', v_n; end if;

  -- 3) outro workspace, nulo, viewer e agent
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform manywolf.email_audience_tags(v_w2);
    raise exception 'FALHOU 3: outro workspace leu as tags';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.email_audience_tags(null);
    raise exception 'FALHOU 3: workspace nulo';
  exception when sqlstate 'P0002' then null;
  end;
  reset role;
  foreach v_st in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_st where m.workspace_id = v_w and m.user_id = v_u;
    set local role authenticated;
    begin
      perform manywolf.email_audience_tags(v_w);
      raise exception 'FALHOU 3: % leu as tags', v_st;
    exception when sqlstate '42501' then null;
    end;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;

  -- 4) a lista CSV: sem a marcação, recusa e nada muda; com ela e a origem "importação CSV", começa
  select t.version, encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms, v_sha
  from manywolf.consent_terms t order by t.created_at desc limit 1;
  if v_terms is null then raise exception 'FALHOU 4: nenhum texto de consentimento'; end if;
  set local role authenticated;
  begin
    perform manywolf.start_contact_import(v_imp, 'importação CSV', false, v_terms, v_sha);
    raise exception 'FALHOU 4: importação sem a marcação começou';
  exception when sqlstate '22023' then
    get stacked diagnostics v_err = message_text;
  end;
  reset role;
  if v_err <> 'Confirme que os contatos autorizaram receber seus e-mails.' then
    raise exception 'FALHOU 4: mensagem sem a marcação: %', v_err;
  end if;
  select i.status into v_st from manywolf.contact_imports i where i.id = v_imp;
  if v_st <> 'previewed' then raise exception 'FALHOU 4: importação mudou sem a marcação: %', v_st; end if;
  set local role authenticated;
  v_st := manywolf.start_contact_import(v_imp, 'importação CSV', true, v_terms, v_sha);
  reset role;
  select i.consent_source = 'importação CSV' and i.consented_by = v_u and i.consented_at is not null into v_ok
  from manywolf.contact_imports i where i.id = v_imp;
  if v_st <> 'running' or not v_ok then raise exception 'FALHOU 4: com a marcação: % %', v_st, v_ok; end if;

  -- 5) versões, atributos e privilégios
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'email_audience_tags' and p.prosecdef
    and p.proconfig @> array['search_path=""'] and p.provolatile = 's';
  if v_n <> 1 or (select count(*) from pg_catalog.pg_proc p where p.proname = 'email_audience_tags') <> 1 then
    raise exception 'FALHOU 5: versões ou atributos da email_audience_tags: %', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.email_audience_tags(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_audience_tags(uuid)', 'execute') then
    raise exception 'FALHOU 5: privilégios da email_audience_tags';
  end if;

  raise exception 'OK: B28: tags da audiência só com contato que recebe e-mail (consentimento do mesmo e-mail, fora do bloqueio e da revisão), com a contagem igual ao público da campanha; Instagram, bloqueado, sem consentimento e outro workspace fora; P0002, 42501; importação sem a marcação recusada sem mudar nada e com a origem importação CSV gravada; versões e privilégios (rollback proposital)';
end
$$;
