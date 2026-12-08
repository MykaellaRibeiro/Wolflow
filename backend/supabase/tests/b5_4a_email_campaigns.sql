-- Campanhas de e-mail (B5.4a, 20261031120000). Antes dela: PENDENTE. Depois: portão nasce closed e sem grant; lista de
-- bloqueio imutável (UPDATE, DELETE e TRUNCATE recusados; a cascata de um workspace removido passa); remetente e
-- endereço (só admin); rascunho com papéis, revisão e textos; estimativa do público (consentimento antigo, bloqueado,
-- marca da L.19, sem consentimento, tags); agendamento com cada recusa na ordem (modelo, endereço, janela de 5 min e de
-- 30 dias, domínio não verificado, domínio marcado, marca velha que não vale e some, 50.000); transições permitidas e
-- recusadas pelo trigger e pelas RPCs; start materializa com os skipped; claim com portão closed, test (prefixo
-- mw-prova-email- e todos @resend.dev) e open, domínio marcado (paused domain_unverified e aviso), bloqueio e marca da
-- L.19 conferidos de novo no lote, lote gravado com a chave antes do sending, token HMAC-SHA256 do id com a chave do
-- Vault (igual em outra leitura, diferente por destinatário, só o sha256 dele gravado); resultado
-- sent, rate_limited (sem gastar tentativa), transient (espera e unknown depois de 24 h), failed e payload diferente
-- recusado; finish com aviso; teto do dia (pausa, retomada no dia seguinte do fuso, dobra só com dado de entrega e
-- devolução abaixo de 2%, virada do dia no fuso); remoção do domínio (begin recusa com campanha viva e grava a marca,
-- abort limpa, delete recusa com campanha viva e conclui); textos exatos; privilégios, RLS, Realtime e uma versão de
-- cada função. Cada chamada guarda o resultado numa variável; a leitura vem no comando seguinte. As chamadas do front
-- rodam como authenticated; as internas, como postgres (dono). O usuário é um que já existe em auth.users.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_terms_sha text;
  v_w1 uuid; v_w2 uuid; v_wp uuid; v_wq uuid; v_wz uuid; v_w5 uuid;
  v_d1 uuid; v_dp uuid; v_dq uuid;
  v_t1 uuid; v_tdel uuid; v_tw2 uuid; v_tp uuid; v_tq uuid;
  v_tag_a uuid; v_tag_b uuid; v_tag_x uuid;
  v_imp uuid; v_impp uuid; v_impq uuid; v_imp5 uuid;
  c_ok1 uuid; c_ok2 uuid; c_old uuid; c_sup uuid; c_rev uuid; c_none uuid; c_tagb uuid; c_rev2 uuid;
  c_p1 uuid; c_p2 uuid; c_q1 uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_c4 uuid; v_cp uuid; v_cq uuid; v_cd uuid; v_c5 uuid;
  v_r jsonb; v_r2 jsonb; v_r3 jsonb;
  v_ok boolean;
  v_tok uuid;
  v_txt text;
  v_n int; v_n2 int;
  v_cap int; v_used int;
  v_e jsonb := '{}'::jsonb;
  v_local timestamp;
  v_tz text := 'America/Sao_Paulo';
  v_sha text := repeat('a', 64);
  v_sha2 text := repeat('b', 64);
  v_key text;
  v_today_q timestamptz;
  v_nf text := 'P0002 Campanha não encontrada.';
  v_ws_nf text := 'P0002 Workspace não encontrado.';
  v_role text := '42501 Só admin e editor podem criar e enviar campanhas.';
  v_tpl text := '22023 Escolha um modelo salvo.';
  v_dom text := '22023 O domínio de envio precisa estar verificado.';
  v_min5 text := '22023 Agende para pelo menos 5 minutos a partir de agora.';
  v_max30 text := '22023 Agende para no máximo 30 dias a partir de agora.';
  v_addr text := '22023 Cadastre o endereço da empresa antes de agendar.';
  v_50k text := '22023 A campanha pode ter até 50.000 destinatários.';
  v_conf text := 'PT409 A campanha foi alterada por outra pessoa. Recarregue.';
  v_started text := 'PT409 Esta campanha já começou e não pode ser editada.';
  v_live text := '22023 Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_campaign_schedule') then
    raise exception 'PENDENTE: campanhas de e-mail ainda não aplicadas (antes da 20261031120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms_sha from manywolf.consent_terms t
  where t.version = 'v1';

  -- 0) montagem, como postgres: w1 (o usuário é editor, no fuso de São Paulo), w2 (de outro time), wp (prova do
  -- portão test), wq (teto do dia, em Tóquio); domínios verificados em w1, wp e wq; modelos; tags; contatos
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', v_tz) returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values ('mw-prova-email-' || v_tag) returning id into v_wp;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_wq', 'Asia/Tokyo') returning id into v_wq;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_wp, 'p-' || v_tag || '.com.br', v_tag || '-rsp', 'verified', now()) returning id into v_dp;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_wq, 'q-' || v_tag || '.com.br', v_tag || '-rsq', 'verified', now()) returning id into v_dq;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, variables, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>Oi {{first_name|"cliente"}}</p>', '<p>Oi {{first_name|"cliente"}}</p>',
          'Oi {{first_name|"cliente"}}', array['first_name'], v_user, v_user) returning id into v_t1;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by, deleted_at)
  values (v_w1, 'Arquivado', 'html', '<p>x</p>', '<p>x</p>', 'x', v_user, v_user, now()) returning id into v_tdel;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w2, 'Vizinho', 'html', '<p>w2</p>', '<p>w2</p>', 'w2', v_user, v_user) returning id into v_tw2;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wp, 'Prova', 'html', '<p>p</p>', '<p>p</p>', 'p', v_user, v_user) returning id into v_tp;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_wq, 'Teto', 'html', '<p>q</p>', '<p>q</p>', 'q', v_user, v_user) returning id into v_tq;
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_A') returning id into v_tag_a;
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_B') returning id into v_tag_b;
  insert into manywolf.tags (workspace_id, name) values (v_w2, v_tag || '_X') returning id into v_tag_x;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Ana', 'ok1@x.com') returning id into c_ok1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Bia', 'ok2@x.com') returning id into c_ok2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Trocou', 'novo@x.com') returning id into c_old;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Bloqueada', 'sup@x.com') returning id into c_sup;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Revisar', 'rev@x.com') returning id into c_rev;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Sem', 'none@x.com') returning id into c_none;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'TagB', 'tagb@x.com') returning id into c_tagb;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Revisar2', 'rev2@x.com') returning id into c_rev2;
  insert into manywolf.contacts (workspace_id, name) values (v_w1, 'Sem email');
  insert into manywolf.contacts (workspace_id, name, email) values (v_wp, 'P1', 'p1@resend.dev') returning id into c_p1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_wp, 'P2', 'p2@x.com') returning id into c_p2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_wq, 'Q1', 'q1@x.com') returning id into c_q1;
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values
    (v_w1, c_ok1, v_tag_a), (v_w1, c_ok2, v_tag_a), (v_w1, c_sup, v_tag_a), (v_w1, c_tagb, v_tag_b),
    (v_w1, c_tagb, v_tag_a);
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w1, v_user, 'b5_4a.csv', repeat('a', 64), 100, 6, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_user, now(), 'v1', v_terms_sha, 6) returning id into v_imp;
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_wp, v_user, 'p.csv', repeat('a', 64), 100, 2, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_user, now(), 'v1', v_terms_sha, 2) returning id into v_impp;
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_wq, v_user, 'q.csv', repeat('a', 64), 100, 1, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_user, now(), 'v1', v_terms_sha, 1) returning id into v_impq;
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  values
    (v_w1, c_ok1, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'ok1@x.com'),
    (v_w1, c_ok2, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'ok2@x.com'),
    (v_w1, c_old, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'velho@x.com'),
    (v_w1, c_sup, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'sup@x.com'),
    (v_w1, c_rev, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'rev@x.com'),
    (v_w1, c_tagb, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'tagb@x.com'),
    (v_w1, c_rev2, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'rev2@x.com'),
    (v_wp, c_p1, v_impp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'p1@resend.dev'),
    (v_wp, c_p2, v_impp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'p2@x.com'),
    (v_wq, c_q1, v_impq, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'q1@x.com');
  insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_w1, 'sup@x.com', 'unsubscribed');
  update manywolf.contacts set email_review_at = now(), email_review_import_id = v_imp where id = c_rev;

  -- 1) portão: ninguém de fora executa o set. B23c (12/11): a trava no ar pode estar released (a Wolf foi ligada em
  --    12/11); o teste fecha a trava aqui, dentro da própria transação (o raise final desfaz)
  perform manywolf.email_send_gate_set('closed');
  if has_function_privilege('authenticated', 'manywolf.email_send_gate_set(text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_send_gate_set(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_send_gate_set(text)', 'execute') then
    raise exception 'FALHOU 1: portão não nasceu closed e sem grant';
  end if;

  -- 2) lista de bloqueio imutável para qualquer papel (postgres e service_role); só entra endereço novo; a cascata de
  -- workspace removido passa
  begin update manywolf.email_suppressions set reason = 'bounced' where workspace_id = v_w1 and email = 'sup@x.com';
    v_e := v_e || '{"update": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('update', sqlstate); end;
  begin delete from manywolf.email_suppressions where workspace_id = v_w1 and email = 'sup@x.com';
    v_e := v_e || '{"delete": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('delete', sqlstate); end;
  begin truncate manywolf.email_suppressions;
    v_e := v_e || '{"truncate": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('truncate', sqlstate); end;
  -- o service_role tem grant all na tabela (20261003120000:537): quem recusa é o trigger
  set local role service_role;
  begin update manywolf.email_suppressions set reason = 'bounced' where workspace_id = v_w1 and email = 'sup@x.com';
    v_e := v_e || '{"sr_update": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sr_update', sqlstate); end;
  begin delete from manywolf.email_suppressions where workspace_id = v_w1 and email = 'sup@x.com';
    v_e := v_e || '{"sr_delete": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sr_delete', sqlstate); end;
  begin truncate manywolf.email_suppressions;
    v_e := v_e || '{"sr_truncate": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sr_truncate', sqlstate); end;
  reset role;
  insert into manywolf.workspaces (name) values (v_tag || '_wz') returning id into v_wz;
  insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_wz, 'z@x.com', 'bounced');
  begin delete from manywolf.workspaces where id = v_wz; v_e := v_e || '{"cascata": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cascata', sqlstate); end;
  if v_e is distinct from '{"update": "P0001", "delete": "P0001", "truncate": "P0001", "sr_update": "P0001",
       "sr_delete": "P0001", "sr_truncate": "P0001", "cascata": "ok"}'::jsonb
     or not exists (select 1 from manywolf.email_suppressions where workspace_id = v_w1 and email = 'sup@x.com'
                    and reason = 'unsubscribed')
     or exists (select 1 from manywolf.email_suppressions where workspace_id = v_wz) then
    raise exception 'FALHOU 2: lista de bloqueio %', v_e;
  end if;

  -- 3) rascunho: editor cria; viewer e não-membro recusados; modelo arquivado, tag de fora e campos inválidos
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.email_campaign_save(v_w1, null, null, 'Promo', null, 'Promo de outubro', 'Só hoje', 'ofertas',
    'resp@x.com', array[v_tag_a], array[v_tag_b]);
  begin perform manywolf.email_campaign_save(v_w2, null, null, 'X', null, null, null, null, null, null, null);
    v_e := v_e || '{"outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_ws', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', v_tdel, null, null, null, null, null, null);
    v_e := v_e || '{"arquivado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('arquivado', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', v_tw2, null, null, null, null, null, null);
    v_e := v_e || '{"modelo_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('modelo_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', null, null, null, null, null, array[v_tag_x], null);
    v_e := v_e || '{"tag_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tag_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', null, 'Linha' || chr(10) || 'quebrada', null, null,
      null, null, null);
    v_e := v_e || '{"assunto": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('assunto', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', null, null, null, 'Ofertas!', null, null, null);
    v_e := v_e || '{"remetente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('remetente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', null, null, null, null, 'nao-e-email', null, null);
    v_e := v_e || '{"resposta": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('resposta', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', null, null, null, null, null, null, null);
    v_e := v_e || '{"viewer": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text,
    true);
  set local role authenticated;
  begin perform manywolf.email_campaign_save(v_w1, null, null, 'X', null, null, null, null, null, null, null);
    v_e := v_e || '{"nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nao_membro', sqlstate || ' ' || sqlerrm); end;
  reset role;
  v_c1 := (v_r->>'id')::uuid;
  if v_e is distinct from jsonb_build_object('outro_ws', v_ws_nf, 'arquivado', v_tpl, 'modelo_w2', v_tpl,
       'tag_w2', 'P0002 Tag não encontrada.', 'assunto', '22023 Dados da campanha inválidos.',
       'remetente', '22023 Dados da campanha inválidos.', 'resposta', '22023 Dados da campanha inválidos.',
       'viewer', v_role, 'nao_membro', v_ws_nf)
     or (v_r->>'revision')::int <> 1
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_c1 and c.status = 'draft'
                    and c.from_local = 'ofertas' and c.tag_any = array[v_tag_a] and c.tag_none = array[v_tag_b]
                    and c.created_by = v_user) then
    raise exception 'FALHOU 3: rascunho % %', v_r, v_e;
  end if;

  -- 4) edição com revisão: certa sobe a revisão; velha é conflito; de outra pessoa (campanha inexistente) P0002
  v_e := '{}'::jsonb;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.email_campaign_save(v_w1, v_c1, 1, 'Promo', v_t1, 'Promo de outubro', 'Só hoje', 'ofertas',
    'resp@x.com', array[v_tag_a], array[v_tag_b]);
  begin perform manywolf.email_campaign_save(v_w1, v_c1, 1, 'Promo', v_t1, null, null, null, null, null, null);
    v_e := v_e || '{"revisao_velha": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('revisao_velha', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w1, gen_random_uuid(), 1, 'Promo', null, null, null, null, null, null,
      null);
    v_e := v_e || '{"inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('revisao_velha', v_conf, 'inexistente', v_nf)
     or (v_r->>'revision')::int <> 2
     or (select c.template_id from manywolf.email_campaigns c where c.id = v_c1) is distinct from v_t1 then
    raise exception 'FALHOU 4: edição % %', v_r, v_e;
  end if;

  -- 5) estimativa (todo membro lê): tag A sem tag B → ok1 e ok2 elegíveis, sup bloqueado; sem tags → mais rev (a
  -- revisar), none e old (sem consentimento: o de old é do e-mail antigo), tagb e rev2 elegíveis
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_r := manywolf.email_campaign_estimate(v_w1, array[v_tag_a], array[v_tag_b]);
  v_r2 := manywolf.email_campaign_estimate(v_w1, null, null);
  reset role;
  -- B30 (20270169120000): a estimativa ganhou "invalidos" (domínio reservado); aqui nenhum, com ou sem a B30
  if v_r - 'invalidos' is distinct from '{"elegiveis": 2, "sem_consentimento": 0, "bloqueados": 1, "a_revisar": 0}'::jsonb
     or v_r2 - 'invalidos' is distinct from '{"elegiveis": 4, "sem_consentimento": 2, "bloqueados": 1, "a_revisar": 1}'::jsonb
     or coalesce((v_r ->> 'invalidos')::int, 0) + coalesce((v_r2 ->> 'invalidos')::int, 0) <> 0 then
    raise exception 'FALHOU 5: estimativa % %', v_r, v_r2;
  end if;
  -- e-mail fora do formato não chega a existir (o check de contacts recusa)
  begin insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Inválido', 'Maiuscula@X.com');
    v_txt := 'aceitou';
  exception when others then v_txt := sqlstate; end;
  if v_txt is distinct from '23514' then raise exception 'FALHOU 5: e-mail inválido no contato: %', v_txt; end if;

  -- 6) remetente e endereço: só admin; editor 42501; inválido 22023; não-membro P0002
  v_e := '{}'::jsonb;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin perform manywolf.email_sender_settings_save(v_w1, 'Loja', 'Rua A, 1, Recife');
    v_e := v_e || '{"editor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('editor', sqlstate || ' ' || sqlerrm); end;
  -- 7a) agendar sem o endereço da empresa
  v_local := (now() + interval '1 hour') at time zone v_tz;
  begin perform manywolf.email_campaign_schedule(v_c1, 2, v_local, v_tz);
    v_e := v_e || '{"sem_endereco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_endereco', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin perform manywolf.email_sender_settings_save(v_w1, 'Loja <x>', 'Rua A');
    v_e := v_e || '{"invalido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('invalido', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_sender_settings_save(v_w2, 'Loja', 'Rua A, 1, Recife');
    v_e := v_e || '{"outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_ws', sqlstate || ' ' || sqlerrm); end;
  v_ok := manywolf.email_sender_settings_save(v_w1, 'Loja do Bairro', 'Rua A, 1, Recife, PE');
  reset role;
  if v_e is distinct from jsonb_build_object(
       'editor', '42501 Só o admin do workspace pode editar o remetente e o endereço.', 'sem_endereco', v_addr,
       'invalido', '22023 Preencha o nome do remetente (até 100 caracteres) e o endereço da empresa (de 5 a 300).',
       'outro_ws', v_ws_nf)
     or v_ok is distinct from true
     or not exists (select 1 from manywolf.email_sender_settings s where s.workspace_id = v_w1
                    and s.from_name = 'Loja do Bairro' and s.updated_by = v_user) then
    raise exception 'FALHOU 6: remetente %', v_e;
  end if;

  -- 7) agendamento: cada recusa (modelo; janela de 5 min e de 30 dias; domínio não verificado; domínio marcado), a
  -- marca velha que não vale e some, e o agendado com o snapshot
  v_e := '{}'::jsonb;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_r := manywolf.email_campaign_save(v_w1, null, null, 'Sem modelo', null, 'Assunto', null, null, null, null, null);
  begin perform manywolf.email_campaign_schedule((v_r->>'id')::uuid, 1, v_local, v_tz);
    v_e := v_e || '{"sem_modelo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_modelo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_schedule(v_c1, 2, ((now() + interval '4 minutes') at time zone v_tz), v_tz);
    v_e := v_e || '{"menos_5_min": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('menos_5_min', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_schedule(v_c1, 2, ((now() + interval '31 days') at time zone v_tz), v_tz);
    v_e := v_e || '{"mais_30_dias": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('mais_30_dias', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_schedule(v_c1, 1, v_local, v_tz);
    v_e := v_e || '{"revisao_velha": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('revisao_velha', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.email_domains set status = 'pending' where id = v_d1;
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_c1, 2, v_local, v_tz);
    v_e := v_e || '{"nao_verificado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nao_verificado', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.email_domains set status = 'verified', removing_at = now() - interval '1 minute' where id = v_d1;
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_c1, 2, v_local, v_tz);
    v_e := v_e || '{"marcado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marcado', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.email_domains set removing_at = now() - interval '11 minutes' where id = v_d1;
  set local role authenticated;
  v_r := manywolf.email_campaign_schedule(v_c1, 2, v_local, v_tz);
  reset role;
  if v_e is distinct from jsonb_build_object('sem_modelo', v_tpl, 'menos_5_min', v_min5, 'mais_30_dias', v_max30,
       'revisao_velha', v_conf, 'nao_verificado', v_dom, 'marcado', v_dom)
     or (v_r->>'revision')::int <> 3 or (v_r->>'elegiveis')::int <> 2
     or (select d.removing_at from manywolf.email_domains d where d.id = v_d1) is not null
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_c1 and c.status = 'scheduled'
                    and abs(extract(epoch from c.scheduled_at - (now() + interval '1 hour'))) < 1)
     or not exists (select 1 from manywolf.email_campaign_snapshots s where s.campaign_id = v_c1
                    and s.template_id = v_t1 and s.html = '<p>Oi {{first_name|"cliente"}}</p>'
                    and s.subject = 'Promo de outubro' and s.preheader = 'Só hoje' and s.from_name = 'Loja do Bairro'
                    and s.from_local = 'ofertas' and s.reply_to = 'resp@x.com'
                    and s.company_address = 'Rua A, 1, Recife, PE' and s.email_domain_id = v_d1
                    and s.variables = array['first_name']) then
    raise exception 'FALHOU 7: agendamento % %', v_r, v_e;
  end if;

  -- 8) depois de agendada: editar é "já começou"; transições pelas RPCs (pause, resume volta a scheduled sem início,
  -- cancel) e recusas pelo estado; o trigger recusa as transições fora da lista para qualquer papel
  v_e := '{}'::jsonb;
  set local role authenticated;
  begin perform manywolf.email_campaign_save(v_w1, v_c1, 3, 'Promo', v_t1, null, null, null, null, null, null);
    v_e := v_e || '{"editar_agendada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('editar_agendada', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_resume(v_c1, 3);
    v_e := v_e || '{"resume_agendada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('resume_agendada', sqlstate || ' ' || sqlerrm); end;
  v_r := manywolf.email_campaign_pause(v_c1, 3);
  v_r2 := manywolf.email_campaign_resume(v_c1, 4);
  reset role;
  if v_e is distinct from jsonb_build_object('editar_agendada', v_started, 'resume_agendada', v_conf)
     or v_r is distinct from '{"status": "paused", "revision": 4}'::jsonb
     or v_r2 is distinct from '{"status": "scheduled", "revision": 5}'::jsonb then
    raise exception 'FALHOU 8: transições pelas RPCs % % %', v_r, v_r2, v_e;
  end if;
  v_e := '{}'::jsonb;
  v_r := manywolf.email_campaign_save(v_w1, null, null, 'Rascunho', null, null, null, null, null, null, null);
  begin update manywolf.email_campaigns set status = 'done' where id = (v_r->>'id')::uuid;
    v_e := v_e || '{"draft_done": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('draft_done', sqlstate); end;
  begin update manywolf.email_campaigns set status = 'draft' where id = v_c1;
    v_e := v_e || '{"scheduled_draft": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('scheduled_draft', sqlstate); end;
  set local role authenticated;
  v_r2 := manywolf.email_campaign_cancel((v_r->>'id')::uuid, 1);
  begin perform manywolf.email_campaign_cancel((v_r->>'id')::uuid, 2);
    v_e := v_e || '{"cancelar_cancelada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cancelar_cancelada', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_pause((v_r->>'id')::uuid, 2);
    v_e := v_e || '{"pausar_cancelada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('pausar_cancelada', sqlstate || ' ' || sqlerrm); end;
  reset role;
  begin update manywolf.email_campaigns set status = 'scheduled' where id = (v_r->>'id')::uuid;
    v_e := v_e || '{"canceled_scheduled": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('canceled_scheduled', sqlstate); end;
  if v_e is distinct from jsonb_build_object('draft_done', '22023', 'scheduled_draft', '22023',
       'cancelar_cancelada', v_conf, 'pausar_cancelada', v_conf, 'canceled_scheduled', '22023')
     or v_r2 is distinct from '{"status": "canceled", "revision": 2}'::jsonb then
    raise exception 'FALHOU 8: trigger e recusas % %', v_r2, v_e;
  end if;

  -- 9) start: só agendada e vencida; materializa com os skipped (público da tag A sem B: ok1 e ok2 na fila, sup
  -- bloqueado; c_tagb fora pela tag B)
  v_r := manywolf.email_campaign_start(v_c1);
  update manywolf.email_campaigns set scheduled_at = now() - interval '1 minute' where id = v_c1;
  v_r2 := manywolf.email_campaign_start(v_c1);
  v_r3 := manywolf.email_campaign_start(v_c1);
  if v_r is distinct from '{"started": false, "status": "scheduled"}'::jsonb
     or v_r2 is distinct from '{"started": true, "status": "sending", "queued": 2}'::jsonb
     or v_r3 is distinct from '{"started": false, "status": "sending"}'::jsonb
     or (select jsonb_object_agg(r.contact_id::text, r.status) from manywolf.email_campaign_recipients r
         where r.campaign_id = v_c1)
        is distinct from jsonb_build_object(c_ok1::text, 'queued', c_ok2::text, 'queued', c_sup::text,
          'skipped_suppressed')
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_c1 and c.recipients_total = 3
                    and c.skipped_count = 1 and c.started_at is not null) then
    raise exception 'FALHOU 9: start % % % %', v_r, v_r2, v_r3,
      (select jsonb_agg(r.status) from manywolf.email_campaign_recipients r where r.campaign_id = v_c1);
  end if;

  -- 10) claim: portão closed não pega nada; open pega 1 (ok2 foi bloqueada depois do start: skipped no lote), com a
  -- chave gravada, posição 0 e token cujo sha256 é o gravado; 2º claim espera o lote em aberto
  v_r := manywolf.email_campaign_claim_batch(v_c1);
  -- B23 (20270136120000): o open deixou de existir; com ela, released (sem ela, open como antes)
  perform manywolf.email_send_gate_set(case when to_regclass('manywolf.email_send_releases') is null then 'open'
    else 'released' end);
  if to_regclass('manywolf.email_send_releases') is not null then
    execute 'insert into manywolf.email_send_releases (workspace_id) select w.id from manywolf.workspaces w '
      || 'where w.name like $1 on conflict do nothing' using '%' || v_tag || '%';
  end if;
  insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_w1, 'ok2@x.com', 'complaint');
  v_r2 := manywolf.email_campaign_claim_batch(v_c1);
  v_r3 := manywolf.email_campaign_claim_batch(v_c1);
  if v_r is distinct from '{"status": "gate_closed"}'::jsonb
     or v_r2->>'status' <> 'claimed' or (v_r2->>'batch_no')::int <> 1
     or v_r2->>'idempotency_key' <> 'mw-camp-' || v_c1::text || '-1'
     or jsonb_array_length(v_r2->'recipients') <> 1 or v_r2->'recipients'->0->>'email' <> 'ok1@x.com'
     or (v_r2->'recipients'->0->>'position')::int <> 0 or v_r2->'recipients'->0->>'first_name' is not null
     or v_r2->'recipients'->0->>'name' <> 'Ana' or v_r2->>'subject' <> 'Promo de outubro'
     or v_r2->'from' is distinct from jsonb_build_object('name', 'Loja do Bairro', 'local', 'ofertas',
          'domain', 'a-' || v_tag || '.com.br')
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.contact_id = c_ok1
                    and r.status = 'sending' and r.batch_no = 1 and r.position = 0 and r.claimed_at is not null
                    and r.unsubscribe_token_hash
                        = encode(sha256(convert_to(v_r2->'recipients'->0->>'unsubscribe_token', 'UTF8')), 'hex'))
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.contact_id = c_ok2
                    and r.status = 'skipped_suppressed' and r.batch_no is null)
     or not exists (select 1 from manywolf.email_campaign_batches b where b.campaign_id = v_c1 and b.batch_no = 1
                    and b.state = 'sending' and b.attempts = 0 and b.idempotency_key = v_r2->>'idempotency_key')
     or v_r3->>'status' <> 'wait' then
    raise exception 'FALHOU 10: claim % % %', v_r, v_r2, v_r3;
  end if;
  -- 10b) token de descadastro: é o HMAC-SHA256 do id do destinatário com a chave do Vault; outra leitura do lote dá o
  -- mesmo token; os 3 destinatários de C1 têm o sha256 do HMAC do próprio id, todos diferentes; o token não está em
  -- nenhuma coluna do destinatário nem do lote
  select s.decrypted_secret into v_key from vault.decrypted_secrets s where s.name = 'mw_email_unsubscribe_key';
  v_r3 := manywolf.email_campaign_batch_payload(v_c1, 1, 'claimed');
  v_txt := v_r2->'recipients'->0->>'unsubscribe_token';
  select count(*), count(distinct r.unsubscribe_token_hash) into v_n, v_n2
  from manywolf.email_campaign_recipients r
  where r.campaign_id = v_c1
    and r.unsubscribe_token_hash
        = encode(sha256(convert_to(encode(extensions.hmac(r.id::text, v_key, 'sha256'), 'hex'), 'UTF8')), 'hex');
  if v_key is null or v_txt is null or v_txt !~ '^[0-9a-f]{64}$'
     or v_txt <> encode(extensions.hmac(v_r2->'recipients'->0->>'id', v_key, 'sha256'), 'hex')
     or v_r3->'recipients'->0->>'unsubscribe_token' is distinct from v_txt
     or v_n <> 3 or v_n2 <> 3
     or (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id = v_c1) <> 3
     or exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1
                and position(v_txt in row_to_json(r)::text) > 0)
     or exists (select 1 from manywolf.email_campaign_batches b where b.campaign_id = v_c1
                and position(v_txt in row_to_json(b)::text) > 0) then
    raise exception 'FALHOU 10b: token % %', v_n, v_n2;
  end if;

  -- 11) resultado: payload diferente recusado; sent grava os ids; repetir não aplica; claim vazio; finish com aviso
  v_e := '{}'::jsonb;
  v_r := manywolf.email_campaign_batch_result(v_c1, 1, 'mw-camp-' || v_c1::text || '-1', v_sha, 'sent',
    jsonb_build_array('re_' || v_tag || '_1'), null);
  begin perform manywolf.email_campaign_batch_result(v_c1, 1, 'mw-camp-' || v_c1::text || '-1', v_sha2, 'sent',
      jsonb_build_array('re_x'), null);
    v_e := v_e || '{"payload_diferente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('payload_diferente', sqlstate); end;
  begin perform manywolf.email_campaign_batch_result(v_c1, 1, 'outra-chave', v_sha, 'sent', '[]', null);
    v_e := v_e || '{"chave_errada": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('chave_errada', sqlstate); end;
  v_r2 := manywolf.email_campaign_batch_result(v_c1, 1, 'mw-camp-' || v_c1::text || '-1', v_sha, 'sent',
    jsonb_build_array('re_' || v_tag || '_1'), null);
  v_r3 := manywolf.email_campaign_claim_batch(v_c1);
  if v_e is distinct from '{"payload_diferente": "22023", "chave_errada": "P0002"}'::jsonb
     or v_r is distinct from '{"applied": true, "state": "sent"}'::jsonb
     or v_r2 is distinct from '{"applied": false, "state": "sent"}'::jsonb
     or v_r3 is distinct from '{"status": "empty"}'::jsonb
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c1 and r.contact_id = c_ok1
                    and r.status = 'sent' and r.resend_email_id = 're_' || v_tag || '_1' and r.sent_at is not null)
     or not exists (select 1 from manywolf.email_campaign_batches b where b.campaign_id = v_c1 and b.batch_no = 1
                    and b.state = 'sent' and b.payload_sha256 = v_sha) then
    raise exception 'FALHOU 11: resultado % % % %', v_r, v_r2, v_r3, v_e;
  end if;
  v_r := manywolf.email_campaign_finish(v_c1);
  if v_r is distinct from '{"status": "done", "finished": true, "sent": 1}'::jsonb
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_c1 and c.status = 'done'
                    and c.sent_count = 1 and c.skipped_count = 2 and c.finished_at is not null)
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'email_campaign_done'
                    and n.body = 'A campanha Promo terminou: 1 e-mails enviados.') then
    raise exception 'FALHOU 11: finish %', v_r;
  end if;

  -- 12) repetição: transient espera e repete com a mesma chave; rate_limited não gasta tentativa; depois de 24 h do 1º
  -- envio o lote vira unknown e não sai mais; failed marca os destinatários. Campanhas C2 (tagb e rev2) e C3 (tagb)
  v_c2 := ((manywolf.email_campaign_save(v_w1, null, null, 'C2', v_t1, 'Assunto', null, null, null, null, null))
    ->>'id')::uuid;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c2, v_w1, v_t1, '<p>x</p>', 'x', '{}', 'Assunto', 'Loja', 'contato', 'Rua A, 1', v_d1);
  update manywolf.email_campaigns set status = 'scheduled', scheduled_at = now() - interval '1 minute' where id = v_c2;
  update manywolf.email_campaigns set tag_any = array[v_tag_b] where id = v_c2;
  -- rev2 vira "a revisar" depois do start: o lote não a leva
  v_r := manywolf.email_campaign_start(v_c2);
  update manywolf.contacts set email_review_at = now(), email_review_import_id = v_imp where id = c_rev2;
  update manywolf.email_campaigns set tag_any = '{}' where id = v_c2;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c2, v_w1, c_rev2, 'rev2@x.com', repeat('c', 64));
  v_r := manywolf.email_campaign_claim_batch(v_c2);
  v_r2 := manywolf.email_campaign_batch_result(v_c2, 1, v_r->>'idempotency_key', v_sha, 'transient', null, 'timeout');
  v_r3 := manywolf.email_campaign_claim_batch(v_c2);
  if v_r->>'status' <> 'claimed' or jsonb_array_length(v_r->'recipients') <> 1
     or v_r->'recipients'->0->>'email' <> 'tagb@x.com'
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c2 and r.contact_id = c_rev2
                    and r.status = 'skipped_review')
     or v_r2 is distinct from '{"applied": true, "state": "retry"}'::jsonb
     or v_r3->>'status' <> 'wait'
     or not exists (select 1 from manywolf.email_campaign_batches b where b.campaign_id = v_c2 and b.batch_no = 1
                    and b.attempts = 1 and b.next_attempt_at > now() and b.last_error_code = 'timeout') then
    raise exception 'FALHOU 12: transient % % %', v_r, v_r2, v_r3;
  end if;
  update manywolf.email_campaign_batches set next_attempt_at = now() - interval '1 second'
  where campaign_id = v_c2 and batch_no = 1;
  v_r := manywolf.email_campaign_claim_batch(v_c2);
  v_r2 := manywolf.email_campaign_batch_result(v_c2, 1, v_r->>'idempotency_key', v_sha, 'rate_limited', null, null);
  if v_r->>'status' <> 'retry' or v_r->>'idempotency_key' <> 'mw-camp-' || v_c2::text || '-1'
     or v_r2 is distinct from '{"applied": true, "state": "retry"}'::jsonb
     or not exists (select 1 from manywolf.email_campaign_batches b where b.campaign_id = v_c2 and b.batch_no = 1
                    and b.attempts = 1 and b.last_error_code = 'rate_limited') then
    raise exception 'FALHOU 12: retry e 429 % %', v_r, v_r2;
  end if;
  update manywolf.email_campaign_batches set next_attempt_at = now() - interval '1 second',
    first_sent_at = now() - interval '25 hours'
  where campaign_id = v_c2 and batch_no = 1;
  v_r := manywolf.email_campaign_claim_batch(v_c2);
  if v_r is distinct from '{"status": "empty"}'::jsonb
     or not exists (select 1 from manywolf.email_campaign_batches b where b.campaign_id = v_c2 and b.batch_no = 1
                    and b.state = 'unknown')
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c2
                    and r.contact_id = c_tagb and r.status = 'unknown') then
    raise exception 'FALHOU 12: 24 h %', v_r;
  end if;
  v_c3 := ((manywolf.email_campaign_save(v_w1, null, null, 'C3', v_t1, 'Assunto', null, null, null, array[v_tag_b],
    null))->>'id')::uuid;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c3, v_w1, v_t1, '<p>x</p>', 'x', '{}', 'Assunto', 'Loja', 'contato', 'Rua A, 1', v_d1);
  update manywolf.email_campaigns set status = 'scheduled', scheduled_at = now() - interval '1 minute' where id = v_c3;
  v_r := manywolf.email_campaign_start(v_c3);
  v_r := manywolf.email_campaign_claim_batch(v_c3);
  v_r2 := manywolf.email_campaign_batch_result(v_c3, 1, v_r->>'idempotency_key', v_sha, 'failed', null, 'http_422');
  if v_r2 is distinct from '{"applied": true, "state": "failed"}'::jsonb
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_c3
                    and r.contact_id = c_tagb and r.status = 'failed')
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_c3 and c.failed_count = 1) then
    raise exception 'FALHOU 12: failed % %', v_r, v_r2;
  end if;

  -- 13) domínio marcado no claim: a campanha vai para paused domain_unverified, com aviso
  v_c4 := ((manywolf.email_campaign_save(v_w1, null, null, 'C4', v_t1, 'Assunto', null, null, null, array[v_tag_b],
    null))->>'id')::uuid;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_c4, v_w1, v_t1, '<p>x</p>', 'x', '{}', 'Assunto', 'Loja', 'contato', 'Rua A, 1', v_d1);
  update manywolf.email_campaigns set status = 'scheduled', scheduled_at = now() - interval '1 minute' where id = v_c4;
  v_r := manywolf.email_campaign_start(v_c4);
  update manywolf.email_domains set removing_at = now() where id = v_d1;
  v_r := manywolf.email_campaign_claim_batch(v_c4);
  if v_r is distinct from '{"status": "paused", "reason": "domain_unverified"}'::jsonb
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_c4 and c.status = 'paused'
                    and c.pause_reason = 'domain_unverified')
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1
                    and n.kind = 'email_campaign_paused_domain'
                    and n.body = 'A campanha C4 foi pausada porque o domínio de envio não está verificado.') then
    raise exception 'FALHOU 13: domínio marcado no claim %', v_r;
  end if;

  -- 14) remoção do domínio: com C4 pausada (viva), begin e delete recusam com o texto; cancelada, begin grava a marca e
  -- devolve o token (B5.4g2), abort com o token limpa (repetir devolve false), begin de outro workspace P0002, delete
  -- conclui
  v_e := '{}'::jsonb;
  update manywolf.email_domains set removing_at = null where id = v_d1;
  begin perform manywolf.email_domain_delete_begin(v_w1, v_d1); v_e := v_e || '{"begin_viva": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('begin_viva', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_delete(v_d1, 'removed'); v_e := v_e || '{"delete_viva": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('delete_viva', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_delete_begin(v_w2, v_d1); v_e := v_e || '{"begin_outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('begin_outro_ws', sqlstate || ' ' || sqlerrm); end;
  -- sem campanha viva no domínio (C2, C3 e C4 canceladas)
  update manywolf.email_campaigns set status = 'canceled', pause_reason = null, paused_at = null
  where workspace_id = v_w1 and status in ('scheduled', 'sending', 'paused');
  v_tok := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_txt := (select d.removing_at::text from manywolf.email_domains d where d.id = v_d1);
  v_r := jsonb_build_object('abort1', manywolf.email_domain_delete_abort(v_w1, v_d1, v_tok));
  v_r := v_r || jsonb_build_object('abort2', manywolf.email_domain_delete_abort(v_w1, v_d1, v_tok));
  if v_e is distinct from jsonb_build_object('begin_viva', v_live, 'delete_viva', v_live,
       'begin_outro_ws', 'P0002 Domínio de envio não encontrado.')
     or v_tok is null or v_txt is null
     or v_r is distinct from '{"abort1": true, "abort2": false}'::jsonb
     or (select d.removing_at from manywolf.email_domains d where d.id = v_d1) is not null then
    raise exception 'FALHOU 14: remoção do domínio % % %', v_e, v_txt, v_r;
  end if;

  -- 15) portão test: só workspace mw-prova-email- e só lote todo em @resend.dev
  perform manywolf.email_send_gate_set('test');
  v_cp := gen_random_uuid();
  insert into manywolf.email_campaigns (id, workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_cp, v_wp, 'Prova', v_tp, 'Assunto', 'scheduled', now() - interval '1 minute');
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_cp, v_wp, v_tp, '<p>p</p>', 'p', '{}', 'Assunto', 'Prova', 'contato', 'Rua P, 1', v_dp);
  v_r := manywolf.email_campaign_start(v_cp);
  v_r := manywolf.email_campaign_claim_batch(v_cp);
  delete from manywolf.contact_email_consents where contact_id = c_p2;
  v_r2 := manywolf.email_campaign_claim_batch(v_cp);
  v_c5 := gen_random_uuid();
  insert into manywolf.email_campaigns (id, workspace_id, name, template_id, subject, status, scheduled_at)
  values (v_c5, v_w1, 'Fora do prefixo', v_t1, 'Assunto', 'sending', now());
  v_r3 := manywolf.email_campaign_claim_batch(v_c5);
  if v_r is distinct from '{"status": "gate_test_refused"}'::jsonb
     or v_r2->>'status' <> 'claimed' or jsonb_array_length(v_r2->'recipients') <> 1
     or v_r2->'recipients'->0->>'email' <> 'p1@resend.dev'
     or v_r3 is distinct from '{"status": "gate_test_refused"}'::jsonb then
    raise exception 'FALHOU 15: portão test % % %', v_r, v_r2, v_r3;
  end if;
  -- B23 (20270136120000): o open deixou de existir; com ela, released (sem ela, open como antes)
  perform manywolf.email_send_gate_set(case when to_regclass('manywolf.email_send_releases') is null then 'open'
    else 'released' end);
  if to_regclass('manywolf.email_send_releases') is not null then
    execute 'insert into manywolf.email_send_releases (workspace_id) select w.id from manywolf.workspaces w '
      || 'where w.name like $1 on conflict do nothing' using '%' || v_tag || '%';
  end if;

  -- 16) teto do dia em Tóquio: 500 já saíram hoje → paused quota; pausa de ontem volta sozinha; dobra só com dado de
  -- entrega e devolução abaixo de 2%; a virada do dia é a de Tóquio
  v_today_q := (now() at time zone 'Asia/Tokyo')::date::timestamp at time zone 'Asia/Tokyo';
  v_cq := gen_random_uuid();
  insert into manywolf.email_campaigns (id, workspace_id, name, template_id, subject, status, scheduled_at, started_at)
  values (v_cq, v_wq, 'Teto', v_tq, 'Assunto', 'sending', now() - interval '1 day', now() - interval '1 day');
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address, email_domain_id)
  values (v_cq, v_wq, v_tq, '<p>q</p>', 'q', '{}', 'Assunto', 'Teto', 'contato', 'Rua Q, 1', v_dq);
  -- 500 enviados hoje (contatos de lastro, um por linha)
  insert into manywolf.contacts (workspace_id, name, email)
  select v_wq, 'L' || g, 'l' || g || '@x.com' from generate_series(1, 600) g;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, claimed_at, sent_at)
  select v_cq, v_wq, c.id, c.email, 'sent', 900 + (row_number() over (order by c.email))::int / 100,
    ((row_number() over (order by c.email))::int % 100), encode(sha256(convert_to(c.id::text, 'UTF8')), 'hex'),
    v_today_q + interval '1 second', v_today_q + interval '1 second'
  from manywolf.contacts c where c.workspace_id = v_wq and c.name like 'L%' and c.email <> 'q1@x.com'
  order by c.email limit 500;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_cq, v_wq, c_q1, 'q1@x.com', repeat('d', 64));
  v_r := manywolf.email_campaign_claim_batch(v_cq);
  if v_r is distinct from '{"status": "paused", "reason": "quota", "daily_cap": 500}'::jsonb
     or not exists (select 1 from manywolf.email_campaigns c where c.id = v_cq and c.status = 'paused'
                    and c.pause_reason = 'quota') then
    raise exception 'FALHOU 16: teto %', v_r;
  end if;
  -- no dia seguinte do fuso: os 500 ficam no dia anterior (1 s antes da virada), a pausa é de ontem e o claim retoma;
  -- sem dado de entrega o teto não dobra
  update manywolf.email_campaign_recipients set claimed_at = v_today_q - interval '1 second'
  where campaign_id = v_cq and status = 'sent';
  update manywolf.email_campaigns set paused_at = v_today_q - interval '1 second' where id = v_cq;
  update manywolf.email_send_quota set cap_day = cap_day - 1 where workspace_id = v_wq;
  v_r := manywolf.email_campaign_claim_batch(v_cq);
  if v_r->>'status' <> 'claimed' or jsonb_array_length(v_r->'recipients') <> 1
     or (select q.daily_cap from manywolf.email_send_quota q where q.workspace_id = v_wq) <> 500 then
    raise exception 'FALHOU 16: retomada do dia seguinte %', v_r;
  end if;
  -- dobra: 500 de ontem com dado de entrega e 9 devoluções (1,8%) → 1.000; com 10 (2%) → mantém
  update manywolf.email_campaign_recipients set delivered_at = claimed_at where campaign_id = v_cq and status = 'sent';
  update manywolf.email_campaign_recipients set status = 'bounced'
  where id in (select r.id from manywolf.email_campaign_recipients r where r.campaign_id = v_cq and r.status = 'sent'
               order by r.id limit 9);
  update manywolf.email_send_quota set cap_day = cap_day - 1 where workspace_id = v_wq;
  select q.cap, q.used_today into v_cap, v_used from manywolf.email_daily_quota(v_wq) q;
  update manywolf.email_campaign_recipients set status = 'bounced'
  where id in (select r.id from manywolf.email_campaign_recipients r where r.campaign_id = v_cq and r.status = 'sent'
               order by r.id limit 1);
  update manywolf.email_send_quota set cap_day = cap_day - 1, daily_cap = 500 where workspace_id = v_wq;
  select q.cap into v_n from manywolf.email_daily_quota(v_wq) q;
  if v_cap <> 1000 or v_used <> 1 or v_n <> 500 then
    raise exception 'FALHOU 16: dobra % (usados hoje %), com 2%% de devolução %', v_cap, v_used, v_n;
  end if;

  -- 17) 50.000 destinatários: com 50.001 elegíveis o agendamento recusa com o texto
  v_e := '{}'::jsonb;
  insert into manywolf.workspaces (name) values (v_tag || '_w5') returning id into v_w5;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w5, v_user, 'editor');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w5, 'f-' || v_tag || '.com.br', v_tag || '-rs5', 'verified', now());
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address)
  values (v_w5, 'Grande', 'Rua G, 1, Recife');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w5, 'G', 'html', '<p>g</p>', '<p>g</p>', 'g', v_user, v_user) returning id into v_t1;
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w5, v_user, 'g1.csv', repeat('a', 64), 100, 50000, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_user, now(), 'v1', v_terms_sha, 50000) returning id into v_imp;
  -- a importação vai até 50.000 linhas (20261003120000:70): o 50.001º consentimento vem de uma 2ª importação
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w5, v_user, 'g2.csv', repeat('a', 64), 100, 1, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_user, now(), 'v1', v_terms_sha, 1) returning id into v_imp5;
  insert into manywolf.contacts (workspace_id, email) select v_w5, 'g' || g || '@x.com' from generate_series(1, 50001) g;
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_w5, c.id, case when c.email = 'g50001@x.com' then v_imp5 else v_imp end, 'Formulário do site', v_user,
    now(), 'v1', v_terms_sha, c.email
  from manywolf.contacts c where c.workspace_id = v_w5;
  set local role authenticated;
  v_r := manywolf.email_campaign_save(v_w5, null, null, 'Grande', v_t1, 'Assunto', null, null, null, null, null);
  begin perform manywolf.email_campaign_schedule((v_r->>'id')::uuid, 1, v_local, v_tz);
    v_e := v_e || '{"50001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('50001', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('50001', v_50k) then
    raise exception 'FALHOU 17: 50.000 %', v_e;
  end if;

  -- 18) privilégios, RLS, Realtime e uma versão de cada função
  select string_agg(r || ':' || f || '=' || has_function_privilege(r, f, 'execute'), ', ' order by r, f) into v_txt
  from unnest(array['anon', 'authenticated', 'service_role']) r,
       unnest(array['manywolf.email_campaign_save(uuid, uuid, int, text, uuid, text, text, text, text, uuid[], uuid[])',
                    'manywolf.email_campaign_claim_batch(uuid)', 'manywolf.email_domain_delete_begin(uuid, uuid)']) f;
  if v_txt <> 'anon:manywolf.email_campaign_claim_batch(uuid)=false, '
       || 'anon:manywolf.email_campaign_save(uuid, uuid, int, text, uuid, text, text, text, text, uuid[], uuid[])=false, '
       || 'anon:manywolf.email_domain_delete_begin(uuid, uuid)=false, '
       || 'authenticated:manywolf.email_campaign_claim_batch(uuid)=false, '
       || 'authenticated:manywolf.email_campaign_save(uuid, uuid, int, text, uuid, text, text, text, text, uuid[], uuid[])=true, '
       || 'authenticated:manywolf.email_domain_delete_begin(uuid, uuid)=false, '
       || 'service_role:manywolf.email_campaign_claim_batch(uuid)=true, '
       || 'service_role:manywolf.email_campaign_save(uuid, uuid, int, text, uuid, text, text, text, text, uuid[], uuid[])=false, '
       || 'service_role:manywolf.email_domain_delete_begin(uuid, uuid)=true' then
    raise exception 'FALHOU 18: grants de função %', v_txt;
  end if;
  if has_table_privilege('authenticated', 'manywolf.email_campaign_snapshots', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_campaign_recipients', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_campaign_batches', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_send_quota', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_send_gate', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_campaigns', 'insert')
     or has_table_privilege('service_role', 'manywolf.email_campaign_recipients', 'select')
     or not has_table_privilege('authenticated', 'manywolf.email_campaigns', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'removing_at', 'select')
     or not exists (select 1 from pg_catalog.pg_publication_tables t where t.pubname = 'supabase_realtime'
                    and t.schemaname = 'manywolf' and t.tablename = 'email_campaigns')
     or (select count(*) from pg_catalog.pg_trigger t where t.tgrelid = 'manywolf.email_suppressions'::regclass
         and not t.tgisinternal and t.tgenabled = 'A') <> 2 then
    raise exception 'FALHOU 18: tabelas, Realtime ou triggers';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from manywolf.email_campaigns c where c.workspace_id in (v_wp, v_wq, v_w2);
  select count(*) into v_n2 from manywolf.email_campaigns c where c.workspace_id = v_w1;
  reset role;
  if v_n <> 0 or v_n2 < 5 then
    raise exception 'FALHOU 18: RLS (vizinhos %, w1 %)', v_n, v_n2;
  end if;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_campaign_save', 'email_campaign_estimate',
    'email_campaign_schedule', 'email_campaign_pause', 'email_campaign_resume', 'email_campaign_cancel',
    'email_campaign_start', 'email_campaign_claim_batch', 'email_campaign_batch_result', 'email_campaign_finish',
    'email_domain_delete_begin', 'email_domain_delete_abort', 'email_domain_delete', 'email_send_gate_set',
    'email_sender_settings_save');
  if v_n <> 15 then raise exception 'FALHOU 18: versões das funções (%)', v_n; end if;
  -- o delete conclui, sem campanha viva (a do teto cancelada), e a marca vai com a linha
  update manywolf.email_campaigns set status = 'canceled' where id = v_cq;
  update manywolf.email_domains set removing_at = now() where id = v_dq;
  v_ok := manywolf.email_domain_delete(v_dq, 'removed');
  if v_ok is distinct from true or exists (select 1 from manywolf.email_domains d where d.id = v_dq) then
    raise exception 'FALHOU 18: delete do domínio sem campanha viva';
  end if;

  raise exception 'OK: portão nasce closed e sem grant; lista de bloqueio recusa UPDATE, DELETE e TRUNCATE (cascata de workspace removido passa); rascunho com papéis, revisão e textos; estimativa (consentimento antigo, bloqueado, marca da L.19, tags); agendamento com cada recusa (modelo, endereço, 5 min, 30 dias, domínio não verificado e marcado; marca velha some) e snapshot; transições pelo trigger e pelas RPCs; start com skipped; claim com portão closed, test e open, bloqueio e L.19 no lote, chave antes do sending, token com o sha256 gravado; resultado sent, payload diferente recusado, rate_limited sem tentativa, transient com espera, unknown depois de 24 h, failed; finish com aviso; domínio marcado pausa com aviso; remoção (begin, abort e delete) com campanha viva recusada; teto do dia (pausa, retomada no dia seguinte do fuso, dobra só com dado de entrega abaixo de 2%%); 50.000; privilégios, RLS, Realtime e uma versão de cada função passaram (rollback proposital)';
end
$$;
