-- Campanha de grupo: RLS, permissões, Realtime, cron e relatório (B9, 20261228120000). Sem a migration: FALHOU.
-- Depois: o membro lê só as campanhas e etapas do próprio workspace e não escreve direto; o relatório traz etapas,
-- disparo e grupos, votos por opção, votantes e leitura "ativa" na enquete (B9v), e dá P0002 fora do workspace; as 4 RPCs para
-- authenticated (não anon), as internas e o cron para ninguém; uma versão de cada, security definer e search_path
-- vazio; as 2 tabelas na supabase_realtime com REPLICA IDENTITY DEFAULT; o cron mw-wa-campaigns a cada minuto. O
-- usuário é um que já existe em auth.users. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid; v_a2 uuid;
  v_g uuid; v_g2 uuid;
  v_c uuid; v_c2 uuid;
  v_res jsonb;
  v_n int;
  v_err text;
  v_fn text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'viewer');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', null, now(), now()) returning id into v_a2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true) returning id into v_g;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_a2, v_tag || '2@g.us', 'MW teste 2', true) returning id into v_g2;
  -- uma campanha em cada workspace (pelo dono do banco), com uma enquete e um texto
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w, v_a, 'C1', array[v_g]) returning id into v_c;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w2, v_a2, 'C2', array[v_g2]) returning id into v_c2;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, poll_question, poll_options)
  values (v_w, v_c, now() + interval '1 hour', 'poll', 'Qual?', array['A', 'B']);
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
  values (v_w, v_c, now() + interval '2 hours', 'text', 'Oi'), (v_w2, v_c2, now() + interval '1 hour', 'text', 'Oi');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) o membro lê só o próprio workspace e não escreve direto
  set local role authenticated;
  if (select count(*) from manywolf.wa_group_campaigns c where c.id in (v_c, v_c2)) <> 1
     or (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id in (v_c, v_c2)) <> 2
     or (select count(*) from manywolf.wa_group_campaign_steps st where st.workspace_id = v_w2) <> 0 then
    raise exception 'FALHOU 1a: leitura pela RLS';
  end if;
  v_err := null;
  begin
    update manywolf.wa_group_campaigns c set name = 'X' where c.id = v_c;
  exception when insufficient_privilege then v_err := '42501';
  end;
  if v_err is distinct from '42501' then raise exception 'FALHOU 1b: update direto passou'; end if;
  v_err := null;
  begin
    insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
    values (v_w, v_c, now(), 'text', 'X');
  exception when insufficient_privilege then v_err := '42501';
  end;
  if v_err is distinct from '42501' then raise exception 'FALHOU 1c: insert direto passou'; end if;

  -- 2) relatório: etapas na ordem; enquete com votos por opção (em 0), votantes 0 e leitura ativa (B9v); texto com
  -- votos, votantes e leitura null; P0002 fora
  v_res := manywolf.wa_group_campaign_report(v_c);
  v_err := null;
  begin
    perform manywolf.wa_group_campaign_report(v_c2);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_res->>'status' <> 'draft' or jsonb_array_length(v_res->'steps') <> 2
     or v_res->'steps'->0->>'kind' <> 'poll'
     or v_res->'steps'->0->'votos' <> '[{"opcao": "A", "total": 0}, {"opcao": "B", "total": 0}]'::jsonb
     or v_res->'steps'->0->'votantes' <> '0'::jsonb or v_res->'steps'->0->>'leitura' <> 'ativa'
     or v_res->'steps'->1->'votos' <> 'null'::jsonb or v_res->'steps'->1->'votantes' <> 'null'::jsonb
     or v_res->'steps'->1->'leitura' <> 'null'::jsonb
     or v_res->'steps'->0->'groups' <> '[]'::jsonb or v_res->'steps'->0->'broadcast' <> 'null'::jsonb then
    raise exception 'FALHOU 2a: relatório %', v_res;
  end if;
  if v_err is distinct from 'P0002 Campanha não encontrada.' then raise exception 'FALHOU 2b: relatório de fora %', v_err; end if;

  -- 3) permissões e atributos
  foreach v_fn in array array['wa_group_campaign_save(uuid, jsonb, int)', 'wa_group_campaign_schedule(uuid)',
    'wa_group_campaign_control(uuid, text)', 'wa_group_campaign_report(uuid)'] loop
    if not has_function_privilege('authenticated', 'manywolf.' || v_fn, 'execute')
       or has_function_privilege('anon', 'manywolf.' || v_fn, 'execute') then
      raise exception 'FALHOU 3a: grant de %', v_fn;
    end if;
  end loop;
  foreach v_fn in array array['run_wa_group_campaigns()', 'wa_group_step_parts(text, boolean, boolean)',
    'wa_group_poll_problem(text, text[])', 'is_wa_group_campaign_broadcast(uuid)'] loop
    if has_function_privilege('authenticated', 'manywolf.' || v_fn, 'execute')
       or has_function_privilege('anon', 'manywolf.' || v_fn, 'execute')
       or has_function_privilege('service_role', 'manywolf.' || v_fn, 'execute') then
      raise exception 'FALHOU 3b: interna % com grant', v_fn;
    end if;
  end loop;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_schedule',
        'wa_group_campaign_control', 'wa_group_campaign_report', 'run_wa_group_campaigns',
        'is_wa_group_campaign_broadcast', 'claim_wa_group_send', 'list_wa_group_broadcasts',
        'update_wa_group_broadcast', 'pause_wa_group_broadcast', 'resume_wa_group_broadcast',
        'cancel_wa_group_broadcast')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 12 then
    raise exception 'FALHOU 3c: versões, security definer ou search_path';
  end if;
  if not has_function_privilege('service_role', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('authenticated',
       'manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.list_wa_group_broadcasts(uuid, text[], int, timestamptz, uuid)', 'execute')
     or has_table_privilege('anon', 'manywolf.wa_group_campaigns', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_group_campaign_steps', 'select') then
    raise exception 'FALHOU 3d: grants das funções alteradas ou das tabelas';
  end if;

  -- 4) Realtime e cron
  if (select count(*) from pg_catalog.pg_publication_tables t
      where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf'
        and t.tablename in ('wa_group_campaigns', 'wa_group_campaign_steps', 'wa_group_broadcasts')) <> 3
     or exists (select 1 from pg_catalog.pg_class c where c.oid in ('manywolf.wa_group_campaigns'::regclass,
                  'manywolf.wa_group_campaign_steps'::regclass) and c.relreplident <> 'd')
     or not exists (select 1 from pg_catalog.pg_class c where c.oid = 'manywolf.wa_group_campaigns'::regclass
                      and c.relrowsecurity)
     or not exists (select 1 from pg_catalog.pg_class c where c.oid = 'manywolf.wa_group_campaign_steps'::regclass
                      and c.relrowsecurity)
     or (select count(*) from cron.job j where j.jobname = 'mw-wa-campaigns' and j.schedule = '* * * * *'
           and j.command like '%manywolf.run_wa_group_campaigns()%') <> 1 then
    raise exception 'FALHOU 4: Realtime, RLS ou cron';
  end if;

  raise exception 'OK: B9: o membro lê só as campanhas e etapas do próprio workspace e não escreve direto; relatório com etapas, votos por opção, votantes 0 e leitura ativa na enquete e null no texto, P0002 fora; 4 RPCs para authenticated e não anon; internas e cron para ninguém; 12 funções com security definer e search_path vazio; grants das alteradas iguais; tabelas na supabase_realtime com REPLICA IDENTITY DEFAULT e RLS; cron mw-wa-campaigns a cada minuto (rollback proposital)';
end
$$;
