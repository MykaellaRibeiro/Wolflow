-- Vínculo só pelo telefone marcado para revisão (L.19, 20261107120000): numa importação real (create, start e lote
-- como editor), o update pelo telefone que preenche o e-mail vazio marca o contato (email_review_at e
-- email_review_import_id); o update pelo e-mail e o create não marcam; o relatório conta phone_links e não cai depois
-- da revisão; a contacts_list mostra phone_link_review antes de consented (e suppressed antes dele) e filtra por ele;
-- contact_email_review_confirm: agent e viewer 42501, outro workspace e não-membro P0002 "Workspace não encontrado.",
-- contato inexistente e de outro workspace P0002 "Contato não encontrado.", nenhuma recusa muda a marca; editor e
-- admin confirmam (true), repetir devolve false, a importação de origem fica; check da marca sem importação; uma
-- versão de cada função, atributos e só authenticated executando a nova. Cada chamada guarda o resultado numa
-- variável; a leitura vem no comando seguinte, como postgres. O usuário é um que já existe em auth.users; o papel dele
-- em w1 muda entre as chamadas. Termina em rollback.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_terms_sha text;
  v_sha text := repeat('a', 64);
  v_imp uuid;
  k_phone uuid; k_phone2 uuid; k_mail uuid; k_new uuid; k_w2 uuid;
  v_r jsonb;
  v_report jsonb;
  v_j jsonb;
  v_ok boolean; v_ok2 boolean; v_ok3 boolean;
  v_e jsonb := '{}'::jsonb;
  v_n int;
  v_code text;
  v_ws_nf text := 'P0002 Workspace não encontrado.';
  v_ct_nf text := 'P0002 Contato não encontrado.';
  v_role text := '42501 Só admin e editor podem revisar contatos.';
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
  -- dois contatos só com telefone (como chegam do WhatsApp), um com e-mail e sem telefone, um em w2
  insert into manywolf.contacts (workspace_id, name, phone) values (v_w1, 'Telefone', '+5581987654321')
  returning id into k_phone;
  insert into manywolf.contacts (workspace_id, name, phone) values (v_w1, 'Telefone 2', '+5521977776666')
  returning id into k_phone2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Com email', 'mail@example.com')
  returning id into k_mail;
  insert into manywolf.contacts (workspace_id, name, phone) values (v_w2, 'Outro workspace', '+5531966665555')
  returning id into k_w2;

  -- 1. importação real como editor: 2 linhas casam pelo telefone, 1 pelo e-mail (preenche o telefone) e 1 cria
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_imp := manywolf.create_contact_import(v_w1, 'l19.csv', v_sha, 100, 4, '{"email": 0, "phone": 1}', 'utf-8');
  perform manywolf.start_contact_import(v_imp, 'Loja virtual, clientes com opt-in', true, 'v1', v_terms_sha);
  v_r := manywolf.import_contacts_batch(v_imp, 1, jsonb_build_array(
    jsonb_build_object('email', 'tel@example.com', 'phone', '+5581987654321'),
    jsonb_build_object('email', 'tel2@example.com', 'phone', '+5521977776666'),
    jsonb_build_object('email', 'mail@example.com', 'phone', '+5511911112222'),
    jsonb_build_object('email', 'novo@example.com')));
  reset role;
  select c.id into k_new from manywolf.contacts c where c.workspace_id = v_w1 and c.email = 'novo@example.com';
  if v_r->>'status' is distinct from 'done' or k_new is null
     or (select count(*) from manywolf.contacts c
         where c.id in (k_phone, k_phone2) and c.email_review_at is not null and c.email_review_import_id = v_imp
           and c.email in ('tel@example.com', 'tel2@example.com')) <> 2
     or exists (select 1 from manywolf.contacts c where c.id in (k_mail, k_new)
                and (c.email_review_at is not null or c.email_review_import_id is not null))
     or (select c.phone from manywolf.contacts c where c.id = k_mail) is distinct from '+5511911112222'
     or (select count(*) from manywolf.contact_email_consents x where x.import_id = v_imp) <> 4 then
    raise exception 'FALHOU 1: marca do lote: lote %, contatos %', v_r,
      (select jsonb_agg(jsonb_build_object('email', c.email, 'review_at', c.email_review_at,
         'review_import', c.email_review_import_id)) from manywolf.contacts c where c.workspace_id = v_w1);
  end if;

  -- 2. relatório conta os 2 vínculos pelo telefone
  set local role authenticated;
  v_report := manywolf.contact_import_report(v_imp);
  reset role;
  if v_report->'phone_links' is distinct from '2'::jsonb or (v_report->>'created')::int <> 1
     or (v_report->>'updated')::int <> 3 then
    raise exception 'FALHOU 2: relatório %', v_report;
  end if;

  -- 3. lista: phone_link_review antes de consented, suppressed antes dele, e o filtro
  insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_w1, 'tel2@example.com', 'unsubscribed');
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, null, null, array['phone_link_review']);
  reset role;
  if (select array_agg((x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x) is distinct from array[k_phone]
     or v_j->'items'->0->>'email_status' is distinct from 'phone_link_review' then
    raise exception 'FALHOU 3: filtro phone_link_review devolveu %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'tel2@');
  reset role;
  if v_j->'items'->0->>'email_status' is distinct from 'suppressed' then
    raise exception 'FALHOU 3: bloqueio não venceu a marca: %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, null, null, array['consented']);
  reset role;
  if (select array_agg((x->>'id')::uuid order by (x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x)
     is distinct from (select array_agg(i order by i) from unnest(array[k_mail, k_new]) i) then
    raise exception 'FALHOU 3: filtro consented devolveu %', v_j->'items';
  end if;

  -- 4. recusas, cada uma sem mudar a marca: não-membro (isca), outro workspace, contato inexistente e de outro
  -- workspace, agent e viewer
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text,
    true);
  set local role authenticated;
  begin v_ok := manywolf.contact_email_review_confirm(v_w1, k_phone); v_e := v_e || '{"nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nao_membro', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin v_ok := manywolf.contact_email_review_confirm(v_w2, k_w2); v_e := v_e || '{"outro_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_workspace', sqlstate || ' ' || sqlerrm); end;
  begin v_ok := manywolf.contact_email_review_confirm(null, k_phone); v_e := v_e || '{"workspace_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('workspace_nulo', sqlstate || ' ' || sqlerrm); end;
  begin v_ok := manywolf.contact_email_review_confirm(v_w1, gen_random_uuid()); v_e := v_e || '{"inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  begin v_ok := manywolf.contact_email_review_confirm(v_w1, k_w2); v_e := v_e || '{"contato_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('contato_w2', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'agent' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin v_ok := manywolf.contact_email_review_confirm(v_w1, k_phone); v_e := v_e || '{"agent": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  -- agent com contato inexistente: o P0002 vem antes do 42501 (ordem do contrato)
  begin v_ok := manywolf.contact_email_review_confirm(v_w1, gen_random_uuid());
    v_e := v_e || '{"agent_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent_inexistente', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  begin v_ok := manywolf.contact_email_review_confirm(v_w1, k_phone); v_e := v_e || '{"viewer": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('nao_membro', v_ws_nf, 'outro_workspace', v_ws_nf,
       'workspace_nulo', v_ws_nf, 'inexistente', v_ct_nf, 'contato_w2', v_ct_nf, 'agent', v_role,
       'agent_inexistente', v_ct_nf, 'viewer', v_role) then
    raise exception 'FALHOU 4: recusas %', v_e;
  end if;
  if (select count(*) from manywolf.contacts c
      where c.id in (k_phone, k_phone2) and c.email_review_at is not null and c.email_review_import_id = v_imp) <> 2 then
    raise exception 'FALHOU 4: uma recusa mudou a marca';
  end if;

  -- 5. editor confirma (true), repetir devolve false; admin confirma o outro; a importação de origem fica
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_ok := manywolf.contact_email_review_confirm(v_w1, k_phone);
  reset role;
  set local role authenticated;
  v_ok2 := manywolf.contact_email_review_confirm(v_w1, k_phone);
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_ok3 := manywolf.contact_email_review_confirm(v_w1, k_phone2);
  reset role;
  if v_ok is distinct from true or v_ok2 is distinct from false or v_ok3 is distinct from true
     or exists (select 1 from manywolf.contacts c where c.id in (k_phone, k_phone2) and c.email_review_at is not null)
     or (select count(*) from manywolf.contacts c
         where c.id in (k_phone, k_phone2) and c.email_review_import_id = v_imp) <> 2 then
    raise exception 'FALHOU 5: confirmação editor % repetir % admin %', v_ok, v_ok2, v_ok3;
  end if;

  -- 6. depois da revisão: relatório continua com 2 e o contato aparece como consented
  set local role authenticated;
  v_report := manywolf.contact_import_report(v_imp);
  v_j := manywolf.contacts_list(v_w1, 'tel@');
  reset role;
  if v_report->'phone_links' is distinct from '2'::jsonb
     or v_j->'items'->0->>'email_status' is distinct from 'consented' then
    raise exception 'FALHOU 6: depois da revisão: relatório %, lista %', v_report, v_j->'items';
  end if;

  -- 7. marca sem importação recusada pelo check
  begin update manywolf.contacts set email_review_at = now() where id = k_mail; v_code := 'aceitou';
  exception when others then v_code := sqlstate; end;
  if v_code is distinct from '23514' then
    raise exception 'FALHOU 7: marca sem importação: %', v_code;
  end if;

  -- 8. uma versão de cada função, atributos e permissões
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('import_contacts_batch', 'contact_import_report', 'contacts_list', 'contact_email_review_confirm');
  if v_n <> 4 or not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'contact_email_review_confirm'
        and pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_contact_id uuid'
        and p.prorettype = 'boolean'::regtype and p.provolatile = 'v' and p.prosecdef
        and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 8: versões ou atributos (%)', v_n;
  end if;
  select string_agg(r || '=' || has_function_privilege(r,
           'manywolf.contact_email_review_confirm(uuid, uuid)', 'execute'), ', ' order by r)
    into v_code
  from unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'anon=false, authenticated=true, service_role=false' then
    raise exception 'FALHOU 8: grants esperados anon=false, authenticated=true, service_role=false; obtidos %', v_code;
  end if;

  raise exception 'OK: importação real como editor marcou só os 2 vínculos pelo telefone (update pelo e-mail e create sem marca), relatório com phone_links 2 antes e depois da revisão, contacts_list com phone_link_review antes de consented, suppressed antes dele e o filtro, recusas na ordem (não-membro e outro workspace P0002 do workspace, inexistente e de outro workspace P0002 do contato, agent e viewer 42501) sem mudar a marca, editor e admin confirmaram, repetir devolveu false, origem mantida, check da marca sem importação, uma versão, atributos e só authenticated executando a nova passaram (rollback proposital)';
end
$$;
