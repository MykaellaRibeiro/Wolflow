-- Marca durável de remoção possivelmente efetivada (B5.4g4, 20261208120000). Antes dela: PENDENTE. Depois: reprodução do
-- Codex na B5.4g3 (begin → partial → novo begin → abort → attach): attach recusado, reserva em creating sem id do
-- Resend, marca gravada, agendamento recusado; tentativa que caiu sem o partial (marca vencida) assumida e abortada:
-- attach recusado; o abort da 1ª tentativa íntegra continua funcional (reserva: o attach volta a valer; verificado:
-- o status volta), sem marca; o finish leva a linha e com ela a marca; linha verificada parcial continua em removing
-- com a marca; a marca fica fora do grant de colunas do front; uma versão de cada função trocada. As internas rodam como
-- postgres (dono); o agendamento, como authenticated (editor). Cada chamada guarda o resultado numa variável; a leitura
-- vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w3 uuid; v_w4 uuid; v_w5 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid; v_d4 uuid; v_d5 uuid;
  v_t1 uuid; v_c1 uuid; v_rev int;
  v_ta uuid; v_tb uuid;
  v_r jsonb;
  v_e jsonb := '{}'::jsonb;
  v_ok boolean;
  v_n int;
  v_local timestamp := (now() + interval '1 hour') at time zone 'America/Sao_Paulo';
  v_dom text := '22023 O domínio de envio precisa estar verificado.';
  v_row record;
