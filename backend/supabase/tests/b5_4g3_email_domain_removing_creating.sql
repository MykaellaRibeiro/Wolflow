-- Reserva em remoção e apply_check em removing (B5.4g3, 20261207120000). Antes dela: PENDENTE. Depois: reprodução 1
-- do Codex: cadastro atrasado numa reserva cuja remoção começou (attach recusado durante a tentativa e depois do
-- partial, com DELETE 200 seguido de 503 ou timeout), a reserva continua em creating com o token, sem id do Resend, e o
-- agendamento recusado; a próxima remoção assume e leva a reserva; abort (nada apagado) limpa o token e o attach volta a
-- valer; attach normal sem remoção vincula; reprodução 2: check iniciado antes da remoção devolve verified depois do
-- begin e depois do partial: apply_check devolve gone, a linha fica em removing e nenhum aviso de verificado; apply_check
-- normal aplica e avisa uma vez; uma versão de cada, SECURITY DEFINER e só service_role. As internas rodam como postgres
-- (dono); o agendamento, como authenticated (editor). Cada chamada guarda o resultado numa variável; a leitura vem no
-- comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid; v_w4 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid; v_d4 uuid;
  v_t1 uuid; v_c1 uuid;
  v_ta uuid; v_tb uuid;
  v_r jsonb;
  v_e jsonb := '{}'::jsonb;
  v_ok boolean;
  v_seen timestamptz;
  v_n int;
  v_rev int;
  v_local timestamp := (now() + interval '1 hour') at time zone 'America/Sao_Paulo';
  v_dom text := '22023 O domínio de envio precisa estar verificado.';
  v_row record;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_domain_delete_partial'
               and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3c44f77b316c3f7e6ac14e6aa96abe78')
     or not exists (select 1 from pg_catalog.pg_attribute a
                    where a.attrelid = 'manywolf.email_domains'::regclass and a.attname = 'removal_token'
                      and not a.attisdropped) then
    raise exception 'PENDENTE: reserva em remoção e apply_check em removing ainda não aplicados (antes da 20261207120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- 0) montagem, como postgres: w1 (o usuário é editor) com reserva em creating, modelo, endereço e campanha em
  -- rascunho; w2 com reserva para o abort; w3 com domínio verificado; w4 com domínio pending
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Sao_Paulo') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.email_domains (workspace_id, name) values (v_w1, 'a-' || v_tag || '.com.br') returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name) values (v_w2, 'b-' || v_tag || '.com.br') returning id into v_d2;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w3, 'c-' || v_tag || '.com.br', v_tag || '-rs3', 'verified', now()) returning id into v_d3;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w4, 'd-' || v_tag || '.com.br', v_tag || '-rs4', 'pending') returning id into v_d4;
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Oferta', 'html', '<p>x</p>', '<p>x</p>', 'x', v_user, v_user) returning id into v_t1;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address)
  values (v_w1, 'Loja', 'Rua A, 1, Recife');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.email_campaign_save(v_w1, null, null, 'Promo', v_t1, 'Assunto', null, 'ofertas', null, null, null);
  reset role;
  v_c1 := (v_r->>'id')::uuid;
  v_rev := (v_r->>'revision')::int;

  -- 1) reprodução 1 do Codex: o cadastro passou do claim; a remoção começa na reserva; attach atrasado recusado durante
  -- a tentativa; DELETE 200 e depois 503 ou timeout → partial; attach atrasado recusado de novo; agendamento recusado
  v_ta := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_r := jsonb_build_object('attach_durante',
    manywolf.email_domain_attach(v_d1, v_tag || '-rs1', 'verified', '[]'::jsonb));
  v_ok := manywolf.email_domain_delete_partial(v_w1, v_d1, v_ta);
  v_r := v_r || jsonb_build_object('attach_depois',
    manywolf.email_domain_attach(v_d1, v_tag || '-rs1', 'verified', '[]'::jsonb));
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_c1, v_rev, v_local, 'America/Sao_Paulo');
    v_e := v_e || '{"agenda": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agenda', sqlstate || ' ' || sqlerrm); end;
  reset role;
  select d.status, d.resend_domain_id, d.verified_at, d.removal_token, d.removing_at into v_row
  from manywolf.email_domains d where d.id = v_d1;
  if v_ok is distinct from true or v_r is distinct from '{"attach_durante": false, "attach_depois": false}'::jsonb
     or v_e is distinct from jsonb_build_object('agenda', v_dom)
     or v_row.status <> 'creating' or v_row.resend_domain_id is not null or v_row.verified_at is not null
     or v_row.removal_token is distinct from v_ta or v_row.removing_at is not null then
    raise exception 'FALHOU 1: cadastro atrasado na reserva em remoção % % % %', v_ok, v_r, v_e, row_to_json(v_row);
  end if;

  -- 2) a próxima remoção assume a reserva (token novo) e a leva (released)
  v_tb := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_ok := manywolf.email_domain_delete_finish(v_w1, v_d1, v_tb, 'released');
  if v_tb is null or v_tb = v_ta or v_ok is distinct from true
     or exists (select 1 from manywolf.email_domains d where d.id = v_d1) then
    raise exception 'FALHOU 2: retomada da reserva % %', v_tb, v_ok;
  end if;

  -- 3) abort (nada apagado) limpa o token e o attach volta a valer; attach normal sem remoção vincula
  v_ta := manywolf.email_domain_delete_begin(v_w2, v_d2);
  v_ok := manywolf.email_domain_delete_abort(v_w2, v_d2, v_ta);
  v_r := jsonb_build_object('abort', v_ok,
    'attach', manywolf.email_domain_attach(v_d2, v_tag || '-rs2', 'not_started', '[]'::jsonb));
  select d.status, d.resend_domain_id, d.removal_token into v_row from manywolf.email_domains d where d.id = v_d2;
  if v_r is distinct from '{"abort": true, "attach": true}'::jsonb or v_row.status <> 'not_started'
     or v_row.resend_domain_id <> v_tag || '-rs2' or v_row.removal_token is not null then
    raise exception 'FALHOU 3: abort e attach normal % %', v_r, row_to_json(v_row);
  end if;

  -- 4) reprodução 2 do Codex: check lido antes da remoção (p_seen) devolve verified depois do begin e depois do
  -- partial: gone, a linha fica em removing, nenhum aviso de verificado
  update manywolf.email_domains set status = 'pending' where id = v_d3;
  select d.verify_requested_at into v_seen from manywolf.email_domains d where d.id = v_d3;
  v_ta := manywolf.email_domain_delete_begin(v_w3, v_d3);
  v_r := jsonb_build_object('durante', manywolf.email_domain_apply_check(v_d3, v_seen, 'verified', '[]'::jsonb));
  v_ok := manywolf.email_domain_delete_partial(v_w3, v_d3, v_ta);
  v_r := v_r || jsonb_build_object('depois', manywolf.email_domain_apply_check(v_d3, v_seen, 'verified', '[]'::jsonb));
  select d.status, d.records into v_row from manywolf.email_domains d where d.id = v_d3;
  select count(*) into v_n from manywolf.notifications n where n.workspace_id = v_w3
    and n.kind in ('email_domain_verified', 'email_domain_unverified', 'email_domain_failed');
  if v_r is distinct from '{"durante": "gone", "depois": "gone"}'::jsonb or v_ok is distinct from true
     or v_row.status <> 'removing' or v_n <> 0 then
    raise exception 'FALHOU 4: apply_check em removing % % avisos %', v_r, row_to_json(v_row), v_n;
  end if;

  -- 5) apply_check normal: aplica e avisa uma vez (a 2ª igual não avisa de novo)
  select d.verify_requested_at into v_seen from manywolf.email_domains d where d.id = v_d4;
  v_r := jsonb_build_object('primeira', manywolf.email_domain_apply_check(v_d4, v_seen, 'verified', '[]'::jsonb));
  v_r := v_r || jsonb_build_object('segunda', manywolf.email_domain_apply_check(v_d4, v_seen, 'verified', '[]'::jsonb));
  select d.status, d.verified_at into v_row from manywolf.email_domains d where d.id = v_d4;
  select count(*) into v_n from manywolf.notifications n where n.workspace_id = v_w4 and n.kind = 'email_domain_verified';
  if v_r is distinct from '{"primeira": "applied", "segunda": "applied"}'::jsonb or v_row.status <> 'verified'
     or v_row.verified_at is null or v_n <> 1 then
    raise exception 'FALHOU 5: apply_check normal % % avisos %', v_r, row_to_json(v_row), v_n;
  end if;

  -- 6) uma versão de cada, SECURITY DEFINER e só service_role executa
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosecdef
    and p.proname in ('email_domain_attach', 'email_domain_apply_check', 'email_domain_delete_partial');
  if v_n <> 3
     or has_function_privilege('authenticated', 'manywolf.email_domain_attach(uuid, text, text, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb, bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_domain_delete_partial(uuid, uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_domain_attach(uuid, text, text, jsonb)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb, bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_domain_delete_partial(uuid, uuid, uuid)', 'execute') then
    raise exception 'FALHOU 6: versões ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B5.4g3: cadastro atrasado na reserva em remoção recusado durante a tentativa e depois do partial (reserva em creating com o token, sem id do Resend, agendamento recusado; reprodução 1 do Codex); a próxima remoção assume e leva a reserva; abort limpa o token e o attach volta a valer; attach normal vincula; apply_check em removing devolve gone sem gravar nem avisar, durante e depois do partial (reprodução 2 do Codex); apply_check normal aplica e avisa uma vez; uma versão de cada, SECURITY DEFINER e só service_role passaram (rollback proposital)';
end
$$;
