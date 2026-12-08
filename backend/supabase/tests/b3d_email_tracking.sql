-- Rastreio de aberturas e cliques do domínio de envio (B3d, 20270102120000). Antes dela: PENDENTE. Depois:
-- email_domain_set_tracking (só service_role) recusa entrada inválida com 22023; outro workspace ou id inexistente dá
-- gone; grava o subdomínio, a abertura e o clique como o Resend devolveu (nulo também) e nunca mexe em status, registros
-- ou hora da conferência; o check da coluna recusa subdomínio fora do formato; authenticated lê as 3 colunas e
-- continua sem resend_domain_id; anon nada; uma versão, SECURITY DEFINER e search_path vazio; apply_check, attach e
-- set_dmarc com o mesmo md5 de antes. As chamadas rodam como postgres (dono).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid; v_d1 uuid; v_d2 uuid;
  v_r text; v_r2 text;
  v_e jsonb := '{}'::jsonb;
  v_before jsonb;
  v_n int;
  v_records jsonb := '[{"record": "Tracking", "name": "links.x.com.br", "type": "CNAME", "ttl": "Auto", "status": "pending", "value": "links1.resend-dns.com"}]';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_domain_set_tracking') then
    raise exception 'PENDENTE: rastreio do domínio de envio ainda não aplicado (antes da 20270102120000)';
  end if;

  -- 0) montagem: 2 workspaces com um domínio cada
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, records, verified_at, last_checked_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', v_records, now() - interval '2 days',
          now() - interval '1 day')
  returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'pending') returning id into v_d2;
  select to_jsonb(d) - 'tracking_subdomain' - 'open_tracking' - 'click_tracking' - 'updated_at' into v_before
  from manywolf.email_domains d where d.id = v_d1;

  -- 1) entradas inválidas: 22023; outro workspace e inexistente: gone; nada muda
  begin perform manywolf.email_domain_set_tracking(null, v_w1, 'links', true, true); v_e := v_e || '{"id_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('id_nulo', sqlstate); end;
  begin perform manywolf.email_domain_set_tracking(v_d1, null, 'links', true, true); v_e := v_e || '{"ws_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ws_nulo', sqlstate); end;
  begin perform manywolf.email_domain_set_tracking(v_d1, v_w1, 'Links', true, true); v_e := v_e || '{"maiuscula": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('maiuscula', sqlstate); end;
  begin perform manywolf.email_domain_set_tracking(v_d1, v_w1, 'a.links', true, true); v_e := v_e || '{"ponto": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ponto', sqlstate); end;
  begin perform manywolf.email_domain_set_tracking(v_d1, v_w1, '-links', true, true); v_e := v_e || '{"hifen": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('hifen', sqlstate); end;
  begin perform manywolf.email_domain_set_tracking(v_d1, v_w1, repeat('a', 64), true, true); v_e := v_e || '{"longo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('longo', sqlstate); end;
  v_r := manywolf.email_domain_set_tracking(v_d1, v_w2, 'links', true, true);
  v_r2 := manywolf.email_domain_set_tracking(gen_random_uuid(), v_w1, 'links', true, true);
  if v_e is distinct from '{"id_nulo": "22023", "ws_nulo": "22023", "maiuscula": "22023", "ponto": "22023", "hifen": "22023", "longo": "22023"}'::jsonb
     or v_r <> 'gone' or v_r2 <> 'gone'
     or exists (select 1 from manywolf.email_domains d where d.id in (v_d1, v_d2)
                and (d.tracking_subdomain is not null or d.open_tracking is not null or d.click_tracking is not null)) then
    raise exception 'FALHOU 1: entradas % % %', v_e, v_r, v_r2;
  end if;

  -- 2) grava o que o Resend devolveu, também nulo; status, registros e horas da conferência não mudam
  v_r := manywolf.email_domain_set_tracking(v_d1, v_w1, 'links', true, false);
  if v_r <> 'applied'
     or not exists (select 1 from manywolf.email_domains d where d.id = v_d1 and d.tracking_subdomain = 'links'
                    and d.open_tracking and not d.click_tracking)
     or (select to_jsonb(d) - 'tracking_subdomain' - 'open_tracking' - 'click_tracking' - 'updated_at'
         from manywolf.email_domains d where d.id = v_d1) is distinct from v_before then
    raise exception 'FALHOU 2: gravar o rastreio (%) mudou outra coluna ou não gravou', v_r;
  end if;
  v_r := manywolf.email_domain_set_tracking(v_d1, v_w1, null, null, null);
  if v_r <> 'applied'
     or not exists (select 1 from manywolf.email_domains d where d.id = v_d1 and d.tracking_subdomain is null
                    and d.open_tracking is null and d.click_tracking is null)
     or exists (select 1 from manywolf.email_domains d where d.id = v_d2
                and (d.tracking_subdomain is not null or d.open_tracking is not null or d.click_tracking is not null))
     or (select d.status from manywolf.email_domains d where d.id = v_d1) <> 'verified' then
    raise exception 'FALHOU 2b: nulo do Resend (%)', v_r;
  end if;

  -- 3) o check da coluna recusa subdomínio fora do formato, também por update direto
  begin
    update manywolf.email_domains set tracking_subdomain = 'Links.' where id = v_d1;
    v_r := 'ok';
  exception when others then v_r := sqlstate;
  end;
  if v_r <> '23514' then
    raise exception 'FALHOU 3: check do subdomínio (%)', v_r;
  end if;

  -- 4) privilégios: só service_role executa; authenticated lê as 3 colunas e continua sem resend_domain_id; anon nada;
  -- uma versão, SECURITY DEFINER e search_path vazio
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'email_domain_set_tracking' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_domain_set_tracking') <> 1
     or not has_function_privilege('service_role', 'manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean, bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean, bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean, bigint)', 'execute')
     or not has_column_privilege('authenticated', 'manywolf.email_domains', 'tracking_subdomain', 'select')
     or not has_column_privilege('authenticated', 'manywolf.email_domains', 'open_tracking', 'select')
     or not has_column_privilege('authenticated', 'manywolf.email_domains', 'click_tracking', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'resend_domain_id', 'select')
     or has_any_column_privilege('anon', 'manywolf.email_domains', 'select')
     or has_any_column_privilege('authenticated', 'manywolf.email_domains', 'update') then
    raise exception 'FALHOU 4: privilégios, versões ou atributos (%)', v_n;
  end if;

  -- 5) nenhuma função existente mudou: apply_check, attach e set_dmarc com o md5 (LF) de antes, uma versão cada
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and ((p.proname = 'email_domain_apply_check' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '8ba5ad762157e5f5d7e072522e2ed81f')
      or (p.proname = 'email_domain_attach' and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c0f32fee257561e80e49c31befcc5131')
      or (p.proname = 'email_domain_set_dmarc' and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'deebb36613a93a33c208d71756e04040'));
  if v_n <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('email_domain_apply_check', 'email_domain_attach', 'email_domain_set_dmarc')) <> 3 then
    raise exception 'FALHOU 5: funções existentes mudaram (% com o md5 de antes)', v_n;
  end if;

  raise exception 'OK: B3d: entradas inválidas 22023; outro workspace e inexistente gone; grava subdomínio, abertura e clique (nulo também) sem mexer em status, registros ou horas; check da coluna 23514; authenticated lê as 3 colunas sem resend_domain_id; anon nada; só service_role executa; uma versão, SECURITY DEFINER e search_path vazio; apply_check, attach e set_dmarc intactos (rollback proposital)';
end
$$;
