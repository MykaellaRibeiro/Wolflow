-- Token da tentativa e remoção parcial do domínio de envio (B5.4g2, 20261203120000). Antes dela: PENDENTE. Depois:
-- begin devolve o token e põe a linha em 'removing'; 2ª tentativa com a 1ª viva recusa com PT409 e o texto (reprodução
-- 2 do Codex: o abort de B não limpa a marca de A, nem com token errado ou nulo); finish com token errado PT409 e o
-- email_domain_delete sem token devolve false com a tentativa viva; agendamento recusado durante a remoção; remoção
-- parcial (reprodução 1 do Codex: 1º DELETE 200, 2º 503): partial deixa a linha em 'removing', sem marca e sem status
-- para voltar, o abort depois não devolve, set_status, mark_verify e apply_check não trazem de volta, agendamento
-- recusado; a próxima remoção assume e conclui; marca vencida (10 min) ou apagada pelo schedule assumida com token novo
-- e sem devolver o status; abort de tentativa íntegra devolve o status; linha em 'creating' (released e create
-- simultâneo); checks; privilégios, colunas fora do front e uma versão de cada função. Cada chamada guarda o resultado
-- numa variável; a leitura vem no comando seguinte. As internas rodam como postgres (dono); o agendamento, como
-- authenticated (editor).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid;
  v_t1 uuid; v_c1 uuid;
  v_ta uuid; v_tb uuid; v_tc uuid; v_td uuid;
  v_ok boolean;
  v_r jsonb;
  v_e jsonb := '{}'::jsonb;
  v_txt text;
  v_n int;
  v_local timestamp := (now() + interval '1 hour') at time zone 'America/Sao_Paulo';
  v_busy text := 'PT409 O domínio já está sendo removido. Aguarde alguns segundos e atualize a página.';
  v_dom text := '22023 O domínio de envio precisa estar verificado.';
  v_row record;
