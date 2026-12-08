-- Autorização do Wolf Gestão para a raiz wolfgestao.com (B23b, 20270137120000). Antes dela: PENDENTE. Depois:
-- 1) as autorizações são só o Wolf Gestão e o dono da linha wolfgestao.com (a da prova, semente da B3e, continua);
-- 2) o Wolf Gestão passa da regra da raiz: reserva um subdomínio novo (ou, se já tem domínio, cai na regra de 1 domínio
--    por workspace, que vem depois da raiz); outro workspace, do mesmo admin, segue com "Este domínio não está
--    disponível." para a raiz e para o subdomínio, sem linha;
-- 3) a tabela continua sem privilégio para authenticated e service_role.
-- O usuário é um que já existe em auth.users; vira admin do Wolf Gestão só nesta transação. O raise final desfaz tudo.
do $$
declare
  c_wolf uuid := 'aee72acf-eaca-466b-b3b1-3d05c90800cf';
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_wx uuid;
  v_na text := '22023 Este domínio não está disponível.';
  v_um text := '22023 Este workspace já tem um domínio de envio. Remova o atual para cadastrar outro.';
  v_had boolean;
  v_e jsonb := '{}';
begin
  -- outro banco (sem o Wolf Gestão): a migration não insere nada e não há o que conferir
  if not exists (select 1 from manywolf.workspaces w where w.id = c_wolf) then
    raise exception 'PENDENTE: sem o workspace Wolf Gestão neste banco, a autorização da 20270137120000 não vale aqui';
  end if;
  if not exists (select 1 from manywolf.email_domain_root_grants g where g.workspace_id = c_wolf
                 and g.root = 'wolfgestao.com') then
    raise exception 'PENDENTE: autorização do Wolf Gestão para wolfgestao.com ainda não aplicada (antes da 20270137120000)';
  end if;

  -- 1) só as esperadas: o Wolf Gestão e os donos da linha wolfgestao.com
  if exists (select 1 from manywolf.email_domain_root_grants g
             where g.workspace_id <> c_wolf
               and not exists (select 1 from manywolf.email_domains d where d.workspace_id = g.workspace_id
                               and d.name = 'wolfgestao.com'))
     or (select count(*) from manywolf.email_domains d where d.name = 'wolfgestao.com')
        <> (select count(*) from manywolf.email_domain_root_grants g join manywolf.email_domains d
            on d.workspace_id = g.workspace_id and d.name = 'wolfgestao.com' where g.root = 'wolfgestao.com') then
    raise exception 'FALHOU 1: autorizações diferentes das esperadas';
  end if;

  -- 2) o Wolf Gestão passa da raiz; o outro workspace do mesmo admin não
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_wx') returning id into v_wx;
  insert into manywolf.memberships (workspace_id, user_id, role) values (c_wolf, v_u, 'admin'), (v_wx, v_u, 'admin')
  on conflict (workspace_id, user_id) do update set role = 'admin';
  v_had := exists (select 1 from manywolf.email_domains d where d.workspace_id = c_wolf);
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  begin perform manywolf.email_domain_reserve(c_wolf, v_tag || '.wolfgestao.com'); v_e := v_e || '{"wolf": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wolf', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_reserve(v_wx, 'wolfgestao.com'); v_e := v_e || '{"raiz": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('raiz', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_domain_reserve(v_wx, 'x' || v_tag || '.wolfgestao.com'); v_e := v_e || '{"sub": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sub', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object('wolf', case when v_had then v_um else 'ok' end, 'raiz', v_na, 'sub', v_na)
     or (not v_had and not exists (select 1 from manywolf.email_domains d where d.workspace_id = c_wolf
                                   and d.name = v_tag || '.wolfgestao.com' and d.status = 'creating'))
     or exists (select 1 from manywolf.email_domains d where d.workspace_id = v_wx) then
    raise exception 'FALHOU 2: reserva % (já tinha domínio: %)', v_e, v_had;
  end if;

  -- 3) a tabela continua interna
  if has_table_privilege('authenticated', 'manywolf.email_domain_root_grants', 'select')
     or has_table_privilege('service_role', 'manywolf.email_domain_root_grants', 'select')
     or has_table_privilege('authenticated', 'manywolf.email_domain_root_grants', 'insert') then
    raise exception 'FALHOU 3: privilégio na email_domain_root_grants';
  end if;

  raise exception 'OK: B23b: autorizações só do Wolf Gestão e do dono da linha wolfgestao.com (a da prova continua); o Wolf Gestão passa da regra da raiz e o outro workspace do mesmo admin recebe a mensagem genérica, sem linha; tabela sem privilégio (rollback proposital)';
end
$$;
