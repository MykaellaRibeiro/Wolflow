-- Grupos automáticos do WhatsApp (B19a, 20270125120000). Antes dela: PENDENTE. Depois:
-- a) papéis e isolamento: outro workspace e grupo automático inexistente P0002; viewer e agent leem e recebem 42501 ao
--    salvar e pausar (P0002 antes de 42501, 42501 antes de 22023); entradas fora da regra 22023;
-- b) código de 12 caracteres, sem colisão com os de 10 (open_wa_link não acha; open_wa_entry_link não acha o de 10);
-- c) o 1º grupo (adotado) só ganha o convite; sem convite o link está indisponível; com ele vira o grupo da vez;
-- d) pré-criação aos 80% pela estimativa (membros contados + cliques de pessoa); robô fora; trava closed não reserva;
-- e) create: claim grava a tentativa, token errado e 2º resultado recusados, nunca 2 "Turma 2"; etapas uma a uma (a
--    foto não segura); ready com as 2 regras e o convite;
-- f) virada pela estimativa para o próximo pronto;
-- g) intervalo de 60 min, uma por vez, teto do dia; claim repetida vira unknown (pede sincronização); 2 sincronizações
--    sem o grupo: failed, e a mesma posição é tentada de novo; adoção pelo nome exato;
-- h) conta desconectada: paused_account com aviso; volta a active;
-- i) grupo sem admin: broken com aviso, o próximo pronto vira o da vez;
-- j) pausa (editor): nada é criado e o link segue no grupo da vez;
-- k) cheio sem próximo pronto: "full" com aviso;
-- l) trava em test só cria "MW teste..."; em closed a claim não cria;
-- m) convite e jid nunca nas RPCs do front; n) contagem de grupo fora: not_rotation; o) versões e privilégios;
-- p) retenção dos cliques do link de entrada (12 meses, no cron mw-wa-rotation).
-- Montagem como postgres; as RPCs do front como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_wa1 uuid; v_sup uuid; v_off uuid; v_wa2 uuid;
  v_g1 uuid; v_noadm uuid; v_gw2 uuid; v_g2 uuid; v_g3 uuid;
  v_pic uuid := gen_random_uuid(); v_pic2 uuid := gen_random_uuid();
  v_inv1 text := 'AbCdEfGhIjKlMnOpQrStU1'; v_inv2 text := 'AbCdEfGhIjKlMnOpQrStU2'; v_inv3 text := 'AbCdEfGhIjKlMnOpQrStU3';
  v_rot uuid; v_rot2 uuid; v_code text;
  v_jid2 text := '120363' || lpad((floor(random() * 1e11))::bigint::text, 11, '0') || '@g.us';
  v_jid7 text := '120364' || lpad((floor(random() * 1e11))::bigint::text, 11, '0') || '@g.us';
  v_rg1 uuid; v_rg2 uuid; v_rg3 uuid; v_rg4 uuid;
  v_r jsonb; v_e text; v_tok uuid; v_n int; v_role text; v_out text := ''; v_want text;
  i int;
