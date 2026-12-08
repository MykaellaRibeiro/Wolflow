-- Manual ativo para o "Gerar com IA" (B18e, 20270156120000). Antes dela: PENDENTE. Depois:
-- 1) com um manual ativo (o do banco, se houver; senão um criado aqui), ai_active_launch_manual() devolve a versão, o
--    texto e os params dele (as 3 chaves, iguais às da linha ativa e às da ai_launch_manual pelo id);
-- 2) sem manual ativo, 22023 "Cadastre o manual de disparos antes de gerar a campanha." (o mesmo do lançamento);
-- 3) uma versão, estável, security definer, search_path vazio; só o service_role executa.
-- Como postgres; o raise final desfaz tudo (também a troca da ativa).
do $$
declare
  v_id uuid;
  v_got jsonb;
  v_ref jsonb;
  v_err text;
  v_params constant jsonb := '{"janela": {"inicio": "09:00", "fim": "21:30"}, "fases": {"aquecimento": {"mensagens": 8,
    "enquetes_min": 2}, "antes_da_live": {"mensagens": 7, "enquetes_min": 1}, "dia_da_live": {"mensagens": 6,
    "enquetes_min": 1}, "oferta": {"mensagens": 5, "enquetes_min": 0}}, "antes_da_live_dias": 3, "contagem_min": [120, 30],
    "marcar_todos_max": 2}';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ai_active_launch_manual') then
    raise exception 'PENDENTE: manual ativo para o Gerar com IA ainda não aplicado (antes da 20270156120000)';
  end if;

  -- 1) com manual ativo (o do banco; sem nenhum, um de teste)
  select m.id into v_id from manywolf.wa_launch_manuals m where m.is_active;
  if v_id is null then
    insert into manywolf.wa_launch_manuals (version, body, params, is_active, activated_at)
    values (coalesce((select max(m.version) from manywolf.wa_launch_manuals m), 0) + 1, 'Manual de teste B18e.',
      v_params, true, now()) returning id into v_id;
  end if;
  v_got := manywolf.ai_active_launch_manual();
  v_ref := manywolf.ai_launch_manual(v_id);
  if v_got is distinct from v_ref
     or (select array_agg(k order by k) from jsonb_object_keys(v_got) k) is distinct from array['body', 'params', 'version']
     or (v_got->>'version')::int is distinct from (select m.version from manywolf.wa_launch_manuals m where m.id = v_id) then
    raise exception 'FALHOU 1: manual ativo % %', v_got - 'body', v_ref - 'body';
  end if;

  -- 2) sem manual ativo
  update manywolf.wa_launch_manuals m set is_active = false where m.is_active;
  begin
    perform manywolf.ai_active_launch_manual();
    v_err := 'sem erro';
  exception when others then
    v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 Cadastre o manual de disparos antes de gerar a campanha.' then
    raise exception 'FALHOU 2: sem manual ativo: %', v_err;
  end if;

  -- 3) versão, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ai_active_launch_manual') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ai_active_launch_manual' and p.prosecdef
                      and p.provolatile = 's' and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role', 'manywolf.ai_active_launch_manual()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ai_active_launch_manual()', 'execute')
     or has_function_privilege('anon', 'manywolf.ai_active_launch_manual()', 'execute') then
    raise exception 'FALHOU 3: versão, atributos ou privilégios';
  end if;

  raise exception 'OK: B18e: ai_active_launch_manual devolve versão, texto e params do manual ativo (iguais aos da ai_launch_manual); sem ativo, 22023 do lançamento; só service_role (rollback proposital)';
end
$$;
