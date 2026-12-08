-- Listas na campanha de e-mail (B31, 20270170120000). Antes dela: PENDENTE. Depois:
-- 1) delete_tag: tag em campanha agendada, enviando ou pausada recusa (22023 com o nome da campanha) e nada muda; em
--    campanha enviada não segura; o rascunho perde a tag (revisão + 1); apagar tira só a tag dos contatos (os contatos
--    ficam);
-- 2) email_campaign_audience_list: só quem receberia (eligible), pelo id do contato, com total e próximo; busca sem
--    caixa no nome e no e-mail, com % literal; outro workspace e nulo P0002; viewer e agent 42501; limite 22023;
-- 3) email_campaign_exclusions_set: troca a lista do rascunho e devolve a contagem; contato de outro workspace é
--    ignorado; revisão velha e campanha agendada PT409 (nada muda); viewer 42501;
-- 4) email_campaign_start: os tirados não entram; a contagem da fila sem eles;
-- 5) email_campaign_exclusions_get: todo membro lê os tirados com nome e e-mail; outro workspace P0002;
-- 6) tabela interna (RLS e sem grant), versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_terms text; v_w uuid; v_w2 uuid; v_d uuid; v_t uuid; v_imp uuid;
  v_tg uuid; v_tg2 uuid; v_tg3 uuid; v_tgx uuid; v_tgd uuid; v_t2 uuid;
  v_ids uuid[]; v_fora uuid;
  v_cs uuid; v_cp uuid; v_cd uuid; v_cdraft uuid; v_cnew uuid; v_cx uuid;
  v_r jsonb; v_got jsonb := '{}'; v_e jsonb := '{}'; v_n int; v_err text; v_rev int; v_st text;
  -- auditoria 15/11 (20270172120000): tirar contatos sobe a revisão e devolve a nova; o teste vale antes e depois
  v_audit boolean := exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                             where n.nspname = 'manywolf' and p.proname = 'email_campaign_exclusions_set'
                               and p.prosrc like '%auditoria 15/11%');
