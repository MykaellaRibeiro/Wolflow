-- Retenção do CSV da importação e limpeza da prévia abandonada (L.17 + L.18, 20261130120000). Antes dela: PENDENTE.
-- Depois: contact_import_retention_due recusa limite fora de 1..500 (22023); tira a prévia de 31 dias sem
-- consentimento (linha fora, entra na fila) nos 2 workspaces e devolve, das desta montagem, exatamente as 2 concluídas
-- de 31 dias (csv) e as 2 prévias tiradas (preview); não toca a concluída e a prévia de 29 dias, a running de 40 dias
-- nem a prévia de 31 dias com consentimento; a concluída de 31 dias continua com a linha e a trilha de consentimento; a
-- 2ª chamada antes do done devolve as mesmas 4 (nada some sem o objeto apagado); contact_import_retention_done recusa
-- entrada inválida (22023), marca a concluída uma vez (applied, depois gone), não marca a de 29 dias nem com outro
-- workspace, tira a prévia da fila uma vez; depois de tudo feito, a due não devolve nenhuma desta montagem; o check da
-- marca recusa prévia (23514); privilégios (só service_role executa; a fila sem grant), uma versão de cada, SECURITY
-- DEFINER e search_path vazio. Tudo como postgres, numa transação desfeita no fim. Cada chamada guarda o resultado numa
-- variável; a leitura vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_sha text;
  v_w1 uuid; v_w2 uuid; v_c1 uuid; v_c2 uuid;
  i_d31 uuid; i_d29 uuid; i_p31 uuid; i_p29 uuid; i_r40 uuid; i_pc31 uuid; i_d31b uuid; i_p31b uuid;
  v_mine uuid[];
  v_due jsonb; v_due2 jsonb; v_due3 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_r text; v_r2 text; v_r3 text; v_r4 text; v_r5 text; v_r6 text; v_r7 text; v_r8 text;
  v_n int;
  v_expected jsonb;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'contact_import_retention_due') then
    raise exception 'PENDENTE: retenção do CSV e limpeza da prévia ainda não aplicadas (antes da 20261130120000)';
  end if;

  -- 0) montagem, como postgres: w1 com 6 importações e w2 com 2; consentimento ligado à concluída de 31 dias e à
  -- prévia de 31 dias "com consentimento"
  select encode(sha256(convert_to(t.body, 'UTF8')), 'hex') into v_sha from manywolf.consent_terms t where t.version = 'v1';
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'C1', 'c1-' || v_tag || '@x.com')
  returning id into v_c1;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'C2', 'c2-' || v_tag || '@x.com')
  returning id into v_c2;
  -- concluídas e running: com consentimento gravado na importação (check)
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, status, consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through,
    created_at, finished_at)
  values (v_w1, gen_random_uuid(), 'd31.csv', repeat('a', 64), 10, 1, '{"email": 0}', 'utf-8', 'done', 'Formulário',
          gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 1, now() - interval '40 days',
          now() - interval '31 days') returning id into i_d31;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, status, consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through,
    created_at, finished_at)
  values (v_w1, gen_random_uuid(), 'd29.csv', repeat('a', 64), 10, 1, '{"email": 0}', 'utf-8', 'done', 'Formulário',
          gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 1, now() - interval '40 days',
          now() - interval '29 days') returning id into i_d29;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, status, consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through,
    created_at)
  values (v_w1, gen_random_uuid(), 'r40.csv', repeat('a', 64), 10, 2, '{"email": 0}', 'utf-8', 'running', 'Formulário',
          gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 1, now() - interval '40 days')
  returning id into i_r40;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, status, consent_source, consented_by, consented_at, terms_version, terms_sha256, processed_through,
    created_at, finished_at)
  values (v_w2, gen_random_uuid(), 'd31b.csv', repeat('a', 64), 10, 1, '{"email": 0}', 'utf-8', 'done', 'Formulário',
          gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 1, now() - interval '40 days',
          now() - interval '31 days') returning id into i_d31b;
  -- prévias
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, created_at)
  values (v_w1, gen_random_uuid(), 'p31.csv', repeat('b', 64), 10, 1, '{"email": 0}', 'utf-8', now() - interval '31 days')
  returning id into i_p31;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, created_at)
  values (v_w1, gen_random_uuid(), 'p29.csv', repeat('b', 64), 10, 1, '{"email": 0}', 'utf-8',
          now() - interval '29 days 1 hour') returning id into i_p29;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, created_at)
  values (v_w1, gen_random_uuid(), 'pc31.csv', repeat('b', 64), 10, 1, '{"email": 0}', 'utf-8', now() - interval '31 days')
  returning id into i_pc31;
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding, created_at)
  values (v_w2, gen_random_uuid(), 'p31b.csv', repeat('b', 64), 10, 1, '{"email": 0}', 'utf-8', now() - interval '31 days')
  returning id into i_p31b;
  insert into manywolf.contact_email_consents (workspace_id, contact_id, import_id, source, granted_by, granted_at,
    terms_version, terms_sha256, email) values
    (v_w1, v_c1, i_d31, 'Formulário', gen_random_uuid(), now() - interval '40 days', 'v1', v_sha, 'c1-' || v_tag || '@x.com'),
    (v_w1, v_c2, i_pc31, 'Formulário', gen_random_uuid(), now() - interval '31 days', 'v1', v_sha, 'c2-' || v_tag || '@x.com');
  v_mine := array[i_d31, i_d29, i_p31, i_p29, i_r40, i_pc31, i_d31b, i_p31b];
  v_expected := jsonb_build_array(
    jsonb_build_object('kind', 'csv', 'workspace_id', v_w1, 'import_id', i_d31),
    jsonb_build_object('kind', 'csv', 'workspace_id', v_w2, 'import_id', i_d31b),
    jsonb_build_object('kind', 'preview', 'workspace_id', v_w1, 'import_id', i_p31),
    jsonb_build_object('kind', 'preview', 'workspace_id', v_w2, 'import_id', i_p31b));

  -- 1) limites inválidos: 22023
  begin perform manywolf.contact_import_retention_due(0); v_e := v_e || '{"zero": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('zero', sqlstate); end;
  begin perform manywolf.contact_import_retention_due(null); v_e := v_e || '{"nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate); end;
  begin perform manywolf.contact_import_retention_due(501); v_e := v_e || '{"acima": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('acima', sqlstate); end;
  begin perform manywolf.contact_import_retention_done('outro', v_w1, i_d31); v_e := v_e || '{"tipo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tipo', sqlstate); end;
  begin perform manywolf.contact_import_retention_done('csv', null, i_d31); v_e := v_e || '{"ws_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ws_nulo', sqlstate); end;
  if v_e is distinct from '{"zero": "22023", "nulo": "22023", "acima": "22023", "tipo": "22023", "ws_nulo": "22023"}'::jsonb
     or exists (select 1 from manywolf.contact_imports i where i.id = any (v_mine) and i.file_deleted_at is not null) then
    raise exception 'FALHOU 1: entradas %', v_e;
  end if;

  -- 2) 1ª due: as 4 desta montagem (2 csv e 2 preview), nada mais delas
  select coalesce(jsonb_agg(jsonb_build_object('kind', d.kind, 'workspace_id', d.workspace_id, 'import_id', d.import_id)
                  order by d.kind, d.workspace_id = v_w2, d.import_id), '[]'::jsonb)
    into v_due
  from manywolf.contact_import_retention_due(500) d where d.import_id = any (v_mine);
  if v_due is distinct from v_expected then
    raise exception 'FALHOU 2: 1ª due %', v_due;
  end if;

  -- 3) estado: as 2 prévias vencidas sem consentimento saíram e estão na fila; o resto ficou, com a trilha
  if exists (select 1 from manywolf.contact_imports i where i.id in (i_p31, i_p31b))
     or (select count(*) from manywolf.contact_import_purge p where p.import_id in (i_p31, i_p31b)) <> 2
     or (select count(*) from manywolf.contact_imports i where i.id in (i_d31, i_d29, i_p29, i_r40, i_pc31, i_d31b)) <> 6
     or (select count(*) from manywolf.contact_imports i where i.id = i_r40 and i.status = 'running') <> 1
     or (select count(*) from manywolf.contact_imports i where i.id = i_pc31 and i.status = 'previewed') <> 1
     or (select count(*) from manywolf.contact_email_consents c where c.import_id in (i_d31, i_pc31)) <> 2 then
    raise exception 'FALHOU 3: estado depois da 1ª due';
  end if;

  -- 4) 2ª due antes do done: as mesmas 4 (nada some sem o objeto apagado)
  select coalesce(jsonb_agg(jsonb_build_object('kind', d.kind, 'workspace_id', d.workspace_id, 'import_id', d.import_id)
                  order by d.kind, d.workspace_id = v_w2, d.import_id), '[]'::jsonb)
    into v_due2
  from manywolf.contact_import_retention_due(500) d where d.import_id = any (v_mine);
  if v_due2 is distinct from v_expected then
    raise exception 'FALHOU 4: 2ª due %', v_due2;
  end if;

  -- 5) done: marca a concluída uma vez; a de 29 dias e com outro workspace não; tira a prévia da fila uma vez
  v_r := manywolf.contact_import_retention_done('csv', v_w1, i_d31);
  v_r2 := manywolf.contact_import_retention_done('csv', v_w1, i_d31);
  v_r3 := manywolf.contact_import_retention_done('csv', v_w1, i_d29);
  v_r4 := manywolf.contact_import_retention_done('csv', v_w1, i_d31b);
  v_r5 := manywolf.contact_import_retention_done('preview', v_w1, i_p31);
  v_r6 := manywolf.contact_import_retention_done('preview', v_w1, i_p31);
  v_r7 := manywolf.contact_import_retention_done('csv', v_w2, i_d31b);
  v_r8 := manywolf.contact_import_retention_done('preview', v_w2, i_p31b);
  if array[v_r, v_r2, v_r3, v_r4, v_r5, v_r6, v_r7, v_r8]
       is distinct from array['applied', 'gone', 'gone', 'gone', 'applied', 'gone', 'applied', 'applied']
     or (select count(*) from manywolf.contact_imports i where i.id in (i_d31, i_d31b) and i.file_deleted_at is not null
         and i.status = 'done') <> 2
     or exists (select 1 from manywolf.contact_imports i where i.id = i_d29 and i.file_deleted_at is not null)
     or exists (select 1 from manywolf.contact_import_purge p where p.import_id in (i_p31, i_p31b))
     or (select count(*) from manywolf.contact_email_consents c where c.import_id = i_d31) <> 1 then
    raise exception 'FALHOU 5: done % % % % % % % %', v_r, v_r2, v_r3, v_r4, v_r5, v_r6, v_r7, v_r8;
  end if;

  -- 6) 3ª due: nenhuma desta montagem
  select coalesce(jsonb_agg(d.import_id), '[]'::jsonb) into v_due3
  from manywolf.contact_import_retention_due(500) d where d.import_id = any (v_mine);
  if v_due3 <> '[]'::jsonb then
    raise exception 'FALHOU 6: 3ª due %', v_due3;
  end if;

  -- 7) o check da marca recusa prévia
  begin update manywolf.contact_imports set file_deleted_at = now() where id = i_p29; v_r := 'aceitou';
  exception when others then v_r := sqlstate; end;
  if v_r is distinct from '23514' then raise exception 'FALHOU 7: marca em prévia %', v_r; end if;

  -- 8) privilégios, versões e atributos
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('contact_import_retention_due', 'contact_import_retention_done')
    and p.prosecdef and p.proconfig = array['search_path=""']
    and has_function_privilege('service_role', p.oid, 'execute')
    and not has_function_privilege('authenticated', p.oid, 'execute')
    and not has_function_privilege('anon', p.oid, 'execute');
  if v_n <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('contact_import_retention_due', 'contact_import_retention_done')) <> 2
     or has_any_column_privilege('service_role', 'manywolf.contact_import_purge', 'select')
     or has_any_column_privilege('authenticated', 'manywolf.contact_import_purge', 'select')
     or has_table_privilege('service_role', 'manywolf.contact_import_purge', 'delete')
     or has_table_privilege('service_role', 'manywolf.contact_imports', 'delete') then
    raise exception 'FALHOU 8: privilégios, versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: L.17: limite fora de 1..500 e entradas inválidas 22023; due tira a prévia de 31 dias sem consentimento (fila) nos 2 workspaces e devolve as 2 concluídas e as 2 prévias de 31 dias; não toca as de 29 dias, a running nem a prévia com consentimento; concluída fica com a linha e a trilha; 2ª due igual antes do done; done marca uma vez, não marca a de 29 dias nem com outro workspace, tira a fila uma vez; 3ª due vazia; check da marca 23514 em prévia; só service_role executa, fila sem grant; uma versão de cada, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
