-- Relatório do e-mail igual ao do WhatsApp (B32, 20270171120000). Antes dela: PENDENTE. Depois:
-- 1) email_campaign_summary: enviados, entregues, abertos (únicos), cliques (contatos), descadastros, devoluções e
--    spam; as 3 taxas com 1 casa (null sem denominador); cliques por link (domínio sem caixa e caminho; o webhook já
--    guarda o link sem query nem fragmento); todo membro lê; outro workspace e nulo P0002;
-- 2) email_campaign_link_create: token de 43 caracteres (B39, 20270177120000: ou o código de 12), só o sha256 guardado, prazo de 1 a 90 dias; campanha que não
--    começou e prazo fora 22023; viewer 42501; de fora P0002;
-- 3) wa_results_link_open com o hash: tipo 'email', os mesmos números, o nome da campanha e os links pela
--    redact_contact; nenhum nome, e-mail ou id de contato na resposta; vence_em;
-- 4) email_campaign_links_list sem token nem hash; desligado pela wa_results_link_revoke: a lista mostra desligado e o
--    link não abre; vencido não abre;
-- 5) o check do tipo: 'campaign' e 'report' com email_campaign_id recusam (23514);
-- 6) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_w uuid; v_w2 uuid; v_t uuid; v_c uuid; v_c0 uuid; v_cdraft uuid; v_cf uuid; v_tf uuid;
  v_r jsonb; v_got jsonb := '{}'; v_e jsonb := '{}'; v_n int; v_token text; v_link uuid; v_hash text;
  v_rec uuid[]; v_txt text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_campaign_summary') then
    raise exception 'PENDENTE: relatório do e-mail ainda não aplicado (antes da 20270171120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário com e-mail em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w, 'B32', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_t;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w2, 'B32', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_tf;
  -- a campanha com o e-mail de um contato no nome (a resposta pública oculta)
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at,
    finished_at)
  values (v_w, 'Oferta para ana.isca@x.com', v_t, 'Oi', 'done', now() - interval '2 days', now() - interval '2 days',
    now() - interval '1 day') returning id into v_c;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_w, 'Vazia', v_t, 'Oi', 'sending', now() - interval '1 hour', now() - interval '1 hour') returning id into v_c0;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, status)
  values (v_w, 'Rascunho', v_t, 'draft') returning id into v_cdraft;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_w2, 'De fora', v_tf, 'Oi', 'sending', now() - interval '1 hour', now() - interval '1 hour')
  returning id into v_cf;
  -- 7 destinatários: r1 entregue, aberto 3 vezes, clicou e descadastrou; r2 entregue e aberto; r3 devolvido; r4
  -- entregue e spam; r5 na fila; r6 entregue; r7 enviado, sem entrega, spam
  with c as (
    insert into manywolf.contacts (workspace_id, name, email)
    select v_w, 'Isca Pessoa ' || g, 'isca' || g || '@x.com' from generate_series(1, 7) g returning id, email)
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, claimed_at, sent_at, delivered_at, opened_at, clicked_at, unsubscribed_at,
    open_count, click_count)
  select v_c, v_w, c.id, c.email,
    case n when 3 then 'bounced' when 4 then 'complained' when 7 then 'complained' when 5 then 'queued' else 'sent' end,
    case when n <> 5 then 1 end, case when n <> 5 then n - 1 end, md5(c.id::text) || md5(v_tag),
    case when n <> 5 then now() end, case when n <> 5 then now() end,
    case when n in (1, 2, 4, 6) then now() end, case when n in (1, 2) then now() end, case when n = 1 then now() end,
    case when n = 1 then now() end, case n when 1 then 3 when 2 then 1 else 0 end, case when n = 1 then 4 else 0 end
  from (select c.*, row_number() over (order by c.email) as n from c) c;
  select array_agg(r.id order by r.email) into v_rec from manywolf.email_campaign_recipients r where r.campaign_id = v_c;
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, link_url)
  select v_w, v_c, v_rec[1], 'clicked', now(), v_tag || '-' || x.i, x.u
  from (values (1, 'https://loja.com/oferta'), (2, 'https://LOJA.com/oferta'),
               (3, 'https://loja.com/oferta'), (4, 'http://outra.com.br'),
               (5, 'https://loja.com/u/ana.isca@x.com')) x(i, u);

  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);

  -- 1) o painel
  set local role authenticated;
  v_r := manywolf.email_campaign_summary(v_w, v_c);
  v_got := jsonb_build_object('vazia', manywolf.email_campaign_summary(v_w, v_c0));
  reset role;
  if v_r is distinct from '{"enviados": 6, "entregues": 4, "taxa_entrega": 66.7, "abertos": 2, "taxa_abertura": 50.0,
       "cliques": 1, "taxa_clique": 25.0, "descadastros": 1, "devolucoes": 1, "spam": 2,
       "links": [{"link": "loja.com/oferta", "cliques": 3}, {"link": "loja.com/u/ana.isca@x.com", "cliques": 1},
                 {"link": "outra.com.br", "cliques": 1}]}'::jsonb
     or v_got -> 'vazia' is distinct from '{"enviados": 0, "entregues": 0, "taxa_entrega": null, "abertos": 0,
       "taxa_abertura": null, "cliques": 0, "taxa_clique": null, "descadastros": 0, "devolucoes": 0, "spam": 0,
       "links": []}'::jsonb then
    raise exception 'FALHOU 1: painel % %', v_r, v_got;
  end if;
  v_e := '{}';
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  if manywolf.email_campaign_summary(v_w, v_c) ->> 'enviados' <> '6' then
    raise exception 'FALHOU 1: viewer não leu';
  end if;
  begin perform manywolf.email_campaign_summary(v_w2, v_cf);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate); end;
  begin perform manywolf.email_campaign_summary(v_w, v_cf);
  exception when others then v_e := v_e || jsonb_build_object('cruzado', sqlstate); end;
  begin perform manywolf.email_campaign_summary(null, v_c);
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate); end;
  -- 2) gerar: viewer 42501
  begin perform manywolf.email_campaign_link_create(v_c, 30);
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate); end;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_u;
  set local role authenticated;
  begin perform manywolf.email_campaign_link_create(v_cdraft, 30);
  exception when others then v_e := v_e || jsonb_build_object('rascunho', sqlstate); end;
  begin perform manywolf.email_campaign_link_create(v_c, 0);
  exception when others then v_e := v_e || jsonb_build_object('dias0', sqlstate); end;
  begin perform manywolf.email_campaign_link_create(v_c, 91);
  exception when others then v_e := v_e || jsonb_build_object('dias91', sqlstate); end;
  begin perform manywolf.email_campaign_link_create(v_cf, 30);
  exception when others then v_e := v_e || jsonb_build_object('gerar_fora', sqlstate); end;
  v_r := manywolf.email_campaign_link_create(v_c, 7);
  reset role;
  if v_e is distinct from '{"fora": "P0002", "cruzado": "P0002", "nulo": "P0002", "viewer": "42501",
       "rascunho": "22023", "dias0": "22023", "dias91": "22023", "gerar_fora": "P0002"}'::jsonb then
    raise exception 'FALHOU 2: erros %', v_e;
  end if;
  v_token := v_r ->> 'token';
  v_link := (v_r ->> 'id')::uuid;
  v_hash := encode(sha256(convert_to(v_token, 'UTF8')), 'hex');
  if v_token !~ '^([A-Za-z0-9_-]{43}|[A-Za-z0-9]{12})$'
     or not exists (select 1 from manywolf.wa_results_links l where l.id = v_link and l.kind = 'email'
                    and l.email_campaign_id = v_c and l.workspace_id = v_w and l.token_hash = v_hash
                    and l.created_by = v_u and l.campaign_id is null
                    and l.expires_at between now() + interval '7 days' - interval '1 minute'
                                         and now() + interval '7 days' + interval '1 minute') then
    raise exception 'FALHOU 2: link gravado';
  end if;

  -- 3) abrir
  v_r := manywolf.wa_results_link_open(v_hash);
  v_txt := v_r::text;
  if v_r ->> 'status' <> 'ok' or v_r -> 'resultado' ->> 'tipo' <> 'email'
     or v_r -> 'resultado' -> 'campanha' ->> 'nome' <> 'Oferta para [oculto]'
     or v_r -> 'resultado' -> 'campanha' ->> 'enviada_em' is null or v_r -> 'resultado' ->> 'vence_em' is null
     or v_r -> 'resultado' ->> 'fuso' is null
     or (v_r -> 'resultado') - array['tipo', 'fuso', 'campanha', 'vence_em', 'links']
        is distinct from '{"enviados": 6, "entregues": 4, "taxa_entrega": 66.7, "abertos": 2, "taxa_abertura": 50.0,
          "cliques": 1, "taxa_clique": 25.0, "descadastros": 1, "devolucoes": 1, "spam": 2}'::jsonb
     or v_r -> 'resultado' -> 'links' is distinct from '[{"link": "loja.com/oferta", "cliques": 3},
          {"link": "loja.com/u/[oculto]", "cliques": 1}, {"link": "outra.com.br", "cliques": 1}]'::jsonb
     or v_txt like '%isca%' or v_txt like '%' || v_c::text || '%'
     or exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c
                and (v_txt like '%' || r.id::text || '%' or v_txt like '%' || r.contact_id::text || '%')) then
    raise exception 'FALHOU 3: aberto %', v_r;
  end if;

  -- 4) lista (só os da campanha), desligar e vencer
  set local role authenticated;
  v_r := manywolf.email_campaign_link_create(v_c0, 1);
  v_got := manywolf.email_campaign_links_list(v_c);
  reset role;
  if jsonb_array_length(v_got) <> 1 or v_got -> 0 ->> 'id' <> v_link::text or v_got -> 0 ->> 'status' <> 'ativo'
     or v_got::text like '%' || v_hash || '%' or v_got::text like '%' || v_token || '%'
     or (v_got -> 0) ? 'token' or (v_got -> 0) ? 'token_hash' then
    raise exception 'FALHOU 4: lista %', v_got;
  end if;
  set local role authenticated;
  perform manywolf.wa_results_link_revoke(v_link);
  v_got := manywolf.email_campaign_links_list(v_c);
  reset role;
  if v_got -> 0 ->> 'status' <> 'desligado' or manywolf.wa_results_link_open(v_hash) is not null then
    raise exception 'FALHOU 4: desligado %', v_got;
  end if;
  update manywolf.wa_results_links l set created_at = now() - interval '2 days', expires_at = now() - interval '1 day'
  where l.id = (v_r ->> 'id')::uuid;
  if manywolf.wa_results_link_open(encode(sha256(convert_to(v_r ->> 'token', 'UTF8')), 'hex')) is not null then
    raise exception 'FALHOU 4: vencido abriu';
  end if;

  -- 5) o check do tipo
  v_e := '{}';
  begin
    insert into manywolf.wa_results_links (workspace_id, kind, campaign_id, email_campaign_id, token_hash, expires_at)
    values (v_w, 'campaign', gen_random_uuid(), v_c, repeat('c', 64), now() + interval '1 day');
  exception when others then v_e := v_e || jsonb_build_object('campaign', sqlstate); end;
  begin
    insert into manywolf.wa_results_links (workspace_id, kind, email_campaign_id, report_group_ids, report_campaign_ids,
      report_from, report_to, token_hash, expires_at)
    values (v_w, 'report', v_c, '{}', array[gen_random_uuid()], current_date, current_date, repeat('d', 64),
      now() + interval '1 day');
  exception when others then v_e := v_e || jsonb_build_object('report', sqlstate); end;
  begin
    insert into manywolf.wa_results_links (workspace_id, kind, token_hash, expires_at)
    values (v_w, 'email', repeat('e', 64), now() + interval '1 day');
  exception when others then v_e := v_e || jsonb_build_object('email_sem', sqlstate); end;
  if v_e is distinct from '{"campaign": "23514", "report": "23514", "email_sem": "23514"}'::jsonb then
    raise exception 'FALHOU 5: check %', v_e;
  end if;

  -- 6) versões, atributos e privilégios
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_campaign_stats', 'email_campaign_summary',
    'email_client_report_view', 'email_campaign_link_create', 'email_campaign_links_list', 'wa_results_link_open')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 6 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('email_campaign_stats', 'email_campaign_summary',
                    'email_client_report_view', 'email_campaign_link_create', 'email_campaign_links_list',
                    'wa_results_link_open')) <> 6 then
    raise exception 'FALHOU 6: versões ou atributos: %', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.email_campaign_summary(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_link_create(uuid, int)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_links_list(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_summary(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_link_create(uuid, int)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_links_list(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_stats(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_stats(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_client_report_view(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_client_report_view(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_link_open(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_results_link_open(text)', 'execute') then
    raise exception 'FALHOU 6: privilégios';
  end if;

  raise exception 'OK: B32: painel com enviados, entregues, abertos, cliques, descadastros, devoluções e spam, as 3 taxas e os cliques por link; link do cliente com token de 43 e só o hash, prazo e erros; aberto sem contato e com o nome oculto; lista sem token; desligado e vencido não abrem; check do tipo; versões e privilégios (rollback proposital)';
end
$$;
