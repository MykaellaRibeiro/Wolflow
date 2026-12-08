-- Manual que cabe (B18c-3, 20270149120000). Antes dela: PENDENTE. Depois:
-- a) launch_manual_params_problem aceita max_por_dia opcional (inteiro de 0 a 10) e recusa fora disso; chave a mais
--    continua recusada;
-- b) launch_manual_params_fit: cada fase com as enquetes mínimas mais o que não pode ser enquete (link, contagens,
--    oferta); com max_por_dia, o mínimo do antes da live nos dias dele; os aprovados de 11/11 cabem;
-- c) wa_launch_manual_save recusa a fase que não cabe (22023 "Parâmetros do manual inválidos: fases.<fase>.") e salva os
--    aprovados com max_por_dia 2;
-- d) uma versão de antes que não cabe (como a de teste ativa em 11/11) continua podendo ser desativada;
-- e) versões e privilégios.
-- Montagem como postgres; o salvar como authenticated (admin do workspace da Wolf pelo Vault); desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_ok constant jsonb := '{"janela": {"inicio": "09:00", "fim": "21:30"}, "fases": {"aquecimento": {"mensagens": 8,
    "enquetes_min": 2}, "antes_da_live": {"mensagens": 7, "enquetes_min": 1}, "dia_da_live": {"mensagens": 6,
    "enquetes_min": 1}, "oferta": {"mensagens": 5, "enquetes_min": 0}}, "antes_da_live_dias": 3,
    "contagem_min": [120, 30], "marcar_todos_max": 2}';
  v_u uuid; v_wolf uuid; v_sec uuid; v_old uuid;
  v_got jsonb; v_r text; v_e text := ''; v_new jsonb;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'launch_manual_params_fit') then
    raise exception 'PENDENTE: manual que cabe ainda não aplicado (antes da 20270149120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_wolf') returning id into v_wolf;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wolf, v_u, 'admin');
  select s.id into v_sec from vault.secrets s where s.name = 'mw_wolf_workspace_id';
  if v_sec is null then
    v_sec := vault.create_secret(v_wolf::text, 'mw_wolf_workspace_id');
  else
    perform vault.update_secret(v_sec, v_wolf::text);
  end if;

  -- a) o formato com max_por_dia
  for v_got, v_r in select x.p, x.esperado from (values
      (c_ok, null),
      (c_ok || '{"max_por_dia": 0}', null),
      (c_ok || '{"max_por_dia": 2}', null),
      (c_ok || '{"max_por_dia": 10}', null),
      (c_ok || '{"max_por_dia": 11}', 'max_por_dia'),
      (c_ok || '{"max_por_dia": -1}', 'max_por_dia'),
      (c_ok || '{"max_por_dia": 1.5}', 'max_por_dia'),
      (c_ok || '{"max_por_dia": "2"}', 'max_por_dia'),
      (c_ok || '{"max_por_dia": true}', 'max_por_dia'),
      (c_ok || '{"max_por_dia": 2, "extra": 1}', 'chaves'),
      (c_ok - 'marcar_todos_max' || '{"max_por_dia": 2}', 'chaves')) as x(p, esperado) loop
    if manywolf.launch_manual_params_problem(v_got) is distinct from v_r then
      raise exception 'FALHOU a: % deu % (esperado %)', v_got, manywolf.launch_manual_params_problem(v_got), v_r;
    end if;
  end loop;

  -- b) cada fase cabe
  for v_got, v_r in select x.p, x.esperado from (values
      (c_ok, null),
      (c_ok || '{"max_por_dia": 2}', null),
      (jsonb_set(c_ok, '{fases,oferta}', '{"mensagens": 1, "enquetes_min": 1}'), 'fases.oferta'),
      (jsonb_set(c_ok, '{fases,oferta}', '{"mensagens": 1, "enquetes_min": 0}'), null),
      (jsonb_set(c_ok, '{fases,oferta}', '{"mensagens": 0, "enquetes_min": 0}'), null),
      (jsonb_set(c_ok, '{fases,dia_da_live}', '{"mensagens": 3, "enquetes_min": 1}'), 'fases.dia_da_live'),
      (jsonb_set(c_ok, '{fases,dia_da_live}', '{"mensagens": 4, "enquetes_min": 1}'), null),
      (jsonb_set(c_ok, '{fases,aquecimento}', '{"mensagens": 2, "enquetes_min": 2}'), 'fases.aquecimento'),
      (jsonb_set(c_ok, '{fases,antes_da_live}', '{"mensagens": 3, "enquetes_min": 3}'), 'fases.antes_da_live'),
      (jsonb_set(jsonb_set(c_ok, '{fases,antes_da_live}', '{"mensagens": 5, "enquetes_min": 2}'), '{antes_da_live_dias}',
        '1') || '{"max_por_dia": 1}', 'fases.antes_da_live'),
      (jsonb_set(jsonb_set(c_ok, '{fases,antes_da_live}', '{"mensagens": 5, "enquetes_min": 2}'), '{antes_da_live_dias}',
        '1'), null)) as x(p, esperado) loop
    if manywolf.launch_manual_params_fit(v_got) is distinct from v_r then
      raise exception 'FALHOU b: % deu % (esperado %)', v_got, manywolf.launch_manual_params_fit(v_got), v_r;
    end if;
  end loop;

  -- d) montagem: a versão de antes que não cabe, ativa (como a de teste em 11/11)
  update manywolf.wa_launch_manuals m set is_active = false where m.is_active;
  insert into manywolf.wa_launch_manuals (version, body, params, is_active, activated_at)
  values ((select coalesce(max(m.version), 0) + 1 from manywolf.wa_launch_manuals m), 'Manual de teste.',
    jsonb_set(c_ok, '{fases,oferta}', '{"mensagens": 1, "enquetes_min": 1}'), true, now())
  returning id into v_old;

  -- c) salvar
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.wa_launch_manual_save('Manual.', jsonb_set(c_ok, '{fases,oferta}',
      '{"mensagens": 1, "enquetes_min": 1}'));
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_launch_manual_save('Manual.', c_ok || '{"max_por_dia": 11}');
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  v_new := manywolf.wa_launch_manual_save('Manual da Wolf.', c_ok || '{"max_por_dia": 2}');
  -- d) ativar a nova desativa a de antes, mesmo ela não cabendo
  perform manywolf.wa_launch_manual_activate((v_new->>'id')::uuid);
  reset role;
  if v_e is distinct from '22023 Parâmetros do manual inválidos: fases.oferta.|22023 Parâmetros do manual inválidos: max_por_dia.|'
     or (select m.params->>'max_por_dia' from manywolf.wa_launch_manuals m where m.id = (v_new->>'id')::uuid)
        is distinct from '2' then
    raise exception 'FALHOU c: salvar: %', v_e;
  end if;
  if (select string_agg(m.id::text || ':' || m.is_active, ',' order by m.version) from manywolf.wa_launch_manuals m
      where m.id in (v_old, (v_new->>'id')::uuid))
     is distinct from v_old::text || ':false,' || (v_new->>'id') || ':true' then
    raise exception 'FALHOU d: a versão de antes que não cabe não foi desativada';
  end if;

  -- e) versões e privilégios
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('launch_manual_params_problem', 'launch_manual_params_fit',
               'wa_launch_manual_save')
             group by p.proname having count(*) <> 1)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_launch_manual_save' and p.prosecdef)
     or has_function_privilege('authenticated', 'manywolf.launch_manual_params_fit(jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.launch_manual_params_fit(jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_launch_manual_save(text, jsonb)', 'execute') then
    raise exception 'FALHOU e: versões ou privilégios';
  end if;

  raise exception 'OK: B18c-3: max_por_dia opcional de 0 a 10; cada fase cabe as enquetes mínimas e o que não pode ser enquete (link, contagens, oferta) e o antes da live nos dias dele; salvar recusa a fase que não cabe e salva os aprovados com max_por_dia 2; a versão de antes que não cabe continua podendo ser desativada; versões e privilégios (rollback proposital)';
end
$$;