begin
  if not exists (select 1 from information_schema.tables
                 where table_schema = 'manywolf' and table_name = 'wa_rotations') then
    raise exception 'PENDENTE: grupos automáticos ainda não aplicados (antes da 20270125120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  update manywolf.wa_group_create_gate g set mode = 'closed' where g.id;

  -- montagem: w1 (admin) com o número, o apoio, um número desconectado, G1 (admin), um grupo sem admin e a foto;
  -- w2 (sem o usuário) com o número, um grupo e uma foto
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  create function pg_temp.acc(p_ws uuid, p_status text) returns uuid language plpgsql as $f$
  declare v_id uuid;
  begin
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
      status_event_at)
    values (p_ws, 'evolution', 'mw-' || gen_random_uuid(), p_status,
      '5599' || lpad((floor(random() * 1e9))::bigint::text, 9, '0'), now() - interval '1 day', now() - interval '1 day')
    returning id into v_id;
    return v_id;
  end
  $f$;
  v_wa1 := pg_temp.acc(v_w1, 'connected');
  v_sup := pg_temp.acc(v_w1, 'connected');
  v_off := pg_temp.acc(v_w1, 'disconnected');
  v_wa2 := pg_temp.acc(v_w2, 'connected');
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '1@g.us', 'MW teste Turma 1', true, true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '9@g.us', 'MW teste sem admin', true, false) returning id into v_noadm;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w2, v_wa2, v_tag || '8@g.us', 'MW teste w2', true, true) returning id into v_gw2;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, x.ws, 'image', 'image/png', 1000, md5(random()::text) || md5(random()::text), 'foto.png',
    x.ws::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext('image', 'image/png'), v_user, now()
  from (values (v_pic, v_w1), (v_pic2, v_w2)) x(id, ws);

  -- a) erros e papéis
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_rotation_save(v_w2, null, v_wa2, null, 'MW teste Turma', null, null, null, null, 50, 80, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_list(v_w2); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_get(v_w1, gen_random_uuid()); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_pause(v_w1, gen_random_uuid(), true); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, ' ', null, null, null, null, 50, 80, 3, null);
    v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, repeat('x', 91), null, null, null, null, 50, 80, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 49, 80, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 1025, 80,
      3, null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 50, 96, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 50, 80, 6,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, v_wa1, 'MW teste Turma', null, null, null, null, 50, 80, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, v_wa2, 'MW teste Turma', null, null, null, null, 50, 80, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, v_pic2, null, null, 50, 80,
      3, null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 50, 80, 3,
      v_gw2); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, null, 'MW teste Turma', null, null, null, null, 50, 80, 3,
      v_noadm); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, null, v_off, null, 'MW teste Turma', null, null, null, null, 50, 80, 3,
      null); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  reset role;
  if v_e is distinct from 'P0002|P0002|P0002|P0002|22023|22023|22023|22023|'
       || '22023 O próximo grupo é criado entre 50% e 95% do limite.|22023|22023|22023|22023|22023|22023|22023|' then
    raise exception 'FALHOU a1: erros %', v_e;
  end if;
  if exists (select 1 from manywolf.wa_rotations r where r.workspace_id in (v_w1, v_w2)) then
    raise exception 'FALHOU a2: entrada recusada gravou grupo automático';
  end if;

  -- o grupo automático da prova: limite 50, pré-criação aos 80%, 3 por dia, foto, G1 como o 1º, com o apoio (B19b)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_rotation_save(v_w1, null, v_wa1, v_sup, ' MW teste Turma ', 'Regras do grupo', v_pic, null, null,
    50, 80, 3, v_g1);
  v_e := '';
  begin perform manywolf.wa_rotation_save(v_w1, null, v_wa1, v_sup, 'MW teste Outro', null, null, null, null, 50, 80, 3,
      v_g1); v_e := v_e || 'aceito';
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm; end;
  reset role;
  v_rot := (v_r->>'id')::uuid;
  v_code := v_r->>'entry_code';
  if v_e is distinct from '22023 Este grupo já faz parte de outro grupo automático.' then
    raise exception 'FALHOU a3: o mesmo grupo em 2 grupos automáticos: %', v_e;
  end if;
  if (select r.name_base from manywolf.wa_rotations r where r.id = v_rot) is distinct from 'MW teste Turma' then
    raise exception 'FALHOU a4: nome sem o btrim';
  end if;
  -- grupo automático de outro workspace, pelo w1: P0002 (montado como postgres)
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w2, v_wa2, 'MW teste w2', manywolf.wa_rotation_code()) returning id into v_rot2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := '';
  begin perform manywolf.wa_rotation_get(v_w1, v_rot2); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_pause(v_w1, v_rot2, true); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_rotation_save(v_w1, v_rot2, v_wa2, null, 'MW teste w2', null, null, null, null, 50, 80, 3,
      null); v_e := v_e || 'aceito';
  exception when others then v_e := v_e || sqlstate; end;
  v_out := manywolf.wa_rotation_list(v_w1)::text;
  reset role;
  if v_e is distinct from 'P0002|P0002|P0002' or v_out like '%' || v_rot2::text || '%'
     or (select r.status from manywolf.wa_rotations r where r.id = v_rot2) <> 'active' then
    raise exception 'FALHOU a6: grupo automático de outro workspace: %', v_e;
  end if;
  delete from manywolf.wa_rotations r where r.id = v_rot2;
  v_out := '';

  -- papéis: viewer e agent leem e recebem 42501 ao salvar e pausar; P0002 antes de 42501 e 42501 antes de 22023
  foreach v_role in array array['viewer', 'agent', 'editor'] loop
    update manywolf.memberships set role = v_role where workspace_id = v_w1 and user_id = v_user;
    perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
    set local role authenticated;
    v_e := v_role || ':';
    begin perform manywolf.wa_rotation_list(v_w1); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || '|'; end;
    begin perform manywolf.wa_rotation_get(v_w1, v_rot); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || '|'; end;
    begin perform manywolf.wa_rotation_save(v_w1, gen_random_uuid(), v_wa1, null, '', null, null, null, null, 50, 80, 3,
        null); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || '|'; end;
    begin perform manywolf.wa_rotation_save(v_w1, v_rot, v_wa1, null, '', null, null, null, null, 50, 80, 3, null);
      v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
    begin perform manywolf.wa_rotation_save(v_w1, v_rot, v_wa1, v_sup, 'MW teste Turma', 'Regras do grupo', v_pic, null,
        null, 50, 80, 3, null); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || '|'; end;
    begin perform manywolf.wa_rotation_pause(v_w1, v_rot, false); v_e := v_e || 'ok';
    exception when others then v_e := v_e || sqlstate; end;
    reset role;
    -- PL/pgSQL: o esperado numa variável antes do IF (nunca CASE dentro da condição)
    v_want := case v_role when 'editor' then 'editor:ok|ok|P0002|22023 O nome tem de 1 a 90 caracteres.|ok|ok'
              else v_role || ':ok|ok|P0002|42501 Só admin e editor configuram grupos automáticos.|42501|42501' end;
    if v_e is distinct from v_want then
      raise exception 'FALHOU a5: %', v_e;
    end if;
  end loop;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;

  -- b) código de 12 sem colisão com os de 10
  if v_code !~ '^[A-Za-z0-9]{12}$' or manywolf.open_wa_link(v_code, false) is not null
     or manywolf.open_wa_entry_link(left(v_code, 10), false)->>'result' is distinct from 'not_found'
     or manywolf.open_wa_entry_link(v_code || 'x', false)->>'result' is distinct from 'not_found' then
    raise exception 'FALHOU b1: código do link de entrada';
  end if;
  select count(distinct c)::int, count(*) filter (where c !~ '^[A-Za-z0-9]{12}$')::int into v_n, i
  from (select manywolf.wa_rotation_code() c from generate_series(1, 2000)) x;
  if v_n <> 2000 or i <> 0 then
    raise exception 'FALHOU b2: códigos repetidos ou fora do formato (% distintos, % fora)', v_n, i;
  end if;

  -- c) o 1º grupo: só o convite; sem ele, indisponível; com ele, o grupo da vez
  select rg.id into v_rg1 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 1;
  if v_rg1 is null or (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 'creating'
     or not exists (select 1 from manywolf.jobs j where j.kind = 'wa_group_create'
                    and j.payload = jsonb_build_object('wa_account_id', v_wa1, 'rotation_group_id', v_rg1)) then
    raise exception 'FALHOU c1: 1º grupo sem a posição 1 ou sem o job';
  end if;
  if manywolf.open_wa_entry_link(v_code, false)->>'result' is distinct from 'unavailable' then
    raise exception 'FALHOU c2: link sem grupo da vez não ficou indisponível';
  end if;
  v_r := manywolf.claim_wa_group_create(v_rg1, v_w1);
  if v_r is distinct from jsonb_build_object('result', 'steps', 'group_jid', v_tag || '1@g.us', 'invite', true)
     or manywolf.claim_wa_group_create(v_rg1, v_w2) is distinct from '{"result": "idle", "reason": "not_found"}'::jsonb then
    raise exception 'FALHOU c3: claim do 1º grupo %', v_r;
  end if;
  perform manywolf.apply_wa_rotation_step(v_rg1, v_w1, 'invite', v_inv1);
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 'current'
     or (select r.current_position from manywolf.wa_rotations r where r.id = v_rot) <> 1 then
    raise exception 'FALHOU c4: 1º grupo com convite não virou o da vez';
  end if;
  -- as chamadas antes do IF: a subconsulta da condição é lida antes das funções
  v_r := manywolf.open_wa_entry_link(v_code, false);
  v_e := manywolf.open_wa_entry_link(v_code, true)->>'url';
  if v_r is distinct from jsonb_build_object('result', 'redirect', 'url', 'https://chat.whatsapp.com/' || v_inv1)
     or v_e is distinct from 'https://chat.whatsapp.com/' || v_inv1
     or (select rg.human_clicks from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 1
     or (select string_agg(k.is_bot::text || ':' || k.clicks, ',' order by k.is_bot)
         from manywolf.wa_entry_link_clicks k where k.rotation_id = v_rot) is distinct from 'false:1,true:1' then
    raise exception 'FALHOU c5: redirecionamento ou cliques';
  end if;

  -- d) pré-criação aos 80% (40 de 50): trava closed não reserva; robô fora da estimativa
  perform manywolf.wa_rotation_after_count(v_g1, v_w1, 40);
  if (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot) <> 1
     or (select rg.human_clicks from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 0 then
    raise exception 'FALHOU d1: com a trava closed, reservou (ou a contagem não zerou os cliques)';
  end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;
  perform manywolf.wa_rotation_after_count(v_g1, v_w1, 39);
  for i in 1 .. 5 loop perform manywolf.open_wa_entry_link(v_code, true); end loop;
  if (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot) <> 1 then
    raise exception 'FALHOU d2: reservou abaixo de 80%% (ou com clique de robô)';
  end if;
  perform manywolf.open_wa_entry_link(v_code, false);
  select rg.id into v_rg2 from manywolf.wa_rotation_groups rg
  where rg.rotation_id = v_rot and rg.position = 2 and rg.subject = 'MW teste Turma 2' and rg.state = 'creating'
    and rg.attempt_at is null;
  if v_rg2 is null or not exists (select 1 from manywolf.jobs j where j.kind = 'wa_group_create'
                                  and j.payload->>'rotation_group_id' = v_rg2::text) then
    raise exception 'FALHOU d3: aos 80%% não reservou a Turma 2 com o job';
  end if;

  -- e) create: tentativa gravada; token errado e 2º resultado recusados; nunca 2 "Turma 2"; etapas uma a uma
  v_r := manywolf.claim_wa_group_create(v_rg2, v_w1);
  v_tok := (v_r->>'token')::uuid;
  if v_r - 'token' is distinct from jsonb_build_object('result', 'create', 'subject', 'MW teste Turma 2',
       'description', 'Regras do grupo', 'participants',
       jsonb_build_array((select a.phone from manywolf.wa_accounts a where a.id = v_sup)), 'promote', true)
     or (select rg.attempt_at from manywolf.wa_rotation_groups rg where rg.id = v_rg2) is null then
    raise exception 'FALHOU e1: claim do create %', v_r;
  end if;
  if manywolf.apply_wa_group_created(v_rg2, v_w1, gen_random_uuid(), 'created', v_jid2, null) <> 'not_owner'
     or manywolf.apply_wa_group_created(v_rg2, v_w1, v_tok, 'created', v_jid2, null) <> 'created'
     or manywolf.apply_wa_group_created(v_rg2, v_w1, v_tok, 'created', v_jid7, null) <> 'not_owner' then
    raise exception 'FALHOU e2: token ou 2º resultado aceitos';
  end if;
  select g.id into v_g2 from manywolf.wa_groups g
  where g.wa_account_id = v_wa1 and g.group_jid = v_jid2 and g.self_is_member and g.self_is_admin;
  if v_g2 is null or exists (select 1 from manywolf.wa_groups g where g.group_jid = v_jid7)
     or (select rg.group_id from manywolf.wa_rotation_groups rg where rg.id = v_rg2) is distinct from v_g2 then
    raise exception 'FALHOU e3: grupo criado não gravado (ativo e admin)';
  end if;
  v_e := 'aceito';
  begin
    insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject)
    values (v_w1, v_rot, v_wa1, 2, 'MW teste Turma 2');
  exception when unique_violation then v_e := 'recusado'; end;
  if v_e <> 'recusado' then raise exception 'FALHOU e4: 2 linhas para a Turma 2'; end if;
  v_r := manywolf.claim_wa_group_create(v_rg2, v_w1);
  if v_r is distinct from jsonb_build_object('result', 'steps', 'group_jid', v_jid2,
       'send_rule', 'announcement', 'edit_rule', 'locked', 'invite', true,
       'picture', jsonb_build_object('bucket', 'mw-flow-assets',
         'path', v_w1::text || '/' || v_pic::text || '.png')) then
    raise exception 'FALHOU e5: etapas %', v_r;
  end if;
  perform manywolf.apply_wa_rotation_step(v_rg2, v_w1, 'send_rule');
  perform manywolf.apply_wa_rotation_step(v_rg2, v_w1, 'edit_rule');
  perform manywolf.apply_wa_rotation_step(v_rg2, v_w1, 'picture_failed');
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg2) <> 'creating' then
    raise exception 'FALHOU e6: ready sem o convite';
  end if;
  perform manywolf.apply_wa_rotation_step(v_rg2, v_w1, 'invite', v_inv2);
  if (select rg.state || ':' || rg.picture_tries from manywolf.wa_rotation_groups rg where rg.id = v_rg2) <> 'ready:1'
     or (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 'current' then
    raise exception 'FALHOU e7: com as regras e o convite, a Turma 2 não ficou ready (a foto não segura)';
  end if;
  v_r := manywolf.claim_wa_group_create(v_rg2, v_w1);
  if v_r->>'result' <> 'steps' or v_r->'picture' is null or (v_r->>'invite')::boolean or v_r ? 'send_rule' then
    raise exception 'FALHOU e8: a foto que falhou não voltou sozinha %', v_r;
  end if;
  perform manywolf.apply_wa_rotation_step(v_rg2, v_w1, 'picture');
  if manywolf.claim_wa_group_create(v_rg2, v_w1) is distinct from '{"result": "idle", "reason": "nothing"}'::jsonb then
    raise exception 'FALHOU e9: etapa repetida depois de feita';
  end if;

  -- f) virada pela estimativa: 40 + 10 cliques de pessoa = 50
  for i in 1 .. 9 loop perform manywolf.open_wa_entry_link(v_code, false); end loop;
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 'current' then
    raise exception 'FALHOU f1: virou antes do limite';
  end if;
  v_r := manywolf.open_wa_entry_link(v_code, false);
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg1) <> 'full'
     or (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg2) <> 'current'
     or (select r.current_position from manywolf.wa_rotations r where r.id = v_rot) <> 2
     or v_r->>'url' is distinct from 'https://chat.whatsapp.com/' || v_inv2 then
    raise exception 'FALHOU f2: virada %', v_r;
  end if;

  -- g) intervalo, uma por vez, teto do dia, unknown, failed e adoção
  perform manywolf.wa_rotation_after_count(v_g2, v_w1, 45);
  if (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot) <> 2
     or manywolf.wa_rotation_request_create(v_rot) <> 'interval' then
    raise exception 'FALHOU g1: reservou dentro dos 60 min';
  end if;
  update manywolf.wa_rotation_groups rg set attempt_at = now() - interval '61 minutes' where rg.id = v_rg2;
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.rotation_group_id = v_rg2
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '61 minutes' from d;
  end if;
  perform manywolf.wa_rotation_after_count(v_g2, v_w1, 45);
  select rg.id into v_rg3 from manywolf.wa_rotation_groups rg
  where rg.rotation_id = v_rot and rg.position = 3 and rg.subject = 'MW teste Turma 3' and rg.state = 'creating';
  if v_rg3 is null or manywolf.wa_rotation_request_create(v_rot) <> 'busy' then
    raise exception 'FALHOU g2: depois dos 60 min, Turma 3 não reservada (ou 2 ao mesmo tempo)';
  end if;
  perform manywolf.claim_wa_group_create(v_rg3, v_w1);
  v_r := manywolf.claim_wa_group_create(v_rg3, v_w1);
  if v_r is distinct from '{"result": "idle", "reason": "unknown"}'::jsonb
     or (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg3) <> 'unknown'
     or not exists (select 1 from manywolf.jobs j where j.kind = 'wa_group_sync'
                    and j.payload = jsonb_build_object('wa_account_id', v_wa1)) then
    raise exception 'FALHOU g3: claim repetida não virou unknown com sincronização pedida';
  end if;
  perform manywolf.run_wa_rotations();
  if (select rg.state || ':' || rg.unknown_syncs from manywolf.wa_rotation_groups rg where rg.id = v_rg3) <> 'unknown:0' then
    raise exception 'FALHOU g4: unknown contou sincronização que não houve';
  end if;
  update manywolf.wa_groups g set synced_at = now() + interval '1 second' where g.id = v_g1;
  perform manywolf.run_wa_rotations();
  update manywolf.wa_groups g set synced_at = now() + interval '2 seconds' where g.id = v_g1;
  perform manywolf.run_wa_rotations();
  if (select rg.state || ':' || rg.unknown_syncs || ':' || rg.error_code from manywolf.wa_rotation_groups rg
      where rg.id = v_rg3) <> 'failed:2:sem_grupo'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1
                    and n.kind = 'wa_rotation_create_failed') then
    raise exception 'FALHOU g5: 2 sincronizações sem o grupo não deram failed com aviso';
  end if;
  -- a mesma posição de novo (depois do intervalo); teto do dia
  update manywolf.wa_rotation_groups rg set attempt_at = now() - interval '2 hours' where rg.rotation_id = v_rot
    and rg.attempt_at is not null;
  -- auditoria 14/11 (quando já no banco): as tentativas gravadas (tabela só de inserção) andam no relógio junto
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    with d as (delete from manywolf.wa_group_create_attempts t where t.rotation_group_id in (select rg.id from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot)
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, now() - interval '2 hours' from d;
  end if;
  update manywolf.wa_rotations r set daily_max = 2 where r.id = v_rot;
  if manywolf.wa_rotation_request_create(v_rot) <> 'daily' then
    raise exception 'FALHOU g6: teto do dia';
  end if;
  update manywolf.wa_rotations r set daily_max = 3 where r.id = v_rot;
  v_e := manywolf.wa_rotation_request_create(v_rot);
  if v_e <> 'reserved'
     or (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot) <> 3
     or (select rg.state || ':' || rg.position from manywolf.wa_rotation_groups rg where rg.id = v_rg3) <> 'creating:3' then
    raise exception 'FALHOU g7: a posição que falhou não foi tentada de novo';
  end if;
  -- adoção: tentativa sem resposta e o grupo com o nome exato aparece na sincronização
  perform manywolf.claim_wa_group_create(v_rg3, v_w1);
  perform manywolf.claim_wa_group_create(v_rg3, v_w1);
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '3@g.us', 'MW teste Turma 3', true, true) returning id into v_g3;
  perform manywolf.run_wa_rotations();
  if (select rg.state || ':' || rg.group_id from manywolf.wa_rotation_groups rg where rg.id = v_rg3)
       is distinct from 'creating:' || v_g3 then
    raise exception 'FALHOU g8: unknown não adotou o grupo pelo nome';
  end if;
  perform manywolf.apply_wa_rotation_step(v_rg3, v_w1, 'send_rule');
  perform manywolf.apply_wa_rotation_step(v_rg3, v_w1, 'edit_rule');
  perform manywolf.apply_wa_rotation_step(v_rg3, v_w1, 'invite', v_inv3);
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg3) <> 'ready' then
    raise exception 'FALHOU g9: Turma 3 adotada não ficou ready';
  end if;

  -- h) conta desconectada: paused_account com aviso; a claim não cria; volta a active
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_wa1;
  perform manywolf.run_wa_rotations();
  if (select r.status from manywolf.wa_rotations r where r.id = v_rot) <> 'paused_account'
     or manywolf.claim_wa_group_create(v_rg3, v_w1) is distinct from '{"result": "idle", "reason": "account"}'::jsonb
     or manywolf.wa_rotation_request_create(v_rot) <> 'paused'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_account') then
    raise exception 'FALHOU h1: conta desconectada';
  end if;
  update manywolf.wa_accounts a set status = 'connected' where a.id = v_wa1;
  perform manywolf.run_wa_rotations();
  if (select r.status from manywolf.wa_rotations r where r.id = v_rot) <> 'active' then
    raise exception 'FALHOU h2: não voltou a active';
  end if;

  -- i) o grupo da vez perde o admin: broken com aviso; a Turma 3 vira o grupo da vez
  update manywolf.wa_groups g set self_is_admin = false where g.id = v_g2;
  perform manywolf.run_wa_rotations();
  if (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg2) <> 'broken'
     or (select rg.state from manywolf.wa_rotation_groups rg where rg.id = v_rg3) <> 'current'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_broken') then
    raise exception 'FALHOU i1: grupo sem admin';
  end if;

  -- j) pausa (editor): nada é criado e o link segue no grupo da vez; volta
  update manywolf.memberships set role = 'editor' where workspace_id = v_w1 and user_id = v_user;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_rotation_pause(v_w1, v_rot, true);
  reset role;
  if v_r is distinct from '{"status": "paused"}'::jsonb or manywolf.wa_rotation_request_create(v_rot) <> 'paused'
     or manywolf.open_wa_entry_link(v_code, false)->>'url' is distinct from 'https://chat.whatsapp.com/' || v_inv3 then
    raise exception 'FALHOU j1: pausa %', v_r;
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_rotation_pause(v_w1, v_rot, false);
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;
  if v_r is distinct from '{"status": "active"}'::jsonb then raise exception 'FALHOU j2: não voltou %', v_r; end if;

  -- k) cheio sem próximo pronto: 1.023 contados + 1 clique de pessoa
  update manywolf.wa_rotation_groups rg set members = 1023, human_clicks = 0 where rg.id = v_rg3;
  v_r := manywolf.open_wa_entry_link(v_code, false);
  if v_r is distinct from '{"result": "full"}'::jsonb
     or (select r.status from manywolf.wa_rotations r where r.id = v_rot) <> 'full'
     or not exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'wa_rotation_full') then
    raise exception 'FALHOU k1: cheio %', v_r;
  end if;

  -- l) trava em test: só "MW teste..."; em test e closed a claim não cria
  update manywolf.wa_group_create_gate g set mode = 'test' where g.id;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_rotation_save(v_w1, null, v_sup, v_wa1, 'Turma VIP', null, null, null, null, 100, 80, 3, null);
  reset role;
  v_rot2 := (v_r->>'id')::uuid;
  if exists (select 1 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot2)
     or manywolf.wa_rotation_request_create(v_rot2) <> 'gate_test' then
    raise exception 'FALHOU l1: trava em test reservou nome fora de "MW teste"';
  end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;
  perform manywolf.wa_rotation_request_create(v_rot2);
  select rg.id into v_rg4 from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot2 and rg.subject = 'Turma VIP 1';
  update manywolf.wa_group_create_gate g set mode = 'test' where g.id;
  v_e := manywolf.claim_wa_group_create(v_rg4, v_w1)->>'reason';
  update manywolf.wa_group_create_gate g set mode = 'closed' where g.id;
  v_e := v_e || ':' || (manywolf.claim_wa_group_create(v_rg4, v_w1)->>'reason');
  if v_rg4 is null or v_e is distinct from 'gate_test:gate_closed'
     or (select rg.attempt_at from manywolf.wa_rotation_groups rg where rg.id = v_rg4) is not null then
    raise exception 'FALHOU l2: claim com a trava em test ou closed: %', v_e;
  end if;

  -- m) convite e jid nunca nas RPCs do front; convite_ok
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_out := manywolf.wa_rotation_list(v_w1)::text || manywolf.wa_rotation_get(v_w1, v_rot)::text
    || manywolf.wa_rotation_get(v_w1, v_rot2)::text;
  v_r := manywolf.wa_rotation_get(v_w1, v_rot);
  reset role;
  if v_out like '%AbCdEfGhIjKlMnOpQrStU%' or v_out like '%@g.us%' or v_out like '%chat.whatsapp.com%'
     or exists (select 1 from manywolf.wa_accounts a where a.workspace_id = v_w1 and v_out like '%' || a.phone || '%') then
    raise exception 'FALHOU m1: convite, jid ou número numa RPC do front';
  end if;
  select string_agg((g->>'posicao') || ':' || (g->>'estado') || ':' || (g->>'convite_ok'), ',' order by (g->>'posicao')::int)
  into v_e from jsonb_array_elements(v_r->'grupos') g;
  if v_e is distinct from '1:full:true,2:broken:true,3:current:true' or v_r->>'criacao' <> 'desligada'
     or (v_r->>'criados_24h')::int <> 2 or (v_r->>'cliques_pessoa_7d')::int < 1 or (v_r->>'cliques_robo_7d')::int < 1 then
    raise exception 'FALHOU m2: detalhe %', v_r;
  end if;

  -- p) retenção dos cliques do link de entrada: 12 meses, no cron mw-wa-rotation
  insert into manywolf.wa_entry_link_clicks (workspace_id, rotation_id, group_id, is_bot, clicked_at, clicks)
  values (v_w1, v_rot, v_g1, false, now() - interval '12 months 1 day', 7),
         (v_w1, v_rot, v_g1, false, now() - interval '11 months 29 days', 5);
  select count(*)::int into v_n from manywolf.wa_entry_link_clicks k where k.rotation_id = v_rot;
  perform manywolf.run_wa_rotations();
  if exists (select 1 from manywolf.wa_entry_link_clicks k
             where k.rotation_id = v_rot and k.clicked_at = now() - interval '12 months 1 day')
     or not exists (select 1 from manywolf.wa_entry_link_clicks k
                    where k.rotation_id = v_rot and k.clicked_at = now() - interval '11 months 29 days')
     or (select count(*)::int from manywolf.wa_entry_link_clicks k where k.rotation_id = v_rot) <> v_n - 1 then
    raise exception 'FALHOU p1: retenção dos cliques do link de entrada';
  end if;

  -- n) contagem de grupo fora de grupo automático ou de outro workspace
  if manywolf.wa_rotation_after_count(v_noadm, v_w1, 3) <> 'not_rotation'
     or manywolf.wa_rotation_after_count(v_g1, v_w2, 3) <> 'not_rotation' then
    raise exception 'FALHOU n1: contagem fora';
  end if;

  -- o) versões e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('set_wa_group_create_gate', 'wa_rotation_code',
        'wa_rotation_mark_unknown', 'wa_rotation_request_create', 'wa_rotation_advance', 'claim_wa_group_create',
        'apply_wa_group_created', 'apply_wa_rotation_step', 'wa_rotation_after_count', 'open_wa_entry_link',
        'run_wa_rotations', 'wa_rotation_save', 'wa_rotation_list', 'wa_rotation_get', 'wa_rotation_pause')) <> 15
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_rotation_save', 'wa_rotation_list', 'wa_rotation_get',
                  'wa_rotation_pause')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']
                       or not has_function_privilege('authenticated', p.oid, 'execute')
                       or has_function_privilege('anon', p.oid, 'execute')
                       or has_function_privilege('service_role', p.oid, 'execute')))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('claim_wa_group_create', 'apply_wa_group_created',
                  'apply_wa_rotation_step', 'wa_rotation_after_count', 'open_wa_entry_link')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']
                       or not has_function_privilege('service_role', p.oid, 'execute')
                       or has_function_privilege('authenticated', p.oid, 'execute')
                       or has_function_privilege('anon', p.oid, 'execute')))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('set_wa_group_create_gate', 'wa_rotation_code',
                  'wa_rotation_mark_unknown', 'wa_rotation_request_create', 'wa_rotation_advance', 'run_wa_rotations')
                  and (has_function_privilege('authenticated', p.oid, 'execute')
                       or has_function_privilege('service_role', p.oid, 'execute')
                       or has_function_privilege('anon', p.oid, 'execute')))
     or has_table_privilege('authenticated', 'manywolf.wa_rotations', 'select')
     or has_table_privilege('authenticated', 'manywolf.wa_rotation_groups', 'select')
     or has_table_privilege('authenticated', 'manywolf.wa_entry_link_clicks', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_rotation_groups', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_group_create_gate', 'update')
     or has_table_privilege('authenticated', 'manywolf.wa_group_create_gate', 'select')
     or not exists (select 1 from cron.job c where c.jobname = 'mw-wa-rotation' and c.schedule = '*/5 * * * *') then
    raise exception 'FALHOU o: versões ou privilégios';
  end if;

  raise exception 'OK: B19a: papéis e isolamento (P0002, 42501, 22023); código de 12 sem colisão com os de 10; 1º grupo só com o convite; pré-criação aos 80%% pela estimativa, robô fora, trava closed não reserva; create com a tentativa gravada, nunca 2 Turma 2, etapas uma a uma e a foto não segura; virada; intervalo, uma por vez, teto do dia, unknown, failed e adoção pelo nome; conta desconectada; broken; pausa; cheio sem próximo; trava em test e closed; convite e jid fora das RPCs do front; retenção de 12 meses dos cliques; versões e privilégios (rollback proposital)';
end
$$;
