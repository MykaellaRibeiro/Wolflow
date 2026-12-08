-- Consentimento filtrado antes do LIMIT na contact_import_retention_due (L.17b, 20261205120000). Antes dela: PENDENTE
-- (a função ainda é a da 20261130120000). Depois: 200 prévias de 40 dias protegidas por consentimento seguidas de 1
-- prévia elegível de 35 dias: a due(200) tira a elegível (linha fora, entra na fila e volta como preview) e não toca as
-- 200 protegidas nem os consentimentos delas; a 2ª chamada não tira mais nada (protegidas, fila e consentimentos iguais;
-- a elegível volta da fila até o done); a importação running de 40 dias fica intacta; uma versão, SECURITY DEFINER,
-- search_path vazio e só service_role executa. Tudo como postgres, numa transação desfeita no fim. Cada chamada guarda o
-- resultado numa variável; a leitura vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_sha text;
  v_w1 uuid; v_c1 uuid;
  v_prot uuid[];
  i_ok uuid; i_run uuid;
  v_due jsonb; v_due2 jsonb;
  v_n int; v_q int; v_k int; v_r int;
  v_n2 int; v_q2 int; v_k2 int; v_r2 int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due'
                   and md5(replace(p.prosrc, E'\r\n', E'\n')) <> 'f75e69e29408e1bfaf2f055a5204f36c') then
    raise exception 'PENDENTE: consentimento antes do LIMIT na retenção ainda não aplicado (antes da 20261205120000)';
  end if;

  -- 0) montagem, como postgres: 200 prévias de 40 dias com consentimento (protegidas), 1 prévia de 35 dias sem
  -- consentimento (elegível, mais nova que todas as protegidas) e 1 importação running de 40 dias
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_sha from manywolf.consent_terms t where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'C1', 'c1-' || v_tag || '@x.com')
  returning id into v_c1;
  with ins as (
    insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows,
      mapping, encoding, created_at)
    select v_w1, gen_random_uuid(), 'p' || g || '.csv', repeat('b', 64), 10, 1, '{"email": 0}', 'utf-8',
      now() - interval '40 days' + g * interval '1 second'
    from generate_series(1, 200) g
    returning id
  )
  select array_agg(ins.id) into v_prot from ins;
  insert into manywolf.contact_email_consents (workspace_id, contact_id, import_id, source, granted_by, granted_at,
    terms_version, terms_sha256, email)
  select v_w1, v_c1, p, 'Formulário', gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 'c1-' || v_tag || '@x.com'
  from unnest(v_prot) p;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, created_at)
  values (v_w1, gen_random_uuid(), 'ok.csv', repeat('b', 64), 10, 1, '{"email": 0}', 'utf-8', now() - interval '35 days')
  returning id into i_ok;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, status, consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through,
    created_at)
  values (v_w1, gen_random_uuid(), 'r40.csv', repeat('a', 64), 10, 2, '{"email": 0}', 'utf-8', 'running', 'Formulário',
          gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 1, now() - interval '40 days')
  returning id into i_run;

  -- 1) 1ª due(200): a elegível sai e entra na fila (volta como preview); as 200 protegidas e os consentimentos ficam
  select coalesce(jsonb_agg(jsonb_build_object('kind', d.kind, 'import_id', d.import_id)), '[]'::jsonb) into v_due
  from manywolf.contact_import_retention_due(200) d where d.workspace_id = v_w1;
  select count(*) into v_n from manywolf.contact_imports i where i.id = any (v_prot) and i.status = 'previewed';
  select count(*) into v_q from manywolf.contact_import_purge p where p.workspace_id = v_w1;
  select count(*) into v_k from manywolf.contact_email_consents c where c.workspace_id = v_w1;
  select count(*) into v_r from manywolf.contact_imports i where i.id = i_run and i.status = 'running';
  if v_due is distinct from jsonb_build_array(jsonb_build_object('kind', 'preview', 'import_id', i_ok))
     or exists (select 1 from manywolf.contact_imports i where i.id = i_ok)
     or not exists (select 1 from manywolf.contact_import_purge p where p.import_id = i_ok and p.workspace_id = v_w1)
     or v_n <> 200 or v_q <> 1 or v_k <> 200 or v_r <> 1 then
    raise exception 'FALHOU 1: elegível atrás de 200 protegidas % (protegidas %, fila %, consentimentos %, running %)',
      v_due, v_n, v_q, v_k, v_r;
  end if;

  -- 2) 2ª due(200): nada mais sai; a elegível volta da fila (até o done); running intacta
  select coalesce(jsonb_agg(jsonb_build_object('kind', d.kind, 'import_id', d.import_id)), '[]'::jsonb) into v_due2
  from manywolf.contact_import_retention_due(200) d where d.workspace_id = v_w1;
  select count(*) into v_n2 from manywolf.contact_imports i where i.id = any (v_prot) and i.status = 'previewed';
  select count(*) into v_q2 from manywolf.contact_import_purge p where p.workspace_id = v_w1;
  select count(*) into v_k2 from manywolf.contact_email_consents c where c.workspace_id = v_w1;
  select count(*) into v_r2 from manywolf.contact_imports i where i.id = i_run and i.status = 'running'
    and i.file_deleted_at is null;
  if v_due2 is distinct from v_due or v_n2 <> 200 or v_q2 <> 1 or v_k2 <> 200 or v_r2 <> 1 then
    raise exception 'FALHOU 2: 2ª chamada % (protegidas %, fila %, consentimentos %, running %)', v_due2, v_n2, v_q2,
      v_k2, v_r2;
  end if;

  -- 3) uma versão, SECURITY DEFINER, search_path vazio, só service_role executa
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or has_function_privilege('authenticated', 'manywolf.contact_import_retention_due(int)', 'execute')
     or has_function_privilege('anon', 'manywolf.contact_import_retention_due(int)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.contact_import_retention_due(int)', 'execute') then
    raise exception 'FALHOU 3: versão, atributos ou privilégios';
  end if;

  raise exception 'OK: L.17b: elegível atrás de 200 prévias protegidas entra na fila; protegidas e consentimentos intactos; 2ª chamada sem efeito; running intacta; uma versão, SECURITY DEFINER, search_path vazio e só service_role passaram (rollback proposital)';
end
$$;
