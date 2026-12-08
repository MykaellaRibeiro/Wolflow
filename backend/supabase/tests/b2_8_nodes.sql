do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_f uuid;
  v_v uuid;
  v_tcm uuid;
  v_tdm uuid;
  v_tg1 uuid;
  v_tg2 uuid;
  v_tgb uuid;
  v_c1 uuid;
  v_r1 uuid;
  v_c uuid;
  v_r uuid;
  v_pr uuid;
  v_res jsonb;
  v_tags text[];
  v_n int;
  v_job bigint;
  v_tok uuid;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  -- dono de cada run do teste (B2.8c): job run_flow do workspace do run, em execução com claim próprio e o run no
  -- payload, como o claim_jobs deixa; dedupe_key mwteste_dono: fora das contagens de job. Cada caso usa um run
  -- novo e o job dele
  create function pg_temp.mw_job(p_run uuid) returns manywolf.jobs
  language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), 'mwteste_dono:' || r.id, 'running',
      gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'vip') returning id into v_tg1;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'lead') returning id into v_tg2;
  insert into manywolf.tags (workspace_id, name) values (v_w2, 'vip') returning id into v_tgb;
  insert into manywolf.custom_fields (workspace_id, key, label, field_type) values
    (v_w1, 'apelido', 'Apelido', 'text'), (v_w1, 'idade', 'Idade', 'number'),
    (v_w1, 'nascimento', 'Nascimento', 'date'), (v_w1, 'cliente', 'Cliente', 'boolean'),
    (v_w2, 'cidade', 'Cidade', 'text');

  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_tcm;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_dm_keyword', v_acc, true) returning id into v_tdm;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  -- run 1 em n1: add_tag, remove_tag, set_field e notify em sequência
  v_c1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_c1', 'c1');
  v_r1 := (manywolf.start_flow_run(v_tcm, v_c1, v_tag || '_cm1')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r1) j;
  perform manywolf.acquire_run(v_r1, v_job, v_tok);
  perform manywolf.advance_run(v_r1, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);

  -- 1. add_tag grava a tag e avança pela aresta
  v_res := manywolf.apply_flow_action(v_r1, 'n1', jsonb_build_object('kind', 'add_tag', 'tag_id', v_tg1), 'n2', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'running', 'next_node_id', 'n2') then
    raise exception 'FALHOU 1: %', v_res;
  end if;
  if not exists (select 1 from manywolf.contact_tags ct
                 where ct.workspace_id = v_w1 and ct.contact_id = v_c1 and ct.tag_id = v_tg1) then
    raise exception 'FALHOU 1: tag não gravada';
  end if;
  if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r1) is distinct from 'n2' then
    raise exception 'FALHOU 1: run não avançou';
  end if;

  -- 2. repetir o mesmo nó é sem efeito
  v_res := manywolf.apply_flow_action(v_r1, 'n1', jsonb_build_object('kind', 'add_tag', 'tag_id', v_tg1), 'n2', v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 2: repetição aplicou'; end if;
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r1 and s.node_id = 'n1';
  if v_n <> 1 then raise exception 'FALHOU 2: % steps em n1', v_n; end if;

  -- 3. condition: só as tags que o contato tem no workspace do run; id inválido e de outro workspace não batem
  v_tags := manywolf.get_run_contact_tags(v_r1,
    array[v_tg1::text, upper(v_tg1::text), v_tg2::text, v_tgb::text, 'nao-e-uuid']);
  if cardinality(v_tags) <> 2 or not (v_tg1::text = any(v_tags)) or not (upper(v_tg1::text) = any(v_tags)) then
    raise exception 'FALHOU 3: %', v_tags;
  end if;

  -- 4. remove_tag tira a tag; repetir é sem efeito
  v_res := manywolf.apply_flow_action(v_r1, 'n2', jsonb_build_object('kind', 'remove_tag', 'tag_id', v_tg1), 'n3', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'running', 'next_node_id', 'n3') then
    raise exception 'FALHOU 4: %', v_res;
  end if;
  if exists (select 1 from manywolf.contact_tags ct where ct.contact_id = v_c1) then
    raise exception 'FALHOU 4: tag não removida';
  end if;
  v_res := manywolf.apply_flow_action(v_r1, 'n2', jsonb_build_object('kind', 'remove_tag', 'tag_id', v_tg1), 'n3', v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 4: repetição aplicou'; end if;

  -- 5. set_field válido para cada tipo, gravado com o tipo JSON certo
  perform manywolf.apply_flow_action(v_r1, 'n3',
    jsonb_build_object('kind', 'set_field', 'field_key', 'apelido', 'value', 'Ana'), 'n4', v_job, v_tok);
  perform manywolf.apply_flow_action(v_r1, 'n4',
    jsonb_build_object('kind', 'set_field', 'field_key', 'idade', 'value', '42'), 'n5', v_job, v_tok);
  if (select v.value from manywolf.contact_field_values v join manywolf.custom_fields f on f.id = v.field_id
      where v.contact_id = v_c1 and f.key = 'idade') is distinct from '42'::jsonb then
    raise exception 'FALHOU 5: número em texto';
  end if;
  perform manywolf.apply_flow_action(v_r1, 'n5',
    jsonb_build_object('kind', 'set_field', 'field_key', 'idade', 'value', 7.5), 'n6', v_job, v_tok);
  perform manywolf.apply_flow_action(v_r1, 'n6',
    jsonb_build_object('kind', 'set_field', 'field_key', 'nascimento', 'value', '2026-09-29'), 'n7', v_job, v_tok);
  perform manywolf.apply_flow_action(v_r1, 'n7',
    jsonb_build_object('kind', 'set_field', 'field_key', 'cliente', 'value', 'true'), 'n8', v_job, v_tok);
  if (select v.value from manywolf.contact_field_values v join manywolf.custom_fields f on f.id = v.field_id
      where v.contact_id = v_c1 and f.key = 'cliente') is distinct from 'true'::jsonb then
    raise exception 'FALHOU 5: booleano em texto';
  end if;
  v_res := manywolf.apply_flow_action(v_r1, 'n8',
    jsonb_build_object('kind', 'set_field', 'field_key', 'cliente', 'value', false), 'n9', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'running', 'next_node_id', 'n9') then
    raise exception 'FALHOU 5: %', v_res;
  end if;
  if (select jsonb_object_agg(f.key, v.value) from manywolf.contact_field_values v
      join manywolf.custom_fields f on f.id = v.field_id where v.contact_id = v_c1 and v.workspace_id = v_w1)
     is distinct from '{"apelido": "Ana", "idade": 7.5, "nascimento": "2026-09-29", "cliente": false}'::jsonb then
    raise exception 'FALHOU 5: valores gravados';
  end if;

  -- 6. notify sem aresta: aviso flow_notify cortado em 500 caracteres e run completed
  v_res := manywolf.apply_flow_action(v_r1, 'n9',
    jsonb_build_object('kind', 'notify', 'message', '  ' || repeat('a', 600)), null, v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'completed', 'next_node_id', null) then
    raise exception 'FALHOU 6: %', v_res;
  end if;
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w1 and n.kind = 'flow_notify' and n.body = repeat('a', 500);
  if v_n <> 1 then raise exception 'FALHOU 6: % avisos', v_n; end if;
  if (select r.status from manywolf.flow_runs r where r.id = v_r1) is distinct from 'completed' then
    raise exception 'FALHOU 6: run não completou';
  end if;

  -- 7. tag de outro workspace, id inválido e remove_tag de outro workspace: run failed, nada gravado
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c2', 'c2');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm2')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'add_tag', 'tag_id', v_tgb), 'n2', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'failed', 'next_node_id', 'n1') then
    raise exception 'FALHOU 7: %', v_res;
  end if;
  if (select r.last_error from manywolf.flow_runs r where r.id = v_r)
     is distinct from 'A tag usada no fluxo não existe neste workspace.' then
    raise exception 'FALHOU 7: motivo';
  end if;
  if exists (select 1 from manywolf.contact_tags ct where ct.contact_id = v_c) then
    raise exception 'FALHOU 7: tag gravada';
  end if;

  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c3', 'c3');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm3')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'add_tag', 'tag_id', 'nao-e-uuid'), 'n2', v_job, v_tok);
  if v_res->>'run_status' is distinct from 'failed' then raise exception 'FALHOU 7: id inválido %', v_res; end if;

  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c4', 'c4');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm4')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'remove_tag', 'tag_id', v_tgb), 'n2', v_job, v_tok);
  if v_res->>'run_status' is distinct from 'failed' then raise exception 'FALHOU 7: remove_tag %', v_res; end if;

  -- 8. campo que só existe em outro workspace: run failed
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c5', 'c5');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm5')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1',
    jsonb_build_object('kind', 'set_field', 'field_key', 'cidade', 'value', 'Recife'), 'n2', v_job, v_tok);
  if v_res->>'run_status' is distinct from 'failed'
     or (select r.last_error from manywolf.flow_runs r where r.id = v_r)
        is distinct from 'O campo usado no fluxo não existe neste workspace.' then
    raise exception 'FALHOU 8: %', v_res;
  end if;
  if exists (select 1 from manywolf.contact_field_values v where v.contact_id = v_c) then
    raise exception 'FALHOU 8: valor gravado';
  end if;

  -- 9. valor inválido para o tipo (número, data inexistente, valor ausente): run failed, nada gravado
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c6', 'c6');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm6')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1',
    jsonb_build_object('kind', 'set_field', 'field_key', 'idade', 'value', 'abc'), 'n2', v_job, v_tok);
  if v_res->>'run_status' is distinct from 'failed'
     or (select r.last_error from manywolf.flow_runs r where r.id = v_r)
        is distinct from 'O valor da ação não é válido para o campo "idade".' then
    raise exception 'FALHOU 9: número %', v_res;
  end if;

  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c7', 'c7');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm7')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1',
    jsonb_build_object('kind', 'set_field', 'field_key', 'nascimento', 'value', '2026-02-30'), 'n2', v_job, v_tok);
  if v_res->>'run_status' is distinct from 'failed' then raise exception 'FALHOU 9: data %', v_res; end if;

  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c8', 'c8');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm8')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'set_field', 'field_key', 'apelido'), 'n2', v_job, v_tok);
  if v_res->>'run_status' is distinct from 'failed' then raise exception 'FALHOU 9: ausente %', v_res; end if;
  select count(*) into v_n from manywolf.contact_field_values v
  where v.workspace_id = v_w1 and v.contact_id <> v_c1;
  if v_n <> 0 then raise exception 'FALHOU 9: % valores gravados', v_n; end if;

  -- 10. pause_automation: conversa pausada, run completed no nó, e o próximo disparo do contato vira paused
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c9', 'c9');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm9')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'pause_automation'), 'n2', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'completed', 'next_node_id', 'n1') then
    raise exception 'FALHOU 10: %', v_res;
  end if;
  if (select c.automation_paused from manywolf.conversations c
      where c.workspace_id = v_w1 and c.ig_account_id = v_acc and c.contact_id = v_c) is distinct from true then
    raise exception 'FALHOU 10: conversa não pausada';
  end if;
  if manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm9b')->>'reason' is distinct from 'paused' then
    raise exception 'FALHOU 10: novo disparo não ficou paused';
  end if;

  -- 11. run fora de running (o do caso 10) ou em outro nó: applied false
  v_res := manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'add_tag', 'tag_id', v_tg1), 'n2', v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 11: run completed aplicou'; end if;
  if exists (select 1 from manywolf.contact_tags ct where ct.contact_id = v_c) then
    raise exception 'FALHOU 11: tag gravada';
  end if;

  -- 12. segundo notify em outro run gera outro aviso; handoff pausa, avisa com texto fixo e completa;
  -- repetir o handoff não gera 2º aviso
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c10', 'c10');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm10')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.apply_flow_action(v_r, 'n2', jsonb_build_object('kind', 'notify', 'message', 'oi'), 'n3', v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 12: nó errado aplicou'; end if;
  perform manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'notify', 'message', 'Chegou lead'), 'n2', v_job, v_tok);
  select count(*) into v_n from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'flow_notify';
  if v_n <> 2 then raise exception 'FALHOU 12: % avisos flow_notify', v_n; end if;
  v_res := manywolf.apply_flow_action(v_r, 'n2', jsonb_build_object('kind', 'handoff'), null, v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'run_status', 'completed', 'next_node_id', 'n2') then
    raise exception 'FALHOU 12: %', v_res;
  end if;
  if (select c.automation_paused from manywolf.conversations c
      where c.workspace_id = v_w1 and c.ig_account_id = v_acc and c.contact_id = v_c) is distinct from true then
    raise exception 'FALHOU 12: conversa não pausada';
  end if;
  v_res := manywolf.apply_flow_action(v_r, 'n2', jsonb_build_object('kind', 'handoff'), null, v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 12: repetição aplicou'; end if;
  select count(*) into v_n from manywolf.notifications n
  where n.workspace_id = v_w1 and n.kind = 'flow_handoff' and n.body = 'Um contato pediu atendimento humano.';
  if v_n <> 1 then raise exception 'FALHOU 12: % avisos flow_handoff', v_n; end if;

  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c11', 'c11');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm11')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'h1', 'running', null, null, null, v_job, v_tok);
  perform manywolf.apply_flow_action(v_r, 'h1', jsonb_build_object('kind', 'handoff'), null, v_job, v_tok);
  select count(*) into v_n from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'flow_handoff';
  if v_n <> 2 then raise exception 'FALHOU 12: handoff de outro contato não avisou (%)', v_n; end if;

  -- 13. ação desconhecida e notify sem texto: recusados sem aplicar
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c12', 'c12');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm12')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'n1', 'running', null, null, null, v_job, v_tok);
  begin
    perform manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'delete_contact'), 'n2', v_job, v_tok);
    raise exception 'FALHOU 13: ação desconhecida aceita';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.apply_flow_action(v_r, 'n1', jsonb_build_object('kind', 'notify', 'message', '  '), 'n2', v_job, v_tok);
    raise exception 'FALHOU 13: notify vazio aceito';
  exception when invalid_parameter_value then null;
  end;
  if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'n1' then
    raise exception 'FALHOU 13: run mudou';
  end if;

  -- 14. public_replies: pending com o comment_id do run; create repetido devolve a mesma linha e o mesmo texto;
  -- um claim só; sent avança; repetir o apply é sem efeito
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c13', 'c13');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm13')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'pr1', 'running', null, null, null, v_job, v_tok);
  v_res := manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_job, v_tok);
  v_pr := (v_res->>'public_reply_id')::uuid;
  if v_res - 'public_reply_id' is distinct from jsonb_build_object('status', 'pending', 'body', 'Olá', 'existed', false) then
    raise exception 'FALHOU 14: %', v_res;
  end if;
  if (select p.comment_id from manywolf.public_replies p where p.id = v_pr and p.workspace_id = v_w1)
     is distinct from v_tag || '_cm13' then
    raise exception 'FALHOU 14: comment_id';
  end if;
  v_res := manywolf.create_public_reply(v_r, 'pr1', 'Outro texto', v_job, v_tok);
  if v_res is distinct from jsonb_build_object('public_reply_id', v_pr, 'status', 'pending', 'body', 'Olá', 'existed', true) then
    raise exception 'FALHOU 14: create repetido %', v_res;
  end if;
  if not manywolf.claim_public_reply(v_pr, v_job, v_tok) then raise exception 'FALHOU 14: 1º claim'; end if;
  if manywolf.claim_public_reply(v_pr, v_job, v_tok) then raise exception 'FALHOU 14: 2º claim'; end if;
  v_res := manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1',
    jsonb_build_object('kind', 'sent', 'reply_id', ' 17890 ', 'next_node_id', 'm1', 'run_status', 'running'), v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'job_action', 'done') then
    raise exception 'FALHOU 14: sent %', v_res;
  end if;
  if not exists (select 1 from manywolf.public_replies p
                 where p.id = v_pr and p.status = 'sent' and p.provider_reply_id = '17890' and p.sent_at is not null) then
    raise exception 'FALHOU 14: linha depois do sent';
  end if;
  if (select r.current_node_id || ':' || r.status from manywolf.flow_runs r where r.id = v_r) is distinct from 'm1:running'
     or not exists (select 1 from manywolf.flow_run_steps s where s.run_id = v_r and s.node_id = 'pr1' and s.status = 'completed') then
    raise exception 'FALHOU 14: run depois do sent';
  end if;
  v_res := manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1',
    jsonb_build_object('kind', 'sent', 'reply_id', '17890', 'next_node_id', 'm1', 'run_status', 'running'), v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 14: apply repetido aplicou'; end if;

  -- 15. retry só com pausa (368): sem pause_until recusado; com pausa volta a pending e reagenda;
  -- final depois do claim grava o motivo e o run segue running
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c14', 'c14');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm14')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'pr1', 'running', null, null, null, v_job, v_tok);
  v_pr := (manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_job, v_tok)->>'public_reply_id')::uuid;
  perform manywolf.claim_public_reply(v_pr, v_job, v_tok);
  begin
    perform manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', jsonb_build_object('kind', 'retry'), v_job, v_tok);
    raise exception 'FALHOU 15: retry sem pausa aceito';
  exception when invalid_parameter_value then null;
  end;
  if (select p.status from manywolf.public_replies p where p.id = v_pr) is distinct from 'sending' then
    raise exception 'FALHOU 15: status mudou no retry recusado';
  end if;
  v_res := manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1',
    jsonb_build_object('kind', 'retry', 'pause_until', now() + interval '1 hour'), v_job, v_tok);
  if v_res->>'job_action' is distinct from 'reschedule' or v_res->>'run_at' is null then
    raise exception 'FALHOU 15: retry %', v_res;
  end if;
  if (select p.status from manywolf.public_replies p where p.id = v_pr) is distinct from 'pending'
     or (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_acc) < now() + interval '59 minutes' then
    raise exception 'FALHOU 15: depois do retry';
  end if;
  if not manywolf.claim_public_reply(v_pr, v_job, v_tok) then raise exception 'FALHOU 15: claim depois do retry'; end if;
  v_res := manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', jsonb_build_object('kind', 'final',
    'error_code', '100', 'last_error', 'O Instagram recusou o conteúdo da mensagem.',
    'next_node_id', 'm1', 'run_status', 'running'), v_job, v_tok);
  if v_res is distinct from jsonb_build_object('applied', true, 'job_action', 'done') then
    raise exception 'FALHOU 15: final %', v_res;
  end if;
  if not exists (select 1 from manywolf.public_replies p where p.id = v_pr and p.status = 'failed'
                 and p.error_code = '100' and p.error_message = 'O Instagram recusou o conteúdo da mensagem.') then
    raise exception 'FALHOU 15: linha depois do final';
  end if;
  if not exists (select 1 from manywolf.flow_runs r where r.id = v_r and r.status = 'running'
                 and r.current_node_id = 'm1' and r.last_error = 'O Instagram recusou o conteúdo da mensagem.')
     or not exists (select 1 from manywolf.flow_run_steps s where s.run_id = v_r and s.node_id = 'pr1' and s.status = 'failed') then
    raise exception 'FALHOU 15: run depois do final';
  end if;

  -- 16. final antes do envio: sem before_send exige sending (applied false); com before_send leva pending a failed
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c15', 'c15');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm15')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'pr1', 'running', null, null, null, v_job, v_tok);
  v_pr := (manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_job, v_tok)->>'public_reply_id')::uuid;
  v_res := manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', jsonb_build_object('kind', 'final',
    'error_code', 'auth', 'last_error', 'A conta do Instagram não está conectada.',
    'next_node_id', null, 'run_status', 'completed'), v_job, v_tok);
  if (v_res->>'applied')::boolean then raise exception 'FALHOU 16: final de pending sem before_send aplicou'; end if;
  v_res := manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', jsonb_build_object('kind', 'final',
    'before_send', true, 'error_code', 'auth', 'last_error', 'A conta do Instagram não está conectada.',
    'next_node_id', null, 'run_status', 'completed'), v_job, v_tok);
  if (v_res->>'applied')::boolean is distinct from true
     or (select p.status from manywolf.public_replies p where p.id = v_pr) is distinct from 'failed'
     or (select r.status from manywolf.flow_runs r where r.id = v_r) is distinct from 'completed' then
    raise exception 'FALHOU 16: before_send %', v_res;
  end if;

  -- 17. run de DM: create recusado e nada gravado
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c16', 'c16');
  v_r := (manywolf.start_flow_run(v_tdm, v_c, v_tag || '_mid16')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'pr1', 'running', null, null, null, v_job, v_tok);
  begin
    perform manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_job, v_tok);
    raise exception 'FALHOU 17: create em run de DM aceito';
  exception when invalid_parameter_value then null;
  end;
  if exists (select 1 from manywolf.public_replies p where p.run_id = v_r) then
    raise exception 'FALHOU 17: linha gravada';
  end if;

  -- 18. claim com run fora de running: false e a resposta segue pending
  v_c := manywolf.upsert_ig_contact(v_w1, v_tag || '_c17', 'c17');
  v_r := (manywolf.start_flow_run(v_tcm, v_c, v_tag || '_cm17')->>'run_id')::uuid;
  select j.id, j.claim_token into v_job, v_tok from pg_temp.mw_job(v_r) j;
  perform manywolf.acquire_run(v_r, v_job, v_tok);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'pr1', 'running', null, null, null, v_job, v_tok);
  v_pr := (manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_job, v_tok)->>'public_reply_id')::uuid;
  perform manywolf.advance_run(v_r, 'pr1', 'entered', 'pr1', 'waiting_input', null, null, null, v_job, v_tok);
  if manywolf.claim_public_reply(v_pr, v_job, v_tok) then raise exception 'FALHOU 18: claim com run waiting_input'; end if;
  if (select p.status from manywolf.public_replies p where p.id = v_pr) is distinct from 'pending' then
    raise exception 'FALHOU 18: status mudou';
  end if;

  -- 19. uma versão de cada função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('get_run_contact_tags', 'apply_flow_action', 'create_public_reply',
    'claim_public_reply', 'apply_public_reply_outcome');
  if v_n is distinct from 5 then raise exception 'FALHOU 19: % versões', v_n; end if;

  -- 20. RLS ligada em public_replies e nenhuma policy
  if not (select c.relrowsecurity from pg_class c where c.oid = 'manywolf.public_replies'::regclass) then
    raise exception 'FALHOU 20: RLS desligada';
  end if;
  select count(*) into v_n from pg_policies p where p.schemaname = 'manywolf' and p.tablename = 'public_replies';
  if v_n <> 0 then raise exception 'FALHOU 20: % policies', v_n; end if;

  -- 21. authenticated não executa nenhuma função nova nem lê public_replies
  set local role authenticated;
  begin
    perform manywolf.get_run_contact_tags(v_r1, array[v_tg1::text]);
    raise exception 'FALHOU 21: get_run_contact_tags';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.apply_flow_action(v_r, 'pr1', jsonb_build_object('kind', 'handoff'), null, v_job, v_tok);
    raise exception 'FALHOU 21: apply_flow_action';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.create_public_reply(v_r, 'pr2', 'Olá', v_job, v_tok);
    raise exception 'FALHOU 21: create_public_reply';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.claim_public_reply(v_pr, v_job, v_tok);
    raise exception 'FALHOU 21: claim_public_reply';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', jsonb_build_object('kind', 'final',
      'last_error', 'x', 'next_node_id', null, 'run_status', 'completed'), v_job, v_tok);
    raise exception 'FALHOU 21: apply_public_reply_outcome';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from manywolf.public_replies;
    raise exception 'FALHOU 21: select em public_replies';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: add_tag, remove_tag, set_field, notify, repetição sem efeito, tag e campo de outro workspace, valor inválido, pause_automation, handoff, public_replies com claim e repetição, retry com pausa, final, run de DM, versões, RLS e permissões passaram (rollback proposital)';
end
$$;
