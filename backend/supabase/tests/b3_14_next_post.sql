-- Gatilho "no próximo post" (B3.14): checks de post_mode; publish sem post_mode grava any ou specific como antes; next
-- arma em now() (a transação inteira tem o mesmo now(), então "tempo passado" é simulado recuando armed_at);
-- bind_next_trigger (B3.14c) vincula o 1º post de ig_media depois do armado, não o do comentário: inactive, none,
-- taken com o 1º post quando o comentário do 2º chega antes (reprodução do Codex), bound depois, 1 s de diferença,
-- empate no mesmo segundo pelo media_id, dois gatilhos na mesma conta no mesmo post; republicar igual mantém armed_at
-- e vínculo, trocar palavra, modo ou armed_from rearma; armed_from futuro com 2 posts depois da publicação vincula o
-- segundo; armed_from no passado vira now(); authenticated lê as colunas novas e não executa o bind. Cada chamada ao
-- bind num comando e a leitura do gatilho em outro.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc1 uuid;
  v_acc2 uuid;
  v_acc3 uuid;
  v_acc4 uuid;
  v_ta uuid;
  v_tb uuid;
  v_tc uuid;
  v_tf2 uuid;
  v_f1 uuid;
  v_f2 uuid;
  v_v uuid;
  v_t1 uuid;
  v_t2 uuid;
  v_t3 uuid;
  v_t4 uuid;
  v_g jsonb;
  v_g_any jsonb;
  v_g_future jsonb;
  v_res jsonb;
  v_row record;
  v_n int;
  v_future timestamptz := now() + interval '1 day';
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig2') returning id into v_acc2;
  insert into manywolf.flows (workspace_id, name) values (v_w1, v_tag || ' F1') returning id into v_f1;
  insert into manywolf.flows (workspace_id, name) values (v_w1, v_tag || ' F2') returning id into v_f2;

  v_g := jsonb_build_object('schema_version', 1, 'edges', '[]'::jsonb, 'nodes', jsonb_build_array(
    jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object(
      'kind', 'ig_comment', 'ig_account_id', v_acc1, 'keywords', jsonb_build_array('drop'), 'match_mode', 'contains',
      'post_mode', 'next'))));
  v_g_any := v_g #- '{nodes,0,data,post_mode}';

  set local role service_role;

  -- 1) publish sem post_mode: any; com media_id: specific; DM: any
  select p.version_id into v_v from manywolf.publish_flow_version(v_f2, v_user, v_g_any, 0) p;
  select t.post_mode, t.armed_at, t.armed_from, t.bound_media_id into v_row
  from manywolf.flow_triggers t where t.flow_version_id = v_v;
  if v_row.post_mode <> 'any' or v_row.armed_at is not null or v_row.armed_from is not null
     or v_row.bound_media_id is not null then
    raise exception 'FALHOU: publish sem post_mode e sem media_id gravou %', row_to_json(v_row);
  end if;
  select p.version_id into v_v
  from manywolf.publish_flow_version(v_f2, v_user, jsonb_set(v_g_any, '{nodes,0,data,media_id}', '"M_ESP"'), 0) p;
  if (select t.post_mode from manywolf.flow_triggers t where t.flow_version_id = v_v) <> 'specific' then
    raise exception 'FALHOU: publish com media_id e sem post_mode não gravou specific';
  end if;
  select p.version_id into v_v from manywolf.publish_flow_version(v_f2, v_user,
    jsonb_set(v_g_any, '{nodes,0,data,kind}', '"ig_dm_keyword"'), 0) p;
  if (select t.post_mode from manywolf.flow_triggers t where t.flow_version_id = v_v) <> 'any' then
    raise exception 'FALHOU: publish de DM não gravou any';
  end if;

  -- 2) checks de post_mode, com uma versão real
  begin
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, media_id)
    values (v_w1, v_f2, v_v, 'ig_comment', v_acc1, 'M0');
    raise exception 'FALHOU: media_id com post_mode any foi aceito';
  exception when check_violation then null;
  end;
  begin
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, post_mode)
    values (v_w1, v_f2, v_v, 'ig_comment', v_acc1, 'next');
    raise exception 'FALHOU: next sem armed_at foi aceito';
  exception when check_violation then null;
  end;
  begin
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, post_mode, armed_at)
    values (v_w1, v_f2, v_v, 'ig_dm_keyword', v_acc1, 'next', now());
    raise exception 'FALHOU: next em DM foi aceito';
  exception when check_violation then null;
  end;
  begin
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, bound_media_id)
    values (v_w1, v_f2, v_v, 'ig_comment', v_acc1, 'M0');
    raise exception 'FALHOU: bound_media_id em any foi aceito';
  exception when check_violation then null;
  end;
  begin
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, armed_from)
    values (v_w1, v_f2, v_v, 'ig_comment', v_acc1, now());
    raise exception 'FALHOU: armed_from em any foi aceito';
  exception when check_violation then null;
  end;
  begin
    insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, post_mode)
    values (v_w1, v_f2, v_v, 'ig_comment', v_acc1, 'novo');
    raise exception 'FALHOU: post_mode desconhecido foi aceito';
  exception when check_violation then null;
  end;

  -- 3) publish next arma em now(), sem vínculo
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user, v_g, 0) p;
  select t.id, t.post_mode, t.armed_at, t.armed_from, t.bound_media_id into v_row
  from manywolf.flow_triggers t where t.flow_version_id = v_v;
  v_t1 := v_row.id;
  if v_row.post_mode <> 'next' or v_row.armed_at is distinct from now() or v_row.armed_from is not null
     or v_row.bound_media_id is not null then
    raise exception 'FALHOU: publish next gravou %', row_to_json(v_row);
  end if;

  -- 4) bind
  begin
    perform manywolf.bind_next_trigger(v_w1, v_t1, ' ');
    raise exception 'FALHOU: bind sem post foi aceito';
  exception when sqlstate '22023' then null;
  end;
  if manywolf.bind_next_trigger(v_w2, v_t1, 'M1')->>'result' <> 'inactive' then
    raise exception 'FALHOU: bind com outro workspace não deu inactive';
  end if;
  if manywolf.bind_next_trigger(v_w1, gen_random_uuid(), 'M1')->>'result' <> 'inactive' then
    raise exception 'FALHOU: bind de gatilho inexistente não deu inactive';
  end if;
  if manywolf.bind_next_trigger(v_w1, (select t.id from manywolf.flow_triggers t where t.flow_id = v_f2 and t.active),
       'M1')->>'result' <> 'inactive' then
    raise exception 'FALHOU: bind de gatilho que não é next não deu inactive';
  end if;
  -- sem post em ig_media: none, sem vínculo
  v_res := manywolf.bind_next_trigger(v_w1, v_t1, v_tag || '_M1');
  if v_res is distinct from jsonb_build_object('result', 'none', 'armed_at', now()) then
    raise exception 'FALHOU: bind sem ig_media deu %', v_res;
  end if;
  -- post de outra conta do mesmo workspace depois do armado, post antes e post no mesmo instante do armado: none
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, posted_at) values
    (v_w1, v_acc2, v_tag || '_MX', now() + interval '1 minute'),
    (v_w1, v_acc1, v_tag || '_M1', now() - interval '1 minute'),
    (v_w1, v_acc1, v_tag || '_M0', now());
  v_res := manywolf.bind_next_trigger(v_w1, v_t1, v_tag || '_M0');
  if v_res->>'result' is distinct from 'none' then
    raise exception 'FALHOU: post de outra conta, anterior ou no instante do armado deu %', v_res;
  end if;
  if (select t.bound_media_id from manywolf.flow_triggers t where t.id = v_t1) is not null then
    raise exception 'FALHOU: none gravou vínculo';
  end if;
  -- reprodução do Codex: P1 (M2, +1 min) e P2 (M3, +2 min) em ig_media; o comentário em P2 chega primeiro
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, posted_at) values
    (v_w1, v_acc1, v_tag || '_M3', now() + interval '2 minutes'),
    (v_w1, v_acc1, v_tag || '_M2', now() + interval '1 minute');
  v_res := manywolf.bind_next_trigger(v_w1, v_t1, v_tag || '_M3');
  if v_res is distinct from jsonb_build_object('result', 'taken', 'armed_at', now(), 'bound_media_id', v_tag || '_M2') then
    raise exception 'FALHOU: comentário no P2 antes do P1 deu %', v_res;
  end if;
  if (select t.bound_media_id from manywolf.flow_triggers t where t.id = v_t1) is distinct from v_tag || '_M2' then
    raise exception 'FALHOU: comentário no P2 não vinculou o P1';
  end if;
  v_res := manywolf.bind_next_trigger(v_w1, v_t1, v_tag || '_M2');
  if v_res->>'result' is distinct from 'bound' then raise exception 'FALHOU: comentário no P1 deu %', v_res; end if;
  v_res := manywolf.bind_next_trigger(v_w1, v_t1, v_tag || '_M3');
  if v_res->>'result' is distinct from 'taken' then raise exception 'FALHOU: P2 de novo deu %', v_res; end if;
  if (select t.bound_media_id from manywolf.flow_triggers t where t.id = v_t1) is distinct from v_tag || '_M2' then
    raise exception 'FALHOU: vínculo mudou depois do P1 e do P2';
  end if;

  -- 4b) 1 s de diferença e dois gatilhos armados na mesma conta (acc3): os dois no 1º post, comentados no 2º
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig3') returning id into v_acc3;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig4') returning id into v_acc4;
  -- gatilhos no F2, que não é publicado de novo: o publish do F1 nos blocos seguintes desativa os ativos do F1
  select t.id into v_tf2 from manywolf.flow_triggers t where t.flow_id = v_f2 and t.active;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, post_mode, armed_at)
  select t.workspace_id, t.flow_id, t.flow_version_id, 'ig_comment', v_acc3, 'next', now()
  from manywolf.flow_triggers t where t.id = v_tf2
  returning id into v_ta;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, post_mode, armed_at)
  select t.workspace_id, t.flow_id, t.flow_version_id, 'ig_comment', v_acc3, 'next', now()
  from manywolf.flow_triggers t where t.id = v_tf2
  returning id into v_tb;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, post_mode, armed_at)
  select t.workspace_id, t.flow_id, t.flow_version_id, 'ig_comment', v_acc4, 'next', now()
  from manywolf.flow_triggers t where t.id = v_tf2
  returning id into v_tc;
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, posted_at) values
    (v_w1, v_acc3, v_tag || '_S2', now() + interval '2 seconds'),
    (v_w1, v_acc3, v_tag || '_S1', now() + interval '1 second');
  v_res := manywolf.bind_next_trigger(v_w1, v_ta, v_tag || '_S2');
  if v_res->>'result' is distinct from 'taken' or v_res->>'bound_media_id' is distinct from v_tag || '_S1' then
    raise exception 'FALHOU: 1 s de diferença, gatilho A deu %', v_res;
  end if;
  v_res := manywolf.bind_next_trigger(v_w1, v_tb, v_tag || '_S2');
  if v_res->>'result' is distinct from 'taken' or v_res->>'bound_media_id' is distinct from v_tag || '_S1' then
    raise exception 'FALHOU: 1 s de diferença, gatilho B deu %', v_res;
  end if;
  select count(*) into v_n from manywolf.flow_triggers t
  where t.id in (v_ta, v_tb) and t.bound_media_id = v_tag || '_S1';
  if v_n <> 2 then raise exception 'FALHOU: % de 2 gatilhos da mesma conta no 1º post', v_n; end if;
  -- empate no mesmo segundo (acc4): decide o menor media_id
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, posted_at) values
    (v_w1, v_acc4, v_tag || '_Tb', now() + interval '1 second'),
    (v_w1, v_acc4, v_tag || '_Ta', now() + interval '1 second');
  v_res := manywolf.bind_next_trigger(v_w1, v_tc, v_tag || '_Tb');
  if v_res->>'result' is distinct from 'taken' or v_res->>'bound_media_id' is distinct from v_tag || '_Ta' then
    raise exception 'FALHOU: empate no mesmo segundo deu %', v_res;
  end if;
  if (select t.bound_media_id from manywolf.flow_triggers t where t.id = v_tc) is distinct from v_tag || '_Ta' then
    raise exception 'FALHOU: empate não vinculou o menor media_id';
  end if;

  -- 5) republicar igual mantém armed_at (recuado 1 h para simular o tempo) e vínculo; o gatilho antigo fica inativo
  update manywolf.flow_triggers t set armed_at = now() - interval '1 hour' where t.id = v_t1;
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user, v_g, 0) p;
  select t.id, t.armed_at, t.bound_media_id into v_row from manywolf.flow_triggers t where t.flow_version_id = v_v;
  v_t2 := v_row.id;
  if v_row.armed_at is distinct from now() - interval '1 hour' or v_row.bound_media_id is distinct from v_tag || '_M2' then
    raise exception 'FALHOU: republicar igual não manteve armed_at e vínculo: %', row_to_json(v_row);
  end if;
  if (select t.active from manywolf.flow_triggers t where t.id = v_t1) then
    raise exception 'FALHOU: gatilho anterior continuou ativo';
  end if;
  if manywolf.bind_next_trigger(v_w1, v_t1, v_tag || '_M2')->>'result' <> 'inactive' then
    raise exception 'FALHOU: bind no gatilho da versão anterior não deu inactive';
  end if;

  -- 6) trocar palavra rearma; trocar modo de comparação também
  update manywolf.flow_triggers t set armed_at = now() - interval '1 hour' where t.id = v_t2;
  select p.version_id into v_v
  from manywolf.publish_flow_version(v_f1, v_user, jsonb_set(v_g, '{nodes,0,data,keywords}', '["outra"]'), 0) p;
  select t.armed_at, t.bound_media_id into v_row from manywolf.flow_triggers t where t.flow_version_id = v_v;
  if v_row.armed_at is distinct from now() or v_row.bound_media_id is not null then
    raise exception 'FALHOU: trocar a palavra não rearmou: %', row_to_json(v_row);
  end if;
  update manywolf.flow_triggers t set bound_media_id = v_tag || '_M2' where t.flow_version_id = v_v;
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user,
    jsonb_set(jsonb_set(v_g, '{nodes,0,data,keywords}', '["outra"]'), '{nodes,0,data,match_mode}', '"exact"'), 0) p;
  if (select t.bound_media_id from manywolf.flow_triggers t where t.flow_version_id = v_v) is not null then
    raise exception 'FALHOU: trocar o modo de comparação não rearmou';
  end if;

  -- 7) armed_from futuro: armed_at = armed_from; post depois da publicação e antes do armed_from nunca vincula, o
  --    seguinte vincula
  v_g_future := jsonb_set(v_g, '{nodes,0,data,armed_from}', to_jsonb(
    to_char(v_future at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US') || 'Z'));
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user, v_g_future, 0) p;
  select t.id, t.armed_at, t.armed_from, t.bound_media_id into v_row
  from manywolf.flow_triggers t where t.flow_version_id = v_v;
  v_t3 := v_row.id;
  if v_row.armed_at is distinct from v_future or v_row.armed_from is distinct from v_future
     or v_row.bound_media_id is not null then
    raise exception 'FALHOU: armed_from futuro gravou %', row_to_json(v_row);
  end if;
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, posted_at) values
    (v_w1, v_acc1, v_tag || '_M4', now() + interval '1 hour'),
    (v_w1, v_acc1, v_tag || '_M5', v_future + interval '1 hour');
  v_res := manywolf.bind_next_trigger(v_w1, v_t3, v_tag || '_M4');
  if v_res->>'result' is distinct from 'taken' or v_res->>'bound_media_id' is distinct from v_tag || '_M5' then
    raise exception 'FALHOU: comentário no post antes do armed_from deu %', v_res;
  end if;
  v_res := manywolf.bind_next_trigger(v_w1, v_t3, v_tag || '_M5');
  if v_res->>'result' is distinct from 'bound' then
    raise exception 'FALHOU: post depois do armed_from não vinculou: %', v_res;
  end if;

  -- 8) mesmo armed_from escrito com outro fuso: igual, mantém o vínculo
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user,
    jsonb_set(v_g, '{nodes,0,data,armed_from}', to_jsonb(
      to_char(v_future at time zone 'America/Sao_Paulo', 'YYYY-MM-DD"T"HH24:MI:SS.US') || '-03:00')), 0) p;
  select t.armed_at, t.bound_media_id into v_row from manywolf.flow_triggers t where t.flow_version_id = v_v;
  if v_row.armed_at is distinct from v_future or v_row.bound_media_id is distinct from v_tag || '_M5' then
    raise exception 'FALHOU: mesmo armed_from em outro fuso não manteve: %', row_to_json(v_row);
  end if;

  -- 9) trocar armed_from rearma; armed_from no passado vira now() e fica gravado como veio
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user,
    jsonb_set(v_g, '{nodes,0,data,armed_from}', to_jsonb((now() - interval '1 day')::text)), 0) p;
  select t.id, t.armed_at, t.armed_from, t.bound_media_id into v_row
  from manywolf.flow_triggers t where t.flow_version_id = v_v;
  v_t4 := v_row.id;
  if v_row.armed_at is distinct from now() or v_row.armed_from is distinct from now() - interval '1 day'
     or v_row.bound_media_id is not null then
    raise exception 'FALHOU: armed_from no passado gravou %', row_to_json(v_row);
  end if;

  -- 10) voltar para qualquer post limpa armed_at, armed_from e vínculo
  update manywolf.flow_triggers t set bound_media_id = v_tag || '_M2' where t.id = v_t4;
  select p.version_id into v_v
  from manywolf.publish_flow_version(v_f1, v_user, jsonb_set(v_g, '{nodes,0,data,post_mode}', '"any"'), 0) p;
  select t.post_mode, t.armed_at, t.armed_from, t.bound_media_id into v_row
  from manywolf.flow_triggers t where t.flow_version_id = v_v;
  if v_row.post_mode <> 'any' or v_row.armed_at is not null or v_row.armed_from is not null
     or v_row.bound_media_id is not null then
    raise exception 'FALHOU: voltar para any gravou %', row_to_json(v_row);
  end if;
  -- e voltar para next arma de novo, sem o vínculo de antes
  select p.version_id into v_v from manywolf.publish_flow_version(v_f1, v_user, v_g, 0) p;
  select t.armed_at, t.bound_media_id into v_row from manywolf.flow_triggers t where t.flow_version_id = v_v;
  if v_row.armed_at is distinct from now() or v_row.bound_media_id is not null then
    raise exception 'FALHOU: next depois de any herdou: %', row_to_json(v_row);
  end if;

  reset role;

  -- 11) privilégios: authenticated lê as colunas e não executa o bind; anon também não
  if not (has_column_privilege('authenticated', 'manywolf.flow_triggers', 'post_mode', 'select')
          and has_column_privilege('authenticated', 'manywolf.flow_triggers', 'armed_from', 'select')
          and has_column_privilege('authenticated', 'manywolf.flow_triggers', 'armed_at', 'select')
          and has_column_privilege('authenticated', 'manywolf.flow_triggers', 'bound_media_id', 'select')) then
    raise exception 'FALHOU: authenticated sem select nas colunas novas';
  end if;
  if has_function_privilege('authenticated', 'manywolf.bind_next_trigger(uuid, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.bind_next_trigger(uuid, uuid, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.bind_next_trigger(uuid, uuid, text)', 'execute') then
    raise exception 'FALHOU: execute do bind fora do service_role';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select to_jsonb(t.bound_media_id) into v_res from manywolf.flow_triggers t where t.id = v_t3;
  if v_res is distinct from to_jsonb(v_tag || '_M5') then
    raise exception 'FALHOU: membro não leu bound_media_id: %', v_res;
  end if;
  begin
    perform manywolf.bind_next_trigger(v_w1, v_t3, v_tag || '_M5');
    raise exception 'FALHOU: authenticated executou o bind';
  exception when insufficient_privilege then null;
  end;
  reset role;

  -- 12) sem overload
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('publish_flow_version', 'bind_next_trigger');
  if v_n <> 2 then raise exception 'FALHOU: % funções publish_flow_version/bind_next_trigger', v_n; end if;
  -- corpo da B3.14c (md5 do arquivo 20261014120000, CRLF em LF) e atributos
  if not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'bind_next_trigger' and p.prosecdef
        and p.proconfig = array['search_path=""']
        and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'a81bfcceb06bf449b3ce4fcd19612fbf') then
    raise exception 'FALHOU: bind_next_trigger não é a da B3.14c';
  end if;

  raise exception 'OK: publish sem post_mode grava any (sem media_id e em DM) e specific (com media_id), checks recusam media_id em any, next sem armed_at, next em DM, vínculo e armed_from fora de next e modo desconhecido, next arma em now() sem vínculo, bind dá 22023 sem post, inactive para outro workspace, inexistente e não next, none sem ig_media e com post de outra conta, anterior e no mesmo instante do armado, comentário no P2 antes do P1 dá taken e vincula o P1, P1 depois dá bound e P2 de novo taken, 1 s de diferença e dois gatilhos da mesma conta no 1º post, empate no mesmo segundo pelo menor media_id, republicar igual mantém armed_at e vínculo e desativa o anterior (bind nele dá inactive), trocar palavra e modo rearma, armed_from futuro arma nele e vincula o segundo de 2 posts, mesmo armed_from em outro fuso mantém, armed_from no passado vira now(), any limpa tudo e next de novo não herda, authenticated lê as colunas e não executa o bind, uma versão de cada e o corpo da B3.14c passaram (rollback proposital)';
end
$$;
