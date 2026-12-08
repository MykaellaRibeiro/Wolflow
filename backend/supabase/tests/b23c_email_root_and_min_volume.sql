-- Raiz wolfaceleradora.com reservada e reputação com volume mínimo (B23c, 20270152120000). Antes dela: PENDENTE. Depois:
-- 1) outro workspace recusado em wolfaceleradora.com, news.wolfaceleradora.com e a.b.wolfaceleradora.com (22023 "Este
--    domínio não está disponível.", sem linha); o workspace autorizado na raiz aceito; a wolfgestao.com igual (recusada
--    sem a autorização dela, aceita com ela); um nome parecido de fora da raiz (xwolfaceleradora.com) segue livre;
-- 2) o que já está cadastrado não muda: o domínio da Wolf no banco, quando o Wolf Gestão está nele, segue com o nome e o
--    status, e o Wolf Gestão tem a autorização da raiz nova;
-- 3) reputação: 10 enviados com 1 devolução não pausa; 49 com 3 não pausa; 50 com 3 pausa (bounce); 50 com 1
--    reclamação pausa (complaint);
-- 4) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_wa uuid; v_wb uuid; v_wg uuid;
  v_e jsonb := '{}';
  v_got jsonb := '{}';
  v_ws uuid;
  v_t uuid; v_c uuid; v_d uuid;
  v_case record;
  v_wolf record;
  v_txt text;
