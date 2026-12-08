-- Vendas e receita no painel (B25b, 20270144120000). Antes dela: PENDENTE. Depois:
-- 1) erros na ordem P0002 (nulo, de fora) → 22023 (dias fora de 7, 30 e 90); todo membro lê (viewer);
-- 2) 7 dias: compras pelo paid_at no período (a reembolsada conta como compra e como reembolso), por moeda sem somar
--    moedas, por origem (email, whatsapp, sem), pelo_link, estimadas, pendentes pelo occurred_at, a última venda;
--    a venda paga 1 s antes da meia-noite do 1º dia fica fora, a paga na meia-noite entra; outro workspace nunca entra;
-- 3) 30 e 90 dias: entram as mais velhas;
-- 4) privilégios, versão e atributos.
-- Montagem como postgres; a leitura como authenticated (viewer). O raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w1 uuid; v_w2 uuid;
  v_s1 uuid; v_s2 uuid;
  v_from7 timestamptz;
  v_e jsonb := '{}';
  v_7 jsonb; v_30 jsonb; v_90 jsonb;
  c_email uuid := gen_random_uuid();
  c_wa uuid := gen_random_uuid();
  c_bc uuid := gen_random_uuid();
begin
  if to_regprocedure('manywolf.sales_overview(uuid, integer)') is null then
    raise exception 'PENDENTE: vendas no painel ainda não aplicadas (antes da 20270144120000)';
  end if;

  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Recife') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u, 'viewer');
  insert into manywolf.sales_sources (workspace_id, name) values (v_w1, 'Fonte 1') returning id into v_s1;
  insert into manywolf.sales_sources (workspace_id, name) values (v_w2, 'Fonte 2') returning id into v_s2;
  v_from7 := ((now() at time zone 'America/Recife')::date - 6)::timestamp at time zone 'America/Recife';

  -- vendas de w1 (o paid_at e o occurred_at relativos a agora; a borda do 1º dia dos 7)
  insert into manywolf.sales (workspace_id, source_id, order_id, status, amount_minor, currency, occurred_at, paid_at,
    match_by, attribution, attributed_kind, attributed_id) values
    (v_w1, v_s1, 'A', 'paid', 10000, 'BRL', now(), now(), 'sem', 'link', 'email_campaign', c_email),
    (v_w1, v_s1, 'B', 'refunded', 5000, 'BRL', now() - interval '3 days', now() - interval '3 days', 'sem',
     'clique_email', 'email_campaign', c_email),
    (v_w1, v_s1, 'C', 'paid', 2000, 'BRL', now() - interval '10 days', now() - interval '10 days', 'sem',
     'utm_campaign', 'wa_campaign', c_wa),
    (v_w1, v_s1, 'D', 'paid', 1000, 'USD', now(), now(), 'sem', 'sem', null, null),
    (v_w1, v_s1, 'E', 'pending', 3000, 'BRL', now(), null, 'sem', 'sem', null, null),
    (v_w1, v_s1, 'F', 'paid', 7000, 'BRL', now() - interval '40 days', now() - interval '40 days', 'sem', 'link',
     'wa_broadcast', c_bc),
    (v_w1, v_s1, 'G', 'chargeback', 1500, 'BRL', now() - interval '1 day', now() - interval '1 day', 'sem', 'sem',
     null, null),
    (v_w1, v_s1, 'H', 'paid', 400, 'BRL', v_from7 - interval '1 second', v_from7 - interval '1 second', 'sem', 'sem',
     null, null),
    (v_w1, v_s1, 'I', 'paid', 600, 'BRL', v_from7, v_from7, 'sem', 'sem', null, null);
  -- outro workspace: nunca entra
  insert into manywolf.sales (workspace_id, source_id, order_id, status, amount_minor, currency, occurred_at, paid_at,
    match_by) values (v_w2, v_s2, 'A', 'paid', 99999, 'BRL', now(), now(), 'sem');

  -- 1) erros e papel
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.sales_overview(null, 7);
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_overview(v_w2, 7);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_overview(v_w2, 15);
  exception when others then v_e := v_e || jsonb_build_object('fora_dias', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_overview(v_w1, 15);
  exception when others then v_e := v_e || jsonb_build_object('dias', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_overview(v_w1, null);
  exception when others then v_e := v_e || jsonb_build_object('dias_nulo', sqlstate || ' ' || sqlerrm); end;
  v_7 := manywolf.sales_overview(v_w1, 7);
  v_30 := manywolf.sales_overview(v_w1, 30);
  v_90 := manywolf.sales_overview(v_w1, 90);
  reset role;
  if v_e is distinct from jsonb_build_object('nulo', 'P0002 Workspace não encontrado.',
       'fora', 'P0002 Workspace não encontrado.', 'fora_dias', 'P0002 Workspace não encontrado.',
       'dias', '22023 Escolha 7, 30 ou 90 dias.', 'dias_nulo', '22023 Escolha 7, 30 ou 90 dias.') then
    raise exception 'FALHOU 1: erros %', v_e;
  end if;

  -- 2) 7 dias: A, B (reembolsada), D (USD), G (chargeback), I (na meia-noite); H fica fora; E pendente
  if v_7 -> 'por_moeda' is distinct from jsonb_build_array(
       jsonb_build_object('moeda', 'BRL', 'compras', 4, 'receita_minor', 17100, 'reembolsos', 2,
         'reembolso_minor', 6500, 'liquida_minor', 10600),
       jsonb_build_object('moeda', 'USD', 'compras', 1, 'receita_minor', 1000, 'reembolsos', 0,
         'reembolso_minor', 0, 'liquida_minor', 1000))
     or v_7 -> 'por_origem' is distinct from jsonb_build_array(
       jsonb_build_object('origem', 'email', 'moeda', 'BRL', 'compras', 2, 'liquida_minor', 10000),
       jsonb_build_object('origem', 'sem', 'moeda', 'BRL', 'compras', 2, 'liquida_minor', 600),
       jsonb_build_object('origem', 'sem', 'moeda', 'USD', 'compras', 1, 'liquida_minor', 1000))
     or (v_7 ->> 'pelo_link')::int <> 1 or (v_7 ->> 'estimadas')::int <> 1 or (v_7 ->> 'pendentes')::int <> 1
     or (v_7 ->> 'ultima_venda_em')::timestamptz is null
     or (v_7 -> 'periodo' ->> 'dias')::int <> 7 or v_7 -> 'periodo' ->> 'fuso' <> 'America/Recife'
     or (v_7 -> 'periodo' ->> 'de')::timestamptz <> v_from7 then
    raise exception 'FALHOU 2: 7 dias %', v_7;
  end if;

  -- 3) 30 dias: + C (whatsapp, estimada) e H; 90 dias: + F (whatsapp pelo link)
  if v_30 -> 'por_moeda' -> 0 ->> 'compras' <> '6' or v_30 -> 'por_moeda' -> 0 ->> 'liquida_minor' <> '13000'
     or not (v_30 -> 'por_origem') @> jsonb_build_array(jsonb_build_object('origem', 'whatsapp', 'moeda', 'BRL',
       'compras', 1, 'liquida_minor', 2000))
     or (v_30 ->> 'estimadas')::int <> 2
     or v_90 -> 'por_moeda' -> 0 ->> 'compras' <> '7' or v_90 -> 'por_moeda' -> 0 ->> 'liquida_minor' <> '20000'
     or not (v_90 -> 'por_origem') @> jsonb_build_array(jsonb_build_object('origem', 'whatsapp', 'moeda', 'BRL',
       'compras', 2, 'liquida_minor', 9000))
     or (v_90 ->> 'pelo_link')::int <> 2
     or v_90::text like '%99999%' then
    raise exception 'FALHOU 3: 30 e 90 dias % %', v_30 -> 'por_moeda', v_90 -> 'por_moeda';
  end if;

  -- 4) privilégios, versão e atributos
  if not has_function_privilege('authenticated', 'manywolf.sales_overview(uuid, integer)', 'execute')
     or has_function_privilege('anon', 'manywolf.sales_overview(uuid, integer)', 'execute')
     or has_function_privilege('service_role', 'manywolf.sales_overview(uuid, integer)', 'execute')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'sales_overview') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'sales_overview' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or to_regclass('manywolf.sales_workspace_paid_idx') is null then
    raise exception 'FALHOU 4: privilégios, versão ou atributos';
  end if;

  raise exception 'OK: B25b: P0002 antes de 22023, todo membro lê; compras pelo pagamento no período (reembolsada conta nas duas), por moeda e por origem, pelo link, estimadas, pendentes e a última venda; borda da meia-noite do 1º dia; outro workspace fora; 30 e 90 dias; privilégios, versão e atributos (rollback proposital)';
end
$$;
