-- Campanha do WhatsApp com até 80 mensagens (B9b, 20270131120000). Antes dela: PENDENTE. Depois:
-- 1) pela wa_group_campaign_save (a da tela): 80 etapas salvam; 81 recusam com "A campanha pode ter até 80
--    mensagens." (22023) e nada muda; 30 continuam salvando;
-- 2) pela wa_group_campaign_save_as (a da IA, ator explícito): 81 recusam com o mesmo texto; 80 salvam;
-- 3) 1 versão da save_as e da save, SECURITY DEFINER, search_path vazio; a pública continua chamando a save_as.
-- Montagem como postgres; a tela como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w uuid; v_a uuid; v_g uuid;
  v_c uuid;
  v_res jsonb;
  v_err text;
  v_at timestamptz := date_trunc('minute', now()) + interval '1 day';
  c_max constant text := '22023 A campanha pode ter até 80 mensagens.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_save_as' and p.prosrc like '%B9b%') then
    raise exception 'PENDENTE: campanha com até 80 mensagens ainda não aplicada (antes da 20270131120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.payload(p_w uuid, p_a uuid, p_g uuid, p_at timestamptz, p_n int) returns jsonb language sql as $f$
    select jsonb_build_object('workspace_id', p_w, 'wa_account_id', p_a, 'name', 'Lançamento', 'group_ids',
      jsonb_build_array(p_g), 'steps', (select jsonb_agg(jsonb_build_object('send_at', p_at + n * interval '1 minute',
        'kind', 'text', 'body', 'Mensagem ' || n) order by n) from generate_series(1, p_n) n))
  $f$;
  create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;
  insert into manywolf.workspaces (name) values (v_tag) returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000041', now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'G1', true) returning id into v_g;

  -- 1) a tela: 80 salvam; 81 recusam sem mudar nada; 30 continuam salvando
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_res := manywolf.wa_group_campaign_save(null, pg_temp.payload(v_w, v_a, v_g, v_at, 80), null);
  v_c := (v_res->>'campaign_id')::uuid;
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %L::jsonb, 1)', v_c,
    pg_temp.payload(v_w, v_a, v_g, v_at, 81)::text));
  reset role;
  if (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c) <> 80
     or v_err is distinct from c_max
     or (select c.draft_revision from manywolf.wa_group_campaigns c where c.id = v_c) <> 1 then
    raise exception 'FALHOU 1a: 80 etapas ou a recusa das 81 (% etapas, %)',
      (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c), v_err;
  end if;
  set local role authenticated;
  v_res := manywolf.wa_group_campaign_save(v_c, pg_temp.payload(v_w, v_a, v_g, v_at, 30), 1);
  reset role;
  if (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c) <> 30
     or (v_res->>'draft_revision')::int <> 2 then
    raise exception 'FALHOU 1b: 30 etapas não salvaram %', v_res;
  end if;

  -- 2) a save_as (sem sessão, como a IA): 81 recusam com o mesmo texto; 80 salvam
  perform set_config('request.jwt.claims', '', true);
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_save_as(%L, null, %L::jsonb, null)', v_u,
    pg_temp.payload(v_w, v_a, v_g, v_at, 81)::text));
  v_res := manywolf.wa_group_campaign_save_as(v_u, null, pg_temp.payload(v_w, v_a, v_g, v_at, 80), null);
  if v_err is distinct from c_max
     or (select count(*) from manywolf.wa_group_campaign_steps st
         where st.campaign_id = (v_res->>'campaign_id')::uuid) <> 80 then
    raise exception 'FALHOU 2: save_as com 81 ou 80 (%)', v_err;
  end if;

  -- 3) versões, atributos e a pública chamando a save_as
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_save_as')) <> 2
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_save_as')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_save'
                      and p.prosrc like '%manywolf.wa_group_campaign_save_as(auth.uid(), p_campaign_id, p_payload, p_draft_revision)%')
     or has_function_privilege('authenticated', 'manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, integer)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_group_campaign_save(uuid, jsonb, integer)', 'execute') then
    raise exception 'FALHOU 3: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B9b: 80 etapas salvam pela tela e pela save_as; 81 recusam com "A campanha pode ter até 80 mensagens." sem mudar nada; 30 continuam salvando; versões e privilégios (rollback proposital)';
end
$$;