begin
  if not exists (select 1 from pg_catalog.pg_constraint c
                 where c.conname = 'email_domain_root_grants_root_check'
                   and pg_get_constraintdef(c.oid) like '%wolfaceleradora.com%') then
    raise exception 'PENDENTE: raiz wolfaceleradora.com e volume mínimo ainda não aplicados (antes da 20270152120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;

  -- montagem: wa (sem autorização), wb (autorizado na wolfaceleradora.com), wg (autorizado na wolfgestao.com); o
  -- usuário é admin dos 3
  insert into manywolf.workspaces (name) values (v_tag || '_a') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_b') returning id into v_wb;
  insert into manywolf.workspaces (name) values (v_tag || '_g') returning id into v_wg;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wa, v_u, 'admin'), (v_wb, v_u, 'admin'),
    (v_wg, v_u, 'admin');
  insert into manywolf.email_domain_root_grants (workspace_id, root) values (v_wb, 'wolfaceleradora.com'),
    (v_wg, 'wolfgestao.com');

  -- 1) a reserva
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := jsonb_build_object(
    'raiz', pg_temp.err(format('select manywolf.email_domain_reserve(%L, %L)', v_wa, 'wolfaceleradora.com')),
    'news', pg_temp.err(format('select manywolf.email_domain_reserve(%L, %L)', v_wa, 'News.WolfAceleradora.com.')),
    'ab', pg_temp.err(format('select manywolf.email_domain_reserve(%L, %L)', v_wa, 'a.b.wolfaceleradora.com')),
    'gestao_sem', pg_temp.err(format('select manywolf.email_domain_reserve(%L, %L)', v_wa, 'news.wolfgestao.com')),
    'gestao_outra_raiz', pg_temp.err(format('select manywolf.email_domain_reserve(%L, %L)', v_wg, 'news.wolfaceleradora.com')),
    'acel_outra_raiz', pg_temp.err(format('select manywolf.email_domain_reserve(%L, %L)', v_wb, 'news.wolfgestao.com')));
  reset role;
  if v_e is distinct from jsonb_build_object(
      'raiz', '22023 Este domínio não está disponível.', 'news', '22023 Este domínio não está disponível.',
      'ab', '22023 Este domínio não está disponível.', 'gestao_sem', '22023 Este domínio não está disponível.',
      'gestao_outra_raiz', '22023 Este domínio não está disponível.',
      'acel_outra_raiz', '22023 Este domínio não está disponível.')
     or exists (select 1 from manywolf.email_domains d where d.workspace_id in (v_wa, v_wb, v_wg)) then
    raise exception 'FALHOU 1a: recusas %', v_e;
  end if;
  set local role authenticated;
  v_got := jsonb_build_object(
    'acel', (select r.status from manywolf.email_domain_reserve(v_wb, 'mail-' || v_tag || '.wolfaceleradora.com') r),
    'gestao', (select r.status from manywolf.email_domain_reserve(v_wg, 'mail-' || v_tag || '.wolfgestao.com') r),
    'parecido', (select r.status from manywolf.email_domain_reserve(v_wa, 'x' || v_tag || 'wolfaceleradora.com') r));
  reset role;
  if v_got is distinct from '{"acel": "creating", "gestao": "creating", "parecido": "creating"}'::jsonb then
    raise exception 'FALHOU 1b: aceitos %', v_got;
  end if;

  -- 2) o que já está cadastrado não muda (só quando o Wolf Gestão está neste banco)
  if exists (select 1 from manywolf.workspaces w where w.id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf') then
    if not exists (select 1 from manywolf.email_domain_root_grants g
                   where g.workspace_id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf' and g.root = 'wolfaceleradora.com')
       or not exists (select 1 from manywolf.email_domain_root_grants g
                      where g.workspace_id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf' and g.root = 'wolfgestao.com')
       or exists (select 1 from manywolf.email_domain_root_grants g
                  where g.root = 'wolfaceleradora.com' and g.workspace_id not in ('aee72acf-eaca-466b-b3b1-3d05c90800cf', v_wb)) then
      raise exception 'FALHOU 2: autorização do Wolf Gestão';
    end if;
    for v_wolf in select d.name, d.status from manywolf.email_domains d
                  where d.workspace_id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf' loop
      if v_wolf.name like '%wolfaceleradora.com' and v_wolf.status is null then
        raise exception 'FALHOU 2: domínio da Wolf sem status';
      end if;
    end loop;
  end if;

  -- 3) reputação com volume mínimo: um workspace liberado por caso, os destinatários pegos hoje
  for v_case in select * from (values (10, 1, 0), (49, 3, 0), (50, 3, 0), (50, 0, 1), (50, 2, 0)) x(n, bounced, complained) loop
    insert into manywolf.workspaces (name) values (v_tag || '_r' || v_case.n || v_case.bounced || v_case.complained)
    returning id into v_ws;
    insert into manywolf.email_send_releases (workspace_id, released_by, released_at, initial_cap)
    values (v_ws, v_u, now(), 100);
    insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status, verified_at)
    values (v_ws, 'r' || v_case.n || v_case.bounced || v_case.complained || '-' || v_tag || '.com.br',
      v_tag || '-r' || v_case.n || v_case.bounced || v_case.complained, 'verified', now()) returning id into v_d;
    insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
    values (v_ws, 'B23c', 'html', '<p>r</p>', '<p>r</p>', 'r', v_u, v_u) returning id into v_t;
    insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, started_at)
    values (v_ws, 'Rep', v_t, 'Assunto', 'sending', now(), now()) returning id into v_c;
    with c as (insert into manywolf.contacts (workspace_id, name, email)
               select v_ws, 'R' || g, 'b23c' || g || '@x.com' from generate_series(1, v_case.n) g returning id, email)
    insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
      position, unsubscribe_token_hash, claimed_at, sent_at)
    select v_c, v_ws, c.id, c.email, 'sent', 1, row_number() over (order by c.id) - 1, md5(c.id::text) || md5(v_tag),
      now(), now() from c;
    update manywolf.email_campaign_recipients r set status = 'bounced'
    where r.id in (select x.id from manywolf.email_campaign_recipients x where x.campaign_id = v_c order by x.id
                   limit v_case.bounced);
    update manywolf.email_campaign_recipients r set status = 'complained'
    where r.id in (select x.id from manywolf.email_campaign_recipients x where x.campaign_id = v_c and x.status = 'sent'
                   order by x.id limit v_case.complained);
    -- a função e a leitura da liberação em comandos separados (o mesmo comando enxerga a foto de antes do update)
    v_txt := coalesce(manywolf.email_reputation_trip(v_ws), 'nao');
    v_got := v_got || jsonb_build_object(v_case.n || '_' || v_case.bounced || '_' || v_case.complained, v_txt || ':'
      || (select coalesce(r.reputation_reason, 'livre') from manywolf.email_send_releases r where r.workspace_id = v_ws));
  end loop;
  if v_got - 'acel' - 'gestao' - 'parecido' is distinct from jsonb_build_object(
       '10_1_0', 'nao:livre', '49_3_0', 'nao:livre', '50_3_0', 'bounce:bounce', '50_0_1', 'complaint:complaint',
       '50_2_0', 'nao:livre') then
    raise exception 'FALHOU 3: reputação %', v_got;
  end if;

  -- 4) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('email_domain_reserve', 'email_reputation_trip')) <> 2
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_reputation_trip' and not p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or has_function_privilege('authenticated', 'manywolf.email_reputation_trip(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.email_reputation_trip(uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.email_domain_root_grants', 'select')
     or has_table_privilege('service_role', 'manywolf.email_domain_root_grants', 'select') then
    raise exception 'FALHOU 4: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B23c: wolfaceleradora.com, news e a.b recusados para quem não tem a raiz; o autorizado aceito; wolfgestao.com igual; nome parecido livre; o cadastrado e a autorização do Wolf Gestão; reputação só com 50 ou mais enviados no dia (10 com 1, 49 com 3 e 50 com 2 não pausam; 50 com 3 devoluções e 50 com 1 reclamação pausam); versões e privilégios (rollback proposital)';
end
$$;
