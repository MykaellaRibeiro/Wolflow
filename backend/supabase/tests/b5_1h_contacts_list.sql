-- Lista de contatos (B5.1h): como membro (viewer), página a página, todo contato do workspace sai uma vez, na ordem do
-- cursor, com 4 contatos no mesmo created_at na virada da página; busca sem acento por nome, e-mail e dígitos do
-- telefone, com % literal; filtro de tag; situação do e-mail (as 4, bloqueio vencendo consentimento, consentimento de
-- e-mail antigo) e o filtro dela; origem, canais e instagram_username; e-mail fora do formato recusado nas 3 tabelas;
-- nada do workspace vizinho; erros P0002 e 22023; chaves do item do contrato; uma versão, atributos, índice e só
-- authenticated executando. B12 (20270115120000): as abas por canal (e-mail, Instagram, WhatsApp), o contato com os 3
-- canais nas 3, só telefone fora do WhatsApp, canal com busca, tag, situação do e-mail e cursor em 2 páginas, e
-- "Canal inválido." na ordem dos erros. Cada chamada guarda o resultado numa variável; a leitura vem no comando seguinte.
-- O usuário é um que já existe em auth.users (viewer em w1); w2 é de outro time.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_tag_a uuid;
  v_tag_b uuid;
  v_tag_x uuid;
  v_tags51 uuid[];
  v_imp uuid;
  v_terms_sha text;
  v_old timestamptz := '2025-12-01 12:00:00+00';
  c_joao1 uuid; c_joao2 uuid; c_mail uuid; c_phone uuid; c_pct uuid; c_pct2 uuid; c_taga uuid;
  c_noemail uuid; c_sup uuid; c_cons uuid; c_both uuid; c_old uuid; c_none uuid;
  c_ig uuid; c_wa uuid; c_imp_ig uuid; c_w2 uuid;
  v_j jsonb;
  v_cursor text;
  v_pages int := 0;
  v_ids uuid[] := '{}';
  v_all uuid[] := '{}';
  v_prev_at timestamptz;
  v_prev_id uuid;
  v_bad int := 0;
  v_n int;
  v_code text;
  v_item jsonb;
  v_e jsonb := '{}'::jsonb;
  v_ch text;
  v_exp uuid[];
  v_tag_c uuid;
  c_tri uuid;
  v_match uuid[];