begin
  if not exists (select 1 from pg_catalog.pg_attribute a
                 where a.attrelid = 'manywolf.email_domains'::regclass and a.attname = 'removal_partial_at'
                   and not a.attisdropped) then
    raise exception 'PENDENTE: marca durável da remoção parcial ainda não aplicada (antes da 20261208120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- 0) montagem, como postgres: w1 (o usuário é editor) com reserva, modelo, endereço e campanha em rascunho; w2 e w3
  -- com reservas; w4 e w5 com domínios verificados
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Sao_Paulo') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.workspaces (name) values (v_tag || '_w5') returning id into v_w5;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.email_domains (workspace_id, name) values (v_w1, 'a-' || v_tag || '.com.br') returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name) values (v_w2, 'b-' || v_tag || '.com.br') returning id into v_d2;
  insert into manywolf.email_domains (workspace_id, name) values (v_w3, 'c-' || v_tag || '.com.br') returning id into v_d3;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w4, 'd-' || v_tag || '.com.br', v_tag || '-rs4', 'verified', now()) returning id into v_d4;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w5, 'e-' || v_tag || '.com.br', v_tag || '-rs5', 'verified', now()) returning id into v_d5;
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

  -- 1) reprodução do Codex: begin A → partial → begin B → abort B → attach: recusado; marca gravada; agendamento recusado
  v_ta := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_ok := manywolf.email_domain_delete_partial(v_w1, v_d1, v_ta);
  v_tb := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_r := jsonb_build_object('partial', v_ok, 'abort_b', manywolf.email_domain_delete_abort(v_w1, v_d1, v_tb));
  v_r := v_r || jsonb_build_object('attach', manywolf.email_domain_attach(v_d1, v_tag || '-rs1', 'verified', '[]'::jsonb));
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_schedule(v_c1, v_rev, v_local, 'America/Sao_Paulo');
    v_e := v_e || '{"agenda": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agenda', sqlstate || ' ' || sqlerrm); end;
  reset role;
  select d.status, d.resend_domain_id, d.verified_at, d.removal_token, d.removal_partial_at into v_row
  from manywolf.email_domains d where d.id = v_d1;
  if v_r is distinct from '{"partial": true, "abort_b": true, "attach": false}'::jsonb
     or v_e is distinct from jsonb_build_object('agenda', v_dom)
     or v_row.status <> 'creating' or v_row.resend_domain_id is not null or v_row.verified_at is not null
     or v_row.removal_token is not null or v_row.removal_partial_at is null then
    raise exception 'FALHOU 1: abort posterior reabriu o attach % % %', v_r, v_e, row_to_json(v_row);
  end if;

  -- 2) tentativa que caiu sem o partial (marca vencida, pode ter apagado): assumida e abortada; attach recusado
  v_ta := manywolf.email_domain_delete_begin(v_w2, v_d2);
  update manywolf.email_domains set removing_at = now() - interval '11 minutes' where id = v_d2;
  v_tb := manywolf.email_domain_delete_begin(v_w2, v_d2);
  v_r := jsonb_build_object('abort_b', manywolf.email_domain_delete_abort(v_w2, v_d2, v_tb));
  v_r := v_r || jsonb_build_object('attach', manywolf.email_domain_attach(v_d2, v_tag || '-rs2', 'verified', '[]'::jsonb));
  select d.status, d.removal_token, d.removal_partial_at into v_row from manywolf.email_domains d where d.id = v_d2;
  if v_r is distinct from '{"abort_b": true, "attach": false}'::jsonb or v_row.status <> 'creating'
     or v_row.removal_partial_at is null then
    raise exception 'FALHOU 2: tentativa assumida % %', v_r, row_to_json(v_row);
  end if;

  -- 3) abort da 1ª tentativa íntegra continua funcional: reserva (attach volta a valer) e verificado (status volta);
  -- sem marca
  v_ta := manywolf.email_domain_delete_begin(v_w3, v_d3);
  v_r := jsonb_build_object('abort', manywolf.email_domain_delete_abort(v_w3, v_d3, v_ta));
  v_r := v_r || jsonb_build_object('attach', manywolf.email_domain_attach(v_d3, v_tag || '-rs3', 'not_started', '[]'::jsonb));
  v_ta := manywolf.email_domain_delete_begin(v_w4, v_d4);
  v_r := v_r || jsonb_build_object('abort_verificado', manywolf.email_domain_delete_abort(v_w4, v_d4, v_ta));
  select count(*) into v_n from manywolf.email_domains d
  where (d.id = v_d3 and d.status = 'not_started' and d.removal_partial_at is null)
     or (d.id = v_d4 and d.status = 'verified' and d.removal_partial_at is null and d.removal_token is null);
  if v_r is distinct from '{"abort": true, "attach": true, "abort_verificado": true}'::jsonb or v_n <> 2 then
    raise exception 'FALHOU 3: abort da tentativa íntegra % (%)', v_r, v_n;
  end if;

  -- 4) o finish leva a linha e com ela a marca; linha verificada parcial: removing com a marca, abort posterior não volta
  v_ta := manywolf.email_domain_delete_begin(v_w1, v_d1);
  v_ok := manywolf.email_domain_delete_finish(v_w1, v_d1, v_ta, 'released');
  if v_ok is distinct from true or exists (select 1 from manywolf.email_domains d where d.id = v_d1) then
    raise exception 'FALHOU 4: finish da reserva marcada %', v_ok;
  end if;
  v_ta := manywolf.email_domain_delete_begin(v_w5, v_d5);
  v_ok := manywolf.email_domain_delete_partial(v_w5, v_d5, v_ta);
  v_tb := manywolf.email_domain_delete_begin(v_w5, v_d5);
  v_r := jsonb_build_object('partial', v_ok, 'abort_b', manywolf.email_domain_delete_abort(v_w5, v_d5, v_tb));
  select d.status, d.removal_partial_at into v_row from manywolf.email_domains d where d.id = v_d5;
  if v_r is distinct from '{"partial": true, "abort_b": true}'::jsonb or v_row.status <> 'removing'
     or v_row.removal_partial_at is null then
    raise exception 'FALHOU 4: verificado parcial % %', v_r, row_to_json(v_row);
  end if;

  -- 5) marca fora do grant do front; uma versão de cada função trocada, SECURITY DEFINER, só service_role
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.prosecdef
    and p.proname in ('email_domain_delete_begin', 'email_domain_attach', 'email_domain_delete_partial');
  if v_n <> 3
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'removal_partial_at', 'select')
     or has_function_privilege('authenticated', 'manywolf.email_domain_attach(uuid, text, text, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_domain_delete_begin(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_domain_delete_partial(uuid, uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_domain_attach(uuid, text, text, jsonb)', 'execute') then
    raise exception 'FALHOU 5: versões, colunas ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B5.4g4: begin, partial, novo begin e abort não reabrem o attach (reprodução do Codex; reserva em creating sem id do Resend, marca gravada, agendamento recusado); tentativa que caiu sem o partial assumida e abortada não reabre o attach; abort da 1ª tentativa íntegra continua funcional (reserva e verificado), sem marca; finish leva a reserva marcada; verificado parcial continua em removing com a marca; marca fora do grant do front; uma versão de cada, SECURITY DEFINER e só service_role passaram (rollback proposital)';
end
$$;
