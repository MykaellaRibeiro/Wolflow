-- Arquivar campanha de grupo (B9a, 20270109120000). Antes dela: PENDENTE. Depois: wa_group_campaign_archive arquiva
-- draft, done e canceled (archived_at, draft_revision + 1, status igual) e recusa scheduled, running e paused com 22023
-- "Cancele a campanha antes de apagar."; repetir em arquivada devolve o atual sem somar; P0002 de fora, inexistente e
-- nulo; 42501 de viewer e agent (antes do 22023); editor arquiva; save, schedule e control em arquivada dão P0002
-- antes de qualquer outra checagem; o relatório da arquivada continua; o cron não cria disparo de arquivada; coluna e
-- privilégios. O usuário é um que já existe em auth.users. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid; v_a2 uuid;
  v_g uuid; v_g2 uuid;
  v_c record;
  v_ids uuid[] := '{}';
  v_out uuid;
  v_res jsonb;
  v_err text;
  v_txt text;
  v_rev int;
  v_at timestamptz;
  c_nf constant text := 'P0002 Campanha não encontrada.';
  c_role constant text := '42501 Só admin e editor podem gerenciar disparos.';
  c_live constant text := '22023 Cancele a campanha antes de apagar.';
begin
  if to_regprocedure('manywolf.wa_group_campaign_archive(uuid)') is null then
    raise exception 'PENDENTE: arquivar campanha ainda não aplicado (antes da 20270109120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', null, now(), now()) returning id into v_a2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, true, false) returning id into v_g;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_a2, v_tag || '2@g.us', 'MW teste 2', true) returning id into v_g2;
  -- 1 campanha por status em w (nomes = status; draft2 e draft3 para os papéis), cada uma com 1 etapa de texto que
  -- vence agora (o cron a pegaria se a campanha rodasse); 1 campanha em w2
  for v_txt in select unnest(array['draft', 'done', 'canceled', 'scheduled', 'running', 'paused', 'draft2', 'draft3']) loop
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
    values (v_w, v_a, v_txt, array[v_g], regexp_replace(v_txt, '[0-9]$', '')) returning id into v_out;
    insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
    values (v_w, v_out, now() + interval '1 minute', 'text', 'Oi');
    v_ids := v_ids || v_out;
  end loop;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w2, v_a2, 'fora', array[v_g2]) returning id into v_out;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) arquiva draft, done e canceled: archived_at, draft_revision + 1, status igual; a resposta é a da tabela
  for v_c in select c.id, c.name, c.status, c.draft_revision from manywolf.wa_group_campaigns c
             where c.id = any (v_ids) and c.name in ('draft', 'done', 'canceled') order by c.name loop
    v_res := manywolf.wa_group_campaign_archive(v_c.id);
    if v_res <> jsonb_build_object('status', v_c.status, 'draft_revision', v_c.draft_revision + 1)
       or (select c.status || ':' || c.draft_revision || ':' || (c.archived_at is not null)
           from manywolf.wa_group_campaigns c where c.id = v_c.id)
          <> v_c.status || ':' || (v_c.draft_revision + 1) || ':true' then
      raise exception 'FALHOU 1: arquivar % deu %', v_c.name, v_res;
    end if;
  end loop;

  -- 2) repetir em arquivada devolve o atual, sem somar e sem mexer no archived_at
  select c.id, c.draft_revision, c.archived_at into v_c from manywolf.wa_group_campaigns c
  where c.id = any (v_ids) and c.name = 'done';
  v_res := manywolf.wa_group_campaign_archive(v_c.id);
  if v_res <> jsonb_build_object('status', 'done', 'draft_revision', v_c.draft_revision)
     or (select c.draft_revision from manywolf.wa_group_campaigns c where c.id = v_c.id) <> v_c.draft_revision
     or (select c.archived_at from manywolf.wa_group_campaigns c where c.id = v_c.id) <> v_c.archived_at then
    raise exception 'FALHOU 2: repetir somou ou mudou: %', v_res;
  end if;

  -- 3) scheduled, running e paused recusam com o texto; nada muda
  for v_c in select c.id, c.name, c.draft_revision from manywolf.wa_group_campaigns c
             where c.id = any (v_ids) and c.name in ('scheduled', 'running', 'paused') order by c.name loop
    v_err := pg_temp.err(format('select manywolf.wa_group_campaign_archive(%L)', v_c.id));
    if v_err is distinct from c_live
       or (select c.archived_at is null and c.draft_revision = v_c.draft_revision and c.status = v_c.name
           from manywolf.wa_group_campaigns c where c.id = v_c.id) is not true then
      raise exception 'FALHOU 3: arquivar % deu %', v_c.name, v_err;
    end if;
  end loop;

  -- 4) P0002: de outro workspace, inexistente e nulo
  if pg_temp.err(format('select manywolf.wa_group_campaign_archive(%L)', v_out)) is distinct from c_nf
     or pg_temp.err(format('select manywolf.wa_group_campaign_archive(%L)', gen_random_uuid())) is distinct from c_nf
     or pg_temp.err('select manywolf.wa_group_campaign_archive(null)') is distinct from c_nf
     or (select c.archived_at from manywolf.wa_group_campaigns c where c.id = v_out) is not null then
    raise exception 'FALHOU 4: P0002 de fora, inexistente ou nulo';
  end if;

  -- 5) viewer e agent: 42501 (antes do 22023 e depois do P0002); editor arquiva
  foreach v_txt in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w and m.user_id = v_user;
    if pg_temp.err(format('select manywolf.wa_group_campaign_archive(%L)', v_ids[7])) is distinct from c_role
       or pg_temp.err(format('select manywolf.wa_group_campaign_archive(%L)', v_ids[4])) is distinct from c_role
       or pg_temp.err(format('select manywolf.wa_group_campaign_archive(%L)', v_out)) is distinct from c_nf
       or (select c.archived_at from manywolf.wa_group_campaigns c where c.id = v_ids[7]) is not null then
      raise exception 'FALHOU 5a: % arquivou ou deu outro erro', v_txt;
    end if;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_user;
  v_res := manywolf.wa_group_campaign_archive(v_ids[8]);
  if v_res->>'status' <> 'draft' or (select c.archived_at from manywolf.wa_group_campaigns c where c.id = v_ids[8]) is null then
    raise exception 'FALHOU 5b: editor não arquivou %', v_res;
  end if;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w and m.user_id = v_user;

  -- 6) save, schedule e control em arquivada: P0002 antes de qualquer outra checagem (payload fora do formato,
  -- revisão velha, ação desconhecida); nada muda
  select c.id, c.draft_revision into v_c from manywolf.wa_group_campaigns c where c.id = v_ids[1];
  v_rev := v_c.draft_revision;
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %L::jsonb, %s)', v_c.id,
    jsonb_build_object('wa_account_id', v_a, 'name', 'Novo', 'group_ids', jsonb_build_array(v_g), 'steps',
      jsonb_build_array(jsonb_build_object('send_at', now() + interval '1 hour', 'kind', 'text', 'body', 'X'))), v_rev));
  if v_err is distinct from c_nf then raise exception 'FALHOU 6a: save em arquivada %', v_err; end if;
  if pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, null, 1)', v_c.id)) is distinct from c_nf
     or pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %L::jsonb, %s)', v_c.id, '{}', v_rev - 1))
          is distinct from c_nf then
    raise exception 'FALHOU 6b: save em arquivada com payload ou revisão errados';
  end if;
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_schedule(%L)', v_c.id));
  if v_err is distinct from c_nf then raise exception 'FALHOU 6c: schedule em arquivada %', v_err; end if;
  foreach v_txt in array array['pause', 'resume', 'cancel', 'stop'] loop
    v_err := pg_temp.err(format('select manywolf.wa_group_campaign_control(%L, %L)', v_ids[3], v_txt));
    if v_err is distinct from c_nf then raise exception 'FALHOU 6d: control % em arquivada %', v_txt, v_err; end if;
  end loop;
  if (select string_agg(c.name || ':' || c.status || ':' || c.draft_revision, ',' order by c.name)
      from manywolf.wa_group_campaigns c where c.id in (v_ids[1], v_ids[3]))
     <> 'canceled:canceled:2,draft:draft:' || v_rev
     or (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id = v_ids[1] and st.body = 'Oi') <> 1 then
    raise exception 'FALHOU 6e: a arquivada mudou';
  end if;
  -- a não arquivada continua: save e schedule no draft2... (o draft2 ficou sem arquivar no 5a)
  v_res := manywolf.wa_group_campaign_save(v_ids[7], jsonb_build_object('wa_account_id', v_a, 'name', 'draft2',
    'group_ids', jsonb_build_array(v_g), 'steps',
    jsonb_build_array(jsonb_build_object('send_at', now() + interval '1 hour', 'kind', 'text', 'body', 'X'))), 1);
  if (v_res->>'draft_revision')::int <> 2
     or manywolf.wa_group_campaign_schedule(v_ids[7])->>'status' <> 'scheduled'
     or manywolf.wa_group_campaign_control(v_ids[7], 'cancel')->>'status' <> 'canceled' then
    raise exception 'FALHOU 6f: campanha não arquivada %', v_res;
  end if;

  -- 7) relatório da arquivada continua (status, etapa)
  v_res := manywolf.wa_group_campaign_report(v_ids[2]);
  if v_res->>'status' <> 'done' or jsonb_array_length(v_res->'steps') <> 1 or v_res->'steps'->0->>'body' <> 'Oi' then
    raise exception 'FALHOU 7: relatório da arquivada %', v_res;
  end if;

  -- 8) cron: nenhuma etapa das arquivadas ganha disparo (mesmo vencendo agora)
  perform manywolf.run_wa_group_campaigns();
  if exists (select 1 from manywolf.wa_group_campaign_steps st join manywolf.wa_group_campaigns c on c.id = st.campaign_id
             where c.id = any (v_ids) and c.archived_at is not null and (st.broadcast_id is not null or st.status <> 'pending')) then
    raise exception 'FALHOU 8: o cron mexeu em etapa de campanha arquivada';
  end if;

  -- 9) leitura da coluna pelo membro (RLS), coluna e privilégios
  set local role authenticated;
  if (select count(*) from manywolf.wa_group_campaigns c where c.id = any (v_ids) and c.archived_at is not null) <> 4
     or (select count(*) from manywolf.wa_group_campaigns c where c.id = v_out) <> 0 then
    reset role;
    raise exception 'FALHOU 9a: leitura do archived_at pela RLS';
  end if;
  reset role;
  if (select c.data_type || ':' || c.is_nullable || ':' || coalesce(c.column_default, '-')
      from information_schema.columns c
      where c.table_schema = 'manywolf' and c.table_name = 'wa_group_campaigns' and c.column_name = 'archived_at')
       is distinct from 'timestamp with time zone:YES:-'
     or not has_column_privilege('authenticated', 'manywolf.wa_group_campaigns', 'archived_at', 'select')
     or has_column_privilege('anon', 'manywolf.wa_group_campaigns', 'archived_at', 'select')
     or has_column_privilege('authenticated', 'manywolf.wa_group_campaigns', 'archived_at', 'update') then
    raise exception 'FALHOU 9b: coluna archived_at';
  end if;
  foreach v_txt in array array['wa_group_campaign_archive(uuid)', 'wa_group_campaign_save(uuid, jsonb, int)',
    'wa_group_campaign_schedule(uuid)', 'wa_group_campaign_control(uuid, text)'] loop
    if not has_function_privilege('authenticated', 'manywolf.' || v_txt, 'execute')
       or has_function_privilege('anon', 'manywolf.' || v_txt, 'execute')
       or has_function_privilege('service_role', 'manywolf.' || v_txt, 'execute') then
      raise exception 'FALHOU 9c: grant de %', v_txt;
    end if;
  end loop;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_archive', 'wa_group_campaign_save',
        'wa_group_campaign_schedule', 'wa_group_campaign_control')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 4
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_archive', 'wa_group_campaign_save',
           'wa_group_campaign_schedule', 'wa_group_campaign_control')) <> 4
     or (select pg_catalog.format_type(p.prorettype, null) from pg_catalog.pg_proc p
         where p.oid = 'manywolf.wa_group_campaign_archive(uuid)'::regprocedure) <> 'jsonb' then
    raise exception 'FALHOU 9d: versões, security definer, search_path ou retorno';
  end if;

  raise exception 'OK: B9a: arquiva draft, done e canceled (archived_at, draft_revision + 1, status igual) e recusa scheduled, running e paused com "Cancele a campanha antes de apagar."; repetir devolve o atual sem somar; P0002 de fora, inexistente e nulo; 42501 de viewer e agent; editor arquiva; save, schedule e control em arquivada P0002 antes de tudo; a não arquivada continua; relatório da arquivada; cron sem disparo de arquivada; coluna legível pelo membro, privilégios e 1 versão de cada (rollback proposital)';
end
$$;
