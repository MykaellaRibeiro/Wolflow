begin;

-- B18c-3: o manual de disparos que não cabe é recusado antes da IA (decisões do tech lead e da dona, 11/11; o
-- "Lançamento com IA" de 11/11 falhou em fase_enquetes_min: o manual de teste pedia, na oferta, 1 mensagem com 1
-- enquete e a mensagem da oferta, que não pode ser enquete).
-- 1) launch_manual_params_problem aceita max_por_dia (opcional, inteiro de 0 a 10; ausente ou 0 = sem limite): no
--    máximo N envios por dia no grupo, fora o dia da live (a véspera aceita N + 1). Só afrouxa: a CHECK da tabela que
--    usa a função continua valendo para as versões de antes.
-- 2) launch_manual_params_fit (nova): cada fase com mensagens tem de caber as enquetes mínimas mais as mensagens que
--    não podem ser enquete (o link da live em qualquer fase antes da live, as contagens no dia da live e a oferta); com
--    max_por_dia, o mínimo do antes da live cabe nos dias dele. Não entra na CHECK da tabela: uma versão de antes que não
--    cabe (a de teste ativa em 11/11) continua podendo ser desativada.
-- 3) wa_launch_manual_save chama as 2 (o mesmo erro 22023 "Parâmetros do manual inválidos: <campo>.").
-- O resto (cota pelos dias, véspera, limite por dia na distribuição e a conferência antes da IA) é da mw-flow-ai.

-- a) guarda: B18c-3 já no banco recusa; as 2 funções numa versão cada, com o md5 (LF) de hoje
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'launch_manual_params_fit') then
    raise exception 'A B18c-3 já está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('launch_manual_params_problem', 'wa_launch_manual_save')
             group by p.proname having count(*) <> 1)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'launch_manual_params_problem'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '8d268bedd85059b5a1ed69c18a5dc812')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_launch_manual_save'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '6a2f2a600fe315d470f070c6ce34bd0a') then
    raise exception 'launch_manual_params_problem ou wa_launch_manual_save diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) o formato, com max_por_dia
