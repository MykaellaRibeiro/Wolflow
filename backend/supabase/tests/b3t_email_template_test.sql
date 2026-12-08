-- Envio de teste de modelo (B3t, 20261225120000). Antes dela: PENDENTE. Depois: email_test_template_prepare na ordem
-- P0002 "Modelo não encontrado." (inexistente, apagado, de workspace sem o usuário, usuário nulo) → 42501 (agent,
-- viewer) → gate (closed recusa; test só em mw-prova-email-, com o destino sendo o login de quem clicou, sem exigir
-- @resend.dev; open libera) → endereço da empresa → domínio (pendente, marcado há pouco; marca velha não vale) → teto (o
-- mesmo de 20 por hora, somado com o teste de campanha, e o mesmo advisory lock); nenhuma recusa reserva; conteúdo:
-- assunto "[Teste] <nome>", remetente do workspace com contato@domínio, sem resposta-para e sem pré-cabeçalho, html e
-- text salvos do modelo, só o login de quem clicou; linha em email_test_sends com template_id e sem campaign_id;
-- exatamente um dos dois; o modelo apagado leva a linha junto; email_campaign_test_result serve sem mudança; o teste
-- de campanha segue igual; privilégios, uma versão, SECURITY DEFINER e search_path vazio. Usa 2 usuários que já
-- existem em auth.users (nada é criado no auth). O gate muda só dentro da transação, desfeita no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_u2 uuid; v_email text;
  v_w1 uuid; v_w2 uuid; v_wp uuid; v_wa uuid; v_wv uuid; v_wn uuid; v_wd uuid;
  v_d1 uuid;
  v_t1 uuid; v_tdel uuid; v_t2 uuid; v_tp uuid; v_ta uuid; v_tv uuid; v_tn uuid; v_td uuid;
  v_c1 uuid;
  v_r jsonb; v_r2 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_n int;
  v_k bigint;
  v_id uuid;
  v_nf text := 'P0002 Modelo não encontrado.';
  v_role text := '42501 Só admin e editor podem editar modelos de e-mail.';
  v_gate text := '22023 O envio de e-mails está desligado no momento.';
  v_addr text := '22023 Cadastre o endereço da empresa antes de enviar o teste.';
  v_dom text := '22023 O domínio de envio precisa estar verificado.';
  v_cap text := '53400 Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_test_template_prepare') then
    raise exception 'PENDENTE: envio de teste de modelo ainda não aplicado (antes da 20261225120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null and btrim(u.email) <> '' order by u.created_at limit 1;
  select u.id into v_u2 from auth.users u where u.email is not null and btrim(u.email) <> '' and u.id <> v_u
  order by u.created_at limit 1;
  if v_u is null or v_u2 is null then raise exception 'FALHOU: precisa de 2 usuários com e-mail em auth.users'; end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = v_u;

  -- 0) montagem, como postgres. u: editor de w1, admin de wp (prova), agent de wa, viewer de wv, admin de wn (sem
  -- remetente) e de wd (domínio pendente); u2 só em w2
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values ('mw-prova-email-' || v_tag) returning id into v_wp;
  insert into manywolf.workspaces (name) values (v_tag || '_wa') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_wv') returning id into v_wv;
  insert into manywolf.workspaces (name) values (v_tag || '_wn') returning id into v_wn;
  insert into manywolf.workspaces (name) values (v_tag || '_wd') returning id into v_wd;
  insert into manywolf.memberships (workspace_id, user_id, role) values
    (v_w1, v_u, 'editor'), (v_wp, v_u, 'admin'), (v_wa, v_u, 'agent'), (v_wv, v_u, 'viewer'), (v_wn, v_u, 'admin'),
    (v_wd, v_u, 'admin'), (v_w2, v_u2, 'admin');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at) values
    (v_wp, 'p-' || v_tag || '.com.br', v_tag || '-rsp', 'verified', now()),
    (v_wn, 'n-' || v_tag || '.com.br', v_tag || '-rsn', 'verified', now()),
    (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'verified', now());
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_wd, 'd-' || v_tag || '.com.br', v_tag || '-rsd', 'pending');
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values
    (v_w1, 'Loja Um', 'Rua Um, 10'), (v_wp, 'Loja P', 'Rua P, 6'), (v_wd, 'Loja D', 'Rua D, 4'),
    (v_w2, 'Loja Dois', 'Rua Dois, 2'), (v_wa, 'Loja A', 'Rua A, 1'), (v_wv, 'Loja V', 'Rua V, 1');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, variables, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>Oi {{first_name}}</p>', '<p>Oi {{first_name}}</p>', 'Oi {{first_name}}',
          array['first_name'], v_u, v_u) returning id into v_t1;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by, deleted_at)
  values (v_w1, 'Apagado', 'html', '<p>x</p>', '<p>x</p>', 'x', v_u, v_u, now()) returning id into v_tdel;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w2, 'Vizinho', 'html', '<p>v</p>', '<p>v</p>', 'v', v_u2, v_u2) returning id into v_t2;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wp, 'Prova', 'html', '<p>p</p>', '<p>p</p>', 'p', v_u, v_u) returning id into v_tp;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wa, 'A', 'html', '<p>a</p>', '<p>a</p>', 'a', v_u, v_u) returning id into v_ta;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wv, 'V', 'html', '<p>v</p>', '<p>v</p>', 'v', v_u, v_u) returning id into v_tv;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wn, 'N', 'html', '<p>n</p>', '<p>n</p>', 'n', v_u, v_u) returning id into v_tn;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wd, 'D', 'html', '<p>d</p>', '<p>d</p>', 'd', v_u, v_u) returning id into v_td;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject) values (v_w1, 'Rascunho', v_t1, 'Promo')
  returning id into v_c1;

  -- 1) P0002 e 42501 vêm antes do gate (que está closed aqui)
  perform manywolf.email_send_gate_set('closed');
  begin perform manywolf.email_test_template_prepare(v_u, gen_random_uuid()); v_e := v_e || '{"inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_tdel); v_e := v_e || '{"apagado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apagado', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_t2); v_e := v_e || '{"de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('de_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(null, v_t1); v_e := v_e || '{"usuario_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('usuario_nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, null); v_e := v_e || '{"modelo_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('modelo_nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_ta); v_e := v_e || '{"agent": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_tv); v_e := v_e || '{"viewer": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('inexistente', v_nf, 'apagado', v_nf, 'de_fora', v_nf, 'usuario_nulo', v_nf,
       'modelo_nulo', v_nf, 'agent', v_role, 'viewer', v_role) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) gate: closed recusa; test recusa fora de mw-prova-email- e aceita no workspace de prova (o destino é o login de
  -- quem clicou, sem exigir @resend.dev); nenhuma recusa reserva
  v_e := '{}'::jsonb;
  begin perform manywolf.email_test_template_prepare(v_u, v_t1); v_e := v_e || '{"closed": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('closed', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_gate_set('test');
  -- B23 (20270136120000, decisão 3): com ela, o envio de teste vale no test fora da prova (provado no b23_email_release)
  if to_regclass('manywolf.email_send_releases') is null then
    begin perform manywolf.email_test_template_prepare(v_u, v_t1); v_e := v_e || '{"test_fora": "ok"}';
    exception when others then v_e := v_e || jsonb_build_object('test_fora', sqlstate || ' ' || sqlerrm); end;
  end if;
  if v_e is distinct from jsonb_build_object('closed', v_gate)
       || (case when to_regclass('manywolf.email_send_releases') is null then jsonb_build_object('test_fora', v_gate)
           else '{}'::jsonb end)
     or exists (select 1 from manywolf.email_test_sends t where t.workspace_id in (v_w1, v_wa, v_wv, v_w2)) then
    raise exception 'FALHOU 2: %', v_e;
  end if;
  v_r := manywolf.email_test_template_prepare(v_u, v_tp);
  if v_r->>'subject' is distinct from '[Teste] Prova'
     or v_r->'recipients' is distinct from jsonb_build_array(jsonb_build_object('user_id', v_u, 'email', v_email)) then
    raise exception 'FALHOU 2: test no workspace de prova %', v_r - 'html' - 'text' - 'recipients';
  end if;

  -- 3) open: sem endereço, domínio pendente, marca de remoção recente recusam; marca velha não vale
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
  begin perform manywolf.email_test_template_prepare(v_u, v_tn); v_e := v_e || '{"sem_endereco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_endereco', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_template_prepare(v_u, v_td); v_e := v_e || '{"pendente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('pendente', sqlstate || ' ' || sqlerrm); end;
  update manywolf.email_domains d set removing_at = now() where d.id = v_d1;
  begin perform manywolf.email_test_template_prepare(v_u, v_t1); v_e := v_e || '{"removendo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('removendo', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('sem_endereco', v_addr, 'pendente', v_dom, 'removendo', v_dom)
     or exists (select 1 from manywolf.email_test_sends t where t.workspace_id in (v_w1, v_wn, v_wd)) then
    raise exception 'FALHOU 3: %', v_e;
  end if;
  update manywolf.email_domains d set removing_at = now() - interval '11 minutes' where d.id = v_d1;

  -- 4) conteúdo e a linha reservada; o advisory lock do workspace fica até o fim da transação
  v_r := manywolf.email_test_template_prepare(v_u, v_t1);
  v_id := (v_r->>'test_id')::uuid;
  v_k := hashtextextended('mw_email_test:' || v_w1::text, 0);
  if v_r is distinct from jsonb_build_object(
       'test_id', v_id, 'idempotency_key', 'mw-test-' || v_id, 'template_id', v_t1, 'workspace_name', v_tag || '_w1',
       'from', jsonb_build_object('name', 'Loja Um', 'local', 'contato', 'domain', 'a-' || v_tag || '.com.br'),
       'reply_to', null, 'subject', '[Teste] Oferta', 'preheader', null, 'html', '<p>Oi {{first_name}}</p>',
       'text', 'Oi {{first_name}}', 'company_address', 'Rua Um, 10', 'footer_reason', null,
       'recipients', jsonb_build_array(jsonb_build_object('user_id', v_u, 'email', v_email))) then
    raise exception 'FALHOU 4: conteúdo %', v_r - 'html' - 'text' - 'recipients';
  end if;
  if not exists (select 1 from manywolf.email_test_sends t
                 where t.id = v_id and t.workspace_id = v_w1 and t.template_id = v_t1 and t.campaign_id is null
                   and t.member_ids = array[v_u] and t.recipients = 1 and t.state = 'reserved' and t.requested_by = v_u)
     or not exists (select 1 from pg_catalog.pg_locks l
                    where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.granted
                      and l.classid::bigint = ((v_k >> 32) & 4294967295) and l.objid::bigint = (v_k & 4294967295)) then
    raise exception 'FALHOU 4: linha ou lock';
  end if;

  -- 5) teto somado com o teste de campanha: 1 de modelo + 15 de campanha há 10 min (a de 2 h atrás não conta) = 16;
  -- mais 1 de campanha (17), 3 de modelo (20) aceitos; o 21º, de modelo, recusado; e um de campanha também
  insert into manywolf.email_test_sends (workspace_id, campaign_id, member_ids, recipients, created_at) values
    (v_w1, v_c1, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '10 minutes'),
    (v_w1, v_c1, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '10 minutes'),
    (v_w1, v_c1, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '10 minutes'),
    (v_w1, v_c1, array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()],
     5, now() - interval '2 hours');
  v_r2 := manywolf.email_campaign_test_prepare(v_u, v_c1, array[v_u]);
  perform manywolf.email_test_template_prepare(v_u, v_t1);
  perform manywolf.email_test_template_prepare(v_u, v_t1);
  perform manywolf.email_test_template_prepare(v_u, v_t1);
  v_e := '{}'::jsonb;
  begin perform manywolf.email_test_template_prepare(v_u, v_t1); v_e := v_e || '{"modelo_21": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('modelo_21', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_test_prepare(v_u, v_c1, array[v_u]); v_e := v_e || '{"campanha_21": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('campanha_21', sqlstate || ' ' || sqlerrm); end;
  select coalesce(sum(t.recipients), 0) into v_n from manywolf.email_test_sends t
  where t.workspace_id = v_w1 and t.created_at > now() - interval '1 hour';
  if v_r2->>'test_id' is null or v_n <> 20
     or v_e is distinct from jsonb_build_object('modelo_21', v_cap, 'campanha_21', v_cap) then
    raise exception 'FALHOU 5: teto (% na hora) %', v_n, v_e;
  end if;

  -- 6) resultado: a mesma email_campaign_test_result, uma vez
  if manywolf.email_campaign_test_result(v_id, 'sent', null) is distinct from '{"applied": true, "state": "sent"}'::jsonb
     or manywolf.email_campaign_test_result(v_id, 'failed', 'x') is distinct from '{"applied": false, "state": "sent"}'::jsonb then
    raise exception 'FALHOU 6: resultado';
  end if;

  -- 7) exatamente um de campanha e modelo; o modelo apagado leva as linhas dele
  v_e := '{}'::jsonb;
  begin
    insert into manywolf.email_test_sends (workspace_id, campaign_id, template_id, member_ids, recipients)
    values (v_w1, v_c1, v_t1, array[v_u], 1);
    v_e := v_e || '{"os_dois": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('os_dois', sqlstate); end;
  begin
    insert into manywolf.email_test_sends (workspace_id, member_ids, recipients) values (v_w1, array[v_u], 1);
    v_e := v_e || '{"nenhum": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nenhum', sqlstate); end;
  begin
    insert into manywolf.email_test_sends (workspace_id, template_id, member_ids, recipients) values (v_w2, v_t1, array[v_u], 1);
    v_e := v_e || '{"modelo_de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('modelo_de_fora', sqlstate); end;
  delete from manywolf.email_templates t where t.id = v_tp;
  if v_e is distinct from '{"os_dois": "23514", "nenhum": "23514", "modelo_de_fora": "23503"}'::jsonb
     or exists (select 1 from manywolf.email_test_sends t where t.workspace_id = v_wp) then
    raise exception 'FALHOU 7: %', v_e;
  end if;

  -- 8) privilégios, uma versão, atributos; a função de campanha não mudou
  if has_function_privilege('authenticated', 'manywolf.email_test_template_prepare(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_test_template_prepare(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_test_template_prepare(uuid, uuid)', 'execute')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_test_template_prepare') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_test_template_prepare' and p.prosecdef
                      and p.proconfig = array['search_path=""']
                      and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_user_id uuid, p_template_id uuid'
                      and pg_catalog.pg_get_function_result(p.oid) = 'jsonb')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_campaign_test_prepare'
                      -- desde a B3e (20270107120000): + a recusa do membro na lista de bloqueio; desde a B23
                      -- (20270136120000): a trava pela email_send_allowed;
                      -- auditoria 15/11 (20270172120000): o motivo da recusa (liberação, reputação)
                      -- B33 (20270173120000): a campanha apagada (deleted_at) é P0002
                      -- B42 (20270179120000): o papel pelo actor_has_role e a empresa arquivada (workspace_archived)
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) in ('aeced223513b259bbb0463a6271919f9',
                        '663b4cd0b1db94f3b25d38af11d8531c', '1ec4ab878e09cd7ac51c47dea461b17a',
                        '3c9bf4fce3ae8d7696ccf50045ed9c04', 'f86a1fc59ac477acb79bab1b61a48258')) then
    raise exception 'FALHOU 8: privilégios, versão, atributos ou função de campanha';
  end if;

  raise exception 'OK: B3t: P0002 (inexistente, apagado, de fora, nulos) e 42501 (agent, viewer) antes do gate; gate closed recusa, test só no workspace de prova (destino o login de quem clicou), open libera; sem endereço, domínio pendente e marca recente recusam sem reservar; assunto [Teste] com o nome, contato@domínio, sem resposta-para nem pré-cabeçalho, html e text salvos, só o login de quem clicou; linha com template_id e sem campaign_id; teto de 20 somado com o teste de campanha e o mesmo lock; resultado pela email_campaign_test_result; exatamente um de campanha e modelo; o modelo apagado leva a linha; privilégios, versão e atributos (rollback proposital)';
end
$$;
