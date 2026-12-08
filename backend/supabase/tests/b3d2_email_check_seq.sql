-- B3d2 (20270110120000): 2 leituras do Resend com o mesmo p_seen (achado do Codex na B3d). Antes dela: PENDENTE.
-- Depois:
-- 1) email_domain_check_ticket: número crescente por domínio (check_seq), sem mexer em status nem horas; id
--    inexistente devolve nulo;
-- 2) cenário do Codex: a leitura antiga diz verified, a posterior failed; a posterior aplicada primeiro; a antiga
--    devolve stale sem gravar; estado final failed; nenhum aviso verified depois (1 unverified, o da posterior);
-- 3) rastreio: a set_tracking só grava com o número da última leitura aplicada; com o da antiga, stale sem gravar;
-- 4) p_seq nulo (Edges de antes do deploy): depois de uma leitura numerada aplicada, apply_check e set_tracking com
--    nulo devolvem stale e não gravam nada; antes de qualquer numerada, o nulo funciona como antes;
-- 5) a mesma leitura 2 vezes: a 2ª é stale; uma leitura mais nova aplica; o p_seen diferente continua stale;
-- 6) privilégios e versões: 1 versão de cada, SECURITY DEFINER, search_path vazio, só service_role; as 2 colunas
--    novas fora da leitura de authenticated.
-- Tudo como postgres (dono) numa transação desfeita no fim. Chamada e leitura em comandos separados.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid; v_d1 uuid; v_d2 uuid;
  v_seen timestamptz := now() - interval '10 minutes';
  v_ok jsonb := '[{"record": "DKIM", "name": "resend._domainkey", "type": "TXT", "ttl": "Auto", "status": "verified",
    "value": "p=abc"}]'::jsonb;
  v_bad jsonb := '[{"record": "DKIM", "name": "resend._domainkey", "type": "TXT", "ttl": "Auto", "status": "failed",
    "value": "p=abc"}]'::jsonb;
  t1 bigint; t2 bigint; t3 bigint; t4 bigint;
  v_r text; v_r2 text; v_r3 text;
  v_dom manywolf.email_domains;
  v_before manywolf.email_domains;
  v_fn text;
