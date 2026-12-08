-- Rodapé com a frase do motivo por workspace (B5.4h, 20261122120000). Antes dela: PENDENTE. Depois:
-- email_sender_footer_save na ordem P0002 (workspace sem o usuário, nulo) → 42501 (editor) → 22023 (curta, longa,
-- quebra de linha, tab, < >, http, https, www, ://, domínio, e-mail) → 22023 sem remetente e endereço; nenhuma recusa
-- grava; a válida grava com trim e devolve a frase; vazio volta a null; o check da tabela recusa link e quebra de linha
-- mesmo fora da RPC (23514); o agendamento congela a frase e o nome do workspace no snapshot e trocar os dois depois
-- não muda o snapshot; o payload devolve os congelados e, no snapshot antigo, null nos dois; o envio de teste segue a
-- regra da B5.4d: rascunho com a frase e o nome atuais (null quando não há frase); agendada com os congelados, mesmo
-- depois de a frase e o nome do workspace mudarem; snapshot antigo com null e o nome atual; privilégios (só
-- authenticated executa a RPC), uma
-- versão de cada, SECURITY DEFINER e search_path vazio. Usa um usuário que já existe em auth.users (nada é criado no
-- auth). O gate muda só dentro da transação, desfeita no fim. Cada chamada guarda o resultado numa variável; a leitura
-- vem no comando seguinte. A RPC e o agendamento rodam como authenticated; o resto, como postgres (dono).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid;
  v_d1 uuid; v_t1 uuid;
  c_sched uuid; c_draft uuid; c_old uuid;
  v_tz text := 'America/Recife';
  v_reason text := 'Você está nesta lista porque comprou na Loja do Bairro.';
  v_r text; v_r2 text; v_r3 text;
  v_j jsonb; v_j2 jsonb; v_j3 jsonb; v_j4 jsonb; v_j5 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_bad text[] := array[
    'curta',
    repeat('a', 301),
    E'Linha um da frase\nlinha dois da frase',
    E'Frase com\ttabulação no meio',
    'Frase com <b>negrito</b> no meio',
    'Veja http//sem dois pontos http: aqui',
    'Acesse https://loja.com agora mesmo',
    'Acesse WWW.LOJA agora mesmo',
    'Endereço ftp://arquivo qualquer',
    'Visite loja.com.br para saber mais',
    'Fale com contato@loja.com.br sempre'];
  v_n int;
  v_txt text;
  v_rule text := '22023 O motivo do rodapé precisa ter de 10 a 300 caracteres, em uma linha, sem link nem endereço de site e sem os sinais < e >.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_sender_footer_save') then
    raise exception 'PENDENTE: rodapé personalizado ainda não aplicado (antes da 20261122120000)';
  end if;
  -- B23c (12/11): a trava no ar pode estar released (a Wolf foi ligada em 12/11) e o agendamento do teste não tem
  -- liberação; o teste fecha a trava dentro da própria transação (o raise final desfaz)
  perform manywolf.email_send_gate_set('closed');
  select u.id into v_u from auth.users u where u.email is not null and btrim(u.email) <> '' order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: precisa de 1 usuário com e-mail em auth.users'; end if;

  -- 0) montagem, como postgres. u: admin de w1 e de w3, editor de w2. w1 com domínio verificado, modelo, remetente e
  -- 3 campanhas (rascunho a agendar, rascunho e uma agendada com snapshot antigo, sem os campos novos); w2 com
  -- remetente; w3 sem remetente
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role) values
    (v_w1, v_u, 'admin'), (v_w2, v_u, 'editor'), (v_w3, v_u, 'admin');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>oi</p>', '<p>oi</p>', 'oi', v_u, v_u) returning id into v_t1;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values
    (v_w1, 'Loja 1', 'Rua A, 1'), (v_w2, 'Loja 2', 'Rua B, 2');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Agendar', v_t1, 'Promo')
  returning id into c_sched;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Rascunho', v_t1, 'Promo')
  returning id into c_draft;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w1, 'Antiga', v_t1, 'Promo', 'scheduled', now() + interval '1 day') returning id into c_old;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (c_old, v_w1, v_t1, '<p>velho</p>', 'velho', '{}', 'Promo', 'Loja 1', 'contato', 'Rua A, 1', v_d1);

  -- 1) recusas: P0002, 42501, cada frase inválida 22023, sem remetente 22023; nada gravado
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_sender_footer_save(gen_random_uuid(), v_reason); v_e := v_e || '{"de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('de_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_sender_footer_save(null, v_reason); v_e := v_e || '{"ws_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ws_nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_sender_footer_save(v_w2, v_reason); v_e := v_e || '{"editor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('editor', sqlstate || ' ' || sqlerrm); end;
  for i in 1 .. cardinality(v_bad) loop
    begin perform manywolf.email_sender_footer_save(v_w1, v_bad[i]); v_e := v_e || jsonb_build_object('bad' || i, 'ok');
    exception when others then v_e := v_e || jsonb_build_object('bad' || i, sqlstate || ' ' || sqlerrm); end;
  end loop;
  begin perform manywolf.email_sender_footer_save(v_w3, v_reason); v_e := v_e || '{"sem_remetente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_remetente', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('de_fora', 'P0002 Workspace não encontrado.',
       'ws_nulo', 'P0002 Workspace não encontrado.', 'editor', '42501 Só o admin do workspace pode editar o rodapé.',
       'bad1', v_rule, 'bad2', v_rule, 'bad3', v_rule, 'bad4', v_rule, 'bad5', v_rule, 'bad6', v_rule, 'bad7', v_rule,
       'bad8', v_rule, 'bad9', v_rule, 'bad10', v_rule, 'bad11', v_rule,
       'sem_remetente', '22023 Cadastre o nome do remetente e o endereço da empresa antes de personalizar o rodapé.')
     or exists (select 1 from manywolf.email_sender_settings s where s.workspace_id in (v_w1, v_w2, v_w3)
                and s.footer_reason is not null)
     or exists (select 1 from manywolf.email_sender_settings s where s.workspace_id = v_w3) then
    raise exception 'FALHOU 1: recusas %', v_e;
  end if;

  -- 2) válida: grava com trim (espaço, quebra e tab nas pontas) e devolve a frase; vazio volta a null; de novo a frase
  set local role authenticated;
  v_r := manywolf.email_sender_footer_save(v_w1, E'  \n' || v_reason || E'\t ');
  v_r2 := manywolf.email_sender_footer_save(v_w1, E'  \n ');
  reset role;
  select s.footer_reason into v_txt from manywolf.email_sender_settings s where s.workspace_id = v_w1;
  set local role authenticated;
  v_r3 := manywolf.email_sender_footer_save(v_w1, v_reason);
  reset role;
  if v_r is distinct from v_reason or v_r2 is not null or v_txt is not null or v_r3 is distinct from v_reason
     or not exists (select 1 from manywolf.email_sender_settings s where s.workspace_id = v_w1
                    and s.footer_reason = v_reason and s.updated_by = v_u
                    and s.from_name = 'Loja 1' and s.company_address = 'Rua A, 1') then
    raise exception 'FALHOU 2: válida % % % %', v_r, v_r2, v_txt, v_r3;
  end if;

  -- 3) o check da tabela vale fora da RPC: link, quebra de linha e curta → 23514
  v_e := '{}'::jsonb;
  begin update manywolf.email_sender_settings set footer_reason = 'Visite loja.com.br para saber mais' where workspace_id = v_w2;
    v_e := v_e || '{"link": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('link', sqlstate); end;
  begin update manywolf.email_sender_settings set footer_reason = E'Linha um da frase\nlinha dois' where workspace_id = v_w2;
    v_e := v_e || '{"quebra": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('quebra', sqlstate); end;
  begin update manywolf.email_sender_settings set footer_reason = 'curta' where workspace_id = v_w2;
    v_e := v_e || '{"curta": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('curta', sqlstate); end;
  if v_e is distinct from '{"link": "23514", "quebra": "23514", "curta": "23514"}'::jsonb then
    raise exception 'FALHOU 3: check da tabela %', v_e;
  end if;

  -- 4) agendar congela a frase e o nome; trocar os dois depois não muda o snapshot
  set local role authenticated;
  v_j := manywolf.email_campaign_schedule(c_sched, 1, (now() + interval '1 hour') at time zone v_tz, v_tz);
  reset role;
  update manywolf.workspaces set name = v_tag || '_renomeado' where id = v_w1;
  set local role authenticated;
  v_r := manywolf.email_sender_footer_save(v_w1, 'Frase nova depois do agendamento da campanha.');
  reset role;
  if (v_j->>'revision')::int <> 2
     or not exists (select 1 from manywolf.email_campaign_snapshots s where s.campaign_id = c_sched
                    and s.footer_reason = v_reason and s.workspace_name = v_tag || '_w1') then
    raise exception 'FALHOU 4: congelado no agendamento % %', v_j, v_r;
  end if;

  -- 5) payload: os congelados; snapshot antigo, null nos dois (lotes fechados, só para montar o payload)
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key, state)
  values (c_sched, 1, v_w1, 'mw-camp-' || c_sched || '-1', 'sent'), (c_old, 1, v_w1, 'mw-camp-' || c_old || '-1', 'sent');
  v_j := manywolf.email_campaign_batch_payload(c_sched, 1, 'claimed');
  v_j2 := manywolf.email_campaign_batch_payload(c_old, 1, 'claimed');
  if v_j->>'footer_reason' is distinct from v_reason or v_j->>'workspace_name' is distinct from v_tag || '_w1'
     or not (v_j2 ? 'footer_reason' and v_j2 ? 'workspace_name')
     or v_j2->'footer_reason' <> 'null'::jsonb or v_j2->'workspace_name' <> 'null'::jsonb
     or v_j->>'company_address' <> 'Rua A, 1' then
    raise exception 'FALHOU 5: payload % %', v_j - 'html' - 'text', v_j2 - 'html' - 'text';
  end if;

  -- 6) envio de teste (regra da B5.4d): rascunho com a frase e o nome atuais; agendada com os congelados no snapshot,
  -- mesmo com a frase e o nome do workspace já trocados (passo 4) e depois com a frase apagada; snapshot antigo com
  -- null e o nome atual; rascunho sem frase, null
  -- B23 (20270136120000): o open deixou de existir; com ela, released (sem ela, open como antes)
  perform manywolf.email_send_gate_set(case when to_regclass('manywolf.email_send_releases') is null then 'open'
    else 'released' end);
  -- auditoria 15/11 (20270172120000): o envio de teste exige o workspace liberado; libera os do teste (com a B23 e
  -- sem a correção, liberar não muda nada aqui)
  if to_regclass('manywolf.email_send_releases') is not null then
    perform manywolf.email_send_release(w.id, v_u) from manywolf.workspaces w
    where w.name like '%' || v_tag || '%' and not exists (
      select 1 from manywolf.email_send_releases r where r.workspace_id = w.id and r.revoked_at is null);
  end if;
  v_j := manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]);
  v_j2 := manywolf.email_campaign_test_prepare(v_u, c_sched, array[v_u]);
  update manywolf.email_sender_settings set footer_reason = null where workspace_id = v_w1;
  v_j3 := manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]);
  v_j4 := manywolf.email_campaign_test_prepare(v_u, c_old, array[v_u]);
  v_j5 := manywolf.email_campaign_test_prepare(v_u, c_sched, array[v_u]);
  if v_j->>'footer_reason' is distinct from 'Frase nova depois do agendamento da campanha.'
     or v_j->>'workspace_name' is distinct from v_tag || '_renomeado'
     or v_j2->>'footer_reason' is distinct from v_reason or v_j2->>'workspace_name' is distinct from v_tag || '_w1'
     or v_j5->>'footer_reason' is distinct from v_reason or v_j5->>'workspace_name' is distinct from v_tag || '_w1'
     or not (v_j3 ? 'footer_reason') or v_j3->'footer_reason' <> 'null'::jsonb
     or v_j3->>'workspace_name' is distinct from v_tag || '_renomeado'
     or v_j4->'footer_reason' <> 'null'::jsonb or v_j4->>'workspace_name' is distinct from v_tag || '_renomeado' then
    raise exception 'FALHOU 6: envio de teste % % % % %', v_j->'footer_reason', v_j2->'footer_reason',
      v_j3->'footer_reason', v_j4->'footer_reason', v_j5->'footer_reason';
  end if;

  -- 7) privilégios, versões e atributos
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
    and p.proname in ('email_sender_footer_save', 'email_campaign_schedule', 'email_campaign_batch_payload',
                      'email_campaign_test_prepare');
  if v_n <> 4
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('email_sender_footer_save', 'email_campaign_schedule',
           'email_campaign_batch_payload', 'email_campaign_test_prepare')) <> 4
     or not has_function_privilege('authenticated', 'manywolf.email_sender_footer_save(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_sender_footer_save(uuid, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_sender_footer_save(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_batch_payload(uuid, int, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_campaign_test_prepare(uuid, uuid, uuid[])', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.email_campaign_schedule(uuid, int, timestamp, text)', 'execute')
     or not has_column_privilege('authenticated', 'manywolf.email_sender_settings', 'footer_reason', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_campaign_snapshots', 'select')
     or has_any_column_privilege('authenticated', 'manywolf.email_sender_settings', 'update') then
    raise exception 'FALHOU 7: privilégios, versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: B5.4h: P0002 e 42501 antes da regra; 11 frases inválidas 22023 com o texto; sem remetente 22023; nenhuma recusa grava; trim e vazio vira null; check da tabela 23514 fora da RPC; agendar congela a frase e o nome; payload com os congelados e null no snapshot antigo; envio de teste com a frase e o nome atuais no rascunho e os congelados na agendada; só authenticated executa a RPC; uma versão de cada, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
