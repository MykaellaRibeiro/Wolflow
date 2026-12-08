-- Importação de contatos por CSV (B5.1): e-mail normalizado e único por workspace, chave do telefone com e sem o 9,
-- importação por papel (admin e editor; agent recusado; não-membro e outro workspace P0002), consentimento obrigatório
-- e gravado por contato, lista de bloqueio por workspace, junção pelo e-mail e pelo telefone de contato sem e-mail
-- (Instagram), conflito de telefone ignorado, só acrescenta (nome e campo preenchem o vazio, tags somam), limite de 50
-- tags novas por importação, lote repetido e fora de ordem sem efeito, relatório por motivo e linhas do CSV de erros,
-- 2ª importação das mesmas linhas sem duplicar; bucket privado, permissões e versões.
-- B5.1b (20261003130000): contact_import_access com o workspace canônico e recusa de agent, viewer, não-membro e
-- inexistente; e-mail de um contato e telefone de outro em phone_conflict sem mudar nenhum dos dois; prévia
-- (contact_import_preview) com a mesma resolução do lote; too_many_columns e avisos da Edge; lote recusado antes do loop
-- acima de 2 MB, com string acima de 1.000, 51 tags, 51 campos ou chave de campo longa; consentimento com versão e
-- sha256 do texto; consent_terms só leitura; insert no bucket recusado para authenticated e anon.
-- B5.1c (20261004120000): codificação gravada na importação e no relatório, inválida recusada; consent_terms com UPDATE
-- e DELETE recusados para postgres e service_role, versão nova por insert; consentimento com o sha256 do texto exibido,
-- de outra versão e nulo recusados; contact_import_new_tags com a comparação do lote, teto de 5.000 e papéis.
-- B5.1d (20261004150000): TRUNCATE de consent_terms com e sem CASCADE, de contact_email_consents e de contact_imports
-- CASCADE recusado para postgres e service_role, também em session_replication_role = replica se o teste conseguir
-- definir, sem mudar nada; service_role sem TRUNCATE nas duas tabelas; os 3 triggers ENABLE ALWAYS.
-- B5.1d2 (20261004170000): service_role sem INSERT, UPDATE e DELETE direto em contact_email_consents e consent_terms e
-- sem DELETE em contact_imports; anon, authenticated e service_role sem INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER e
-- REFERENCES na trilha (DELETE, TRUNCATE, TRIGGER e REFERENCES em contact_imports); lote segue gravando consentimento;
-- exclusão de contato e de workspace como service_role leva consentimentos e importações por cascata.
-- B5.1d3 (20261004190000): contact_imports sem INSERT e UPDATE para os 3 papéis; depois do start, service_role não
-- troca origem, quem consentiu nem hash, não cria importação e não executa start nem lote; o lote grava o
-- consentimento com os valores do start.
-- B5.1d4 (20261004210000): consentimento com o e-mail da linha (o de contacts.email no lote), not null, check de
-- formato e índice (workspace_id, email); e-mail do contato trocado não muda o consentimento e some da regra da B5.4.
-- O usuário é um que já existe em auth.users; o papel dele em w1 muda entre as chamadas. As chamadas rodam como
-- authenticated; as conferências, como postgres. Termina em rollback.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_k_ig uuid; v_k_mail uuid; v_k_mail2 uuid; v_k_noname uuid; v_c1 uuid; v_c2 uuid;
  v_imp uuid; v_imp2 uuid; v_imp_w2 uuid; v_imp_admin uuid; v_imp3 uuid; v_imp4 uuid;
  v_sha text := repeat('a', 64);
  v_rows1 jsonb; v_rows2 jsonb; v_rows3 jsonb; v_big jsonb;
  v_r jsonb; v_r2 jsonb; v_r3 jsonb; v_r4 jsonb;
  v_report jsonb; v_report2 jsonb; v_report3 jsonb; v_lines jsonb;
  v_prev jsonb; v_prev3 jsonb;
  v_access uuid;
  v_terms_sha text; v_terms_sha2 text;
  v_new text[];
  v_body text;
  v_status text; v_status2 text;
  v_e jsonb := '{}'::jsonb;
  v_n int; v_n2 int;
  v_contacts_before int;
  v_terms_n int; v_cons_n int; v_imports_n int;
  v_replica text; v_replica_note text;
  v_expected jsonb;
  v_true text[];
  v_w3 uuid; v_imp5 uuid; v_imp6 uuid; v_k_new uuid;
  v_ws_nf text := 'P0002 Workspace não encontrado.';
  v_imp_nf text := 'P0002 Importação não encontrada.';
  v_role text := '42501 Seu papel neste workspace não permite importar contatos.';
  v_file text := '22023 O arquivo precisa ser um CSV de até 10 MB.';
  v_too_many text := '22023 O arquivo precisa ter de 1 a 50 mil linhas de contato.';
  v_map text := '22023 Escolha a coluna do e-mail.';
  v_src text := '22023 Informe de onde vieram os contatos (de 3 a 200 caracteres).';
  v_conf text := '22023 Confirme que os contatos autorizaram receber seus e-mails.';
  v_pre text := '22023 Confirme a origem dos contatos antes de importar.';
  v_batch text := '22023 Não foi possível ler o lote da importação.';
  v_terms text := '22023 O texto de consentimento mudou. Recarregue a página e confirme de novo.';
  v_enc text := '22023 Escolha a codificação do arquivo.';
  v_immutable text := 'P0001 O texto de consentimento não muda: publique uma versão nova.';
  v_source text := 'Loja virtual, clientes com opt-in';
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms_sha from manywolf.consent_terms t
  where t.version = 'v1';
  if v_terms_sha is null then raise exception 'FALHOU: consent_terms sem a versão v1'; end if;

  -- montagem, como postgres: w1 com o usuário editor, w2 sem ele
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.custom_fields (workspace_id, key, label, field_type) values
    (v_w1, 'cidade', 'Cidade', 'text'), (v_w1, 'pontos', 'Pontos', 'number'),
    (v_w1, 'nascimento', 'Nascimento', 'date');
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'VIP');
  -- contato do Instagram com o telefone sem o 9, como chega do WhatsApp, e sem e-mail
  insert into manywolf.contacts (workspace_id, username, phone) values (v_w1, v_tag || '_ig', '+558187654321')
  returning id into v_k_ig;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w1, v_k_ig, 'instagram', v_tag || '_igsid');
  insert into manywolf.contacts (workspace_id, email, name) values (v_w1, 'existe@example.com', 'Nome Antigo')
  returning id into v_k_mail;
  insert into manywolf.contacts (workspace_id, email, phone) values (v_w1, 'outro@example.com', '+558134567890')
  returning id into v_k_mail2;
  insert into manywolf.contacts (workspace_id, email) values (v_w1, 'semnome@example.com') returning id into v_k_noname;
  -- mesmo e-mail em outro workspace é outro contato
  insert into manywolf.contacts (workspace_id, email) values (v_w2, 'existe@example.com');
  insert into manywolf.email_suppressions (workspace_id, email, reason) values
    (v_w1, 'bloqueado@example.com', 'unsubscribed'), (v_w2, 'livre@example.com', 'bounced');

  -- 1. estrutura: e-mail fora do formato e repetido no workspace recusados; chave do telefone
  begin
    insert into manywolf.contacts (workspace_id, email) values (v_w1, 'Upper@Example.com');
    v_e := v_e || '{"maiuscula": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('maiuscula', sqlstate); end;
  begin
    insert into manywolf.contacts (workspace_id, email) values (v_w1, ' espaco@example.com');
    v_e := v_e || '{"espaco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('espaco', sqlstate); end;
  begin
    insert into manywolf.contacts (workspace_id, email) values (v_w1, 'existe@example.com');
    v_e := v_e || '{"repetido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('repetido', sqlstate); end;
  begin
    insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_w1, 'x@example.com', 'outro');
    v_e := v_e || '{"motivo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('motivo', sqlstate); end;
  if v_e is distinct from '{"maiuscula": "23514", "espaco": "23514", "repetido": "23505", "motivo": "23514"}'::jsonb then
    raise exception 'FALHOU 1: constraints %', v_e;
  end if;
  if manywolf.phone_match_key('+5581987654321') is distinct from '+558187654321'
     or manywolf.phone_match_key('+558187654321') is distinct from '+558187654321'
     or manywolf.phone_match_key('+5581961234567') is distinct from '+558161234567'
     or manywolf.phone_match_key('+5511912345678') is distinct from '+5511912345678'
     or manywolf.phone_match_key('+558134567890') is distinct from '+558134567890'
     or manywolf.phone_match_key('+14155552671') is distinct from '+14155552671'
     or not manywolf.email_is_valid('o''neil+lista@sub.example.com.br')
     or manywolf.email_is_valid('a..b@example.com') or manywolf.email_is_valid('a@example.123')
     or manywolf.email_is_valid(null) then
    raise exception 'FALHOU 1: phone_match_key ou email_is_valid';
  end if;

  -- 2. editor: cria, recusas de entrada e de workspace, consentimento, bloqueados, lote antes de começar
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_imp := manywolf.create_contact_import(v_w1, '  lista.csv ', v_sha, 100, 12, '{"email": 0}', 'utf-8');
  begin perform manywolf.create_contact_import(v_w2, 'a.csv', v_sha, 100, 12, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"cria_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', 'x', 100, 12, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"sha": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sha', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 10485761, 12, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"tamanho": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tamanho', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 100, 50001, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"linhas": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('linhas', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 100, 12, '{"name": 1}', 'utf-8');
    v_e := v_e || '{"sem_email": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_email', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 100, 12, '{"email": 0}', 'latin1');
    v_e := v_e || '{"codificacao_invalida": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('codificacao_invalida', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 100, 12, '{"email": 0}', null);
    v_e := v_e || '{"codificacao_nula": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('codificacao_nula', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp, 1, '[{"email": "a@example.com"}]');
    v_e := v_e || '{"lote_antes": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote_antes', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, '  ' || chr(160) || ' ', true, 'v1', v_terms_sha);
    v_e := v_e || '{"origem_vazia": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('origem_vazia', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, false, 'v1', v_terms_sha);
    v_e := v_e || '{"sem_confirmar": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_confirmar', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, null, 'v1', v_terms_sha);
    v_e := v_e || '{"confirmar_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('confirmar_nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, true, 'v0', v_terms_sha);
    v_e := v_e || '{"texto_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('texto_inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, true, null, v_terms_sha);
    v_e := v_e || '{"texto_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('texto_nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, true, 'v1', repeat('b', 64));
    v_e := v_e || '{"sha_diferente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sha_diferente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, true, 'v1', null);
    v_e := v_e || '{"sha_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sha_nulo', sqlstate || ' ' || sqlerrm); end;
  v_report := manywolf.contact_import_report(v_imp);
  v_status := manywolf.start_contact_import(v_imp, '  ' || v_source || '  ', true, 'v1', v_terms_sha);
  v_status2 := manywolf.start_contact_import(v_imp, 'outra origem', true, 'v0', null);
  v_prev := manywolf.contact_import_preview(v_w1, jsonb_build_array(jsonb_build_object('email', 'bloqueado@example.com'),
    jsonb_build_object('email', 'livre@example.com'), jsonb_build_object('email', 'novo@example.com')));
  begin perform manywolf.contact_import_preview(v_w1,
      (select jsonb_agg(jsonb_build_object('email', 'a' || i || '@example.com')) from generate_series(1, 5001) i));
    v_e := v_e || '{"previa_5001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('previa_5001', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_preview(v_w1, '{"email": "a@example.com"}');
    v_e := v_e || '{"previa_objeto": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('previa_objeto', sqlstate || ' ' || sqlerrm); end;
  reset role;

  if v_e is distinct from jsonb_build_object('cria_w2', v_ws_nf, 'sha', v_file, 'tamanho', v_file,
       'linhas', v_too_many, 'sem_email', v_map, 'codificacao_invalida', v_enc, 'codificacao_nula', v_enc,
       'lote_antes', v_pre, 'origem_vazia', v_src,
       'sem_confirmar', v_conf, 'confirmar_nulo', v_conf, 'texto_inexistente', v_terms, 'texto_nulo', v_terms,
       'sha_diferente', v_terms, 'sha_nulo', v_terms,
       'previa_5001', '22023 Não foi possível conferir a prévia.',
       'previa_objeto', '22023 Não foi possível conferir a prévia.') then
    raise exception 'FALHOU 2: recusas %', v_e;
  end if;
  if v_report->>'status' is distinct from 'previewed' or (v_report->>'total_rows')::int <> 12
     or v_report->>'file_name' is distinct from 'lista.csv' or v_report->>'workspace_id' is distinct from v_w1::text
     or v_report->>'encoding' is distinct from 'utf-8' then
    raise exception 'FALHOU 2: relatório antes de começar %', v_report;
  end if;
  if v_status is distinct from 'running' or v_status2 is distinct from 'running'
     or (select i.consent_source || ':' || i.consented_by from manywolf.contact_imports i where i.id = v_imp)
        is distinct from v_source || ':' || v_user
     or (select i.terms_version || ':' || i.terms_sha256 from manywolf.contact_imports i where i.id = v_imp)
        is distinct from 'v1:' || v_terms_sha
     or (select i.created_by from manywolf.contact_imports i where i.id = v_imp) is distinct from v_user
     or (select count(*) from manywolf.contact_imports i where i.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU 2: consentimento % %', v_status, v_status2;
  end if;
  if v_prev is distinct from '[{"outcome": "blocked", "key": null, "claim": null},
       {"outcome": "create", "key": null, "claim": null}, {"outcome": "create", "key": null, "claim": null}]'::jsonb then
    raise exception 'FALHOU 2: prévia dos bloqueados %', v_prev;
  end if;

  -- 3. lote 1 (linhas 1 a 10)
  v_rows1 := jsonb_build_array(
    -- 1: telefone com o 9 casa com o contato do Instagram sem o 9 e sem e-mail: ele ganha o e-mail e o nome
    jsonb_build_object('email', 'novo@example.com', 'name', 'Novo', 'phone', '+5581987654321', 'tags', '[]'::jsonb,
      'fields', '{}'::jsonb, 'warnings', '[]'::jsonb),
    -- 2: mesmo e-mail: nome antigo fica, telefone preenche, tags somam, campo de valor inválido vira aviso
    jsonb_build_object('email', 'existe@example.com', 'name', 'Nome Novo', 'phone', '+5581999990000',
      'tags', jsonb_build_array('VIP', 'vip', ' Clientes '),
      'fields', jsonb_build_object('cidade', 'Recife', 'pontos', 'abc', 'nascimento', '2026-02-30'),
      'warnings', '[]'::jsonb),
    jsonb_build_object('issue', 'email_invalid'),
    jsonb_build_object('issue', 'duplicate_in_file'),
    jsonb_build_object('email', 'bloqueado@example.com', 'name', 'Bloq', 'tags', jsonb_build_array('Nunca')),
    -- 6: telefone de contato com outro e-mail
    jsonb_build_object('email', 'conflito@example.com', 'phone', '+558134567890'),
    -- 7: criado; telefone fora do formato, tag longa e campo inexistente viram aviso
    jsonb_build_object('email', 'criado@example.com', 'name', 'Criado', 'phone', 'abc',
      'tags', jsonb_build_array('Clientes', repeat('x', 51)),
      'fields', jsonb_build_object('pontos', 12.5, 'nascimento', '2026-02-28', 'inexistente', 'x'),
      'warnings', '[]'::jsonb),
    -- 8: bloqueado só em w2
    jsonb_build_object('email', 'livre@example.com'),
    -- 9: e-mail fora do formato mesmo vindo como válido
    jsonb_build_object('email', 'Maiuscula@Example.com'),
    -- 10: nome vazio é preenchido
    jsonb_build_object('email', 'semnome@example.com', 'name', 'Preenchido'));
  -- 11: 51 tags no arquivo chegam como a Edge manda (csv.ts:256-257: as 50 primeiras e tags_limit); 50 novas, só 49
  -- cabem depois de Clientes; 12: limite atingido, a existente entra
  v_rows2 := jsonb_build_array(
    jsonb_build_object('email', 'novo2@example.com',
      'tags', (select jsonb_agg('t' || lpad(i::text, 2, '0') order by i) from generate_series(1, 50) i),
      'warnings', jsonb_build_array('tags_limit')),
    jsonb_build_object('email', 'novo3@example.com', 'tags', jsonb_build_array('t52', 'VIP')));

  v_e := '{}'::jsonb;
  select count(*) into v_contacts_before from manywolf.contacts c where c.workspace_id = v_w1;
  set local role authenticated;
  v_r := manywolf.import_contacts_batch(v_imp, 1, v_rows1);
  -- repetido e fora de ordem: sem efeito
  v_r2 := manywolf.import_contacts_batch(v_imp, 1, v_rows1);
  v_r3 := manywolf.import_contacts_batch(v_imp, 12, jsonb_build_array(jsonb_build_object('email', 'x@example.com')));
  begin perform manywolf.import_contacts_batch(v_imp, 11, v_rows2 || jsonb_build_array(jsonb_build_object('email', 'y@example.com')));
    v_e := v_e || '{"passa_do_total": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('passa_do_total', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp, 11, (select jsonb_agg(jsonb_build_object('issue', 'email_invalid'))
                                                           from generate_series(1, 1001)));
    v_e := v_e || '{"lote_1001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote_1001', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp, 11, '[]');
    v_e := v_e || '{"lote_vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote_vazio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp, 11, '[{"issue": "blocked"}, {"email": "z@example.com"}]');
    v_e := v_e || '{"motivo_da_edge": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('motivo_da_edge', sqlstate || ' ' || sqlerrm); end;
  v_r4 := manywolf.import_contacts_batch(v_imp, 11, v_rows2);
  v_report := manywolf.contact_import_report(v_imp);
  v_lines := manywolf.contact_import_issue_lines(v_imp);
  reset role;

  if v_e is distinct from jsonb_build_object('passa_do_total', v_batch, 'lote_1001', v_batch, 'lote_vazio', v_batch,
       'motivo_da_edge', v_batch) then
    raise exception 'FALHOU 3: recusas de lote %', v_e;
  end if;
  if v_r is distinct from '{"applied": true, "processed_through": 10, "status": "running"}'::jsonb
     or v_r2 is distinct from '{"applied": false, "processed_through": 10, "status": "running"}'::jsonb
     or v_r3 is distinct from '{"applied": false, "processed_through": 10, "status": "running"}'::jsonb
     or v_r4 is distinct from '{"applied": true, "processed_through": 12, "status": "done"}'::jsonb then
    raise exception 'FALHOU 3: retorno dos lotes % % % %', v_r, v_r2, v_r3, v_r4;
  end if;
  -- contato do Instagram: o mesmo, com e-mail e nome; telefone dele fica
  if (select c.email || ':' || c.name || ':' || c.phone from manywolf.contacts c where c.id = v_k_ig)
       is distinct from 'novo@example.com:Novo:+558187654321'
     or (select count(*) from manywolf.contact_channels cc where cc.contact_id = v_k_ig and cc.channel = 'instagram') <> 1
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w1
         and manywolf.phone_match_key(c.phone) = '+558187654321') <> 1 then
    raise exception 'FALHOU 3: contato do Instagram';
  end if;
  if (select c.name || ':' || c.phone from manywolf.contacts c where c.id = v_k_mail)
       is distinct from 'Nome Antigo:+5581999990000'
     or (select string_agg(t.name, ',' order by t.name) from manywolf.contact_tags ct
         join manywolf.tags t on t.id = ct.tag_id where ct.contact_id = v_k_mail) is distinct from 'Clientes,VIP'
     or (select string_agg(f.key || '=' || v.value::text, ',' order by f.key) from manywolf.contact_field_values v
         join manywolf.custom_fields f on f.id = v.field_id where v.contact_id = v_k_mail) is distinct from 'cidade="Recife"'
     or (select c.name from manywolf.contacts c where c.id = v_k_noname) is distinct from 'Preenchido'
     or (select c.email || ':' || c.phone from manywolf.contacts c where c.id = v_k_mail2)
        is distinct from 'outro@example.com:+558134567890' then
    raise exception 'FALHOU 3: contatos atualizados';
  end if;
  if (select c.name || ':' || coalesce(c.phone, 'sem telefone') from manywolf.contacts c
      where c.workspace_id = v_w1 and c.email = 'criado@example.com') is distinct from 'Criado:sem telefone'
     or (select string_agg(f.key || '=' || v.value::text, ',' order by f.key) from manywolf.contact_field_values v
         join manywolf.custom_fields f on f.id = v.field_id join manywolf.contacts c on c.id = v.contact_id
         where c.workspace_id = v_w1 and c.email = 'criado@example.com') is distinct from 'nascimento="2026-02-28",pontos=12.5'
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w1
                and c.email in ('bloqueado@example.com', 'conflito@example.com', 'maiuscula@example.com'))
     or exists (select 1 from manywolf.tags t where t.workspace_id = v_w1 and t.name in ('Nunca', 't50', 't51', 't52'))
     or (select count(*) from manywolf.tags t where t.workspace_id = v_w1) <> 51
     or (select count(*) from manywolf.contact_tags ct join manywolf.contacts c on c.id = ct.contact_id
         where c.workspace_id = v_w1 and c.email = 'novo2@example.com') <> 49
     or (select string_agg(t.name, ',') from manywolf.contact_tags ct join manywolf.tags t on t.id = ct.tag_id
         join manywolf.contacts c on c.id = ct.contact_id
         where c.workspace_id = v_w1 and c.email = 'novo3@example.com') is distinct from 'VIP'
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w1) <> v_contacts_before + 4 then
    raise exception 'FALHOU 3: contatos criados, bloqueados e tags';
  end if;
  if (select count(*) from manywolf.contact_email_consents x where x.import_id = v_imp) <> 7
     or exists (select 1 from manywolf.contact_email_consents x where x.import_id = v_imp
                and (x.source <> v_source or x.granted_by <> v_user or x.workspace_id <> v_w1
                     or x.terms_version <> 'v1' or x.terms_sha256 <> v_terms_sha))
     or not exists (select 1 from manywolf.contact_email_consents x where x.import_id = v_imp and x.contact_id = v_k_ig)
     or exists (select 1 from manywolf.contact_email_consents x where x.import_id = v_imp and x.contact_id = v_k_mail2) then
    raise exception 'FALHOU 3: consentimentos';
  end if;
  if v_report->>'status' is distinct from 'done' or (v_report->>'processed_rows')::int <> 12
     or (v_report->>'created')::int <> 4 or (v_report->>'updated')::int <> 3 or (v_report->>'new_tags')::int <> 50
     or v_report->'ignored' is distinct from
        '{"email_invalid": 2, "duplicate_in_file": 1, "blocked": 1, "phone_conflict": 1}'::jsonb
     or v_report->'warnings' is distinct from
        '{"field_invalid": 2, "phone_invalid": 1, "tag_invalid": 1, "tags_limit": 2}'::jsonb
     or v_report->>'consent_source' is distinct from v_source or v_report->>'finished_at' is null then
    raise exception 'FALHOU 3: relatório %', v_report;
  end if;
  if v_lines is distinct from '[[2, "field_invalid"], [3, "email_invalid"], [4, "duplicate_in_file"], [5, "blocked"],
       [6, "phone_conflict"], [7, "field_invalid"], [7, "phone_invalid"], [7, "tag_invalid"], [9, "email_invalid"],
       [11, "tags_limit"], [12, "tags_limit"]]'::jsonb then
    raise exception 'FALHOU 3: linhas do CSV de erros %', v_lines;
  end if;

  -- 4. as mesmas linhas importadas de novo: nenhum contato novo, consentimento da 2ª importação, tags sem repetir
  select count(*) into v_n from manywolf.contact_tags ct where ct.contact_id = v_k_mail;
  set local role authenticated;
  v_imp2 := manywolf.create_contact_import(v_w1, 'lista.csv', v_sha, 100, 12, '{"email": 0}', 'utf-8');
  perform manywolf.start_contact_import(v_imp2, v_source, true, 'v1', v_terms_sha);
  perform manywolf.import_contacts_batch(v_imp2, 1, v_rows1);
  perform manywolf.import_contacts_batch(v_imp2, 11, v_rows2);
  v_report2 := manywolf.contact_import_report(v_imp2);
  reset role;
  if (v_report2->>'created')::int <> 0 or (v_report2->>'updated')::int <> 7
     or (select count(*) from manywolf.contacts c where c.workspace_id = v_w1) <> v_contacts_before + 4
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w1 and c.email is not null
                group by c.email having count(*) > 1)
     or (select count(*) from manywolf.contact_email_consents x where x.contact_id = v_k_mail) <> 2
     or (select count(*) from manywolf.contact_tags ct where ct.contact_id = v_k_mail) <> v_n then
    raise exception 'FALHOU 4: 2ª importação %', v_report2;
  end if;

  -- 5. agent recusado em tudo; viewer recusado no acesso e na prévia; admin cria; RLS do relatório só para admin e
  -- editor
  v_e := '{}'::jsonb;
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.contact_import_access(v_w1); v_e := v_e || '{"acesso": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('acesso', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 100, 12, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"cria": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_preview(v_w1, '[{"email": "a@example.com"}]'); v_e := v_e || '{"previa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('previa', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_new_tags(v_w1, array['x']); v_e := v_e || '{"tags_novas": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tags_novas', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp, v_source, true, 'v1', v_terms_sha); v_e := v_e || '{"comeca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('comeca', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp, 13, '[{"email": "a@example.com"}]');
    v_e := v_e || '{"lote": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_report(v_imp); v_e := v_e || '{"relatorio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('relatorio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_issue_lines(v_imp); v_e := v_e || '{"linhas": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('linhas', sqlstate || ' ' || sqlerrm); end;
  select count(*) into v_n from manywolf.contact_imports i where i.workspace_id in (v_w1, v_w2);
  reset role;
  if v_e is distinct from jsonb_build_object('acesso', v_role, 'cria', v_role, 'previa', v_role, 'tags_novas', v_role,
       'comeca', v_role, 'lote', v_role, 'relatorio', v_role, 'linhas', v_role) or v_n <> 0 then
    raise exception 'FALHOU 5: agent % (via RLS: %)', v_e, v_n;
  end if;
  v_e := '{}'::jsonb;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.contact_import_access(v_w1); v_e := v_e || '{"acesso": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('acesso', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_preview(v_w1, '[{"email": "a@example.com"}]'); v_e := v_e || '{"previa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('previa', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('acesso', v_role, 'previa', v_role) then
    raise exception 'FALHOU 5: viewer %', v_e;
  end if;

  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_imp_admin := manywolf.create_contact_import(v_w1, 'admin.csv', v_sha, 100, 1, '{"email": 0}', 'utf-8');
  select count(*) into v_n from manywolf.contact_imports i where i.workspace_id in (v_w1, v_w2);
  reset role;
  if v_imp_admin is null or v_n <> 3 then raise exception 'FALHOU 5: admin criou % e vê % pela RLS', v_imp_admin, v_n; end if;

  -- 6. importação de outro workspace e não-membro: P0002 em tudo
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding)
  values (v_w2, v_user, 'w2.csv', v_sha, 100, 1, '{"email": 0}', 'utf-8') returning id into v_imp_w2;
  v_e := '{}'::jsonb;
  set local role authenticated;
  begin perform manywolf.contact_import_report(v_imp_w2); v_e := v_e || '{"relatorio_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('relatorio_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.start_contact_import(v_imp_w2, v_source, true, 'v1', v_terms_sha);
    v_e := v_e || '{"comeca_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('comeca_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(gen_random_uuid(), 1, '[{"email": "a@example.com"}]');
    v_e := v_e || '{"lote_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote_inexistente', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text,
    true);
  set local role authenticated;
  begin perform manywolf.create_contact_import(v_w1, 'a.csv', v_sha, 100, 12, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"cria_nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_nao_membro', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_new_tags(v_w1, array['x']); v_e := v_e || '{"tags_novas_nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tags_novas_nao_membro', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_issue_lines(v_imp); v_e := v_e || '{"linhas_nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('linhas_nao_membro', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_access(v_w1); v_e := v_e || '{"acesso_nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('acesso_nao_membro', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.contact_import_preview(v_w1, '[]'); v_e := v_e || '{"previa_nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('previa_nao_membro', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('relatorio_w2', v_imp_nf, 'comeca_w2', v_imp_nf,
       'lote_inexistente', v_imp_nf, 'cria_nao_membro', v_ws_nf, 'tags_novas_nao_membro', v_ws_nf,
       'linhas_nao_membro', v_imp_nf,
       'acesso_nao_membro', v_ws_nf, 'previa_nao_membro', v_ws_nf)
     or (select i.status from manywolf.contact_imports i where i.id = v_imp_w2) is distinct from 'previewed' then
    raise exception 'FALHOU 6: outro workspace e não-membro %', v_e;
  end if;

  -- 7. bucket privado, sem policy em storage.objects; permissões e versões
  if not exists (select 1 from storage.buckets b where b.id = 'mw-contact-imports' and not b.public
                 and b.file_size_limit = 10485760 and b.allowed_mime_types = array['text/csv'])
     or exists (select 1 from pg_policies p where p.schemaname = 'storage'
                and (coalesce(p.qual, '') || coalesce(p.with_check, '')) like '%mw-contact-imports%') then
    raise exception 'FALHOU 7: bucket';
  end if;
  -- B5.1b: contact_import_blocked saiu. B5.1c: create_contact_import com p_encoding e start_contact_import com
  -- p_terms_sha256, sem overload; contact_import_new_tags nova
  if (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('create_contact_import', 'contact_import_access',
        'contact_import_preview', 'contact_import_new_tags', 'start_contact_import', 'import_contacts_batch',
        'contact_import_report', 'contact_import_issue_lines')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 8
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('create_contact_import', 'contact_import_access',
           'contact_import_preview', 'contact_import_blocked', 'contact_import_new_tags', 'start_contact_import',
           'import_contacts_batch', 'contact_import_report', 'contact_import_issue_lines', 'contact_import_workspace',
           'contact_import_resolve', 'email_is_valid', 'phone_match_key', 'consent_terms_immutable')) <> 13
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('contact_import_workspace', 'contact_import_resolve',
           'email_is_valid', 'phone_match_key', 'consent_terms_immutable')
           and not p.prosecdef and p.proconfig = array['search_path=""']) <> 5
     or pg_get_function_identity_arguments('manywolf.start_contact_import'::regproc)
        <> 'p_import_id uuid, p_consent_source text, p_consent_confirmed boolean, p_terms_version text, p_terms_sha256 text'
     or pg_get_function_identity_arguments('manywolf.create_contact_import'::regproc)
        <> 'p_workspace_id uuid, p_file_name text, p_file_sha256 text, p_file_size integer, p_total_rows integer, '
           || 'p_mapping jsonb, p_encoding text'
     or not exists (select 1 from pg_trigger t where t.tgrelid = 'manywolf.consent_terms'::regclass
                    and t.tgname = 'consent_terms_immutable' and t.tgenabled = 'A') then
    raise exception 'FALHOU 7: versões';
  end if;
  if has_function_privilege('anon', 'manywolf.create_contact_import(uuid, text, text, int, int, jsonb, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.import_contacts_batch(uuid, int, jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.contact_import_report(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.contact_import_access(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.contact_import_preview(uuid, jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.contact_import_new_tags(uuid, text[])', 'execute')
     or has_function_privilege('anon', 'manywolf.start_contact_import(uuid, text, boolean, text, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.create_contact_import(uuid, text, text, int, int, jsonb, text)',
       'execute')
     or not has_function_privilege('authenticated', 'manywolf.contact_import_access(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.contact_import_preview(uuid, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.contact_import_new_tags(uuid, text[])', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.start_contact_import(uuid, text, boolean, text, text)',
       'execute')
     or not has_function_privilege('authenticated', 'manywolf.import_contacts_batch(uuid, int, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.contact_import_report(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.contact_import_issue_lines(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.contact_import_workspace(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.contact_import_resolve(uuid, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_is_valid(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.phone_match_key(text)', 'execute')
     or not has_table_privilege('authenticated', 'manywolf.consent_terms', 'select')
     or has_table_privilege('authenticated', 'manywolf.consent_terms', 'insert')
     or has_table_privilege('authenticated', 'manywolf.consent_terms', 'update')
     or has_table_privilege('anon', 'manywolf.consent_terms', 'select')
     or has_table_privilege('authenticated', 'manywolf.contact_imports', 'insert')
     or has_table_privilege('authenticated', 'manywolf.contact_imports', 'update')
     or not has_table_privilege('authenticated', 'manywolf.contact_imports', 'select')
     or has_table_privilege('authenticated', 'manywolf.contact_import_issues', 'select')
     or has_table_privilege('authenticated', 'manywolf.contact_email_consents', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_suppressions', 'select')
     or has_table_privilege('anon', 'manywolf.contact_imports', 'select') then
    raise exception 'FALHOU 7: permissões';
  end if;

  -- 8. B5.1b, como admin de w1 (papel da seção 5)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  -- e-mail de C1 (sem telefone) com o telefone de C2 (sem e-mail); outro_x e outro_y com o mesmo celular no arquivo
  insert into manywolf.contacts (workspace_id, email, name) values (v_w1, 'c1@example.com', 'C1') returning id into v_c1;
  insert into manywolf.contacts (workspace_id, username, phone) values (v_w1, v_tag || '_c2', '+5581955554444')
  returning id into v_c2;
  v_rows3 := jsonb_build_array(
    jsonb_build_object('email', 'c1@example.com', 'name', 'C1 novo', 'phone', '+5581955554444'),
    jsonb_build_object('email', 'outro_x@example.com', 'phone', '+5581977771111'),
    jsonb_build_object('email', 'outro_y@example.com', 'phone', '+5581977771111'),
    -- telefone de contato com outro e-mail (outro@example.com)
    jsonb_build_object('email', 'novo.outro@example.com', 'phone', '+558134567890'),
    jsonb_build_object('issue', 'too_many_columns'),
    jsonb_build_object('email', 'avisos@example.com',
      'warnings', jsonb_build_array('name_invalid', 'tag_invalid', 'tags_limit', 'desconhecido')));
  -- lote de 1.000 linhas com ~4 KB cada (md5, sem compressão): acima de 2 MB
  select jsonb_agg(jsonb_build_object('email', 'g' || i || '@example.com', 'name', x.s,
           'fields', jsonb_build_object('f1', x.s, 'f2', x.s, 'f3', x.s)))
    into v_big
  from generate_series(1, 1000) i
  cross join lateral (select string_agg(md5(i::text || '-' || j::text), '') as s from generate_series(1, 31) j) x;

  v_e := '{}'::jsonb;
  set local role authenticated;
  v_access := manywolf.contact_import_access(upper(v_w1::text)::uuid);
  begin perform manywolf.contact_import_access(gen_random_uuid()); v_e := v_e || '{"acesso_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('acesso_inexistente', sqlstate || ' ' || sqlerrm); end;
  v_prev3 := manywolf.contact_import_preview(v_w1, (select jsonb_agg(r.value - 'name' - 'warnings' order by r.ord)
    from jsonb_array_elements(v_rows3) with ordinality as r(value, ord) where r.value ? 'email'));
  v_imp3 := manywolf.create_contact_import(v_w1, 'b51b.csv', v_sha, 100, 6, '{"email": 0}', 'utf-8');
  perform manywolf.start_contact_import(v_imp3, v_source, true, 'v1', v_terms_sha);
  -- tetos do lote antes do loop
  begin perform manywolf.import_contacts_batch(v_imp3, 1, v_big); v_e := v_e || '{"lote_2mb": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote_2mb', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp3, 1,
      jsonb_build_array(jsonb_build_object('email', 'a@example.com', 'name', repeat('n', 1001))));
    v_e := v_e || '{"string_1001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('string_1001', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp3, 1, jsonb_build_array(jsonb_build_object('email', 'a@example.com',
      'tags', (select jsonb_agg('t' || i) from generate_series(1, 51) i))));
    v_e := v_e || '{"tags_51": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tags_51', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp3, 1, jsonb_build_array(jsonb_build_object('email', 'a@example.com',
      'fields', (select jsonb_object_agg('f' || i, 'x') from generate_series(1, 51) i))));
    v_e := v_e || '{"campos_51": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('campos_51', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp3, 1, jsonb_build_array(jsonb_build_object('email', 'a@example.com',
      'fields', jsonb_build_object(repeat('k', 1001), 'x'))));
    v_e := v_e || '{"chave_1001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('chave_1001', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.import_contacts_batch(v_imp3, 1, jsonb_build_array(jsonb_build_object('email', 'a@example.com',
      'tags', jsonb_build_array(repeat('t', 1001)))));
    v_e := v_e || '{"tag_1001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tag_1001', sqlstate || ' ' || sqlerrm); end;
  select i.processed_through into v_n from manywolf.contact_imports i where i.id = v_imp3;
  v_r := manywolf.import_contacts_batch(v_imp3, 1, v_rows3);
  v_report3 := manywolf.contact_import_report(v_imp3);
  select t.body into v_body from manywolf.consent_terms t where t.version = 'v1';
  begin insert into manywolf.consent_terms (version, body) values ('v9', 'texto qualquer de teste');
    v_e := v_e || '{"termo_insert": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_insert', sqlstate); end;
  -- insert direto no bucket com o JWT de authenticated
  begin insert into storage.objects (bucket_id, name) values ('mw-contact-imports', v_w1 || '/intruso.csv');
    v_e := v_e || '{"bucket_authenticated": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('bucket_authenticated', sqlstate); end;
  reset role;
  set local role anon;
  begin insert into storage.objects (bucket_id, name) values ('mw-contact-imports', v_w1 || '/intruso-anon.csv');
    v_e := v_e || '{"bucket_anon": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('bucket_anon', sqlstate); end;
  begin perform 1 from manywolf.consent_terms; v_e := v_e || '{"termo_anon": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_anon', sqlstate); end;
  reset role;

  if v_access is distinct from v_w1
     or v_e is distinct from jsonb_build_object('acesso_inexistente', v_ws_nf, 'lote_2mb', v_batch,
       'string_1001', v_batch, 'tags_51', v_batch, 'campos_51', v_batch, 'chave_1001', v_batch, 'tag_1001', v_batch,
       'termo_insert', '42501', 'bucket_authenticated', '42501', 'bucket_anon', '42501', 'termo_anon', '42501')
     or v_n <> 0 or v_body is null then
    raise exception 'FALHOU 8: acesso, tetos do lote, texto e bucket % (processed %)', v_e, v_n;
  end if;
  -- prévia: a mesma resolução do lote; a 3ª linha só vira conflito pelo claim da 2ª (a Edge marca)
  if v_prev3 is distinct from '[{"outcome": "phone_conflict", "key": "+5581955554444", "claim": null},
       {"outcome": "create", "key": "+558177771111", "claim": "+558177771111"},
       {"outcome": "create", "key": "+558177771111", "claim": "+558177771111"},
       {"outcome": "phone_conflict", "key": "+558134567890", "claim": null},
       {"outcome": "create", "key": null, "claim": null}]'::jsonb then
    raise exception 'FALHOU 8: prévia %', v_prev3;
  end if;
  -- lote: C1 e C2 intactos, um contato por chave de telefone, too_many_columns e avisos da Edge
  if v_r is distinct from '{"applied": true, "processed_through": 6, "status": "done"}'::jsonb
     or (select coalesce(c.phone, '-') || ':' || c.name from manywolf.contacts c where c.id = v_c1) is distinct from '-:C1'
     or (select coalesce(c.email, '-') || ':' || c.phone from manywolf.contacts c where c.id = v_c2)
        is distinct from '-:+5581955554444'
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w1 and c.phone is not null
                group by manywolf.phone_match_key(c.phone) having count(*) > 1)
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w1
                and c.email in ('outro_y@example.com', 'novo.outro@example.com'))
     or (v_report3->>'created')::int <> 2 or (v_report3->>'updated')::int <> 0
     or v_report3->'ignored' is distinct from '{"phone_conflict": 3, "too_many_columns": 1}'::jsonb
     or v_report3->'warnings' is distinct from '{"name_invalid": 1, "tag_invalid": 1, "tags_limit": 1}'::jsonb
     or v_report3->>'terms_version' is distinct from 'v1'
     or manywolf.contact_import_issue_lines(v_imp3) is distinct from '[[1, "phone_conflict"], [3, "phone_conflict"],
          [4, "phone_conflict"], [5, "too_many_columns"], [6, "name_invalid"], [6, "tag_invalid"], [6, "tags_limit"]]'::jsonb
     or (select count(*) from manywolf.contact_email_consents x where x.import_id = v_imp3
         and x.terms_version = 'v1' and x.terms_sha256 = v_terms_sha) <> 2 then
    raise exception 'FALHOU 8: lote % relatório %', v_r, v_report3;
  end if;

  -- 9. B5.1c, como admin de w1: consent_terms imutável para postgres e service_role, versão nova por insert;
  -- consentimento com o sha256 do texto da versão; codificação gravada; tags novas pela comparação do lote
  v_e := '{}'::jsonb;
  begin update manywolf.consent_terms set body = body || ' ' where version = 'v1';
    v_e := v_e || '{"termo_update_postgres": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_update_postgres', sqlstate || ' ' || sqlerrm); end;
  begin delete from manywolf.consent_terms where version = 'v1'; v_e := v_e || '{"termo_delete_postgres": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_delete_postgres', sqlstate || ' ' || sqlerrm); end;
  set local role service_role;
  begin update manywolf.consent_terms set body = body || ' ' where version = 'v1';
    v_e := v_e || '{"termo_update_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_update_service', sqlstate); end;
  begin delete from manywolf.consent_terms where version = 'v1'; v_e := v_e || '{"termo_delete_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_delete_service', sqlstate); end;
  reset role;
  insert into manywolf.consent_terms (version, body)
  values ('v2', 'Versão de teste do texto de consentimento, só dentro desta transação.');
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms_sha2 from manywolf.consent_terms t
  where t.version = 'v2';
  set local role authenticated;
  v_imp4 := manywolf.create_contact_import(v_w1, 'b51c.csv', v_sha, 100, 1, '{"email": 0}', 'windows-1252');
  begin perform manywolf.start_contact_import(v_imp4, v_source, true, 'v2', v_terms_sha);
    v_e := v_e || '{"v2_com_sha_v1": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('v2_com_sha_v1', sqlstate || ' ' || sqlerrm); end;
  v_status := manywolf.start_contact_import(v_imp4, v_source, true, 'v2', v_terms_sha2);
  v_report := manywolf.contact_import_report(v_imp4);
  -- existem VIP, Clientes e t01 a t49 (seção 3)
  v_new := manywolf.contact_import_new_tags(v_w1, array['vip', ' Clientes ', 'T01', 'Nova', 'Outra', 'Nova']);
  begin perform manywolf.contact_import_new_tags(v_w1, (select array_agg('t' || i) from generate_series(1, 5001) i));
    v_e := v_e || '{"tags_5001": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tags_5001', sqlstate || ' ' || sqlerrm); end;
  reset role;

  if v_e is distinct from jsonb_build_object('termo_update_postgres', v_immutable, 'termo_delete_postgres', v_immutable,
       -- B5.1d2: service_role sem UPDATE e DELETE, o privilégio recusa antes do trigger
       'termo_update_service', '42501', 'termo_delete_service', '42501', 'v2_com_sha_v1', v_terms,
       'tags_5001', '22023 Não foi possível conferir a prévia.')
     or (select count(*) from manywolf.consent_terms t where t.version = 'v1' and t.body = v_body) <> 1 then
    raise exception 'FALHOU 9: texto imutável, sha256 e teto %', v_e;
  end if;
  if v_status is distinct from 'running'
     or (select i.terms_version || ':' || i.terms_sha256 || ':' || i.encoding from manywolf.contact_imports i
         where i.id = v_imp4) is distinct from 'v2:' || v_terms_sha2 || ':windows-1252'
     or v_report->>'encoding' is distinct from 'windows-1252'
     or (select array_agg(x order by x collate "C") from unnest(v_new) x) is distinct from array['Nova', 'Outra'] then
    raise exception 'FALHOU 9: versão nova, codificação e tags novas % %', v_report, v_new;
  end if;

  -- 10. B5.1d: TRUNCATE recusado em consent_terms (sem CASCADE a FK recusa antes do trigger, 0A000), em
  -- contact_email_consents e em contact_imports CASCADE (chega nos consentimentos); service_role sem o privilégio
  -- (42501); em replica, se o teste conseguir definir, os 3 triggers ainda disparam; nada muda
  select count(*) into v_terms_n from manywolf.consent_terms;
  select count(*) into v_cons_n from manywolf.contact_email_consents;
  select count(*) into v_imports_n from manywolf.contact_imports;
  v_e := '{}'::jsonb;
  begin truncate manywolf.consent_terms; v_e := v_e || '{"truncate_termos_postgres": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('truncate_termos_postgres', sqlstate); end;
  begin truncate manywolf.consent_terms cascade; v_e := v_e || '{"cascade_termos_postgres": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cascade_termos_postgres', sqlstate || ' ' || sqlerrm); end;
  begin truncate manywolf.contact_email_consents; v_e := v_e || '{"truncate_consents_postgres": "ok"}';
  exception when others then
    v_e := v_e || jsonb_build_object('truncate_consents_postgres', sqlstate || ' ' || sqlerrm);
  end;
  begin truncate manywolf.contact_imports cascade; v_e := v_e || '{"cascade_imports_postgres": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cascade_imports_postgres', sqlstate || ' ' || sqlerrm); end;
  set local role service_role;
  begin truncate manywolf.consent_terms; v_e := v_e || '{"truncate_termos_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('truncate_termos_service', sqlstate); end;
  begin truncate manywolf.consent_terms cascade; v_e := v_e || '{"cascade_termos_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cascade_termos_service', sqlstate); end;
  begin truncate manywolf.contact_email_consents; v_e := v_e || '{"truncate_consents_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('truncate_consents_service', sqlstate); end;
  begin truncate manywolf.contact_imports cascade; v_e := v_e || '{"cascade_imports_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cascade_imports_service', sqlstate); end;
  reset role;
  v_expected := jsonb_build_object('truncate_termos_postgres', '0A000', 'cascade_termos_postgres', v_immutable,
    'truncate_consents_postgres', v_immutable, 'cascade_imports_postgres', v_immutable,
    'truncate_termos_service', '42501', 'cascade_termos_service', '42501', 'truncate_consents_service', '42501',
    'cascade_imports_service', '42501');
  -- replica pula os triggers que não são ALWAYS; definir pode exigir privilégio que o postgres não tem
  begin
    perform set_config('session_replication_role', 'replica', true);
    v_replica := current_setting('session_replication_role');
  exception when others then v_replica := sqlstate;
  end;
  if v_replica = 'replica' then
    begin truncate manywolf.consent_terms cascade; v_e := v_e || '{"replica_cascade_termos": "ok"}';
    exception when others then v_e := v_e || jsonb_build_object('replica_cascade_termos', sqlstate || ' ' || sqlerrm); end;
    begin truncate manywolf.contact_email_consents; v_e := v_e || '{"replica_truncate_consents": "ok"}';
    exception when others then
      v_e := v_e || jsonb_build_object('replica_truncate_consents', sqlstate || ' ' || sqlerrm);
    end;
    begin update manywolf.consent_terms set body = body || ' ' where version = 'v1';
      v_e := v_e || '{"replica_update_termos": "ok"}';
    exception when others then v_e := v_e || jsonb_build_object('replica_update_termos', sqlstate || ' ' || sqlerrm); end;
    begin delete from manywolf.consent_terms where version = 'v1'; v_e := v_e || '{"replica_delete_termos": "ok"}';
    exception when others then v_e := v_e || jsonb_build_object('replica_delete_termos', sqlstate || ' ' || sqlerrm); end;
    perform set_config('session_replication_role', 'origin', true);
    v_expected := v_expected || jsonb_build_object('replica_cascade_termos', v_immutable,
      'replica_truncate_consents', v_immutable, 'replica_update_termos', v_immutable,
      'replica_delete_termos', v_immutable);
    v_replica_note := 'em session_replication_role = replica TRUNCATE, UPDATE e DELETE também recusados (P0001)';
  else
    v_replica_note := 'session_replication_role = replica não definível pelo teste (' || v_replica || '), não provado';
  end if;

  if v_e is distinct from v_expected
     or v_cons_n = 0 or v_imports_n = 0
     or (select count(*) from manywolf.consent_terms) <> v_terms_n
     or (select count(*) from manywolf.contact_email_consents) <> v_cons_n
     or (select count(*) from manywolf.contact_imports) <> v_imports_n
     or (select count(*) from manywolf.consent_terms t where t.version = 'v1' and t.body = v_body) <> 1 then
    raise exception 'FALHOU 10: TRUNCATE % (replica %)', v_e, v_replica;
  end if;
  if has_table_privilege('service_role', 'manywolf.consent_terms', 'truncate')
     or has_table_privilege('service_role', 'manywolf.contact_email_consents', 'truncate')
     or (select string_agg(c.relname::text || '.' || t.tgname::text || ':' || t.tgtype::text || ':' || t.tgenabled::text,
                           ',' order by t.tgname)
         from pg_trigger t join pg_class c on c.oid = t.tgrelid
         where t.tgfoid = 'manywolf.consent_terms_immutable'::regproc)
        is distinct from 'consent_terms.consent_terms_immutable:27:A,consent_terms.consent_terms_no_truncate:34:A,'
          || 'contact_email_consents.contact_email_consents_no_truncate:34:A' then
    raise exception 'FALHOU 10: privilégio de TRUNCATE e triggers';
  end if;

  -- 11. B5.1d2: trilha de consentimento fechada por GRANT. service_role sem escrita direta em contact_email_consents e
  -- consent_terms e sem DELETE em contact_imports; matriz dos 3 papéis; o lote (RPC do dono) segue gravando
  -- consentimento; exclusão de contato e de workspace como service_role leva os consentimentos e as importações por
  -- cascata (a ação de FK roda como dono)
  select count(*) into v_terms_n from manywolf.consent_terms;
  select count(*) into v_cons_n from manywolf.contact_email_consents;
  select count(*) into v_imports_n from manywolf.contact_imports;
  v_e := '{}'::jsonb;
  set local role service_role;
  begin insert into manywolf.contact_email_consents
      (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256)
    values (v_w1, v_k_mail, v_imp4, v_source, v_user, now(), 'v1', v_terms_sha);
    v_e := v_e || '{"consent_insert": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('consent_insert', sqlstate); end;
  begin update manywolf.contact_email_consents set source = source where import_id = v_imp;
    v_e := v_e || '{"consent_update": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('consent_update', sqlstate); end;
  begin delete from manywolf.contact_email_consents where import_id = v_imp; v_e := v_e || '{"consent_delete": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('consent_delete', sqlstate); end;
  begin insert into manywolf.consent_terms (version, body) values ('v8', 'Texto de teste da B5.1d2, não deve gravar.');
    v_e := v_e || '{"termo_insert_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_insert_service', sqlstate); end;
  begin update manywolf.consent_terms set body = body || ' ' where version = 'v1';
    v_e := v_e || '{"termo_update_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_update_service', sqlstate); end;
  begin delete from manywolf.consent_terms where version = 'v1'; v_e := v_e || '{"termo_delete_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('termo_delete_service', sqlstate); end;
  begin delete from manywolf.contact_imports where id = v_imp; v_e := v_e || '{"importacao_delete": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('importacao_delete', sqlstate); end;
  reset role;
  if v_e is distinct from jsonb_build_object('consent_insert', '42501', 'consent_update', '42501',
       'consent_delete', '42501', 'termo_insert_service', '42501', 'termo_update_service', '42501',
       'termo_delete_service', '42501', 'importacao_delete', '42501')
     or (select count(*) from manywolf.consent_terms) <> v_terms_n
     or (select count(*) from manywolf.contact_email_consents) <> v_cons_n
     or (select count(*) from manywolf.contact_imports) <> v_imports_n
     or (select i.status from manywolf.contact_imports i where i.id = v_imp) is distinct from 'done' then
    raise exception 'FALHOU 11: escrita direta como service_role %', v_e;
  end if;
  -- matriz: nenhum true em anon, authenticated e service_role (B5.1d3: INSERT e UPDATE de contact_imports também)
  select coalesce(array_agg(r.role || ':' || t.tab || ':' || p.priv order by r.role, t.tab, p.priv), '{}')
    into v_true
  from unnest(array['anon', 'authenticated', 'service_role']) r(role)
  cross join unnest(array['consent_terms', 'contact_email_consents', 'contact_imports']) t(tab)
  cross join unnest(array['insert', 'update', 'delete', 'truncate', 'trigger', 'references']) p(priv)
  where has_table_privilege(r.role, 'manywolf.' || t.tab, p.priv);
  if v_true <> '{}'::text[] then
    raise exception 'FALHOU 11: privilégios que deviam estar fechados %', v_true;
  end if;
  -- o lote da importação (RPC do dono) segue gravando consentimento: v_imp4 da seção 9, versão v2
  set local role authenticated;
  v_r := manywolf.import_contacts_batch(v_imp4, 1, jsonb_build_array(jsonb_build_object('email', 'b51d2@example.com')));
  reset role;
  if v_r is distinct from '{"applied": true, "processed_through": 1, "status": "done"}'::jsonb
     or (select count(*) from manywolf.contact_email_consents x where x.import_id = v_imp4
         and x.terms_version = 'v2' and x.terms_sha256 = v_terms_sha2) <> 1 then
    raise exception 'FALHOU 11: lote depois do revoke %', v_r;
  end if;
  -- exclusão de contato e de workspace como service_role: cascata até os consentimentos e as importações
  select count(*) into v_n from manywolf.contact_email_consents x where x.contact_id = v_k_mail;
  select count(*) into v_n2 from manywolf.contact_email_consents x where x.workspace_id = v_w1;
  select count(*) into v_imports_n from manywolf.contact_imports i where i.workspace_id = v_w1;
  set local role service_role;
  delete from manywolf.contacts c where c.id = v_k_mail;
  select count(*) into v_cons_n from manywolf.contact_email_consents x where x.contact_id = v_k_mail;
  delete from manywolf.workspaces w where w.id = v_w1;
  reset role;
  if v_n = 0 or v_n2 <= v_n or v_imports_n = 0 or v_cons_n <> 0
     or exists (select 1 from manywolf.contact_email_consents x where x.workspace_id = v_w1)
     or exists (select 1 from manywolf.contact_imports i where i.workspace_id = v_w1)
     or exists (select 1 from manywolf.contact_import_issues x where x.workspace_id = v_w1) then
    raise exception 'FALHOU 11: cascata (contato % de %, workspace % importações, restou %)', v_n, v_n2, v_imports_n,
      v_cons_n;
  end if;

  -- 12. B5.1d3: reprodução do Codex invertida. Depois do start, service_role não troca origem, quem consentiu nem hash
  -- em contact_imports, não cria importação e não executa start nem lote; o lote do admin grava o consentimento com
  -- os valores do start. A seção 11 apagou w1: w3 novo, com o usuário admin
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w3, v_user, 'admin');
  set local role authenticated;
  v_imp5 := manywolf.create_contact_import(v_w3, 'b51d3.csv', v_sha, 100, 1, '{"email": 0}', 'utf-8');
  v_status := manywolf.start_contact_import(v_imp5, v_source, true, 'v1', v_terms_sha);
  reset role;
  v_e := '{}'::jsonb;
  set local role service_role;
  begin update manywolf.contact_imports set consent_source = 'Origem forjada', consented_by = gen_random_uuid(),
      terms_sha256 = repeat('b', 64)
    where id = v_imp5;
    v_e := v_e || '{"importacao_update": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('importacao_update', sqlstate); end;
  begin insert into manywolf.contact_imports
      (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding)
    values (v_w3, v_user, 'forjada.csv', v_sha, 100, 1, '{"email": 0}', 'utf-8');
    v_e := v_e || '{"importacao_insert": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('importacao_insert', sqlstate); end;
  begin perform manywolf.import_contacts_batch(v_imp5, 1,
      jsonb_build_array(jsonb_build_object('email', 'forjado@example.com')));
    v_e := v_e || '{"lote_service": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lote_service', sqlstate); end;
  reset role;
  if v_status is distinct from 'running'
     or v_e is distinct from jsonb_build_object('importacao_update', '42501', 'importacao_insert', '42501',
       'lote_service', '42501')
     or has_function_privilege('service_role', 'manywolf.start_contact_import(uuid, text, boolean, text, text)',
          'execute')
     or has_function_privilege('service_role', 'manywolf.import_contacts_batch(uuid, int, jsonb)', 'execute')
     or (select count(*) from manywolf.contact_imports i where i.workspace_id = v_w3) <> 1 then
    raise exception 'FALHOU 12: escrita em contact_imports e RPCs como service_role % (start %)', v_e, v_status;
  end if;
  set local role authenticated;
  v_r := manywolf.import_contacts_batch(v_imp5, 1, jsonb_build_array(jsonb_build_object('email', 'b51d3@example.com')));
  reset role;
  if v_r is distinct from '{"applied": true, "processed_through": 1, "status": "done"}'::jsonb
     or (select count(*) from manywolf.contact_email_consents x where x.import_id = v_imp5) <> 1
     or (select count(*)
         from manywolf.contact_email_consents x
         join manywolf.contact_imports i on i.id = x.import_id
         where x.import_id = v_imp5
           and i.consent_source = v_source and i.consented_by = v_user and i.terms_version = 'v1'
           and i.terms_sha256 = v_terms_sha
           and x.source = i.consent_source and x.granted_by = i.consented_by and x.granted_at = i.consented_at
           and x.terms_version = i.terms_version and x.terms_sha256 = i.terms_sha256) <> 1 then
    raise exception 'FALHOU 12: consentimento diferente do start %', v_r;
  end if;

  -- 13. B5.1d4: o consentimento guarda o e-mail da linha, o mesmo de contacts.email no lote; e-mail fora do normal
  -- (caixa e espaços) é email_invalid sem consentimento; trocar o e-mail do contato não muda o consentimento, e a
  -- regra da B5.4 (consentimento com email = e-mail atual) deixa de achar o contato
  set local role authenticated;
  v_imp6 := manywolf.create_contact_import(v_w3, 'b51d4.csv', v_sha, 100, 2, '{"email": 0}', 'utf-8');
  perform manywolf.start_contact_import(v_imp6, v_source, true, 'v1', v_terms_sha);
  v_r := manywolf.import_contacts_batch(v_imp6, 1, jsonb_build_array(jsonb_build_object('email', ' B51D4@Example.COM '),
    jsonb_build_object('email', 'b51d4@example.com')));
  reset role;
  select c.id into v_k_new from manywolf.contacts c where c.workspace_id = v_w3 and c.email = 'b51d4@example.com';
  if v_r is distinct from '{"applied": true, "processed_through": 2, "status": "done"}'::jsonb or v_k_new is null
     or (select array_agg(x.email) from manywolf.contact_email_consents x where x.import_id = v_imp6)
        is distinct from array['b51d4@example.com']
     or (select count(*) from manywolf.contact_email_consents x join manywolf.contacts c on c.id = x.contact_id
         where x.import_id = v_imp6 and x.contact_id = v_k_new and x.email = c.email) <> 1
     or manywolf.contact_import_issue_lines(v_imp6) is distinct from '[[1, "email_invalid"]]'::jsonb then
    raise exception 'FALHOU 13: e-mail no consentimento %', v_r;
  end if;
  update manywolf.contacts c set email = 'novo.b51d4@example.com' where c.id = v_k_new;
  if (select x.email from manywolf.contact_email_consents x where x.import_id = v_imp6) is distinct from 'b51d4@example.com'
     or (select count(*) from manywolf.contact_email_consents x join manywolf.contacts c
           on c.id = x.contact_id and c.workspace_id = x.workspace_id
         where x.contact_id = v_k_new and x.email = c.email) <> 0 then
    raise exception 'FALHOU 13: consentimento seguiu o e-mail novo do contato';
  end if;
  -- check e not null como postgres (dono); o par contato e importação ainda não tem consentimento
  v_e := '{}'::jsonb;
  begin insert into manywolf.contact_email_consents
      (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
    values (v_w3, v_k_new, v_imp5, v_source, v_user, now(), 'v1', v_terms_sha, 'Fora Do Formato');
    v_e := v_e || '{"email_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('email_fora', sqlstate); end;
  begin insert into manywolf.contact_email_consents
      (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
    values (v_w3, v_k_new, v_imp5, v_source, v_user, now(), 'v1', v_terms_sha, null);
    v_e := v_e || '{"email_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('email_nulo', sqlstate); end;
  if v_e is distinct from '{"email_fora": "23514", "email_nulo": "23502"}'::jsonb
     or not (select a.attnotnull from pg_attribute a
             where a.attrelid = 'manywolf.contact_email_consents'::regclass and a.attname = 'email' and not a.attisdropped)
     or not exists (select 1 from pg_constraint k where k.conrelid = 'manywolf.contact_email_consents'::regclass
                    and k.conname = 'contact_email_consents_email_check' and k.contype = 'c')
     or (select i.indexdef from pg_indexes i where i.schemaname = 'manywolf'
         and i.indexname = 'contact_email_consents_workspace_email_idx')
        is distinct from 'CREATE INDEX contact_email_consents_workspace_email_idx ON manywolf.contact_email_consents '
          || 'USING btree (workspace_id, email)'
     or has_column_privilege('service_role', 'manywolf.contact_email_consents', 'email', 'update')
     or has_column_privilege('authenticated', 'manywolf.contact_email_consents', 'email', 'update')
     or has_column_privilege('authenticated', 'manywolf.contact_email_consents', 'email', 'select')
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'import_contacts_batch') <> 1
     or not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'import_contacts_batch'
                      and pg_get_function_identity_arguments(p.oid) = 'p_import_id uuid, p_first_line integer, p_rows jsonb'
                      and p.prosecdef and p.proconfig = array['search_path=""']
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3ac9130888f8a53fd4fac92c7217825d')
     or has_function_privilege('anon', 'manywolf.import_contacts_batch(uuid, int, jsonb)', 'execute')
     or has_function_privilege('service_role', 'manywolf.import_contacts_batch(uuid, int, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.import_contacts_batch(uuid, int, jsonb)', 'execute') then
    raise exception 'FALHOU 13: coluna, check, índice, privilégios e versão %', v_e;
  end if;

  raise exception 'OK:e-mail fora do formato e repetido no workspace recusados, mesmo e-mail em outro workspace aceito, chave do telefone com e sem o 9 e fixo intacto, editor cria e admin cria, recusas de arquivo, linhas, mapeamento e outro workspace, lote antes do consentimento recusado, origem vazia e sem confirmação recusadas, consentimento gravado uma vez com quem e origem, bloqueados só do workspace, telefone com o 9 casando com o contato do Instagram sem o 9 e sem e-mail (mesmo contato, canal mantido), nome antigo mantido e vazio preenchido, telefone preenchido, tags somadas sem repetir, campo inválido, data inexistente, telefone, tag longa e campo inexistente como aviso, bloqueado e conflito de telefone sem contato, limite de 50 tags novas, lote repetido, fora de ordem, vazio, acima de 1.000, além do total e motivo inválido sem efeito, relatório e linhas do CSV de erros por motivo, 2ª importação das mesmas linhas com 0 criados, 7 atualizados, contatos iguais e 2 consentimentos, agent recusado em tudo e sem linha pela RLS, outro workspace, inexistente e não-membro com P0002, bucket privado sem policy, permissões e versões; B5.1b: acesso com o workspace canônico (UUID em maiúsculas), agent, viewer, não-membro e inexistente recusados no acesso e na prévia, prévia de 5.001 e fora do formato recusada, e-mail de C1 com o telefone de C2 em phone_conflict sem mudar os dois, prévia igual ao lote (bloqueado, conflito com outro e-mail, claim do mesmo telefone no arquivo), um contato por chave de telefone, too_many_columns e avisos name_invalid, tag_invalid e tags_limit da Edge, lote acima de 2 MB, com string, tag e chave acima de 1.000, 51 tags e 51 campos recusado antes do loop, consentimento com a versão v1 e o sha256 do texto, texto inexistente e nulo recusados, consent_terms legível e sem escrita, insert no bucket recusado para authenticated e anon; B5.1c: codificação gravada na importação e no relatório, inválida e nula recusadas, consent_terms com UPDATE e DELETE recusados para postgres e service_role e versão nova por insert, consentimento com o sha256 do texto exibido (diferente, nulo e de outra versão recusados), contact_import_new_tags com a comparação do lote (caixa e espaços), teto de 5.000, agent e não-membro recusados, trigger, versões e permissões; B5.1d: TRUNCATE de consent_terms sem CASCADE (0A000) e com CASCADE, de contact_email_consents e de contact_imports CASCADE recusados para postgres (P0001) e service_role (42501), %, termos, consentimentos e importações com a mesma contagem, service_role sem TRUNCATE nas duas tabelas e os 3 triggers ENABLE ALWAYS; B5.1d2: INSERT, UPDATE e DELETE direto como service_role em contact_email_consents e consent_terms e DELETE em contact_imports recusados (42501) com a mesma contagem, anon, authenticated e service_role sem INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER e REFERENCES na trilha e sem DELETE, TRUNCATE, TRIGGER e REFERENCES em contact_imports, lote gravando consentimento da versão v2, exclusão de contato e de workspace como service_role com consentimentos e importações removidos por cascata; B5.1d3: contact_imports sem INSERT e UPDATE para anon, authenticated e service_role, UPDATE de origem, quem consentiu e hash depois do start e INSERT como service_role recusados (42501), service_role sem EXECUTE em start_contact_import e import_contacts_batch e chamada do lote recusada (42501), consentimento do lote com origem, quem, quando, versão e hash iguais aos do start; B5.1d4: consentimento com o e-mail da linha igual ao contacts.email do lote, linha fora do normal (caixa e espaços) como email_invalid sem consentimento, e-mail do contato trocado sem mudar o consentimento e fora da regra da B5.4, e-mail fora do formato (23514) e nulo (23502) recusados, coluna not null, check, índice (workspace_id, email), sem UPDATE para service_role e authenticated, lote com 1 versão, md5 novo e grants iguais passaram (rollback proposital)', v_replica_note;
end
$$;
