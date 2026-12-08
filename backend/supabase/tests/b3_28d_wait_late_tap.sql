-- Toque gravado depois do prazo com o relógio do banco ainda antes dele (B3.28d, 20261204120000). Antes dela: PENDENTE.
-- Depois, pela advance_message_wait com jobs donos do run como o motor (acquire_run antes): (1) prazo now() + 1 s e
-- toque com horário da Meta now() + 2 s, job do toque primeiro: não move e devolve aguardar; o job do prazo antes do
-- vencimento também aguarda; vencido o prazo (o toque segue depois dele), o job do prazo move para o lembrete; (2) toque
-- antes do prazo e no prazo, com o prazo ainda não vencido: o job do toque move para o botão; (3) sem toque gravado,
-- antes do prazo: o toque do próprio job vale (como antes) e o job do prazo não move; (4) uma versão, atributos e
-- grants. Cada chamada e cada leitura em comandos separados. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_acc uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r uuid;
  v_a manywolf.jobs;
  v_b manywolf.jobs;
  v_res jsonb;
  v_node text;
  v_status text;
  v_n int;
  v_case record;
  v_mark text := 'p' || substr(md5(random()::text), 1, 20);
begin
  -- antes da B3.28d: a função ainda não existe ou é a da B3.28c (md5 do prosrc com LF)
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'advance_message_wait'
                   and md5(replace(p.prosrc, E'\r\n', E'\n')) <> '50405a9ced806b962148e38083d94261') then
    raise exception 'PENDENTE: toque gravado depois do prazo aguardando o prazo ainda não aplicado (antes da 20261204120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;
  -- fluxo de DM publicado direto nas tabelas; o SQL só lê o gatilho
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_dm_keyword', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  create function pg_temp.mw_job(p_run uuid, p_key text) returns manywolf.jobs language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), p_key, 'running', gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;
  -- run de um contato novo em espera no m1, entrado há 2 min, com o prazo dado
  create function pg_temp.mw_wait(p_t uuid, p_w uuid, p_acc uuid, p_src text, p_until timestamptz) returns uuid
  language plpgsql as $f$
  declare v_c uuid; v_run uuid;
  begin
    v_c := manywolf.upsert_ig_contact(p_w, p_src, p_src);
    perform manywolf.upsert_ig_conversation(p_w, p_acc, v_c);
    v_run := (manywolf.start_flow_run(p_t, v_c, p_src)->>'run_id')::uuid;
    update manywolf.flow_runs r set status = 'waiting_input', current_node_id = 'm1', waiting_until = p_until
    where r.id = v_run;
    insert into manywolf.flow_run_steps (workspace_id, run_id, node_id, status, created_at)
    values (p_w, v_run, 'm1', 'entered', now() - interval '2 minutes');
    return v_run;
  end $f$;
  -- toque gravado como a ingest grava (messages.sent_at = horário da Meta)
  create function pg_temp.mw_tap(p_run uuid, p_mark text, p_at timestamptz) returns void language plpgsql as $f$
  declare v_conv uuid; v_w uuid;
  begin
    select c.id, c.workspace_id into v_conv, v_w
    from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id
    join manywolf.conversations c on c.workspace_id = r.workspace_id and c.contact_id = r.contact_id
      and c.ig_account_id = t.ig_account_id
    where r.id = p_run;
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
      sent_at, raw_payload)
    values (v_w, v_conv, 'inbound', 'Quero', 'received', 'instagram', 'mid_' || gen_random_uuid(), p_at,
      jsonb_build_object('postback', jsonb_build_object('title', 'Quero', 'payload', p_mark)));
  end $f$;
  create function pg_temp.mw_call(p_run uuid, p_job manywolf.jobs, p_input text, p_mark text) returns jsonb
  language plpgsql as $f$
  begin
    if not manywolf.acquire_run(p_run, p_job.id, p_job.claim_token) then
      return jsonb_build_object('acquired', false);
    end if;
    return manywolf.advance_message_wait(p_run, 'm1', jsonb_build_object(p_mark, 'm2', 'timeout', 'm3'), p_input,
      case when p_input = 'reply' then p_mark end, p_job.id, p_job.claim_token);
  end $f$;

  -- 1. prazo now() + 1 s, toque da Meta now() + 2 s, job do toque primeiro: aguarda e não move
  v_r := pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_skew', now() + interval '1 second');
  perform pg_temp.mw_tap(v_r, v_mark, now() + interval '2 seconds');
  v_b := pg_temp.mw_job(v_r, v_tag || ':toque:' || v_r);
  v_a := pg_temp.mw_job(v_r, v_tag || ':prazo:' || v_r);
  v_res := pg_temp.mw_call(v_r, v_b, 'reply', v_mark);
  if v_res is distinct from '{"moved": false, "aguardar": true}'::jsonb then
    raise exception 'FALHOU 1: job do toque com o toque gravado depois do prazo devolveu %', v_res;
  end if;
  select r.current_node_id, r.status into v_node, v_status from manywolf.flow_runs r where r.id = v_r;
  if v_node is distinct from 'm1' or v_status is distinct from 'waiting_input' then
    raise exception 'FALHOU 1: o run saiu da espera (% em %)', v_status, v_node;
  end if;
  -- o job do prazo antes do vencimento também aguarda
  v_res := pg_temp.mw_call(v_r, v_a, 'timeout', v_mark);
  if v_res is distinct from '{"moved": false, "aguardar": true}'::jsonb then
    raise exception 'FALHOU 1: job do prazo antes do vencimento devolveu %', v_res;
  end if;
  -- vencido o prazo (o toque continua 1 s depois dele): o job do prazo move para o lembrete
  update manywolf.flow_runs r set waiting_until = now() - interval '1 second' where r.id = v_r;
  update manywolf.messages m set sent_at = now()
  where m.conversation_id in (select c.id from manywolf.conversations c join manywolf.flow_runs r
    on r.contact_id = c.contact_id and r.workspace_id = c.workspace_id where r.id = v_r) and m.direction = 'inbound';
  v_res := pg_temp.mw_call(v_r, v_a, 'timeout', v_mark);
  if v_res is distinct from '{"moved": true, "decided": "timeout", "next_node_id": "m3"}'::jsonb then
    raise exception 'FALHOU 1: job do prazo depois do vencimento devolveu %', v_res;
  end if;
  select r.current_node_id into v_node from manywolf.flow_runs r where r.id = v_r;
  select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r and s.node_id = 'm1' and s.status = 'completed';
  if v_node is distinct from 'm3' or v_n <> 1 then
    raise exception 'FALHOU 1: depois do vencimento o run ficou em % com % passos m1 completed', v_node, v_n;
  end if;

  -- 2. toque antes do prazo e no prazo, prazo ainda não vencido (now() + 1 min): o job do toque move para o botão
  for v_case in select * from (values ('antes', interval '30 seconds'), ('no prazo', interval '60 seconds')) c(nome, quando)
  loop
    v_r := pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_' || replace(v_case.nome, ' ', ''), now() + interval '1 minute');
    perform pg_temp.mw_tap(v_r, v_mark, now() + v_case.quando);
    v_b := pg_temp.mw_job(v_r, v_tag || ':toque:' || v_r);
    v_res := pg_temp.mw_call(v_r, v_b, 'reply', v_mark);
    if v_res is distinct from '{"moved": true, "decided": "reply", "next_node_id": "m2"}'::jsonb then
      raise exception 'FALHOU 2: toque % do prazo devolveu %', v_case.nome, v_res;
    end if;
  end loop;

  -- 3. sem toque gravado, antes do prazo: o toque do próprio job vale (como antes); o job do prazo não move
  v_r := pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_semtoque', now() + interval '1 minute');
  v_a := pg_temp.mw_job(v_r, v_tag || ':prazo:' || v_r);
  v_res := pg_temp.mw_call(v_r, v_a, 'timeout', v_mark);
  if v_res is distinct from '{"moved": false}'::jsonb then
    raise exception 'FALHOU 3: job do prazo antes do vencimento, sem toque, devolveu %', v_res;
  end if;
  v_b := pg_temp.mw_job(v_r, v_tag || ':toque:' || v_r);
  v_res := pg_temp.mw_call(v_r, v_b, 'reply', v_mark);
  if v_res is distinct from '{"moved": true, "decided": "reply", "next_node_id": "m2"}'::jsonb then
    raise exception 'FALHOU 3: toque sem mensagem gravada antes do prazo devolveu %', v_res;
  end if;

  -- 4. uma versão, atributos e grants de antes
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'advance_message_wait';
  if v_n <> 1 or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'advance_message_wait' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_run_id uuid, p_node_id text, p_targets jsonb, p_input text, p_mark text, p_job_id bigint, p_claim_token uuid') then
    raise exception 'FALHOU 4: versões ou atributos (% versões)', v_n;
  end if;
  if not has_function_privilege('service_role', 'manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)', 'execute') then
    raise exception 'FALHOU 4: grants';
  end if;

  raise exception 'OK: B3.28d: toque gravado depois do prazo com o relógio do banco antes dele aguarda, nos dois jobs, e vencido o prazo o job do prazo leva ao lembrete; toque antes e no prazo segue o botão antes do vencimento; sem toque gravado o toque do job vale e o prazo não move; versão, atributos e grants (rollback proposital)';
end
$$;
