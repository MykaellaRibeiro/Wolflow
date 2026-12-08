-- Campanha da B9 com grupo automático (B19c, 20270134120000). Antes dela: PENDENTE. Depois:
-- a) save: rotation_id de outro número 22023 "O grupo automático precisa ser do mesmo número da campanha."; de outro
--    workspace, inexistente ou fora do formato P0002 "Grupo automático não encontrado." (nada salvo); trocar o número
--    da campanha com o vínculo do número antigo 22023; do mesmo número salva; sem a chave limpa; o relatório devolve;
-- b) cron: a etapa junta à lista salva os grupos current e full do grupo automático que não estão nela, pela posição
--    (ready, broken, sem grupo e grupo de outro número ficam de fora); group_ids não muda; etapa que já tem disparo não
--    muda e a próxima pega o grupo novo; campanha sem vínculo como antes;
-- c) teto de 50: os que passam ficam de fora, com 1 aviso wa_campaign_group_limit; lista de 50 não ganha nenhum;
-- d) apagar o grupo automático só limpa o vínculo; e) versões e privilégios.
-- Montagem e cron como postgres; a tela como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid; v_b uuid; v_a2 uuid;
  v_g uuid[] := '{}'; v_l uuid[] := '{}'; v_x uuid[] := '{}';
  v_gb uuid;
  v_rot uuid; v_rot_b uuid; v_rot_w2 uuid; v_rot_big uuid;
  v_c uuid; v_c2 uuid; v_c3 uuid; v_c4 uuid;
  v_r jsonb; v_e text; v_bad text; v_rev int;
  v_at timestamptz := date_trunc('minute', now()) + interval '1 day';
  i int;
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'manywolf' and table_name = 'wa_group_campaigns' and column_name = 'rotation_id') then
    raise exception 'PENDENTE: campanha com grupo automático ainda não aplicada (antes da 20270134120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.acc(p_ws uuid) returns uuid language plpgsql as $f$
  declare v_id uuid;
  begin
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (p_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected',
      '5599' || lpad((floor(random() * 1e9))::bigint::text, 9, '0'), now(), now())
    returning id into v_id;
    return v_id;
  end
  $f$;
  create function pg_temp.grp(p_ws uuid, p_acc uuid, p_name text) returns uuid language plpgsql as $f$
  declare v_id uuid;
  begin
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
    values (p_ws, p_acc, gen_random_uuid() || '@g.us', 'MW teste ' || p_name, true, true, false) returning id into v_id;
    return v_id;
  end
  $f$;
  create function pg_temp.rg(p_rot uuid, p_pos int, p_group uuid, p_state text) returns void language sql as $f$
    insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, group_id, state)
    select r.workspace_id, r.id, r.wa_account_id, p_pos, r.name_base || ' ' || p_pos, p_group, p_state
    from manywolf.wa_rotations r where r.id = p_rot
  $f$;
  -- disparo da etapa: os grupos na ordem das partes de texto, como "G1,G2,..." (pelo nome sem o prefixo)
  create function pg_temp.sent_to(p_campaign uuid, p_body text) returns text language sql as $f$
    select string_agg(replace(g.subject, 'MW teste ', ''), ',' order by s.position)
    from manywolf.wa_group_campaign_steps st
    join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.part = 'text'
    join manywolf.wa_groups g on g.id = s.group_id
    where st.campaign_id = p_campaign and st.body = p_body
  $f$;
  create function pg_temp.payload(p_w uuid, p_a uuid, p_groups uuid[], p_at timestamptz) returns jsonb language sql as $f$
    select jsonb_build_object('workspace_id', p_w, 'wa_account_id', p_a, 'name', 'MW teste rotação',
      'group_ids', to_jsonb(p_groups), 'steps', jsonb_build_array(
        jsonb_build_object('send_at', p_at, 'kind', 'text', 'body', 'E1'),
        jsonb_build_object('send_at', p_at + interval '1 hour', 'kind', 'text', 'body', 'E2')))
  $f$;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  v_a := pg_temp.acc(v_w);
  v_b := pg_temp.acc(v_w);
  v_a2 := pg_temp.acc(v_w2);
  for i in 1..8 loop v_g := v_g || pg_temp.grp(v_w, v_a, 'G' || i); end loop;
  v_gb := pg_temp.grp(v_w, v_b, 'B1');
  for i in 1..49 loop v_l := v_l || pg_temp.grp(v_w, v_a, 'L' || i); end loop;
  for i in 1..3 loop v_x := v_x || pg_temp.grp(v_w, v_a, 'X' || i); end loop;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_a, 'MW teste Turma', manywolf.wa_rotation_code()) returning id into v_rot;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_b, 'MW teste Outro', manywolf.wa_rotation_code()) returning id into v_rot_b;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w2, v_a2, 'MW teste W2', manywolf.wa_rotation_code()) returning id into v_rot_w2;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_a, 'MW teste Grande', manywolf.wa_rotation_code()) returning id into v_rot_big;
  -- grupo automático: G1 (já na lista) full; G3 full na posição 5, inserido antes de G4 current na posição 2; G5 ready;
  -- G6 broken; um grupo de outro número em current; uma posição current sem grupo
  perform pg_temp.rg(v_rot, 1, v_g[1], 'full');
  perform pg_temp.rg(v_rot, 5, v_g[3], 'full');
  perform pg_temp.rg(v_rot, 2, v_g[4], 'current');
  perform pg_temp.rg(v_rot, 3, v_g[5], 'ready');
  perform pg_temp.rg(v_rot, 4, v_g[6], 'broken');
  perform pg_temp.rg(v_rot, 6, v_gb, 'current');
  perform pg_temp.rg(v_rot, 7, null, 'current');
  perform pg_temp.rg(v_rot_big, 3, v_x[3], 'current');
  perform pg_temp.rg(v_rot_big, 1, v_x[1], 'full');
  perform pg_temp.rg(v_rot_big, 2, v_x[2], 'full');

  -- a) save pela tela
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  foreach v_bad in array array[v_rot_b::text, v_rot_w2::text, gen_random_uuid()::text, 'abc'] loop
    begin
      perform manywolf.wa_group_campaign_save(null, pg_temp.payload(v_w, v_a, v_g[1:2], v_at)
        || jsonb_build_object('rotation_id', v_bad), null);
      v_e := v_e || 'aceito|';
    exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|';
    end;
  end loop;
  v_r := manywolf.wa_group_campaign_save(null, pg_temp.payload(v_w, v_a, v_g[1:2], v_at)
    || jsonb_build_object('rotation_id', v_rot), null);
  v_c := (v_r->>'campaign_id')::uuid;
  v_rev := (v_r->>'draft_revision')::int;
  begin
    perform manywolf.wa_group_campaign_save(v_c, jsonb_build_object('wa_account_id', v_b, 'name', 'MW teste rotação',
      'group_ids', jsonb_build_array(v_gb), 'steps', '[]'::jsonb, 'rotation_id', v_rot), v_rev);
    v_bad := 'aceito';
  exception when others then v_bad := sqlstate || ' ' || sqlerrm;
  end;
  v_r := manywolf.wa_group_campaign_report(v_c);
  reset role;
  if v_e is distinct from '22023 O grupo automático precisa ser do mesmo número da campanha.|'
       || repeat('P0002 Grupo automático não encontrado.|', 3)
     or (select count(*) from manywolf.wa_group_campaigns c where c.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU a1: vínculo recusado: %', v_e;
  end if;
  if v_bad is distinct from '22023 O grupo automático precisa ser do mesmo número da campanha.' then
    raise exception 'FALHOU a2: trocar o número com o vínculo do antigo: %', v_bad;
  end if;
  if (select c.rotation_id from manywolf.wa_group_campaigns c where c.id = v_c) is distinct from v_rot
     or v_r->>'rotation_id' is distinct from v_rot::text then
    raise exception 'FALHOU a3: vínculo salvo e no relatório: %', v_r->>'rotation_id';
  end if;
  set local role authenticated;
  v_r := manywolf.wa_group_campaign_save(v_c, pg_temp.payload(v_w, v_a, v_g[1:2], v_at) - 'workspace_id', v_rev);
  v_bad := (select c.rotation_id::text from manywolf.wa_group_campaigns c where c.id = v_c);
  v_r := manywolf.wa_group_campaign_save(v_c, pg_temp.payload(v_w, v_a, v_g[1:2], v_at) - 'workspace_id'
    || jsonb_build_object('rotation_id', v_rot), (v_r->>'draft_revision')::int);
  v_c2 := (manywolf.wa_group_campaign_save(null, pg_temp.payload(v_w, v_a, v_g[1:2], v_at), null)->>'campaign_id')::uuid;
  v_c3 := (manywolf.wa_group_campaign_save(null, pg_temp.payload(v_w, v_a, v_l, v_at)
    || jsonb_build_object('rotation_id', v_rot_big), null)->>'campaign_id')::uuid;
  v_c4 := (manywolf.wa_group_campaign_save(null, pg_temp.payload(v_w, v_a, v_l || v_g[8], v_at)
    || jsonb_build_object('rotation_id', v_rot_big), null)->>'campaign_id')::uuid;
  reset role;
  if v_bad is not null or (select c.rotation_id from manywolf.wa_group_campaigns c where c.id = v_c) is distinct from v_rot
     or (select c.rotation_id from manywolf.wa_group_campaigns c where c.id = v_c2) is not null then
    raise exception 'FALHOU a4: sem a chave não limpou (%), ou não voltou', v_bad;
  end if;

  -- b) cron: E1 vence agora; E2 depois
  update manywolf.wa_group_campaigns c set status = 'scheduled' where c.id in (v_c, v_c2, v_c3, v_c4);
  update manywolf.wa_group_campaign_steps st
  set send_at = now() + case st.body when 'E1' then interval '30 seconds' else interval '1 hour' end
  where st.campaign_id in (v_c, v_c2, v_c3, v_c4);
  perform manywolf.run_wa_group_campaigns();
  if pg_temp.sent_to(v_c, 'E1') is distinct from 'G1,G2,G4,G3'
     or (select b.group_count from manywolf.wa_group_campaign_steps st join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id
         where st.campaign_id = v_c and st.body = 'E1') <> 4
     or (select c.group_ids from manywolf.wa_group_campaigns c where c.id = v_c) <> v_g[1:2] then
    raise exception 'FALHOU b1: grupos da etapa: %', pg_temp.sent_to(v_c, 'E1');
  end if;
  if pg_temp.sent_to(v_c2, 'E1') is distinct from 'G1,G2' then
    raise exception 'FALHOU b2: campanha sem vínculo: %', pg_temp.sent_to(v_c2, 'E1');
  end if;
  -- um grupo novo depois: E1 (com disparo) fica igual; E2 pega
  perform pg_temp.rg(v_rot, 8, v_g[7], 'current');
  update manywolf.wa_group_campaign_steps st set send_at = now() + interval '30 seconds'
  where st.campaign_id = v_c and st.body = 'E2';
  perform manywolf.run_wa_group_campaigns();
  if pg_temp.sent_to(v_c, 'E1') is distinct from 'G1,G2,G4,G3' or pg_temp.sent_to(v_c, 'E2') is distinct from 'G1,G2,G4,G3,G7' then
    raise exception 'FALHOU b3: só a próxima etapa: % / %', pg_temp.sent_to(v_c, 'E1'), pg_temp.sent_to(v_c, 'E2');
  end if;

  -- c) teto de 50
  if pg_temp.sent_to(v_c3, 'E1') is distinct from (select string_agg('L' || n, ',' order by n) from generate_series(1, 49) n) || ',X1'
     or (select cardinality(c.group_ids) from manywolf.wa_group_campaigns c where c.id = v_c3) <> 49
     or pg_temp.sent_to(v_c4, 'E1') is distinct from (select string_agg('L' || n, ',' order by n) from generate_series(1, 49) n) || ',G8'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w and n.kind = 'wa_campaign_group_limit'
           and n.body = 'Uma campanha com grupo automático chegou a 50 grupos: os grupos novos ficam fora das próximas mensagens dela.') <> 1 then
    raise exception 'FALHOU c1: teto de 50: %', right(pg_temp.sent_to(v_c3, 'E1'), 12);
  end if;

  -- d) apagar o grupo automático só limpa o vínculo
  delete from manywolf.wa_rotations r where r.id = v_rot;
  if (select c.rotation_id from manywolf.wa_group_campaigns c where c.id = v_c) is not null
     or not exists (select 1 from manywolf.wa_group_campaigns c where c.id = v_c) then
    raise exception 'FALHOU d1: vínculo depois de apagar o grupo automático';
  end if;

  -- e) versões e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_group_campaign_save_as', 'run_wa_group_campaigns', 'wa_group_campaign_report')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('wa_group_campaign_save_as', 'run_wa_group_campaigns', 'wa_group_campaign_report')) <> 3
     or not has_function_privilege('service_role', 'manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, int)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, int)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_group_campaign_report(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_group_campaign_report(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.run_wa_group_campaigns()', 'execute')
     or has_function_privilege('service_role', 'manywolf.run_wa_group_campaigns()', 'execute')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_campaigns', 'rotation_id', 'select')
     or has_column_privilege('authenticated', 'manywolf.wa_group_campaigns', 'rotation_id', 'update') then
    raise exception 'FALHOU e: versões ou privilégios';
  end if;

  raise exception 'OK: B19c: vínculo de outro número 22023 e de fora P0002 sem salvar; trocar o número com o vínculo antigo 22023; salvo, limpo sem a chave e no relatório; a etapa junta current e full do grupo automático pela posição, sem ready, broken, vazio nem de outro número; lista salva igual; etapa com disparo igual e a próxima com o grupo novo; teto de 50 com 1 aviso; apagar o grupo automático limpa o vínculo; versões e privilégios (rollback proposital)';
end
$$;