begin
  if to_regprocedure('manywolf.email_domain_check_ticket(uuid)') is null then
    raise exception 'PENDENTE: número da leitura do Resend ainda não aplicado (antes da 20270110120000)';
  end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  -- d1 verified (o caso do Codex); d2 pending, sem leitura numerada (o caso das Edges de antes do deploy)
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, records, verify_requested_at,
    verified_at, updated_at)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'verified', v_ok, v_seen, now() - interval '1 day',
    now() - interval '1 hour')
  returning id into v_d1;
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verify_requested_at)
  values (v_w2, 'b-' || v_tag || '.com.br', v_tag || '-rs2', 'pending', v_seen)
  returning id into v_d2;

  -- 1) número: crescente, sem mexer em status nem horas; inexistente nulo
  t1 := manywolf.email_domain_check_ticket(v_d1);
  t2 := manywolf.email_domain_check_ticket(v_d1);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if t1 is null or t2 is distinct from t1 + 1 or v_dom.check_seq is distinct from t2 or v_dom.status <> 'verified'
     or v_dom.updated_at is distinct from now() - interval '1 hour' or v_dom.applied_seq is not null
     or manywolf.email_domain_check_ticket(gen_random_uuid()) is not null then
    raise exception 'FALHOU 1: número da leitura (% %) %', t1, t2, row_to_json(v_dom);
  end if;

  -- 2) cenário do Codex: t1 (antiga) leu verified, t2 (posterior) leu failed; a posterior é aplicada primeiro
  v_r := manywolf.email_domain_apply_check(v_d1, v_seen, 'failed', v_bad, t2);
  v_r2 := manywolf.email_domain_apply_check(v_d1, v_seen, 'verified', v_ok, t1);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_r is distinct from 'applied' or v_r2 is distinct from 'stale' or v_dom.status <> 'failed'
     or v_dom.records is distinct from v_bad or v_dom.applied_seq is distinct from t2
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'email_domain_verified') <> 0
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'email_domain_unverified') <> 1 then
    raise exception 'FALHOU 2: leitura antiga por cima da nova (% %) %', v_r, v_r2, row_to_json(v_dom);
  end if;

  -- 3) rastreio: com o número da antiga, stale sem gravar; com o da aplicada, grava
  v_r := manywolf.email_domain_set_tracking(v_d1, v_w1, 'velho', true, true, t1);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_r is distinct from 'stale' or v_dom.tracking_subdomain is not null or v_dom.open_tracking is not null
     or v_dom.click_tracking is not null then
    raise exception 'FALHOU 3: rastreio da leitura antiga gravado (%) %', v_r, row_to_json(v_dom);
  end if;
  v_r := manywolf.email_domain_set_tracking(v_d1, v_w1, 'links', true, false, t2);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_r is distinct from 'applied' or v_dom.tracking_subdomain is distinct from 'links'
     or v_dom.open_tracking is distinct from true or v_dom.click_tracking is distinct from false
     or manywolf.email_domain_set_tracking(v_d1, v_w2, 'links', true, true, t2) is distinct from 'gone' then
    raise exception 'FALHOU 3: rastreio da leitura aplicada (%) %', v_r, row_to_json(v_dom);
  end if;

  -- 4) nulo depois de uma numerada: stale, nada muda (status, registros, horas, rastreio, avisos)
  select * into v_before from manywolf.email_domains d where d.id = v_d1;
  v_r := manywolf.email_domain_apply_check(v_d1, v_seen, 'verified', v_ok);
  v_r2 := manywolf.email_domain_set_tracking(v_d1, v_w1, null, null, null);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_r is distinct from 'stale' or v_r2 is distinct from 'stale' or row_to_json(v_dom)::text <> row_to_json(v_before)::text
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'email_domain_verified') <> 0 then
    raise exception 'FALHOU 4: nulo por cima de numerada (% %) %', v_r, v_r2, row_to_json(v_dom);
  end if;
  -- antes de qualquer numerada, o nulo funciona como antes
  v_r := manywolf.email_domain_apply_check(v_d2, v_seen, 'verified', v_ok);
  v_r2 := manywolf.email_domain_set_tracking(v_d2, v_w2, 'links', true, true);
  select * into v_dom from manywolf.email_domains d where d.id = v_d2;
  if v_r is distinct from 'applied' or v_r2 is distinct from 'applied' or v_dom.status <> 'verified'
     or v_dom.tracking_subdomain is distinct from 'links' or v_dom.applied_seq is not null then
    raise exception 'FALHOU 4: nulo antes de numerada (% %) %', v_r, v_r2, row_to_json(v_dom);
  end if;

  -- 5) a mesma leitura 2 vezes: a 2ª é stale; uma mais nova aplica; p_seen diferente continua stale
  t3 := manywolf.email_domain_check_ticket(v_d1);
  v_r := manywolf.email_domain_apply_check(v_d1, v_seen, 'verified', v_ok, t3);
  v_r2 := manywolf.email_domain_apply_check(v_d1, v_seen, 'failed', v_bad, t3);
  t4 := manywolf.email_domain_check_ticket(v_d1);
  v_r3 := manywolf.email_domain_apply_check(v_d1, v_seen + interval '1 second', 'failed', v_bad, t4);
  select * into v_dom from manywolf.email_domains d where d.id = v_d1;
  if v_r is distinct from 'applied' or v_r2 is distinct from 'stale' or v_r3 is distinct from 'stale'
     or v_dom.status <> 'verified' or v_dom.applied_seq is distinct from t3 then
    raise exception 'FALHOU 5: repetida ou p_seen (% % %) %', v_r, v_r2, v_r3, row_to_json(v_dom);
  end if;

  -- 6) privilégios e versões
  foreach v_fn in array array['manywolf.email_domain_check_ticket(uuid)',
      'manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb, bigint)',
      'manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean, bigint)'] loop
    if not has_function_privilege('service_role', v_fn, 'execute')
       or has_function_privilege('authenticated', v_fn, 'execute') or has_function_privilege('anon', v_fn, 'execute') then
      raise exception 'FALHOU 6: privilégios de %', v_fn;
    end if;
  end loop;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('email_domain_check_ticket', 'email_domain_apply_check', 'email_domain_set_tracking')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef and p.proconfig = array['search_path=""']
           and p.proname in ('email_domain_check_ticket', 'email_domain_apply_check', 'email_domain_set_tracking')) <> 3
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'check_seq', 'select')
     or has_column_privilege('authenticated', 'manywolf.email_domains', 'applied_seq', 'select') then
    raise exception 'FALHOU 6: versões, atributos ou colunas';
  end if;

  raise exception 'OK: B3d2: número crescente por domínio sem mexer em status; leitura antiga aplicada depois da nova vira stale (estado final failed, nenhum aviso verified depois); rastreio só com o número da última aplicada; nulo depois de numerada stale sem mudar nada, antes como sempre; repetida stale; p_seen diferente stale; 1 versão, SECURITY DEFINER, só service_role; colunas fora da tela (rollback proposital)';
end
$$;
