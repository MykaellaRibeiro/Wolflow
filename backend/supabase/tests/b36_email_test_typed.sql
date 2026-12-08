-- Teste de e-mail para endereços digitados (B36, 20270175120000). Antes dela: PENDENTE. Depois, email_test_prepare_to:
-- a) modelo com 5 endereços (maiúsculas e espaços): aceitos em minúsculas, na ordem; linha em email_test_sends com
--    template_id, recipients 5 e member_ids só com quem clicou (nenhum endereço gravado); assunto "[Teste] <nome>",
--    sem resposta-para;
-- b) 6 endereços e nenhum: 22023 "Escolha de 1 a 5 e-mails."; inválido e repetido: {invalid: n} / {repeated: n} sem
--    reserva;
-- c) descadastrado e na lista de bloqueio: pulados com o motivo, sem erro; todos pulados: sem reserva, test_id nulo;
-- d) teto: cada endereço que sai conta 1 nos 20 por hora (somado com os testes de hoje); passou: 53400;
-- e) campanha em rascunho: o conteúdo da campanha (assunto e resposta-para dela); apagada: P0002; viewer 42501; trava
--    sem liberar o workspace (released sem liberação, closed): 22023 com os textos de hoje; modelo de outro workspace:
--    P0002;
-- f) a email_test_template_prepare de hoje (sem endereços) continua igual: o login de quem clicou;
-- g) 1 versão, SECURITY DEFINER, search_path vazio, só service_role.
-- Usa 1 usuário que já existe em auth.users; a trava muda só dentro da transação, desfeita no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_login text;
  v_w1 uuid; v_wv uuid; v_w2 uuid;
  v_t1 uuid; v_tv uuid; v_t2 uuid; c_draft uuid;
  v_r jsonb;
  v_e jsonb := '{}'::jsonb;
  v_n int;
  v_five text[];
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_test_prepare_to') then
    raise exception 'PENDENTE: teste de e-mail para endereços digitados ainda não aplicado (antes da 20270175120000)';
  end if;
  select u.id, lower(btrim(u.email)) into v_u, v_login from auth.users u
  where u.email is not null and btrim(u.email) <> '' order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: precisa de 1 usuário com e-mail em auth.users'; end if;

  -- montagem: u admin de w1 e viewer de wv; w2 sem u
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_wv') returning id into v_wv;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u, 'admin'), (v_wv, v_u, 'viewer');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at) values
    (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()),
    (v_wv, 'v-' || v_tag || '.com.br', v_tag || '-rsv', 'verified', now()),
    (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'verified', now());
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values
    (v_w1, 'Loja Um', 'Rua Um, 10'), (v_wv, 'Loja V', 'Rua V, 1'), (v_w2, 'Loja Dois', 'Rua Dois, 2');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>Oi</p>', '<p>Oi</p>', 'Oi', v_u, v_u) returning id into v_t1;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wv, 'V', 'html', '<p>v</p>', '<p>v</p>', 'v', v_u, v_u) returning id into v_tv;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w2, 'Vizinho', 'html', '<p>x</p>', '<p>x</p>', 'x', v_u, v_u) returning id into v_t2;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, reply_to)
  values (v_w1, 'Rascunho', v_t1, 'Promo', 'sac@loja.com.br') returning id into c_draft;
  insert into manywolf.email_suppressions (workspace_id, email, reason) values
    (v_w1, 'saiu@cliente.com.br', 'unsubscribed'), (v_w1, 'voltou@cliente.com.br', 'bounced');

  -- trava released e só w1 e wv liberados
  perform manywolf.email_send_gate_set('released');
  perform manywolf.email_send_release(v_w1, v_u);
  perform manywolf.email_send_release(v_wv, v_u);

  -- a) 5 aceitos
  v_five := array[' Ana@Cliente.com.br ', 'b@cliente.com.br', 'c@cliente.com.br', 'd@cliente.com.br', 'e@cliente.com.br'];
  v_r := manywolf.email_test_prepare_to(v_u, v_t1, null, v_five);
  if v_r -> 'recipients' is distinct from '[{"email": "ana@cliente.com.br"}, {"email": "b@cliente.com.br"},
       {"email": "c@cliente.com.br"}, {"email": "d@cliente.com.br"}, {"email": "e@cliente.com.br"}]'::jsonb
     or v_r -> 'skipped' is distinct from '[]'::jsonb
     or v_r ->> 'subject' is distinct from '[Teste] Oferta' or v_r -> 'reply_to' is distinct from 'null'::jsonb
     or v_r ->> 'idempotency_key' is distinct from 'mw-test-' || (v_r ->> 'test_id')
     or (select jsonb_build_array(t.template_id, t.campaign_id, t.recipients, t.member_ids = array_fill(v_u, array[5]),
                                  t.requested_by, t.state)
         from manywolf.email_test_sends t where t.id = (v_r ->> 'test_id')::uuid)
        is distinct from jsonb_build_array(v_t1, null, 5, true, v_u, 'reserved') then
    raise exception 'FALHOU a: 5 aceitos deu %', v_r - 'html' - 'text';
  end if;
  -- nada do endereço digitado gravado na linha
  if exists (select 1 from manywolf.email_test_sends t where t.workspace_id = v_w1
             and (to_jsonb(t))::text like '%cliente.com.br%') then
    raise exception 'FALHOU a: endereço gravado em email_test_sends';
  end if;

  -- b) 6, nenhum, inválido e repetido
  v_n := (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_w1);
  begin perform manywolf.email_test_prepare_to(v_u, v_t1, null, array_append(v_five, 'f@cliente.com.br')); v_e := '{"seis": "ok"}';
  exception when others then v_e := jsonb_build_object('seis', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_prepare_to(v_u, v_t1, null, '{}'::text[]); v_e := v_e || '{"nenhum": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nenhum', sqlstate || ' ' || sqlerrm); end;
  v_e := v_e || jsonb_build_object(
    'invalido', manywolf.email_test_prepare_to(v_u, v_t1, null, array['a@cliente.com.br', 'sem arroba', 'c@cliente.com.br']),
    'repetido', manywolf.email_test_prepare_to(v_u, v_t1, null, array['a@cliente.com.br', 'B@x.com', ' b@X.com ']));
  if v_e is distinct from jsonb_build_object('seis', '22023 Escolha de 1 a 5 e-mails.',
       'nenhum', '22023 Escolha de 1 a 5 e-mails.', 'invalido', '{"invalid": 2}'::jsonb, 'repetido', '{"repeated": 3}'::jsonb)
     or (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_w1) <> v_n then
    raise exception 'FALHOU b: %', v_e;
  end if;

  -- c) pulados com o motivo; todos pulados sem reserva
  v_r := manywolf.email_test_prepare_to(v_u, v_t1, null, array['saiu@cliente.com.br', 'x@cliente.com.br', 'Voltou@cliente.com.br']);
  if v_r -> 'recipients' is distinct from '[{"email": "x@cliente.com.br"}]'::jsonb
     or v_r -> 'skipped' is distinct from jsonb_build_array(
       jsonb_build_object('email', 'saiu@cliente.com.br', 'motivo', 'Descadastrou e não recebe envios deste workspace.'),
       jsonb_build_object('email', 'voltou@cliente.com.br', 'motivo',
         'Está na lista de bloqueio deste workspace (devolução ou reclamação).'))
     or (select t.recipients from manywolf.email_test_sends t where t.id = (v_r ->> 'test_id')::uuid) <> 1 then
    raise exception 'FALHOU c: pulados deu %', v_r - 'html' - 'text';
  end if;
  v_n := (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_w1);
  v_r := manywolf.email_test_prepare_to(v_u, v_t1, null, array['saiu@cliente.com.br']);
  if v_r is distinct from jsonb_build_object('test_id', null, 'recipients', '[]'::jsonb, 'skipped', jsonb_build_array(
       jsonb_build_object('email', 'saiu@cliente.com.br', 'motivo', 'Descadastrou e não recebe envios deste workspace.')))
     or (select count(*) from manywolf.email_test_sends t where t.workspace_id = v_w1) <> v_n then
    raise exception 'FALHOU c: todos pulados deu %', v_r;
  end if;

  -- d) teto: já usados 5 + 1 = 6; mais 5 + 5 = 16; o teste de hoje soma 1 = 17; 4 passam do teto (21), 3 cabem (20)
  perform manywolf.email_test_prepare_to(v_u, v_t1, null, v_five);
  perform manywolf.email_test_prepare_to(v_u, v_t1, null, v_five);
  perform manywolf.email_test_template_prepare(v_u, v_t1);
  begin perform manywolf.email_test_prepare_to(v_u, v_t1, null, v_five[1:4]); v_e := '{"teto": "ok"}';
  exception when others then v_e := jsonb_build_object('teto', sqlstate || ' ' || sqlerrm); end;
  v_r := manywolf.email_test_prepare_to(v_u, v_t1, null, v_five[1:3]);
  if v_e is distinct from '{"teto": "53400 Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde."}'::jsonb
     or jsonb_array_length(v_r -> 'recipients') <> 3
     or (select sum(t.recipients) from manywolf.email_test_sends t where t.workspace_id = v_w1) <> 20 then
    raise exception 'FALHOU d: teto deu % e %', v_e, v_r - 'html' - 'text';
  end if;
  delete from manywolf.email_test_sends t where t.workspace_id = v_w1;

  -- e) campanha, viewer, trava e outro workspace
  v_r := manywolf.email_test_prepare_to(v_u, null, c_draft, array['a@cliente.com.br']);
  if jsonb_build_array(v_r ->> 'subject', v_r ->> 'reply_to', v_r ->> 'campaign_id', v_r -> 'template_id')
       is distinct from jsonb_build_array('[Teste] Promo', 'sac@loja.com.br', c_draft, 'null'::jsonb)
     or (select t.campaign_id from manywolf.email_test_sends t where t.id = (v_r ->> 'test_id')::uuid) <> c_draft then
    raise exception 'FALHOU e: campanha deu %', v_r - 'html' - 'text';
  end if;
  v_e := '{}';
  begin perform manywolf.email_test_prepare_to(v_u, v_tv, null, array['a@cliente.com.br']); v_e := '{"viewer": "ok"}';
  exception when others then v_e := jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_test_prepare_to(v_u, v_t2, null, array['a@cliente.com.br']); v_e := v_e || '{"fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  update manywolf.email_campaigns set deleted_at = now() where id = c_draft;
  begin perform manywolf.email_test_prepare_to(v_u, null, c_draft, array['a@cliente.com.br']); v_e := v_e || '{"apagada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apagada', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_revoke(v_w1, v_u);
  begin perform manywolf.email_test_prepare_to(v_u, v_t1, null, array['a@cliente.com.br']); v_e := v_e || '{"sem_liberar": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_liberar', sqlstate || ' ' || sqlerrm); end;
  perform manywolf.email_send_gate_set('closed');
  begin perform manywolf.email_test_prepare_to(v_u, v_t1, null, array['a@cliente.com.br']); v_e := v_e || '{"fechada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('fechada', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('viewer', '42501 Só admin e editor podem editar modelos de e-mail.',
       'fora', 'P0002 Modelo não encontrado.', 'apagada', 'P0002 Campanha não encontrada.',
       'sem_liberar', '22023 O envio de e-mail deste workspace ainda está em liberação pela Wolf.',
       'fechada', '22023 O envio de e-mails está desligado no momento.') then
    raise exception 'FALHOU e: %', v_e;
  end if;

  -- f) sem endereços, a de hoje: o login de quem clicou
  perform manywolf.email_send_gate_set('released');
  perform manywolf.email_send_release(v_w1, v_u);
  v_r := manywolf.email_test_template_prepare(v_u, v_t1);
  if v_r -> 'recipients' is distinct from jsonb_build_array(jsonb_build_object('user_id', v_u, 'email', v_login)) then
    raise exception 'FALHOU f: teste de hoje deu %', v_r -> 'recipients';
  end if;

  -- g) versão, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_test_prepare_to') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_test_prepare_to' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role', 'manywolf.email_test_prepare_to(uuid, uuid, uuid, text[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_test_prepare_to(uuid, uuid, uuid, text[])', 'execute')
     or has_function_privilege('anon', 'manywolf.email_test_prepare_to(uuid, uuid, uuid, text[])', 'execute') then
    raise exception 'FALHOU g: versão, atributos ou privilégios';
  end if;

  raise exception 'OK: B36: 5 endereços aceitos em minúsculas e sem gravar o endereço; 6 e nenhum recusados, inválido e repetido pela posição sem reserva; descadastrado e bloqueado pulados com o motivo, todos pulados sem reserva; teto somando os endereços com o teste de hoje; campanha com o conteúdo dela; viewer 42501, outro workspace P0002, sem liberar e fechada recusam; sem endereços igual a hoje; versão e privilégios (rollback proposital)';
end
$$;
