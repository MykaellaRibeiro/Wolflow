-- Cota na confirmação de reserva vencida (B3.20b1e, 20261106120000). Antes dela: nada a conferir. Depois, num workspace
-- com 975000000 bytes enviados (39 PDFs de 25000000) e duas reservas não enviadas de 25000000 criadas há 4 h (fora da
-- janela de 3 h, então fora da conta):
-- a) cota cheia (+ 25000000 enviados, 1000000000 contados): confirmar a 1ª vencida dá 53400 com o texto da cota da
--    reserva, sem gravar (uploaded_at nulo, contagem igual);
-- b) de volta a 975000000: a 1ª vencida entra (true, uploaded_at gravado, 1000000000 contados, o teto exato);
-- c) a 2ª vencida, depois disso: 53400 sem gravar; contagem continua 1000000000;
-- d) a 1ª, já enviada, de novo com a cota cheia: true sem mudar uploaded_at (arquivo enviado não passa pela cota);
--    inexistente continua false;
-- e) a confirmação pega a mesma chave de lock da reserva; mesma assinatura, retorno boolean, SECURITY DEFINER com
--    search_path vazio e execução só do service_role.
-- Chamada e leitura sempre em comandos separados. O usuário é um que já existe em auth.users, admin do workspace.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w uuid;
  v_r1 uuid := gen_random_uuid();
  v_r2 uuid := gen_random_uuid();
  v_extra uuid := gen_random_uuid();
  v_ok boolean;
  v_err text;
  v_used bigint;
  v_at timestamptz;
  v_at2 timestamptz;
  v_name text := 'manywolf.flow_asset_mark_uploaded(uuid, uuid, uuid)';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'flow_asset_mark_uploaded'
                   and position('53400' in p.prosrc) > 0) then
    raise exception 'PENDENTE: cota na confirmação de reserva vencida ainda não aplicada (antes da 20261106120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  -- 975000000 enviados
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select g.id, v_w, 'file', 'application/pdf', 25000000, md5(v_tag || g.i || 'a') || md5(v_tag || g.i || 'b'),
    'lote.pdf', v_w::text || '/' || g.id::text || '.pdf', v_user, now()
  from (select gen_random_uuid() as id, i from generate_series(1, 39) i) g;
  -- duas reservas vencidas de 25000000 (criadas há 4 h, não enviadas)
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    created_at)
  values
    (v_r1, v_w, 'file', 'application/pdf', 25000000, md5(v_tag || 'r1a') || md5(v_tag || 'r1b'), 'r1.pdf',
      v_w::text || '/' || v_r1::text || '.pdf', v_user, now() - interval '4 hours'),
    (v_r2, v_w, 'file', 'application/pdf', 25000000, md5(v_tag || 'r2a') || md5(v_tag || 'r2b'), 'r2.pdf',
      v_w::text || '/' || v_r2::text || '.pdf', v_user, now() - interval '4 hours');
  select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
  where a.workspace_id = v_w and (a.uploaded_at is not null or a.created_at > now() - interval '3 hours');
  if v_used <> 975000000 then raise exception 'FALHOU preparo: contados % (esperado 975000000)', v_used; end if;

  -- a) cota cheia: + 25000000 enviados; a 1ª vencida é recusada sem gravar
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  values (v_extra, v_w, 'file', 'application/pdf', 25000000, md5(v_tag || 'xa') || md5(v_tag || 'xb'), 'x.pdf',
    v_w::text || '/' || v_extra::text || '.pdf', v_user, now());
  begin
    set local role service_role;
    perform manywolf.flow_asset_mark_uploaded(v_w, v_user, v_r1);
    raise exception 'FALHOU a: reserva vencida confirmada com a cota cheia';
  exception when sqlstate '53400' then
    get stacked diagnostics v_err = message_text;
  end;
  reset role;
  if v_err is distinct from 'Este workspace chegou ao limite de 1 GB em arquivos.' then
    raise exception 'FALHOU a: texto do 53400 diferente do da cota na reserva: %', v_err;
  end if;
  select a.uploaded_at into v_at from manywolf.flow_assets a where a.id = v_r1;
  select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
  where a.workspace_id = v_w and (a.uploaded_at is not null or a.created_at > now() - interval '3 hours');
  if v_at is not null or v_used <> 1000000000 then
    raise exception 'FALHOU a: recusa gravou (uploaded_at %, contados %)', v_at, v_used;
  end if;
  delete from manywolf.flow_assets a where a.id = v_extra;

  -- b) 975000000 contados: a 1ª vencida entra no teto exato
  set local role service_role;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w, v_user, v_r1);
  reset role;
  select a.uploaded_at into v_at from manywolf.flow_assets a where a.id = v_r1;
  select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
  where a.workspace_id = v_w and (a.uploaded_at is not null or a.created_at > now() - interval '3 hours');
  if v_ok is distinct from true or v_at is null or v_used <> 1000000000 then
    raise exception 'FALHOU b: 1ª vencida com 975000000 contados: % (uploaded_at %, contados %)', v_ok, v_at, v_used;
  end if;

  -- c) a 2ª vencida, depois da 1ª: recusada sem gravar
  v_err := null;
  begin
    set local role service_role;
    perform manywolf.flow_asset_mark_uploaded(v_w, v_user, v_r2);
    raise exception 'FALHOU c: 2ª reserva vencida confirmada passando do teto';
  exception when sqlstate '53400' then
    get stacked diagnostics v_err = message_text;
  end;
  reset role;
  select a.uploaded_at into v_at2 from manywolf.flow_assets a where a.id = v_r2;
  select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
  where a.workspace_id = v_w and (a.uploaded_at is not null or a.created_at > now() - interval '3 hours');
  if v_err is null or v_at2 is not null or v_used <> 1000000000 then
    raise exception 'FALHOU c: 2ª vencida (erro %, uploaded_at %, contados %)', v_err, v_at2, v_used;
  end if;

  -- d) a 1ª, já enviada, com a cota cheia: true sem mudar uploaded_at; inexistente false
  set local role service_role;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w, v_user, v_r1);
  reset role;
  select a.uploaded_at into v_at2 from manywolf.flow_assets a where a.id = v_r1;
  if v_ok is distinct from true or v_at2 is distinct from v_at then
    raise exception 'FALHOU d: enviada de novo com a cota cheia: % (uploaded_at % → %)', v_ok, v_at, v_at2;
  end if;
  set local role service_role;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w, v_user, gen_random_uuid());
  reset role;
  if v_ok is distinct from false then raise exception 'FALHOU d: inexistente %', v_ok; end if;

  -- e) mesma chave de lock da reserva, assinatura, retorno, atributos e permissões
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('flow_asset_mark_uploaded', 'flow_asset_reserve')
        and position($k$pg_advisory_xact_lock(hashtextextended('mw_flow_assets:' || p_workspace_id::text, 0))$k$
          in p.prosrc) > 0) <> 2 then
    raise exception 'FALHOU e: a confirmação e a reserva não pegam a mesma chave de lock';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'flow_asset_mark_uploaded') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'flow_asset_mark_uploaded'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_actor uuid, p_asset_id uuid'
         and p.prorettype = 'pg_catalog.bool'::pg_catalog.regtype and p.prosecdef
         and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role', v_name, 'execute')
     or has_function_privilege('anon', v_name, 'execute')
     or has_function_privilege('authenticated', v_name, 'execute') then
    raise exception 'FALHOU e: assinatura, retorno, atributos ou permissões da flow_asset_mark_uploaded mudaram';
  end if;

  raise exception 'OK: B3.20b1e: com 1000000000 contados a reserva vencida de 25000000 é recusada com 53400 e o texto da cota, sem gravar; com 975000000 ela entra no teto exato e a 2ª vencida é recusada sem gravar; enviada de novo com a cota cheia true sem mudar uploaded_at, inexistente false; mesma chave de lock da reserva, assinatura, retorno boolean, SECURITY DEFINER e só service_role';
end
$$;
