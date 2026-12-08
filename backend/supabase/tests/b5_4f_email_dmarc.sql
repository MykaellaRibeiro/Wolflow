-- DMARC do domínio de envio (B5.4f, 20261120120000). Antes dela: PENDENTE. Depois: email_domain_set_dmarc (só
-- service_role) recusa entrada inválida com 22023; outro workspace ou id inexistente dá gone; o 1º unknown marca
-- unknown sem hora; ok grava status e hora; unknown depois de ok não troca nada (kept); missing grava e avisa uma vez com
-- o texto exato; missing de novo não avisa (mesmo com o aviso anterior lido); ok e depois missing avisa de novo (nova
-- transição); o domínio de outro workspace não muda; authenticated lê as 2 colunas e continua sem resend_domain_id;
-- uma versão, SECURITY DEFINER e search_path vazio. Cada chamada guarda o resultado numa variável; a leitura vem no
-- comando seguinte. As chamadas rodam como postgres (dono).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid; v_d1 uuid; v_d2 uuid;
  v_r text; v_r2 text; v_r3 text;
  v_e jsonb := '{}'::jsonb;
  v_at timestamptz;
  v_n int;
  v_body text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_domain_set_dmarc') then
    raise exception 'PENDENTE: DMARC do domínio de envio ainda não aplicado (antes da 20261120120000)';
  end if;

  -- 0) montagem: 2 workspaces com um domínio cada
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', now()) returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'pending') returning id into v_d2;
  v_body := 'O domínio de envio a-' || v_tag || '.com.br não tem DMARC. Sem ele, Gmail e Yahoo podem recusar ou mandar '
    || 'para spam os e-mails das campanhas. Peça a quem cuida do DNS para criar o registro _dmarc.';

  -- 1) entradas inválidas: 22023; outro workspace e inexistente: gone; nada muda
  begin perform manywolf.email_domain_set_dmarc(null, v_w1, 'ok'); v_e := v_e || '{"id_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('id_nulo', sqlstate); end;
  begin perform manywolf.email_domain_set_dmarc(v_d1, null, 'ok'); v_e := v_e || '{"ws_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ws_nulo', sqlstate); end;
  begin perform manywolf.email_domain_set_dmarc(v_d1, v_w1, null); v_e := v_e || '{"status_nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('status_nulo', sqlstate); end;
  begin perform manywolf.email_domain_set_dmarc(v_d1, v_w1, 'quarantine'); v_e := v_e || '{"status_outro": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('status_outro', sqlstate); end;
  v_r := manywolf.email_domain_set_dmarc(v_d1, v_w2, 'ok');
  v_r2 := manywolf.email_domain_set_dmarc(gen_random_uuid(), v_w1, 'missing');
  if v_e is distinct from '{"id_nulo": "22023", "ws_nulo": "22023", "status_nulo": "22023", "status_outro": "22023"}'::jsonb
     or v_r <> 'gone' or v_r2 <> 'gone'
     or exists (select 1 from manywolf.email_domains d where d.id in (v_d1, v_d2)
                and (d.dmarc_status is not null or d.dmarc_checked_at is not null)) then
    raise exception 'FALHOU 1: entradas % % %', v_e, v_r, v_r2;
  end if;

  -- 2) 1º unknown marca unknown sem hora; ok grava status e hora, sem aviso; unknown depois de ok não troca nada
  v_r := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'unknown');
  select d.dmarc_status into v_body from manywolf.email_domains d where d.id = v_d1 and d.dmarc_checked_at is null;
  v_r2 := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'ok');
  select d.dmarc_checked_at into v_at from manywolf.email_domains d where d.id = v_d1 and d.dmarc_status = 'ok';
  update manywolf.email_domains set dmarc_checked_at = now() - interval '1 day' where id = v_d1;
  v_r3 := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'unknown');
  if v_r <> 'applied' or v_body is distinct from 'unknown' or v_r2 <> 'applied' or v_at is distinct from now()
     or v_r3 <> 'kept'
     or not exists (select 1 from manywolf.email_domains d where d.id = v_d1 and d.dmarc_status = 'ok'
                    and d.dmarc_checked_at = now() - interval '1 day')
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1) then
    raise exception 'FALHOU 2: unknown e ok % % % %', v_r, v_body, v_r2, v_r3;
  end if;
  v_body := 'O domínio de envio a-' || v_tag || '.com.br não tem DMARC. Sem ele, Gmail e Yahoo podem recusar ou mandar '
    || 'para spam os e-mails das campanhas. Peça a quem cuida do DNS para criar o registro _dmarc.';

  -- 3) missing grava e avisa uma vez, com o texto exato; missing de novo não avisa, mesmo com o aviso anterior lido
  v_r := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'missing');
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w1 and n.kind = 'email_domain_dmarc_missing' and n.user_id is null and n.body = v_body;
  update manywolf.notifications set read_at = now() where workspace_id = v_w1;
  v_r2 := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'missing');
  if v_r <> 'applied' or v_n <> 1 or v_r2 <> 'applied'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1) <> 1
     or not exists (select 1 from manywolf.email_domains d where d.id = v_d1 and d.dmarc_status = 'missing'
                    and d.dmarc_checked_at = now()) then
    raise exception 'FALHOU 3: aviso na transição (% avisos) % %', v_n, v_r, v_r2;
  end if;

  -- 4) ok e depois missing: nova transição, novo aviso; o domínio do outro workspace não mudou
  v_r := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'ok');
  v_r2 := manywolf.email_domain_set_dmarc(v_d1, v_w1, 'missing');
  if v_r <> 'applied' or v_r2 <> 'applied'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1
         and n.kind = 'email_domain_dmarc_missing') <> 2
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w2)
     or exists (select 1 from manywolf.email_domains d where d.id = v_d2
                and (d.dmarc_status is not null or d.dmarc_checked_at is not null)) then
    raise exception 'FALHOU 4: nova transição % %', v_r, v_r2;
  end if;

  -- 5) privilégios: só service_role executa; authenticated lê as 2 colunas e continua sem resend_domain_id; uma
  -- versão, SECURITY DEFINER e search_path vazio
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'email_domain_set_dmarc' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'email_domain_set_dmarc') <> 1
     or not has_function_privilege('service_role', 'manywolf.email_domain_set_dmarc(uuid, uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_domain_set_dmarc(uuid, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_domain_set_dmarc(uuid, uuid, text)', 'execute')
     or not has_column_privilege('authenticated', 'manywolf.email_domains', 'dmarc_status', 'select')
     or not has_column_privilege('authenticated', 'manywolf.email_domains', 'dmarc_checked_at', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'resend_domain_id', 'select')
     or has_any_column_privilege('anon', 'manywolf.email_domains', 'select')
     or has_any_column_privilege('authenticated', 'manywolf.email_domains', 'update') then
    raise exception 'FALHOU 5: privilégios, versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: B5.4f: entradas inválidas 22023; outro workspace e inexistente gone; 1º unknown sem hora; ok com hora e sem aviso; unknown depois de ok não troca nada; missing avisa uma vez com o texto exato; missing de novo não avisa; ok e missing avisa de novo; outro workspace intacto; authenticated lê as 2 colunas sem resend_domain_id; só service_role executa; uma versão, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
