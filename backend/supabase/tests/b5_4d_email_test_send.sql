-- Envio de teste (B5.4d, 20261118120000). Antes dela: PENDENTE. Depois: email_campaign_test_prepare na ordem P0002
-- (campanha inexistente, de workspace sem o usuário, usuário nulo) → 42501 (agent, viewer) → gate (closed recusa; test
-- recusa fora de mw-prova-email- e membro fora de @resend.dev) → membros (nulo, vazio, 6, repetido, de outro workspace,
-- inexistente) → estado (done, canceled, failed) → modelo → assunto → endereço → domínio (não verificado, marcado; marca
-- velha não vale) → teto (soma da última hora, 20 aceito, 21 recusado com 53400); nenhuma recusa reserva; rascunho com
-- o modelo atual e agendada com o snapshot, assunto com "[Teste] " e o e-mail de login do membro; o prepare segura o
-- advisory lock do workspace até o fim da transação; email_campaign_test_result uma vez; email_test_members (admin e
-- editor, só membros do workspace); privilégios, uma versão de cada, SECURITY DEFINER e search_path vazio. Usa 2
-- usuários que já existem em auth.users (nada é criado no auth). O gate muda só dentro da transação, desfeita no fim.
-- Cada chamada guarda o resultado numa variável; a leitura vem no comando seguinte. As chamadas internas rodam como
-- postgres (dono); a de membros, como authenticated.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_u2 uuid; v_email text;
  v_w1 uuid; v_w2 uuid; v_wp uuid; v_wa uuid; v_wv uuid; v_we uuid;
  v_d1 uuid; v_dp uuid; v_de uuid;
  v_t1 uuid; v_te uuid; v_tp uuid;
  c_draft uuid; c_notpl uuid; c_nosubj uuid; c_sched uuid; c_done uuid; c_canc uuid; c_fail uuid;
  c_w2 uuid; c_wa uuid; c_wv uuid; c_wp uuid; c_we uuid;
  v_r jsonb; v_r2 jsonb; v_r3 jsonb; v_r4 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_n int;
  v_k bigint;
  v_nf text := 'P0002 Campanha não encontrada.';
  v_role text := '42501 Só admin e editor podem criar e enviar campanhas.';
  v_gate text := '22023 O envio de e-mails está desligado no momento.';
  v_mem text := '22023 Escolha de 1 a 5 membros do workspace.';
  v_state text := '22023 Esta campanha não aceita mais envio de teste.';
  v_tpl text := '22023 Escolha um modelo salvo.';
  v_subj text := '22023 Dados da campanha inválidos.';
  v_addr text := '22023 Cadastre o endereço da empresa antes de enviar o teste.';
  v_dom text := '22023 O domínio de envio precisa estar verificado.';
  v_cap text := '53400 Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_campaign_test_prepare') then
    raise exception 'PENDENTE: envio de teste ainda não aplicado (antes da 20261118120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null and btrim(u.email) <> '' order by u.created_at limit 1;
  select u.id into v_u2 from auth.users u where u.email is not null and btrim(u.email) <> '' and u.id <> v_u
  order by u.created_at limit 1;
  if v_u is null or v_u2 is null then raise exception 'FALHOU: precisa de 2 usuários com e-mail em auth.users'; end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = v_u;

  -- 0) montagem, como postgres. u: admin de w1, editor de we, agent de wa, viewer de wv, admin de wp (prova); u2 só em
  -- w2. Domínios verificados em w1, wp e we; modelos; remetente em we e wp (w1 cadastra no meio do teste)
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values ('mw-prova-email-' || v_tag) returning id into v_wp;
  insert into manywolf.workspaces (name) values (v_tag || '_wa') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_wv') returning id into v_wv;
  insert into manywolf.workspaces (name) values (v_tag || '_we') returning id into v_we;
  insert into manywolf.memberships (workspace_id, user_id, role) values
    (v_w1, v_u, 'admin'), (v_we, v_u, 'editor'), (v_wa, v_u, 'agent'), (v_wv, v_u, 'viewer'), (v_wp, v_u, 'admin'),
    (v_w2, v_u2, 'admin');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_wp, 'p-' || v_tag || '.com.br', v_tag || '-rsp', 'verified', now()) returning id into v_dp;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_we, 'e-' || v_tag || '.com.br', v_tag || '-rse', 'verified', now()) returning id into v_de;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, variables, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>Oi {{first_name|"cliente"}}</p>', '<p>Oi {{first_name|"cliente"}}</p>',
          'Oi {{first_name|"cliente"}}', array['first_name'], v_u, v_u) returning id into v_t1;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_we, 'E', 'html', '<p>e</p>', '<p>e</p>', 'e', v_u, v_u) returning id into v_te;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wp, 'P', 'html', '<p>p</p>', '<p>p</p>', 'p', v_u, v_u) returning id into v_tp;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values
    (v_we, 'Loja E', 'Rua E, 5'), (v_wp, 'Loja P', 'Rua P, 6');
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values
    (v_w1, 'Rascunho', v_t1, 'Promo') returning id into c_draft;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w1, 'Sem modelo', 'Promo')
  returning id into c_notpl;
  insert into manywolf.email_campaigns (workspace_id, name, template_id) values (v_w1, 'Sem assunto', v_t1)
  returning id into c_nosubj;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_w1, 'Agendada', v_t1, 'Assunto da campanha', 'scheduled', now() + interval '1 day') returning id into c_sched;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (c_sched, v_w1, v_t1, '<p>CONGELADO</p>', 'congelado', '{}', 'Assunto congelado', 'Loja Snap', 'ofertas',
    'Rua S, 9', v_d1);
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, finished_at)
  values (v_w1, 'Feita', v_t1, 'Promo', 'done', now() - interval '1 day', now()) returning id into c_done;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status)
  values (v_w1, 'Cancelada', v_t1, 'Promo', 'canceled') returning id into c_canc;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, failed_reason)
  values (v_w1, 'Falhou', v_t1, 'Promo', 'failed', now() - interval '1 day', 'too_many_recipients') returning id into c_fail;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w2, 'Vizinha', 'Promo') returning id into c_w2;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_wa, 'A', 'Promo') returning id into c_wa;
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_wv, 'V', 'Promo') returning id into c_wv;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_wp, 'P', v_tp, 'Promo')
  returning id into c_wp;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_we, 'E', v_te, 'Promo')
  returning id into c_we;

  -- 1) P0002 e 42501 vêm antes do gate (que está closed aqui)
  perform manywolf.email_send_gate_set('closed');
  begin perform manywolf.email_campaign_test_prepare(v_u, gen_random_uuid(), array[v_u]); v_e := v_e || '{"inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_w2, array[v_u]); v_e := v_e || '{"de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('de_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(null, c_draft, array[v_u]); v_e := v_e || '{"usuario_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('usuario_nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_wa, array[v_u]); v_e := v_e || '{"agent": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_wv, array[v_u]); v_e := v_e || '{"viewer": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('inexistente', v_nf, 'de_fora', v_nf, 'usuario_nulo', v_nf,
       'agent', v_role, 'viewer', v_role) then
    raise exception 'FALHOU 1: P0002 e 42501 %', v_e;
  end if;

  -- 2) gate closed: recusa antes dos membros; gate test: recusa fora do prefixo de prova e membro fora de @resend.dev
  -- (no prefixo, membro inválido cai nos membros antes); nenhuma recusa reserva
  v_e := '{}'::jsonb;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]); v_e := v_e || '{"closed": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('closed', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, '{}'); v_e := v_e || '{"closed_vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('closed_vazio', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_gate_set('test');
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]); v_e := v_e || '{"test_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('test_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_wp, array[v_u]); v_e := v_e || '{"test_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('test_membro', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_wp, '{}'); v_e := v_e || '{"test_vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('test_vazio', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('closed', v_gate, 'closed_vazio', v_gate, 'test_fora', v_gate,
       'test_membro', v_gate, 'test_vazio', v_mem)
     or exists (select 1 from manywolf.email_test_sends t where t.workspace_id in (v_w1, v_wp)) then
    raise exception 'FALHOU 2: gate %', v_e;
  end if;

  -- 3) gate open: membros, estado (membros antes), modelo, assunto, endereço e domínio; nenhuma recusa reserva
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
  v_e := '{}'::jsonb;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, null); v_e := v_e || '{"nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, '{}'); v_e := v_e || '{"vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('vazio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u, gen_random_uuid(), gen_random_uuid(),
      gen_random_uuid(), gen_random_uuid(), gen_random_uuid()]); v_e := v_e || '{"seis": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('seis', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u, v_u]); v_e := v_e || '{"repetido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('repetido', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u, v_u2]); v_e := v_e || '{"outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_ws', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[gen_random_uuid()]);
    v_e := v_e || '{"inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_done, '{}'); v_e := v_e || '{"feita_vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('feita_vazio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_done, array[v_u]); v_e := v_e || '{"feita": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('feita', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_canc, array[v_u]); v_e := v_e || '{"cancelada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cancelada', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_fail, array[v_u]); v_e := v_e || '{"falhou": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('falhou', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_notpl, array[v_u]); v_e := v_e || '{"sem_modelo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_modelo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_nosubj, array[v_u]); v_e := v_e || '{"sem_assunto": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_assunto', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]); v_e := v_e || '{"sem_endereco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_endereco', sqlstate || ' ' || sqlerrm); end;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address)
  values (v_w1, 'Loja Um', 'Rua A, 1');
  update manywolf.email_domains set status = 'pending' where id = v_d1;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]); v_e := v_e || '{"nao_verificado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nao_verificado', sqlstate || ' ' || sqlerrm); end;
  update manywolf.email_domains set status = 'verified', removing_at = now() where id = v_d1;
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]); v_e := v_e || '{"marcado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marcado', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('nulo', v_mem, 'vazio', v_mem, 'seis', v_mem, 'repetido', v_mem,
       'outro_ws', v_mem, 'inexistente', v_mem, 'feita_vazio', v_mem, 'feita', v_state, 'cancelada', v_state,
       'falhou', v_state, 'sem_modelo', v_tpl, 'sem_assunto', v_subj, 'sem_endereco', v_addr, 'nao_verificado', v_dom,
       'marcado', v_dom)
     or exists (select 1 from manywolf.email_test_sends t where t.workspace_id in (v_w1, v_wp)) then
    raise exception 'FALHOU 3: recusas com o gate open %', v_e;
  end if;

  -- 4) aceita (marca velha de remoção não vale): rascunho com o modelo atual; agendada com o snapshot; editor em we;
  -- reserva uma linha por chamada, só com ids e contagens; o advisory lock do workspace fica até o fim da transação
  update manywolf.email_domains set removing_at = now() - interval '11 minutes' where id = v_d1;
  v_r := manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]);
  v_r2 := manywolf.email_campaign_test_prepare(v_u, c_sched, array[v_u]);
  v_r3 := manywolf.email_campaign_test_prepare(v_u, c_we, array[v_u]);
  v_k := hashtextextended('mw_email_test:' || v_w1::text, 0);
  if v_r->>'subject' <> '[Teste] Promo' or v_r->>'html' <> '<p>Oi {{first_name|"cliente"}}</p>'
     or v_r->>'text' <> 'Oi {{first_name|"cliente"}}' or v_r->>'workspace_name' <> v_tag || '_w1'
     or v_r->'from' is distinct from jsonb_build_object('name', 'Loja Um', 'local', 'contato', 'domain', 'a-' || v_tag || '.com.br')
     or v_r->>'company_address' <> 'Rua A, 1' or v_r->>'idempotency_key' <> 'mw-test-' || (v_r->>'test_id')
     or v_r->'recipients' is distinct from jsonb_build_array(jsonb_build_object('user_id', v_u, 'email', v_email))
     or v_r2->>'subject' <> '[Teste] Assunto congelado' or v_r2->>'html' <> '<p>CONGELADO</p>'
     or v_r2->'from' is distinct from jsonb_build_object('name', 'Loja Snap', 'local', 'ofertas', 'domain', 'a-' || v_tag || '.com.br')
     or v_r2->>'company_address' <> 'Rua S, 9'
     or v_r3->>'subject' <> '[Teste] Promo' or v_r3->'from'->>'domain' <> 'e-' || v_tag || '.com.br'
     or (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_w1 and t.state = 'reserved'
         and t.requested_by = v_u and t.member_ids = array[v_u] and t.recipients = 1 and t.finished_at is null) <> 2
     or (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_we) <> 1
     or not exists (select 1 from pg_catalog.pg_locks l
                    where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.granted
                      and l.classid::bigint = ((v_k >> 32) & 4294967295) and l.objid::bigint = (v_k & 4294967295)) then
    raise exception 'FALHOU 4: aceito % % %', v_r, v_r2, v_r3;
  end if;

  -- 5) teto: 2 desta hora + 15 de 10 min atrás (a de 2 h atrás não conta) = 17; 18, 19 e 20 aceitos; o 21º recusado
  insert into manywolf.email_test_sends (workspace_id, campaign_id, member_ids, recipients, created_at) values
    (v_w1, c_draft, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '10 minutes'),
    (v_w1, c_draft, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '10 minutes'),
    (v_w1, c_draft, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '10 minutes'),
    (v_w1, c_draft, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '2 hours');
  v_e := '{}'::jsonb;
  v_r := manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]);
  v_r2 := manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]);
  v_r3 := manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]);
  begin perform manywolf.email_campaign_test_prepare(v_u, c_draft, array[v_u]); v_e := v_e || '{"vinte_e_um": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('vinte_e_um', sqlstate || ' ' || sqlerrm); end;
  select coalesce(sum(t.recipients), 0) into v_n from manywolf.email_test_sends t
  where t.workspace_id = v_w1 and t.created_at > now() - interval '1 hour';
  if v_r->>'test_id' is null or v_r2->>'test_id' is null or v_r3->>'test_id' is null
     or v_e is distinct from jsonb_build_object('vinte_e_um', v_cap) or v_n <> 20 then
    raise exception 'FALHOU 5: teto (% na hora) %', v_n, v_e;
  end if;

  -- 6) resultado: sent uma vez; failed com código; entradas inválidas 22023; desconhecido P0002
  v_e := '{}'::jsonb;
  v_r := manywolf.email_campaign_test_result((v_r->>'test_id')::uuid, 'sent', null);
  v_r4 := manywolf.email_campaign_test_result((v_r2->>'test_id')::uuid, 'sent', null);
  v_r2 := manywolf.email_campaign_test_result((v_r2->>'test_id')::uuid, 'failed', 'x');
  v_r3 := manywolf.email_campaign_test_result((v_r3->>'test_id')::uuid, 'failed', 'http_503');
  begin perform manywolf.email_campaign_test_result(gen_random_uuid(), 'sent', null); v_e := v_e || '{"desconhecido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desconhecido', sqlstate); end;
  begin perform manywolf.email_campaign_test_result(gen_random_uuid(), 'outro', null); v_e := v_e || '{"saida": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('saida', sqlstate); end;
  begin perform manywolf.email_campaign_test_result(gen_random_uuid(), 'sent', 'x'); v_e := v_e || '{"sent_com_codigo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sent_com_codigo', sqlstate); end;
  begin perform manywolf.email_campaign_test_result(gen_random_uuid(), 'failed', 'Texto livre'); v_e := v_e || '{"codigo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('codigo', sqlstate); end;
  if v_r is distinct from '{"applied": true, "state": "sent"}'::jsonb
     or v_r4 is distinct from '{"applied": true, "state": "sent"}'::jsonb
     or v_r2 is distinct from '{"applied": false, "state": "sent"}'::jsonb
     or v_r3 is distinct from '{"applied": true, "state": "failed"}'::jsonb
     or v_e is distinct from '{"desconhecido": "P0002", "saida": "22023", "sent_com_codigo": "22023", "codigo": "22023"}'::jsonb
     or (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_w1 and t.state = 'failed'
         and t.error_code = 'http_503' and t.finished_at is not null) <> 1 then
    raise exception 'FALHOU 6: resultado % % % % %', v_r, v_r4, v_r2, v_r3, v_e;
  end if;

  -- 7) membros para a tela: admin vê os membros de w1 (só u; u2 é de w2); viewer 42501; não membro e nulo P0002
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.email_test_members(v_w1);
  begin perform manywolf.email_test_members(v_wv); v_e := v_e || '{"viewer": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_members(v_w2); v_e := v_e || '{"de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('de_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_members(null); v_e := v_e || '{"nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_r is distinct from jsonb_build_array(jsonb_build_object('user_id', v_u, 'email', v_email))
     or v_e is distinct from jsonb_build_object('viewer', v_role, 'de_fora', 'P0002 Workspace não encontrado.',
          'nulo', 'P0002 Workspace não encontrado.') then
    raise exception 'FALHOU 7: membros %', v_e;
  end if;

  -- 8) privilégios, tabela sem grant, uma versão de cada, SECURITY DEFINER e search_path vazio
  select count(*) into v_n
  from unnest(array['anon', 'authenticated', 'service_role']) r,
       unnest(array['manywolf.email_campaign_test_prepare(uuid, uuid, uuid[])',
                    'manywolf.email_campaign_test_result(uuid, text, text)', 'manywolf.email_test_members(uuid)']) f
  where has_function_privilege(r, f, 'execute')
        <> ((r = 'service_role' and f not like '%members%') or (r = 'authenticated' and f like '%members%'));
  if v_n <> 0
     or has_table_privilege('service_role', 'manywolf.email_test_sends', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_test_sends', 'select')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('email_campaign_test_prepare', 'email_campaign_test_result', 'email_test_members')
           and p.prosecdef and p.proconfig = array['search_path=""']) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('email_campaign_test_prepare', 'email_campaign_test_result', 'email_test_members')) <> 3 then
    raise exception 'FALHOU 8: privilégios, versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: B5.4d: P0002 e 42501 antes do gate; gate closed recusa antes dos membros, test recusa fora de mw-prova-email- e membro fora de @resend.dev; membros (nulo, vazio, 6, repetido, de outro workspace, inexistente) antes do estado; done, canceled e failed; modelo, assunto, endereço; domínio não verificado e marcado (marca velha não vale); nenhuma recusa reserva; rascunho com o modelo atual e agendada com o snapshot, assunto com [Teste] e o e-mail de login; advisory lock do workspace; teto com a soma da última hora (20 aceito, 21 recusado); resultado uma vez; membros só para admin e editor; privilégios, uma versão de cada, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