begin
  if not exists (select 1 from pg_catalog.pg_attribute a
                 where a.attrelid = 'manywolf.email_domains'::regclass and a.attname = 'removal_token'
                   and not a.attisdropped) then
    raise exception 'PENDENTE: token da remoção do domínio ainda não aplicado (antes da 20261203120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- 0) montagem, como postgres: w1 (o usuário é editor) com domínio verificado, modelo, endereço e campanha em rascunho;
  -- w2 com domínio verificado; w3 com reserva em 'creating'
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Sao_Paulo') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'verified', now()) returning id into v_d2;
  insert into manywolf.email_domains (workspace_id, name) values (v_w3, 'c-' || v_tag || '.com.br') returning id into v_d3;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>x</p>', '<p>x</p>', 'x', v_user, v_user) returning id into v_t1;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address)
  values (v_w1, 'Loja', 'Rua A, 1, Recife');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.email_campaign_save(v_w1, null, null, 'Promo', v_t1, 'Assunto', null, 'ofertas', null, null, null);
  reset role;
  v_c1 := (v_r->>'id')::uuid;

  -- 1) abort de tentativa íntegra devolve o status: begin A → 'removing' (anterior verified) → abort com o token
  v_ta := manywolf.email_domain_delete_begin(v_w1, v_d1);
  select d.status, d.removing_from, d.removal_token, d.removing_at into v_row from manywolf.email_domains d
  where d.id = v_d1;
  if v_ta is null or v_row.status <> 'removing' or v_row.removing_from <> 'verified' or v_row.removal_token <> v_ta
     or v_row.removing_at is null then
    raise exception 'FALHOU 1: begin % %', v_ta, row_to_json(v_row);
  end if;
  v_ok := manywolf.email_domain_delete_abort(v_w1, v_d1, v_ta);
  select d.status, d.removing_from, d.removal_token, d.removing_at into v_row from manywolf.email_domains d
  where d.id = v_d1;
  if v_ok is distinct from true or v_row.status <> 'verified' or v_row.removing_from is not null
     or v_row.removal_token is not null or v_row.removing_at is not null then
    raise exception 'FALHOU 1: abort não devolveu o status % %', v_ok, row_to_json(v_row);
  end if;

  -- 2) reprodução 2 do Codex: begin A → begin B recusa (PT409); abort de B (token errado e nulo) não limpa a marca de A;
  -- finish com token errado PT409; email_domain_delete sem token false; agendamento recusado durante a remoção
  v_ta := manywolf.email_domain_delete_begin(v_w1, v_d1);
  begin v_tb := manywolf.email_domain_delete_begin(v_w1, v_d1); v_e := v_e || '{"begin_b": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('begin_b', sqlstate || ' ' || sqlerrm); end;
  v_r := jsonb_build_object('abort_errado', manywolf.email_domain_delete_abort(v_w1, v_d1, gen_random_uuid()),
    'abort_nulo', manywolf.email_domain_delete_abort(v_w1, v_d1, null),
    'abort_outro_ws', manywolf.email_domain_delete_abort(v_w2, v_d1, v_ta),
    'partial_errado', manywolf.email_domain_delete_partial(v_w1, v_d1, gen_random_uuid()),
    'delete_sem_token', manywolf.email_domain_delete(v_d1, 'removed'));
  begin perform manywolf.email_domain_delete_finish(v_w1, v_d1, gen_random_uuid(), 'removed');
    v_e := v_e || '{"finish_errado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('finish_errado', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_delete_finish(v_w1, v_d1, null, 'removed');
    v_e := v_e || '{"finish_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('finish_nulo', sqlstate || ' ' || sqlerrm); end;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_c1, 1, v_local, 'America/Sao_Paulo');
    v_e := v_e || '{"agenda_removendo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agenda_removendo', sqlstate || ' ' || sqlerrm); end;
  reset role;
  select d.status, d.removing_from, d.removal_token, d.removing_at into v_row from manywolf.email_domains d
  where d.id = v_d1;
  if v_e is distinct from jsonb_build_object('begin_b', v_busy, 'finish_errado', v_busy, 'finish_nulo', v_busy,
       'agenda_removendo', v_dom)
     or v_r is distinct from '{"abort_errado": false, "abort_nulo": false, "abort_outro_ws": false,
       "partial_errado": false, "delete_sem_token": false}'::jsonb
     or v_tb is not null or v_row.status <> 'removing' or v_row.removing_from <> 'verified'
     or v_row.removal_token <> v_ta or v_row.removing_at is null then
    raise exception 'FALHOU 2: 2 tentativas % % %', v_e, v_r, row_to_json(v_row);
  end if;

  -- 3) reprodução 1 do Codex: 1º DELETE 200, 2º 503 → partial; a linha fica em 'removing' sem marca e sem status para
  -- voltar; o abort depois não devolve; set_status, mark_verify e apply_check não trazem de volta; agendamento recusado
  v_ok := manywolf.email_domain_delete_partial(v_w1, v_d1, v_ta);
  v_r := jsonb_build_object('abort_depois', manywolf.email_domain_delete_abort(v_w1, v_d1, v_ta),
    'set_status', manywolf.email_domain_set_status(v_d1, 'verified', null, null),
    'mark_verify', manywolf.email_domain_mark_verify(v_d1));
  select d.verify_requested_at::text into v_txt from manywolf.email_domains d where d.id = v_d1;
  v_r := v_r || jsonb_build_object('apply_check',
    manywolf.email_domain_apply_check(v_d1, v_txt::timestamptz, 'verified', '[]'::jsonb));
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_c1, 1, v_local, 'America/Sao_Paulo');
    v_e := v_e || '{"agenda_parcial": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agenda_parcial', sqlstate || ' ' || sqlerrm); end;
  reset role;
  select d.status, d.removing_from, d.removal_token, d.removing_at into v_row from manywolf.email_domains d
  where d.id = v_d1;
  if v_ok is distinct from true
     or v_r is distinct from '{"abort_depois": false, "set_status": true, "mark_verify": true, "apply_check": "gone"}'::jsonb
     or v_e is distinct from jsonb_build_object('agenda_parcial', v_dom)
     or v_row.status <> 'removing' or v_row.removing_from is not null or v_row.removal_token is not null
     or v_row.removing_at is not null then
    raise exception 'FALHOU 3: remoção parcial % % % %', v_ok, v_r, v_e, row_to_json(v_row);
  end if;

  -- 4) a próxima remoção assume a linha parcial: token novo, sem status para voltar (o abort tira só a marca); depois
  -- outra conclui com o finish
  v_tc := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_ok := manywolf.email_domain_delete_abort(v_w1, v_d1, v_tc);
  select d.status, d.removing_from, d.removal_token into v_row from manywolf.email_domains d where d.id = v_d1;
  if v_tc is null or v_tc = v_ta or v_ok is distinct from true or v_row.status <> 'removing'
     or v_row.removing_from is not null or v_row.removal_token is not null then
    raise exception 'FALHOU 4: retomada da parcial % %', v_ok, row_to_json(v_row);
  end if;
  v_td := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_ok := manywolf.email_domain_delete_finish(v_w1, v_d1, v_td, 'removed');
  if v_ok is distinct from true or exists (select 1 from manywolf.email_domains d where d.id = v_d1) then
    raise exception 'FALHOU 4: finish da parcial %', v_ok;
  end if;

  -- 5) marca vencida (10 min) assumida com token novo e sem devolver o status (a de antes pode ter apagado); o token
  -- velho não conclui; marca apagada pelo schedule (removing_at nulo, token ficou) também é assumida
  v_ta := manywolf.email_domain_delete_begin(v_w2, v_d2);
  update manywolf.email_domains set removing_at = now() - interval '11 minutes' where id = v_d2;
  v_tb := manywolf.email_domain_delete_begin(v_w2, v_d2);
  v_e := '{}'::jsonb;
  begin perform manywolf.email_domain_delete_finish(v_w2, v_d2, v_ta, 'removed');
    v_e := v_e || '{"finish_velho": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('finish_velho', sqlstate || ' ' || sqlerrm); end;
  update manywolf.email_domains set removing_at = null where id = v_d2;
  v_tc := manywolf.email_domain_delete_begin(v_w2, v_d2);
  v_ok := manywolf.email_domain_delete_abort(v_w2, v_d2, v_tc);
  select d.status, d.removing_from, d.removal_token into v_row from manywolf.email_domains d where d.id = v_d2;
  if v_tb is null or v_tb = v_ta or v_tc is null or v_tc = v_tb
     or v_e is distinct from jsonb_build_object('finish_velho', v_busy)
     or v_ok is distinct from true or v_row.status <> 'removing' or v_row.removing_from is not null
     or v_row.removal_token is not null then
    raise exception 'FALHOU 5: marca vencida % % %', v_e, v_ok, row_to_json(v_row);
  end if;

  -- 6) 'creating': begin não muda o status; finish released conclui. Create simultâneo vinculou (attach): released
  -- devolve false e a tentativa termina
  v_ta := manywolf.email_domain_delete_begin(v_w3, v_d3);
  select d.status, d.removing_from into v_row from manywolf.email_domains d where d.id = v_d3;
  v_ok := manywolf.email_domain_delete_finish(v_w3, v_d3, v_ta, 'released');
  if v_ta is null or v_row.status <> 'creating' or v_row.removing_from is not null or v_ok is distinct from true
     or exists (select 1 from manywolf.email_domains d where d.id = v_d3) then
    raise exception 'FALHOU 6: released % %', v_ok, row_to_json(v_row);
  end if;
  insert into manywolf.email_domains (workspace_id, name) values (v_w3, 'c-' || v_tag || '.com.br') returning id into v_d3;
  v_ta := manywolf.email_domain_delete_begin(v_w3, v_d3);
  v_ok := manywolf.email_domain_attach(v_d3, v_tag || '-rs3', 'not_started', '[]'::jsonb);
  v_r := jsonb_build_object('attach', v_ok,
    'finish', manywolf.email_domain_delete_finish(v_w3, v_d3, v_ta, 'released'));
  select d.status, d.removal_token, d.removing_at into v_row from manywolf.email_domains d where d.id = v_d3;
  -- B5.4g3: attach recusado na reserva em remoção; o finish released leva a reserva
  if v_r is distinct from '{"attach": false, "finish": true}'::jsonb
     or exists (select 1 from manywolf.email_domains d where d.id = v_d3) then
    raise exception 'FALHOU 6: create simultâneo % %', v_r, row_to_json(v_row);
  end if;
  -- reserva nova para os checks da seção 7 (a de cima saiu no finish)
  insert into manywolf.email_domains (workspace_id, name) values (v_w3, 'c-' || v_tag || '.com.br') returning id into v_d3;

  -- 7) checks: 'removing' sem id do Resend e removing_from fora de 'removing' recusados
  v_e := '{}'::jsonb;
  begin insert into manywolf.email_domains (workspace_id, name, status) values (v_w3, 'd-' || v_tag || '.com.br', 'removing');
    v_e := v_e || '{"removing_sem_id": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('removing_sem_id', sqlstate); end;
  begin update manywolf.email_domains set removing_from = 'verified' where id = v_d3;
    v_e := v_e || '{"removing_from_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('removing_from_fora', sqlstate); end;
  if v_e is distinct from '{"removing_sem_id": "23514", "removing_from_fora": "23514"}'::jsonb then
    raise exception 'FALHOU 7: checks %', v_e;
  end if;

  -- 8) privilégios, colunas fora do front e uma versão de cada função. Grants pela matriz função × papel (só
  -- service_role executa), sem comparar texto ordenado (a ordem muda com a collation do banco)
  select count(*) filter (where has_function_privilege(r, f, 'execute') is distinct from (r = 'service_role')),
         string_agg(r || ':' || f, ', ' order by r collate "C", f collate "C")
           filter (where has_function_privilege(r, f, 'execute') is distinct from (r = 'service_role'))
    into v_n, v_txt
  from unnest(array['anon', 'authenticated', 'service_role']) r,
       unnest(array['manywolf.email_domain_delete_begin(uuid, uuid)',
                    'manywolf.email_domain_delete_abort(uuid, uuid, uuid)',
                    'manywolf.email_domain_delete_partial(uuid, uuid, uuid)',
                    'manywolf.email_domain_delete_finish(uuid, uuid, uuid, text)',
                    'manywolf.email_domain_delete(uuid, text)']) f;
  if v_n <> 0 then
    raise exception 'FALHOU 8: grants de função fora do esperado (só service_role executa): %', v_txt;
  end if;
  if has_column_privilege('authenticated', 'manywolf.email_domains', 'removal_token', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'removing_from', 'select')
     or not has_column_privilege('authenticated', 'manywolf.email_domains', 'status', 'select')
     or has_function_privilege('authenticated', 'manywolf.email_domains_removing_guard()', 'execute') then
    raise exception 'FALHOU 8: colunas ou trigger';
  end if;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('email_domain_delete_begin', 'email_domain_delete_abort',
    'email_domain_delete_partial', 'email_domain_delete_finish', 'email_domain_delete', 'email_domains_removing_guard');
  if v_n <> 6 then raise exception 'FALHOU 8: versões das funções (%)', v_n; end if;

  raise exception 'OK: B5.4g2: begin devolve o token e põe a linha em removing; abort de tentativa íntegra devolve o status; 2ª tentativa com a 1ª viva recusada com PT409 e o texto, abort e partial com token errado, nulo ou de outro workspace sem efeito, finish com token errado ou nulo PT409, email_domain_delete sem token false, agendamento recusado durante a remoção (reprodução 2 do Codex); partial deixa a linha em removing sem marca e sem status para voltar, abort depois sem efeito, set_status, mark_verify e apply_check não trazem de volta, agendamento recusado (reprodução 1 do Codex); a próxima remoção assume e conclui; marca vencida e marca apagada assumidas com token novo, token velho não conclui; creating released e create simultâneo; checks; privilégios, colunas fora do front e uma versão de cada função passaram (rollback proposital)';
end
$$;