begin
  -- 30 por página desde a 20261221120000 (antes, 50); o canal desde a 20270115120000
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'contacts_list'
      and pg_catalog.pg_get_function_identity_arguments(p.oid) like '%p_channel%'
  ) then
    raise exception 'PENDENTE: filtro por canal na contacts_list ainda não aplicado (antes da 20270115120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_A') returning id into v_tag_a;
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_B') returning id into v_tag_b;
  insert into manywolf.tags (workspace_id, name) values (v_w2, v_tag || '_X') returning id into v_tag_x;
  with t as (insert into manywolf.tags (workspace_id, name)
             select v_w1, v_tag || '_t' || g from generate_series(1, 49) g returning id)
  select array_agg(t.id) || array[v_tag_a, v_tag_b] into v_tags51 from t;

  -- 120 contatos da paginação, mais novos que os outros; 29 a 32 no mesmo instante (virada da 1ª página, 30 por página)
  insert into manywolf.contacts (workspace_id, name, created_at)
  select v_w1, 'Pagina ' || g,
    '2026-01-01 12:00:00+00'::timestamptz + make_interval(secs => case when g between 29 and 32 then 170 else 200 - g end)
  from generate_series(1, 120) g;

  -- contatos dos outros casos, mais antigos (todos no mesmo instante: o id desempata)
  insert into manywolf.contacts (workspace_id, name, created_at) values (v_w1, 'Joao Pedro', v_old) returning id into c_joao1;
  insert into manywolf.contacts (workspace_id, name, created_at) values (v_w1, 'JOÃO Lima', v_old) returning id into c_joao2;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Ana', 'joao@example.com', v_old) returning id into c_mail;
  insert into manywolf.contacts (workspace_id, name, phone, created_at)
    values (v_w1, 'Carlos', '+5581988887777', v_old) returning id into c_phone;
  insert into manywolf.contacts (workspace_id, name, created_at) values (v_w1, '100% algodão', v_old) returning id into c_pct;
  insert into manywolf.contacts (workspace_id, name, created_at) values (v_w1, '1000 algodão', v_old) returning id into c_pct2;
  insert into manywolf.contacts (workspace_id, name, created_at) values (v_w1, 'Com tag', v_old) returning id into c_taga;
  insert into manywolf.contacts (workspace_id, name, created_at) values (v_w1, 'Sem email', v_old) returning id into c_noemail;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Bloqueada', 'maria@x.com', v_old) returning id into c_sup;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Consentida', 'maria@z.com', v_old) returning id into c_cons;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Os dois', 'both@x.com', v_old) returning id into c_both;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Trocou', 'novo@x.com', v_old) returning id into c_old;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Nada', 'semconsent@x.com', v_old) returning id into c_none;
  insert into manywolf.contacts (workspace_id, name, username, created_at)
    values (v_w1, 'Do Insta', v_tag || '_ig', v_old) returning id into c_ig;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w1, 'Zap antes', 'zap@x.com', v_old) returning id into c_wa;
  insert into manywolf.contacts (workspace_id, name, username, email, created_at)
    values (v_w1, 'Importado antes', v_tag || '_ig2', 'imp@x.com', v_old) returning id into c_imp_ig;
  insert into manywolf.contacts (workspace_id, name, email, created_at)
    values (v_w2, 'João W2', 'joao.w2@example.com', v_old) returning id into c_w2;

  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values (v_w1, c_taga, v_tag_a);
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values (v_w1, c_joao1, v_tag_b);
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values (v_w2, c_w2, v_tag_x);

  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id, created_at) values
    (v_w1, c_ig, 'instagram', v_tag || '_igsid1', v_old),
    (v_w1, c_wa, 'whatsapp', v_tag || '_wa1', v_old + interval '1 minute'),
    (v_w1, c_imp_ig, 'instagram', v_tag || '_igsid2', v_old + interval '3 minutes');

  insert into manywolf.email_suppressions (workspace_id, email, reason) values
    (v_w1, 'maria@x.com', 'unsubscribed'),
    (v_w1, 'both@x.com', 'bounced'),
    (v_w2, 'maria@z.com', 'complaint');

  -- importação concluída e consentimentos (o banco grava pelo lote; aqui direto, como dono)
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_terms_sha from manywolf.consent_terms t
  where t.version = 'v1';
  insert into manywolf.contact_imports
    (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping, encoding, status,
     consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through)
  values (v_w1, v_user, 'b5_1h.csv', repeat('a', 64), 100, 6, '{"email": 0}', 'utf-8', 'done',
          'Formulário do site', v_user, now(), 'v1', v_terms_sha, 6)
  returning id into v_imp;
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email, created_at)
  values
    (v_w1, c_cons, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'maria@z.com', v_old),
    (v_w1, c_both, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'both@x.com', v_old),
    (v_w1, c_old, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'velho@x.com', v_old),
    (v_w1, c_wa, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'zap@x.com', v_old + interval '2 minutes'),
    (v_w1, c_imp_ig, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, 'imp@x.com', v_old + interval '2 minutes');

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1. paginação como viewer: todos os contatos de w1, uma vez cada, em ordem (created_at, id) decrescente
  set local role authenticated;
  loop
    v_j := manywolf.contacts_list(v_w1, null, null, null, v_cursor);
    v_ids := v_ids || array(select (x->>'id')::uuid from jsonb_array_elements(v_j->'items') x);
    v_bad := v_bad + (
      select count(*) from jsonb_array_elements(v_j->'items') with ordinality x(v, i)
      where x.i > 1
        and ((x.v->>'created_at')::timestamptz, (x.v->>'id')::uuid)
          >= ((v_j->'items'->(x.i::int - 2)->>'created_at')::timestamptz, (v_j->'items'->(x.i::int - 2)->>'id')::uuid));
    if v_prev_at is not null and jsonb_array_length(v_j->'items') > 0
       and ((v_j->'items'->0->>'created_at')::timestamptz, (v_j->'items'->0->>'id')::uuid) >= (v_prev_at, v_prev_id) then
      v_bad := v_bad + 1;
    end if;
    v_prev_at := (v_j->'items'->(-1)->>'created_at')::timestamptz;
    v_prev_id := (v_j->'items'->(-1)->>'id')::uuid;
    v_cursor := v_j->>'next_cursor';
    v_pages := v_pages + 1;
    exit when v_cursor is null or v_pages > 10;
  end loop;
  reset role;
  select count(*) into v_n from manywolf.contacts c where c.workspace_id = v_w1;
  if cardinality(v_ids) <> v_n or (select count(distinct i) from unnest(v_ids) i) <> v_n or v_bad <> 0
     or v_pages <> 5 or v_n <> 136 then
    raise exception 'FALHOU 1: % itens, % distintos, % contatos, % fora de ordem, % páginas',
      cardinality(v_ids), (select count(distinct i) from unnest(v_ids) i), v_n, v_bad, v_pages;
  end if;
  v_all := v_all || v_ids;

  -- 2. busca: sem acento e sem caixa no nome e no e-mail; dígitos do telefone; % literal
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'joão');
  reset role;
  v_all := v_all || array(select (x->>'id')::uuid from jsonb_array_elements(v_j->'items') x);
  if (select array_agg((x->>'id')::uuid order by (x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x)
     is distinct from (select array_agg(i order by i) from unnest(array[c_joao1, c_joao2, c_mail]) i) then
    raise exception 'FALHOU 2: busca joão devolveu %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, '(81) 98888');
  reset role;
  if (select array_agg((x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x) is distinct from array[c_phone] then
    raise exception 'FALHOU 2: busca pelo telefone devolveu %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, '100%');
  reset role;
  if (select array_agg((x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x) is distinct from array[c_pct] then
    raise exception 'FALHOU 2: busca com %% literal devolveu %', v_j->'items';
  end if;

  -- 3. tag: só quem tem pelo menos uma das tags
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, null, array[v_tag_a]);
  reset role;
  if (select array_agg((x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x) is distinct from array[c_taga] then
    raise exception 'FALHOU 3: tag A devolveu %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, null, array[v_tag_a, v_tag_b]);
  reset role;
  if (select array_agg((x->>'id')::uuid order by (x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x)
     is distinct from (select array_agg(i order by i) from unnest(array[c_taga, c_joao1]) i) then
    raise exception 'FALHOU 3: tags A ou B devolveu %', v_j->'items';
  end if;

  -- 4. situação do e-mail: cada contato no valor certo; filtro por valor
  set local role authenticated;
  v_item := (manywolf.contacts_list(v_w1, null, null, array['suppressed']))->'items';
  reset role;
  if (select array_agg((x->>'id')::uuid order by (x->>'id')::uuid) from jsonb_array_elements(v_item) x)
     is distinct from (select array_agg(i order by i) from unnest(array[c_sup, c_both]) i) then
    raise exception 'FALHOU 4: filtro suppressed devolveu %', v_item;
  end if;
  set local role authenticated;
  v_item := (manywolf.contacts_list(v_w1, null, null, array['consented']))->'items';
  reset role;
  if (select array_agg((x->>'id')::uuid order by (x->>'id')::uuid) from jsonb_array_elements(v_item) x)
     is distinct from (select array_agg(i order by i) from unnest(array[c_cons, c_wa, c_imp_ig]) i) then
    raise exception 'FALHOU 4: filtro consented devolveu %', v_item;
  end if;
  -- no_consent entre os e-mails @x.com: novo@x.com (consentimento de velho@x.com) e semconsent@x.com
  set local role authenticated;
  v_item := (manywolf.contacts_list(v_w1, 'x.com', null, array['no_consent']))->'items';
  reset role;
  v_all := v_all || array(select (x->>'id')::uuid from jsonb_array_elements(v_item) x);
  if (select array_agg((x->>'id')::uuid order by (x->>'id')::uuid) from jsonb_array_elements(v_item) x)
     is distinct from (select array_agg(i order by i) from unnest(array[c_old, c_none]) i)
     or exists (select 1 from jsonb_array_elements(v_item) x where x->>'email_status' is distinct from 'no_consent') then
    raise exception 'FALHOU 4: filtro no_consent devolveu %', v_item;
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'Sem email', null, array['no_email']);
  reset role;
  if (select array_agg((x->>'id')::uuid) from jsonb_array_elements(v_j->'items') x) is distinct from array[c_noemail]
     or v_j->'items'->0->'email_suppression_reason' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 4: filtro no_email devolveu %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'Bloqueada');
  reset role;
  if v_j->'items'->0->>'email_status' is distinct from 'suppressed'
     or v_j->'items'->0->>'email_suppression_reason' is distinct from 'unsubscribed' then
    raise exception 'FALHOU 4: maria@x.com bloqueada devolveu %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'Os dois');
  reset role;
  if v_j->'items'->0->>'email_status' is distinct from 'suppressed'
     or v_j->'items'->0->>'email_suppression_reason' is distinct from 'bounced' then
    raise exception 'FALHOU 4: bloqueio não venceu o consentimento: %', v_j->'items';
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'Consentida');
  reset role;
  if v_j->'items'->0->>'email_status' is distinct from 'consented'
     or v_j->'items'->0->'email_suppression_reason' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 4: maria@z.com consentida (bloqueio só em w2) devolveu %', v_j->'items';
  end if;

  -- 5. e-mail fora do formato não entra em nenhuma das 3 tabelas (CHECK email_is_valid): a comparação direta basta
  begin insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Maiúscula', 'Maria@X.com');
    v_e := v_e || '{"contato": "aceitou"}';
  exception when others then v_e := v_e || jsonb_build_object('contato', sqlstate); end;
  begin insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_w1, 'Maria@X.com', 'bounced');
    v_e := v_e || '{"bloqueio": "aceitou"}';
  exception when others then v_e := v_e || jsonb_build_object('bloqueio', sqlstate); end;
  begin insert into manywolf.contact_email_consents
      (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
    values (v_w1, c_none, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, ' maria@x.com');
    v_e := v_e || '{"consentimento": "aceitou"}';
  exception when others then v_e := v_e || jsonb_build_object('consentimento', sqlstate); end;
  if v_e is distinct from '{"contato": "23514", "bloqueio": "23514", "consentimento": "23514"}'::jsonb then
    raise exception 'FALHOU 5: e-mail fora do formato: %', v_e;
  end if;

  -- 6. origem, canais e instagram_username
  set local role authenticated;
  v_item := (manywolf.contacts_list(v_w1, null, null, array['consented']))->'items';
  v_j := manywolf.contacts_list(v_w1, 'Do Insta');
  v_item := v_item || (v_j->'items');
  v_j := manywolf.contacts_list(v_w1, 'Sem email');
  v_item := v_item || (v_j->'items');
  reset role;
  if (select count(*) from jsonb_array_elements(v_item) x
      where ((x->>'id')::uuid = c_ig and x->>'origin' = 'instagram' and x->>'instagram_username' = v_tag || '_ig'
             and x->'channels' = '["instagram"]'::jsonb)
         or ((x->>'id')::uuid = c_wa and x->>'origin' = 'whatsapp' and x->'instagram_username' = 'null'::jsonb
             and x->'channels' = '["email", "whatsapp"]'::jsonb)
         or ((x->>'id')::uuid = c_imp_ig and x->>'origin' = 'import' and x->>'instagram_username' = v_tag || '_ig2'
             and x->'channels' = '["email", "instagram"]'::jsonb)
         or ((x->>'id')::uuid = c_cons and x->>'origin' = 'import' and x->'channels' = '["email"]'::jsonb)
         or ((x->>'id')::uuid = c_noemail and x->>'origin' = 'unknown' and x->'channels' = '[]'::jsonb
             and x->'tags' = '[]'::jsonb)) <> 5 then
    raise exception 'FALHOU 6: origem e canais: %', v_item;
  end if;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'Joao Pedro');
  reset role;
  if v_j->'items'->0->'tags' is distinct from jsonb_build_array(jsonb_build_object('id', v_tag_b, 'name', v_tag || '_B')) then
    raise exception 'FALHOU 6: tags do item: %', v_j->'items';
  end if;

  -- 7. chaves do item = as do contrato
  if exists (select 1 from jsonb_array_elements(v_item) x
             where (select array_agg(k order by k) from jsonb_object_keys(x) k)
               is distinct from array['avatar_url', 'channels', 'created_at', 'email', 'email_status',
                 'email_suppression_reason', 'first_name', 'id', 'instagram_username', 'name', 'origin', 'phone',
                 'tags', 'username']) then
    raise exception 'FALHOU 7: chaves do item diferentes do contrato: %', v_item->0;
  end if;

  -- 8. workspace vizinho: nenhum id de w2 em nenhuma resposta
  if exists (select 1 from unnest(v_all) i join manywolf.contacts c on c.id = i where c.workspace_id <> v_w1) then
    raise exception 'FALHOU 8: contato de outro workspace na lista';
  end if;

  -- 9. erros na ordem: P0002 (outro workspace, nulo, tag de outro workspace, não-membro) e depois 22023
  v_e := '{}'::jsonb;
  set local role authenticated;
  begin v_j := manywolf.contacts_list(v_w2); v_e := v_e || '{"outro_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_workspace', sqlstate); end;
  begin v_j := manywolf.contacts_list(null); v_e := v_e || '{"workspace_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('workspace_nulo', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, repeat('x', 101), array[v_tag_x]);
    v_e := v_e || '{"tag_outro_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tag_outro_workspace', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, repeat('x', 101)); v_e := v_e || '{"busca_longa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('busca_longa', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, null, v_tags51); v_e := v_e || '{"tags_51": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tags_51', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, null, null, array['todos']); v_e := v_e || '{"status_invalido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('status_invalido', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, null, null, array[null::text]); v_e := v_e || '{"status_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('status_nulo', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, null, null, null, 'zz'); v_e := v_e || '{"cursor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cursor', sqlstate); end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text,
    true);
  set local role authenticated;
  begin v_j := manywolf.contacts_list(v_w1); v_e := v_e || '{"nao_membro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nao_membro', sqlstate); end;
  reset role;
  if v_e is distinct from '{"outro_workspace": "P0002", "workspace_nulo": "P0002", "tag_outro_workspace": "P0002",
      "busca_longa": "22023", "tags_51": "22023", "status_invalido": "22023", "status_nulo": "22023",
      "cursor": "22023", "nao_membro": "P0002"}'::jsonb then
    raise exception 'FALHOU 9: erros %', v_e;
  end if;

  -- 10. uma versão, atributos, índice e só authenticated executando
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'contacts_list';
  if v_n <> 1 or not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'contacts_list'
        and pg_get_function_identity_arguments(p.oid)
          = 'p_workspace_id uuid, p_search text, p_tag_ids uuid[], p_email_status text[], p_cursor text, p_channel text'
        and p.prorettype = 'jsonb'::regtype and p.provolatile = 's' and p.prosecdef
        and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 10: versões ou atributos da contacts_list (%)', v_n;
  end if;
  if not exists (select 1 from pg_indexes i where i.schemaname = 'manywolf' and i.indexname = 'contacts_workspace_created_idx') then
    raise exception 'FALHOU 10: índice contacts_workspace_created_idx ausente';
  end if;
  select string_agg(r || '=' || has_function_privilege(r,
           'manywolf.contacts_list(uuid, text, uuid[], text[], text, text)', 'execute'), ', ' order by r)
    into v_code
  from unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'anon=false, authenticated=true, service_role=false' then
    raise exception 'FALHOU 10: grants esperados anon=false, authenticated=true, service_role=false; obtidos %', v_code;
  end if;

  -- 11. canal (B12). Mais dados em w1 (como dono): um contato com os 3 canais; 35 contatos "Canal" com WhatsApp, tag C
  -- e e-mail com consentimento, intercalados no tempo com 4 iscas (sem WhatsApp, só com telefone; sem tag; sem
  -- consentimento; outro nome), 4 no mesmo instante nas posições 29 a 32 (virada da página); o vizinho com WhatsApp
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_C') returning id into v_tag_c;
  insert into manywolf.contacts (workspace_id, name, username, email, created_at)
    values (v_w1, 'Tres canais', v_tag || '_ig3', 'tres@x.com', v_old) returning id into c_tri;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id) values
    (v_w1, c_tri, 'instagram', v_tag || '_igsid3'),
    (v_w1, c_tri, 'whatsapp', v_tag || '_wa3'),
    (v_w2, c_w2, 'whatsapp', v_tag || '_waw2');
  insert into manywolf.contacts (workspace_id, name, email, phone, created_at)
  select v_w1, case when g <= 35 then 'Canal ' || g when g = 36 then 'Canal so telefone' when g = 37 then 'Canal sem tag'
                    when g = 38 then 'Canal sem consentimento' else 'Outro nome' end,
    case when g = 39 then 'outro@y.com' else 'canal' || g || '@y.com' end, '+55819000000' || lpad(g::text, 2, '0'),
    '2025-11-01 12:00:00+00'::timestamptz
      + make_interval(secs => case when g between 4 and 7 then 7 when g > 35 then (g - 36) * 10 + 5 else g end * 60)
  from generate_series(1, 39) g;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  select v_w1, c.id, 'whatsapp', v_tag || '_wa_' || c.email from manywolf.contacts c
  where c.workspace_id = v_w1 and c.email like '%@y.com' and c.name <> 'Canal so telefone';
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id)
  select v_w1, c.id, v_tag_c from manywolf.contacts c
  where c.workspace_id = v_w1 and c.email like '%@y.com' and c.name <> 'Canal sem tag';
  insert into manywolf.contact_email_consents
    (workspace_id, contact_id, import_id, source, granted_by, granted_at, terms_version, terms_sha256, email)
  select v_w1, c.id, v_imp, 'Formulário do site', v_user, now(), 'v1', v_terms_sha, c.email from manywolf.contacts c
  where c.workspace_id = v_w1 and c.email like '%@y.com' and c.name <> 'Canal sem consentimento';
  select array_agg(c.id) into v_match from manywolf.contacts c
  where c.workspace_id = v_w1 and c.name ~ '^Canal [0-9]+$';

  -- 11a. cada aba, página a página: o conjunto exato do banco (e-mail pelo contato; Instagram e WhatsApp pelo canal),
  -- sem repetir, em ordem; o contato dos 3 canais nas 3; só telefone e o vizinho fora
  foreach v_ch in array array['email', 'instagram', 'whatsapp'] loop
    v_ids := '{}';
    v_cursor := null;
    v_pages := 0;
    v_bad := 0;
    v_prev_at := null;
    loop
      set local role authenticated;
      v_j := manywolf.contacts_list(v_w1, null, null, null, v_cursor, v_ch);
      reset role;
      v_ids := v_ids || array(select (x->>'id')::uuid from jsonb_array_elements(v_j->'items') x);
      v_bad := v_bad + (
        select count(*) from jsonb_array_elements(v_j->'items') with ordinality x(v, i)
        where x.i > 1
          and ((x.v->>'created_at')::timestamptz, (x.v->>'id')::uuid)
            >= ((v_j->'items'->(x.i::int - 2)->>'created_at')::timestamptz, (v_j->'items'->(x.i::int - 2)->>'id')::uuid));
      if v_prev_at is not null and jsonb_array_length(v_j->'items') > 0
         and ((v_j->'items'->0->>'created_at')::timestamptz, (v_j->'items'->0->>'id')::uuid) >= (v_prev_at, v_prev_id) then
        v_bad := v_bad + 1;
      end if;
      if jsonb_array_length(v_j->'items') > 30 or (v_j->>'next_cursor' is not null and jsonb_array_length(v_j->'items') <> 30) then
        v_bad := v_bad + 1;
      end if;
      v_prev_at := (v_j->'items'->(-1)->>'created_at')::timestamptz;
      v_prev_id := (v_j->'items'->(-1)->>'id')::uuid;
      v_cursor := v_j->>'next_cursor';
      v_pages := v_pages + 1;
      exit when v_cursor is null or v_pages > 10;
    end loop;
    select array_agg(c.id order by c.id) into v_exp from manywolf.contacts c
    where c.workspace_id = v_w1
      and case when v_ch = 'email' then c.email is not null
               else exists (select 1 from manywolf.contact_channels ch
                            where ch.contact_id = c.id and ch.workspace_id = c.workspace_id and ch.channel = v_ch) end;
    if (select array_agg(i order by i) from unnest(v_ids) i) is distinct from v_exp
       or (select count(distinct i) from unnest(v_ids) i) <> cardinality(v_ids) or v_bad <> 0
       or not (c_tri = any (v_ids)) or c_w2 = any (v_ids)
       or (v_ch = 'whatsapp' and (c_phone = any (v_ids) or cardinality(v_ids) <> 40 or v_pages <> 2))
       or (v_ch = 'instagram' and cardinality(v_ids) <> 3)
       or (v_ch = 'email' and (cardinality(v_ids) <> 48 or v_pages <> 2)) then
      raise exception 'FALHOU 11a: aba % com % itens (% distintos, esperados %), % fora de ordem ou de página, % páginas',
        v_ch, cardinality(v_ids), (select count(distinct i) from unnest(v_ids) i), cardinality(v_exp), v_bad, v_pages;
    end if;
  end loop;
  set local role authenticated;
  v_j := manywolf.contacts_list(v_w1, 'Tres canais', null, null, null, 'whatsapp');
  reset role;
  if v_j->'items'->0->'channels' is distinct from '["email", "instagram", "whatsapp"]'::jsonb then
    raise exception 'FALHOU 11a: canais do contato dos 3: %', v_j->'items';
  end if;

  -- 11b. canal + busca + tag + situação do e-mail + cursor: os 35 em 2 páginas (30 e 5), sem iscas
  v_ids := '{}';
  v_cursor := null;
  v_pages := 0;
  loop
    set local role authenticated;
    v_j := manywolf.contacts_list(v_w1, 'canal', array[v_tag_c], array['consented'], v_cursor, 'whatsapp');
    reset role;
    v_ids := v_ids || array(select (x->>'id')::uuid from jsonb_array_elements(v_j->'items') x);
    v_cursor := v_j->>'next_cursor';
    v_pages := v_pages + 1;
    exit when v_cursor is null or v_pages > 10;
  end loop;
  if (select array_agg(i order by i) from unnest(v_ids) i) is distinct from (select array_agg(i order by i) from unnest(v_match) i)
     or cardinality(v_ids) <> 35 or v_pages <> 2 then
    raise exception 'FALHOU 11b: canal com busca, tag, e-mail e cursor: % itens em % páginas', cardinality(v_ids), v_pages;
  end if;

  -- 11c. "Canal inválido." (22023) e a ordem: depois do workspace, da tag, da busca e do filtro de e-mail; antes do cursor
  v_e := '{}'::jsonb;
  set local role authenticated;
  foreach v_ch in array array['sms', '', 'Email', ' whatsapp'] loop
    begin v_j := manywolf.contacts_list(v_w1, null, null, null, null, v_ch); v_e := v_e || jsonb_build_object(v_ch, 'ok');
    exception when others then v_e := v_e || jsonb_build_object(v_ch, sqlstate || ' ' || sqlerrm); end;
  end loop;
  begin v_j := manywolf.contacts_list(v_w2, null, null, null, null, 'sms'); v_e := v_e || '{"outro_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_workspace', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, null, array[v_tag_x], null, null, 'sms'); v_e := v_e || '{"tag": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tag', sqlstate); end;
  begin v_j := manywolf.contacts_list(v_w1, repeat('x', 101), null, null, null, 'sms'); v_e := v_e || '{"busca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('busca', sqlerrm); end;
  begin v_j := manywolf.contacts_list(v_w1, null, null, array['todos'], null, 'sms'); v_e := v_e || '{"email": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('email', sqlerrm); end;
  begin v_j := manywolf.contacts_list(v_w1, null, null, null, 'zz', 'sms'); v_e := v_e || '{"cursor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cursor', sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('sms', '22023 Canal inválido.', '', '22023 Canal inválido.',
      'Email', '22023 Canal inválido.', ' whatsapp', '22023 Canal inválido.', 'outro_workspace', 'P0002', 'tag', 'P0002',
      'busca', 'A busca pode ter até 100 caracteres.', 'email', 'Filtro de e-mail inválido.', 'cursor', 'Canal inválido.') then
    raise exception 'FALHOU 11c: erros do canal %', v_e;
  end if;

  raise exception 'OK: como viewer, os 136 contatos em 5 páginas de 30 sem repetir nem pular e em ordem com 4 no mesmo instante na virada, busca sem acento por nome e e-mail, por dígitos do telefone e com %% literal, filtro de tag, situação do e-mail (bloqueio vencendo consentimento, consentimento de e-mail antigo = no_consent, bloqueio de outro workspace ignorado) e o filtro dela, e-mail fora do formato recusado nas 3 tabelas (23514), origem, canais, instagram_username e tags, chaves do contrato, nada do workspace vizinho, erros P0002 e 22023 na ordem, uma versão (6 parâmetros), atributos, índice e só authenticated executando, e o canal (abas de e-mail, Instagram e WhatsApp página a página iguais ao banco, o contato dos 3 canais nas 3, só telefone fora do WhatsApp, canal com busca, tag, situação do e-mail e cursor em 2 páginas, "Canal inválido." depois do filtro de e-mail e antes do cursor) passaram (rollback proposital)';
end
$$;