-- launch_manual_params_problem: a da B18c-1 (20270138120000), com o trecho B18c-3
create or replace function manywolf.launch_manual_params_problem(p_params jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  c_fases constant text[] := array['aquecimento', 'antes_da_live', 'dia_da_live', 'oferta'];
  v_fase text;
  v_x jsonb;
  v_total int := 0;
begin
  if p_params is null or jsonb_typeof(p_params) <> 'object' then
    return 'formato';
  end if;
  -- B18c-3: max_por_dia é opcional (ausente vale 0, sem limite)
  if (select array_agg(k order by k) from jsonb_object_keys(p_params - 'max_por_dia') k)
     is distinct from array['antes_da_live_dias', 'contagem_min', 'fases', 'janela', 'marcar_todos_max'] then
    return 'chaves';
  end if;
  v_x := p_params->'janela';
  if jsonb_typeof(v_x) <> 'object'
     or (select array_agg(k order by k) from jsonb_object_keys(v_x) k) is distinct from array['fim', 'inicio']
     or jsonb_typeof(v_x->'inicio') <> 'string' or jsonb_typeof(v_x->'fim') <> 'string'
     or v_x->>'inicio' !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or v_x->>'fim' !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
     or v_x->>'inicio' >= v_x->>'fim' then
    return 'janela';
  end if;
  v_x := p_params->'fases';
  if jsonb_typeof(v_x) <> 'object'
     or (select array_agg(k order by k) from jsonb_object_keys(v_x) k)
        is distinct from array['antes_da_live', 'aquecimento', 'dia_da_live', 'oferta'] then
    return 'fases';
  end if;
  foreach v_fase in array c_fases loop
    if jsonb_typeof(v_x->v_fase) <> 'object'
       or (select array_agg(k order by k) from jsonb_object_keys(v_x->v_fase) k)
          is distinct from array['enquetes_min', 'mensagens']
       or jsonb_typeof(v_x->v_fase->'mensagens') <> 'number' or jsonb_typeof(v_x->v_fase->'enquetes_min') <> 'number'
       or (v_x->v_fase->>'mensagens')::numeric not in (select generate_series(0, 80))
       or (v_x->v_fase->>'enquetes_min')::numeric not in (select generate_series(0, 80))
       or (v_x->v_fase->>'enquetes_min')::numeric > (v_x->v_fase->>'mensagens')::numeric then
      return 'fases.' || v_fase;
    end if;
    v_total := v_total + (v_x->v_fase->>'mensagens')::int;
  end loop;
  if v_total not between 1 and 80 then
    return 'total de mensagens';
  end if;
  if jsonb_typeof(p_params->'antes_da_live_dias') <> 'number'
     or (p_params->>'antes_da_live_dias')::numeric not in (select generate_series(1, 7)) then
    return 'antes_da_live_dias';
  end if;
  v_x := p_params->'contagem_min';
  if jsonb_typeof(v_x) <> 'array' or jsonb_array_length(v_x) > 6
     or exists (select 1 from jsonb_array_elements(v_x) e
                where jsonb_typeof(e) <> 'number' or (e #>> '{}')::numeric not in (select generate_series(5, 720)))
     or (select count(distinct e #>> '{}') from jsonb_array_elements(v_x) e) <> jsonb_array_length(v_x)
     or jsonb_array_length(v_x) > (p_params->'fases'->'dia_da_live'->>'mensagens')::int then
    return 'contagem_min';
  end if;
  if jsonb_typeof(p_params->'marcar_todos_max') <> 'number'
     or (p_params->>'marcar_todos_max')::numeric not in (select generate_series(0, 5)) then
    return 'marcar_todos_max';
  end if;
  if p_params ? 'max_por_dia' and (jsonb_typeof(p_params->'max_por_dia') <> 'number'
     or (p_params->>'max_por_dia')::numeric not in (select generate_series(0, 10))) then
    return 'max_por_dia';
  end if;
  return null;
end
$$;

-- c) cada fase cabe: nulo quando cabe; senão a fase. As mensagens que não podem ser enquete são o link da live (pode cair
-- em qualquer fase antes da live: a 1ª ativa leva), cada contagem (dia da live) e a mensagem da oferta. Com max_por_dia,
-- o antes da live cabe em antes_da_live_dias x max_por_dia + 1 (a véspera). Só para a versão nova (a CHECK da tabela
-- continua com a launch_manual_params_problem: as versões de antes não mudam e seguem podendo ser desativadas)
create function manywolf.launch_manual_params_fit(p_params jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_f jsonb := p_params->'fases';
  v_max int := coalesce((p_params->>'max_por_dia')::int, 0);
  v_contagens int := jsonb_array_length(p_params->'contagem_min');
  v_fase text;
  v_need int;
begin
  foreach v_fase in array array['aquecimento', 'antes_da_live', 'dia_da_live', 'oferta'] loop
    if (v_f->v_fase->>'mensagens')::int > 0 then
      v_need := (v_f->v_fase->>'enquetes_min')::int + 1
        + case when v_fase = 'dia_da_live' then v_contagens else 0 end;
      if v_need > (v_f->v_fase->>'mensagens')::int then
        return 'fases.' || v_fase;
      end if;
      if v_fase = 'antes_da_live' and v_max > 0
         and v_need > (p_params->>'antes_da_live_dias')::int * v_max + 1 then
        return 'fases.' || v_fase;
      end if;
    end if;
  end loop;
  return null;
end
$$;

-- d) salvar a versão nova com as 2 conferências
-- wa_launch_manual_save: a da B18c-1 (20270138120000), com o trecho B18c-3
create or replace function manywolf.wa_launch_manual_save(p_body text, p_params jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_body text := btrim(coalesce(p_body, ''));
  v_problem text;
  v_version int;
  v_id uuid;
begin
  if not manywolf.launch_manual_editor() then
    raise exception 'Só os admins da Wolf podem editar o manual de disparos.' using errcode = '42501';
  end if;
  if v_body = '' or char_length(v_body) > 30000 then
    raise exception 'O manual precisa ter de 1 a 30.000 caracteres.' using errcode = '22023';
  end if;
  -- B18c-3: o formato e, só na versão nova, se cada fase cabe (launch_manual_params_fit)
  v_problem := coalesce(manywolf.launch_manual_params_problem(p_params), manywolf.launch_manual_params_fit(p_params));
  if v_problem is not null then
    raise exception 'Parâmetros do manual inválidos: %.', v_problem using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_launch_manual', 0));
  select coalesce(max(m.version), 0) + 1 into v_version from manywolf.wa_launch_manuals m;
  insert into manywolf.wa_launch_manuals (version, body, params, created_by)
  values (v_version, v_body, p_params, auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'version', v_version);
end
$$;

revoke execute on function manywolf.launch_manual_params_fit(jsonb) from public, anon, authenticated;

commit;