begin
  if to_regclass('manywolf.email_campaign_exclusions') is null then
    raise exception 'PENDENTE: listas na campanha de e-mail ainda não aplicadas (antes da 20270170120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário com e-mail em auth.users para o teste'; end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms from manywolf.consent_terms t
  where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w, 'a-' || v_tag || '.com.br', v_tag || '-rs', 'verified', now()) returning id into v_d;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w, 'B31', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_t;
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w, v_u, 'b31.csv', repeat('a', 64), 100, 5, '{"email": 0}', 'utf-8', 'done',
          'importação CSV', v_u, now(), 'v1', v_terms, 5) returning id into v_imp;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lista-b31') returning id into v_tg;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lista-agendada') returning id into v_tg2;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lista-pausada') returning id into v_tg3;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lista-enviando') returning id into v_tgx;
  insert into manywolf.tags (workspace_id, name) values (v_w, 'lista-enviada') returning id into v_tgd;
  -- 4 que recebem (um com 100% no nome) e 1 sem consentimento, todos na lista-b31
  with c as (
    insert into manywolf.contacts (workspace_id, name, email)
    select v_w, x.n, x.e
    from unnest(array['Ana Souza', 'Bruno 100% Lima', 'Carla', null],
                array['ana@x.com', 'bruno@y.com.br', 'carla@z.com', 'dora@w.com']) x(n, e)
    returning id, email),
  t as (insert into manywolf.contact_tags (workspace_id, contact_id, tag_id)
        select v_w, c.id, g.id from c cross join (values (v_tg), (v_tg2), (v_tg3), (v_tgx)) g(id))
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_w, c.id, v_imp, 'importação CSV', v_u, now(), 'v1', v_terms, c.email from c;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w, 'Sem consentimento', 'semc@x.com')
  returning id into v_fora;
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values (v_w, v_fora, v_tg);
  select array_agg(c.id order by c.id) into v_ids from manywolf.contacts c
  where c.workspace_id = v_w and c.id <> v_fora;
  -- contato de outro workspace (para o set ignorar)
  insert into manywolf.contacts (workspace_id, name, email) values (v_w2, 'De fora', 'fora@x.com')
  returning id into v_cx;

  -- campanhas: agendada (lista-agendada), pausada (lista-pausada), enviando (lista-enviando, via tag_none),
  -- enviada (lista-b31), rascunho (lista-b31)
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, tag_any)
  values (v_w, 'Black Friday', v_t, 'Oi', 'scheduled', now() + interval '1 day', array[v_tg2]) returning id into v_cs;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, tag_any,
    pause_reason, paused_at)
  values (v_w, 'Pausada', v_t, 'Oi', 'paused', now() + interval '1 day', array[v_tg3], 'manual', now())
  returning id into v_cp;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at,
    tag_any, tag_none)
  values (v_w, 'Enviando', v_t, 'Oi', 'sending', now() - interval '1 hour', now() - interval '1 hour', array[v_tg],
    array[v_tgx]);
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at,
    finished_at, tag_any)
  values (v_w, 'Enviada', v_t, 'Oi', 'done', now() - interval '2 days', now() - interval '2 days',
    now() - interval '1 day', array[v_tg, v_tgd]) returning id into v_cd;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, tag_any, tag_none)
  values (v_w, 'Rascunho', v_t, 'Oi', 'draft', array[v_tg, v_tg2], array[v_tg2]) returning id into v_cdraft;

  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);

  -- 1) apagar tag
  v_e := '{}';
  foreach v_r in array array[to_jsonb(v_tg2), to_jsonb(v_tg3), to_jsonb(v_tgx)] loop
    set local role authenticated;
    begin
      perform manywolf.delete_tag((v_r #>> '{}')::uuid);
      v_e := v_e || jsonb_build_object(v_r #>> '{}', 'apagou');
    exception when sqlstate '22023' then
      get stacked diagnostics v_err = message_text;
      v_e := v_e || jsonb_build_object(v_r #>> '{}', v_err);
    end;
    reset role;
  end loop;
  if v_e is distinct from jsonb_build_object(
       v_tg2, 'Esta tag está na campanha "Black Friday", que está agendada ou em envio. Espere o envio terminar ou cancele a campanha antes de apagar.',
       v_tg3, 'Esta tag está na campanha "Pausada", que está agendada ou em envio. Espere o envio terminar ou cancele a campanha antes de apagar.',
       v_tgx, 'Esta tag está na campanha "Enviando", que está agendada ou em envio. Espere o envio terminar ou cancele a campanha antes de apagar.')
     or (select count(*) from manywolf.tags g where g.id in (v_tg2, v_tg3, v_tgx)) <> 3
     or (select count(*) from manywolf.contact_tags ct where ct.tag_id in (v_tg2, v_tg3, v_tgx)) <> 12 then
    raise exception 'FALHOU 1: recusa %', v_e;
  end if;
  -- cancelada a agendada, a lista-agendada sai; o rascunho perde a tag (no tag_any e no tag_none); a da enviada sai;
  -- os contatos ficam
  update manywolf.email_campaigns c set status = 'canceled' where c.id = v_cs;
  select c.revision into v_rev from manywolf.email_campaigns c where c.id = v_cdraft;
  set local role authenticated;
  perform manywolf.delete_tag(v_tg2);
  perform manywolf.delete_tag(v_tgd);
  reset role;
  v_got := jsonb_build_object('tags', (select count(*) from manywolf.tags g where g.id in (v_tg2, v_tgd)),
    'vinculos', (select count(*) from manywolf.contact_tags ct where ct.tag_id = v_tg2),
    'contatos', (select count(*) from manywolf.contacts c where c.workspace_id = v_w),
    'rascunho', (select jsonb_build_object('any', c.tag_any, 'none', c.tag_none, 'rev', c.revision - v_rev)
                 from manywolf.email_campaigns c where c.id = v_cdraft));
  if v_got is distinct from jsonb_build_object('tags', 0, 'vinculos', 0, 'contatos', 5,
       'rascunho', jsonb_build_object('any', jsonb_build_array(v_tg), 'none', '[]'::jsonb, 'rev', 1)) then
    raise exception 'FALHOU 1: apagar %', v_got;
  end if;
  if (select c.tag_any from manywolf.email_campaigns c where c.id = v_cd) is distinct from array[v_tg, v_tgd] then
    raise exception 'FALHOU 1: a campanha enviada mudou';
  end if;

  -- 2) quem receberia
  set local role authenticated;
  v_r := manywolf.email_campaign_audience_list(v_w, array[v_tg], null, null, 2, null);
  v_got := jsonb_build_object('p1', v_r);
  v_r := manywolf.email_campaign_audience_list(v_w, array[v_tg], null, null, 2, (v_r ->> 'proximo')::uuid);
  v_got := v_got || jsonb_build_object('p2', v_r,
    'busca_pct', manywolf.email_campaign_audience_list(v_w, array[v_tg], null, '100%', 50, null) -> 'total',
    'busca_pct_falsa', manywolf.email_campaign_audience_list(v_w, array[v_tg], null, 'a%a', 50, null) -> 'total',
    'busca_email', manywolf.email_campaign_audience_list(v_w, array[v_tg], null, '  CARLA@Z ', 50, null) -> 'total',
    'sem_tag', manywolf.email_campaign_audience_list(v_w, null, null, null, 50, null) -> 'total');
  reset role;
  if v_got -> 'p1' -> 'total' <> '4' or jsonb_array_length(v_got -> 'p1' -> 'contatos') <> 2
     or v_got -> 'p1' -> 'contatos' -> 0 ->> 'contact_id' <> v_ids[1]::text
     or v_got -> 'p2' -> 'contatos' -> 1 ->> 'contact_id' <> v_ids[4]::text
     or v_got -> 'p2' -> 'proximo' <> 'null'::jsonb
     or not exists (select 1 from jsonb_array_elements((v_got -> 'p1' -> 'contatos') || (v_got -> 'p2' -> 'contatos')) x
                    where x ->> 'nome' = 'Ana Souza' and x ->> 'email' = 'ana@x.com')
     or exists (select 1 from jsonb_array_elements((v_got -> 'p1' -> 'contatos') || (v_got -> 'p2' -> 'contatos')) x
                where x ->> 'email' = 'semc@x.com')
     or v_got ->> 'busca_pct' <> '1' or v_got ->> 'busca_pct_falsa' <> '0' or v_got ->> 'busca_email' <> '1'
     or v_got ->> 'sem_tag' <> '4' then
    raise exception 'FALHOU 2: lista %', v_got;
  end if;
  v_e := '{}';
  set local role authenticated;
  begin perform manywolf.email_campaign_audience_list(v_w2, null, null, null, 50, null);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate); end;
  begin perform manywolf.email_campaign_audience_list(null, null, null, null, 50, null);
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate); end;
  begin perform manywolf.email_campaign_audience_list(v_w, null, null, null, 101, null);
  exception when others then v_e := v_e || jsonb_build_object('limite', sqlstate); end;
  begin perform manywolf.email_campaign_audience_list(v_w, null, null, repeat('a', 101), 50, null);
  exception when others then v_e := v_e || jsonb_build_object('busca', sqlstate); end;
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  begin perform manywolf.email_campaign_audience_list(v_w, null, null, null, 50, null);
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate); end;
  begin perform manywolf.email_campaign_exclusions_set(v_cdraft, (select c.revision from manywolf.email_campaigns c
                                                                  where c.id = v_cdraft), array[v_ids[1]]);
  exception when others then v_e := v_e || jsonb_build_object('set_viewer', sqlstate); end;
  v_got := manywolf.email_campaign_exclusions_get(v_cdraft);
  reset role;
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  begin perform manywolf.email_campaign_audience_list(v_w, null, null, null, 50, null);
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate); end;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  if v_e is distinct from '{"fora": "P0002", "nulo": "P0002", "limite": "22023", "busca": "22023", "viewer": "42501",
       "set_viewer": "42501", "agent": "42501"}'::jsonb or v_got is distinct from '{"excluidos": []}'::jsonb then
    raise exception 'FALHOU 2: erros % %', v_e, v_got;
  end if;

  -- 3) tirar contatos do rascunho
  select c.revision into v_rev from manywolf.email_campaigns c where c.id = v_cdraft;
  set local role authenticated;
  v_r := manywolf.email_campaign_exclusions_set(v_cdraft, v_rev, array[v_ids[1], v_ids[2], v_cx]);
  v_got := jsonb_build_object('set1', v_r);
  v_r := manywolf.email_campaign_exclusions_set(v_cdraft, coalesce((v_r ->> 'revision')::int, v_rev),
    array[v_ids[2], v_ids[3]]);
  v_got := v_got || jsonb_build_object('set2', v_r);
  v_e := '{}';
  begin perform manywolf.email_campaign_exclusions_set(v_cdraft, v_rev - 1, array[v_ids[1]]);
  exception when others then v_e := v_e || jsonb_build_object('revisao', sqlstate); end;
  begin perform manywolf.email_campaign_exclusions_set(v_cs, (select c.revision from manywolf.email_campaigns c
                                                              where c.id = v_cs), array[v_ids[1]]);
  exception when others then v_e := v_e || jsonb_build_object('cancelada', sqlstate); end;
  reset role;
  if v_got is distinct from (case when v_audit
       then jsonb_build_object('set1', jsonb_build_object('excluidos', 2, 'revision', v_rev + 1),
                               'set2', jsonb_build_object('excluidos', 2, 'revision', v_rev + 2))
       else '{"set1": {"excluidos": 2}, "set2": {"excluidos": 2}}'::jsonb end)
     or v_e is distinct from '{"revisao": "PT409", "cancelada": "PT409"}'::jsonb
     or (select array_agg(e.contact_id order by e.contact_id) from manywolf.email_campaign_exclusions e
         where e.campaign_id = v_cdraft) is distinct from array[v_ids[2], v_ids[3]]
     or (select c.revision from manywolf.email_campaigns c where c.id = v_cdraft)
        <> v_rev + (case when v_audit then 2 else 0 end) then
    raise exception 'FALHOU 3: tirar % %', v_got, v_e;
  end if;

  -- 4) agendada não muda mais; no início, os tirados não entram
  update manywolf.email_campaigns c set status = 'scheduled', scheduled_at = now() - interval '1 minute'
  where c.id = v_cdraft;
  set local role authenticated;
  begin perform manywolf.email_campaign_exclusions_set(v_cdraft, (select c.revision from manywolf.email_campaigns c
                                                                  where c.id = v_cdraft), '{}');
  exception when others then v_e := v_e || jsonb_build_object('agendada', sqlstate); end;
  reset role;
  v_r := manywolf.email_campaign_start(v_cdraft);
  select jsonb_object_agg(r.contact_id, r.status) into v_got from manywolf.email_campaign_recipients r
  where r.campaign_id = v_cdraft;
  if v_e ->> 'agendada' is distinct from 'PT409' or v_r ->> 'queued' <> '2'
     or v_got is distinct from jsonb_build_object(v_ids[1], 'queued', v_ids[4], 'queued', v_fora, 'skipped_consent')
     or (select count(*) from manywolf.email_campaign_exclusions e where e.campaign_id = v_cdraft) <> 2 then
    raise exception 'FALHOU 4: início % %', v_r, v_got;
  end if;

  -- 5) os tirados: todo membro lê; outro workspace P0002
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  v_got := manywolf.email_campaign_exclusions_get(v_cdraft);
  reset role;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w2, 'Fora', 'html', '<p>f</p>', '<p>f</p>', 'f', v_u, v_u) returning id into v_t2;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, status)
  values (v_w2, 'De fora', v_t2, 'draft') returning id into v_cnew;
  set local role authenticated;
  begin perform manywolf.email_campaign_exclusions_get(v_cnew);
  exception when others then v_st := sqlstate; end;
  reset role;
  if v_got is distinct from jsonb_build_object('excluidos', (
       select jsonb_agg(jsonb_build_object('contact_id', c.id, 'nome', c.name, 'email', c.email)
                        order by c.name nulls last, c.email, c.id)
       from manywolf.contacts c where c.id in (v_ids[2], v_ids[3])))
     or v_st is distinct from 'P0002' then
    raise exception 'FALHOU 5: tirados % %', v_got, v_st;
  end if;

  -- 6) tabela interna, versões, atributos e privilégios
  if not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.email_campaign_exclusions'::regclass)
     or has_table_privilege('authenticated', 'manywolf.email_campaign_exclusions', 'select')
     or has_table_privilege('anon', 'manywolf.email_campaign_exclusions', 'select') then
    raise exception 'FALHOU 6: tabela';
  end if;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('delete_tag', 'email_campaign_start', 'email_campaign_audience_list',
    'email_campaign_exclusions_set', 'email_campaign_exclusions_get') and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 5 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('delete_tag', 'email_campaign_start',
                    'email_campaign_audience_list', 'email_campaign_exclusions_set',
                    'email_campaign_exclusions_get')) <> 5 then
    raise exception 'FALHOU 6: versões ou atributos: %', v_n;
  end if;
  if not has_function_privilege('authenticated',
         'manywolf.email_campaign_audience_list(uuid, uuid[], uuid[], text, int, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_exclusions_set(uuid, int, uuid[])', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_exclusions_get(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_exclusions_set(uuid, int, uuid[])', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_audience_list(uuid, uuid[], uuid[], text, int, uuid)',
                               'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_exclusions_get(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.delete_tag(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_start(uuid)', 'execute') then
    raise exception 'FALHOU 6: privilégios';
  end if;

  raise exception 'OK: B31: tag em campanha agendada, pausada ou enviando não apaga (22023 com o nome); apagar tira só a tag e o rascunho perde a tag; quem receberia paginado e com busca; tirados só no rascunho (PT409 depois); o início sem os tirados; todo membro lê os tirados; tabela interna, versões e privilégios (rollback proposital)';
end
$$;
