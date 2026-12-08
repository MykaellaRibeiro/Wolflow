-- Relatório dos grupos (B4.2e4, 20261114120000). Antes dela: PENDENTE. Depois: cada papel lê o próprio workspace
-- (P0002 fora dele e nulo); grupo de outro workspace, de conta removida, inexistente ou nulo P0002; período e lista com
-- o texto exato (92 dias passa, 93 não); entradas e saídas por dia no fuso do workspace (borda da meia-noite), só por
-- evento, sem a base e sem o número da conta; membros presentes e base; ordem dos grupos; nenhum telefone, jid ou
-- contato na resposta (iscas); permissões. Cada chamada num comando e a leitura no seguinte. O usuário é um que já
-- existe em auth.users. Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  -- telefones de fixture obviamente fictícios (DDD 00 não existe), sorteados até não existirem em wa_accounts
  v_phone text;
  v_phone2 text;
  v_phone3 text;
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a uuid; v_r uuid; v_x uuid;
  v_g1 uuid; v_g2 uuid; v_gr uuid; v_gx uuid;
  v_res jsonb;
  v_txt text;
  v_err text;
  v_many uuid[];
  v_tmp uuid;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_group_report') then
    raise exception 'PENDENTE: relatório dos grupos ainda não aplicado (antes da 20261114120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  loop
    v_phone2 := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when v_phone2 <> v_phone and not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone2);
  end loop;
  loop
    v_phone3 := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when v_phone3 not in (v_phone, v_phone2)
      and not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone3);
  end loop;

  -- 0) w1 (o usuário é admin; fuso de São Paulo, UTC-3) com a conta A (grupos "Grupo B" e "Grupo A") e a conta R
  -- removida (grupo GR); w2 sem o usuário (conta X, grupo GX)
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Sao_Paulo') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, status_event_at, removed_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', v_phone3, now(), now()) returning id into v_r;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone2, now(), now()) returning id into v_x;
  -- "Grupo B" com o menor id: a ordem pelo nome nunca coincide com a ordem pelo id
  v_g1 := gen_random_uuid();
  v_g2 := gen_random_uuid();
  if v_g2 < v_g1 then v_tmp := v_g1; v_g1 := v_g2; v_g2 := v_tmp; end if;
  insert into manywolf.wa_groups (id, workspace_id, wa_account_id, group_jid, subject)
  values (v_g1, v_w1, v_a, v_tag || '1@g.us', 'Grupo B');
  insert into manywolf.wa_groups (id, workspace_id, wa_account_id, group_jid, subject)
  values (v_g2, v_w1, v_a, v_tag || '2@g.us', 'Grupo A');
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject)
  values (v_w1, v_r, v_tag || 'r@g.us', 'Grupo removido') returning id into v_gr;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject)
  values (v_w2, v_x, v_tag || 'x@g.us', 'Grupo X') returning id into v_gx;
  -- membros: em g1, p1 presente e base, p2 presente (entrou por evento), p3 saiu, o número da conta presente e base;
  -- em g2, p4 presente; em GR e GX, um presente cada
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, joined_at, left_at,
    changed_at, is_base)
  values
    (v_w1, v_g1, v_tag || 'p1@s.whatsapp.net', '5500900000001', null, null, now(), true),
    (v_w1, v_g1, v_tag || 'p2@s.whatsapp.net', '5500900000002', now(), null, now(), false),
    (v_w1, v_g1, v_tag || 'p3@s.whatsapp.net', '5500900000003', null, now(), now(), true),
    (v_w1, v_g1, v_tag || 'self@s.whatsapp.net', v_phone, null, null, now(), true),
    (v_w1, v_g2, v_tag || 'p4@s.whatsapp.net', '5500900000004', null, null, now(), true),
    (v_w1, v_gr, v_tag || 'pr@s.whatsapp.net', '5500900000005', null, null, now(), true),
    (v_w2, v_gx, v_tag || 'px@s.whatsapp.net', '5500900000006', null, null, now(), true);
  -- eventos em g1 (São Paulo = UTC-3): p2 entra 10/10 02:30 UTC (dia 09 em SP); p5 entra 10/10 12:00 UTC (dia 10); p3 sai
  -- 10/10 13:00 UTC (dia 10); o número da conta entra no dia 10 (fora); antes do período 09/10 02:59 UTC (dia 08 em SP)
  -- e depois dele 12/10 03:30 UTC (dia 12 em SP); em GR e GX, uma entrada cada no dia 10
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action,
    occurred_at)
  values
    (v_w1, v_g1, 900000001, v_tag || 'p2@s.whatsapp.net', '5500900000002', 'add', '2026-10-10 02:30:00+00'),
    (v_w1, v_g1, 900000002, v_tag || 'p5@s.whatsapp.net', '5500900000007', 'add', '2026-10-10 12:00:00+00'),
    (v_w1, v_g1, 900000003, v_tag || 'p3@s.whatsapp.net', '5500900000003', 'remove', '2026-10-10 13:00:00+00'),
    (v_w1, v_g1, 900000004, v_tag || 'self@s.whatsapp.net', v_phone, 'add', '2026-10-10 14:00:00+00'),
    (v_w1, v_g1, 900000005, v_tag || 'p8@s.whatsapp.net', '5500900000008', 'add', '2026-10-09 02:59:00+00'),
    (v_w1, v_g1, 900000006, v_tag || 'p9@s.whatsapp.net', '5500900000009', 'add', '2026-10-12 03:30:00+00'),
    (v_w1, v_gr, 900000007, v_tag || 'pr@s.whatsapp.net', '5500900000005', 'add', '2026-10-10 12:00:00+00'),
    (v_w2, v_gx, 900000008, v_tag || 'px@s.whatsapp.net', '5500900000006', 'add', '2026-10-10 12:00:00+00');

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) cada papel lê: grupos das contas não removidas, em ordem de nome; contagens por dia no fuso, sem base e sem o
  -- número da conta; membros presentes e base
  foreach v_txt in array array['admin', 'editor', 'agent', 'viewer'] loop
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    v_res := manywolf.wa_group_report(v_w1, '2026-10-09', '2026-10-11');
    reset role;
    if v_res->>'timezone' <> 'America/Sao_Paulo' or v_res->>'from' <> '2026-10-09' or v_res->>'to' <> '2026-10-11'
       or jsonb_array_length(v_res->'groups') <> 2
       or v_res->'groups'->0 is distinct from jsonb_build_object('group_id', v_g2, 'wa_account_id', v_a,
            'subject', 'Grupo A', 'members_now', 1, 'base_members', 1, 'joins', 0, 'leaves', 0, 'days', '[]'::jsonb)
       or v_res->'groups'->1 is distinct from jsonb_build_object('group_id', v_g1, 'wa_account_id', v_a,
            'subject', 'Grupo B', 'members_now', 2, 'base_members', 1, 'joins', 2, 'leaves', 1,
            'days', jsonb_build_array(jsonb_build_object('day', '2026-10-09', 'joins', 1, 'leaves', 0),
                                      jsonb_build_object('day', '2026-10-10', 'joins', 1, 'leaves', 1))) then
      raise exception 'FALHOU 1 (%): %', v_txt, v_res;
    end if;
  end loop;

  -- 2) lista de grupos: só g1; os dias fora do período não entram (8 e 12 em SP)
  set local role authenticated;
  v_res := manywolf.wa_group_report(v_w1, '2026-10-08', '2026-10-12', array[v_g1]);
  reset role;
  if jsonb_array_length(v_res->'groups') <> 1 or (v_res->'groups'->0->>'joins')::int <> 4
     or (select string_agg(d->>'day', ',' order by d->>'day') from jsonb_array_elements(v_res->'groups'->0->'days') d)
        <> '2026-10-08,2026-10-09,2026-10-10,2026-10-12' then
    raise exception 'FALHOU 2: %', v_res;
  end if;

  -- 3) P0002: workspace sem o usuário e nulo; grupo de outro workspace, de conta removida, inexistente e nulo
  set local role authenticated;
  foreach v_txt in array array['w2', 'nulo'] loop
    v_err := null;
    begin
      perform manywolf.wa_group_report(case v_txt when 'w2' then v_w2 end, '2026-10-09', '2026-10-11');
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Workspace não encontrado.' then raise exception 'FALHOU 3a (%): %', v_txt, v_err; end if;
  end loop;
  foreach v_txt in array array['w2', 'removida', 'inexistente', 'nulo'] loop
    v_err := null;
    begin
      perform manywolf.wa_group_report(v_w1, '2026-10-09', '2026-10-11',
        array[case v_txt when 'w2' then v_gx when 'removida' then v_gr when 'inexistente' then gen_random_uuid() end]);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Grupo não encontrado.' then raise exception 'FALHOU 3b (%): %', v_txt, v_err; end if;
  end loop;

  -- 4) 22023: período nulo, invertido e de 93 dias; lista vazia e de 501; 92 dias passa
  select array_agg(v_g1) into v_many from generate_series(1, 501);
  foreach v_txt in array array['de_nulo', 'ate_nulo', 'invertido', '93', 'vazia', '501'] loop
    v_err := null;
    begin
      perform manywolf.wa_group_report(v_w1,
        case v_txt when 'de_nulo' then null when '93' then '2026-01-01' else '2026-10-09' end::date,
        case v_txt when 'ate_nulo' then null when 'invertido' then '2026-10-08' when '93' then '2026-04-03'
          else '2026-10-11' end::date,
        case v_txt when 'vazia' then '{}'::uuid[] when '501' then v_many end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from (case when v_txt in ('vazia', '501') then '22023 Escolha de 1 a 500 grupos.'
                                    else '22023 Escolha um período de 1 a 92 dias.' end) then
      raise exception 'FALHOU 4 (%): %', v_txt, v_err;
    end if;
  end loop;
  v_res := manywolf.wa_group_report(v_w1, '2026-01-01', '2026-04-02');
  reset role;
  if jsonb_array_length(v_res->'groups') <> 2 then raise exception 'FALHOU 4: 92 dias %', v_res; end if;

  -- 5) nada de telefone, jid, contato ou evento na resposta (iscas)
  set local role authenticated;
  v_res := manywolf.wa_group_report(v_w1, '2026-10-08', '2026-10-12');
  reset role;
  foreach v_txt in array array[v_phone, '5500900000', v_tag, '@s.whatsapp.net', '@g.us', 'phone', 'jid', 'contact',
    '900000001', 'webhook'] loop
    if position(v_txt in v_res::text) > 0 then raise exception 'FALHOU 5: "%" na resposta', v_txt; end if;
  end loop;

  -- 6) permissões
  if not has_function_privilege('authenticated', 'manywolf.wa_group_report(uuid, date, date, uuid[])', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_group_report(uuid, date, date, uuid[])', 'execute') then
    raise exception 'FALHOU 6: permissões';
  end if;

  raise exception 'OK: B4.2e4: admin, editor, agent e viewer leem o relatório do próprio workspace; grupos das contas não removidas em ordem de nome; entradas e saídas por dia no fuso do workspace com a borda da meia-noite, só por evento, sem a base e sem o número da conta; membros presentes e base; lista de grupos e dias fora do período; P0002 para workspace de fora e nulo e para grupo de fora, de conta removida, inexistente e nulo; 22023 com o texto exato para período nulo, invertido e de 93 dias e lista vazia e de 501; 92 dias passa; sem telefone, jid, contato ou evento na resposta; permissões (rollback proposital)';
end
$$;
