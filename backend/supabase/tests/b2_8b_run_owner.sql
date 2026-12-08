-- Dono do run (B2.8b): acquire_run, recusa de quem não é dono nas 9 funções e os dois caminhos do Codex.
-- B2.8c: job que não é do run recusado (outro workspace, outro run, outro kind) e o caminho 2 nas duas ordens.
-- Os jobs são linhas do próprio teste; "recuperado e pego de novo" é o claim_token novo que o claim_jobs grava.
-- Não chama claim_jobs, que pegaria jobs reais do projeto.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r uuid;
  v_a manywolf.jobs;
  v_b manywolf.jobs;
  v_a2 uuid;
  v_b2 uuid;
  v_m uuid;
  v_pr uuid;
  v_res jsonb;
  v_steps bigint;
  v_n int;
  v_no jsonb := '{"applied": false}'::jsonb;
  v_no_done jsonb := '{"applied": false, "job_action": "done"}'::jsonb;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;

  -- fluxo de comentário publicado direto nas tabelas; o SQL não lê o grafo além do gatilho
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;

  -- job do run em execução, como o claim_jobs deixa: run_flow do workspace do run, o run no payload, status running
  -- e claim_token próprio (B2.8c)
  create function pg_temp.mw_job(p_run uuid, p_key text) returns manywolf.jobs
  language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), p_key, 'running', gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;
  -- recuperado pelo claim_jobs e pego de novo: claim novo
  create function pg_temp.mw_reclaim(p_id bigint) returns uuid
  language sql as $f$
    update manywolf.jobs set claim_token = gen_random_uuid(), locked_at = now(), attempts = attempts + 1
    where id = p_id
    returning claim_token;
  $f$;
  -- dono gravado no run: "job:claim"
  create function pg_temp.mw_owner(p_run uuid) returns text
  language sql as $f$
    select r.owner_job_id || ':' || r.owner_claim_token from manywolf.flow_runs r where r.id = p_run;
  $f$;
  -- run de comentário de um contato novo, em running no gatilho
  create function pg_temp.mw_run(p_t uuid, p_w uuid, p_src text) returns uuid
  language plpgsql as $f$
  declare v_c uuid;
  begin
    v_c := manywolf.upsert_ig_contact(p_w, p_src, p_src);
    return (manywolf.start_flow_run(p_t, v_c, p_src)->>'run_id')::uuid;
  end $f$;

  -- 1. acquire_run
  v_r := pg_temp.mw_run(v_t, v_w1, v_tag || '_cm1');
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_a1');
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_b1');
  -- 1a. sem dono: pega
  if not manywolf.acquire_run(v_r, v_a.id, v_a.claim_token)
     or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a.claim_token then
    raise exception 'FALHOU 1a: sem dono';
  end if;
  -- 1b. o mesmo job com claim novo (reschedule, retry ou recuperação): pega de novo e grava o claim novo
  v_a2 := pg_temp.mw_reclaim(v_a.id);
  if not manywolf.acquire_run(v_r, v_a.id, v_a2) or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a2 then
    raise exception 'FALHOU 1b: mesmo job com claim novo';
  end if;
  -- 1c. claim que não é o atual do job: false e o dono não muda
  if manywolf.acquire_run(v_r, v_a.id, v_a.claim_token) or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a2 then
    raise exception 'FALHOU 1c: claim antigo';
  end if;
  -- 1d. outro job com o dono vivo e o run em running: false e o dono não muda
  if manywolf.acquire_run(v_r, v_b.id, v_b.claim_token) or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a2 then
    raise exception 'FALHOU 1d: outro job com dono vivo';
  end if;
  -- 1e. dono concluído (finish_job zera o claim): outro job pega
  if manywolf.finish_job(v_a.id, v_a2, true) is distinct from 'done'
     or not manywolf.acquire_run(v_r, v_b.id, v_b.claim_token)
     or pg_temp.mw_owner(v_r) is distinct from v_b.id || ':' || v_b.claim_token then
    raise exception 'FALHOU 1e: dono concluído';
  end if;
  -- 1f. run esperando com o dono vivo: outro job pega (run fora de running não tem executor a proteger)
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_a1f');
  if not manywolf.advance_run(v_r, 'gatilho', 'entered', 'gatilho', 'waiting_input', null, now() + interval '1 day', null,
       v_b.id, v_b.claim_token)
     or not manywolf.acquire_run(v_r, v_a.id, v_a.claim_token)
     or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a.claim_token then
    raise exception 'FALHOU 1f: run esperando';
  end if;
  -- 1g. job vivo que não é deste run, com o run esperando (em que um job do run pega): false e o dono não muda.
  --     De outro workspace
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_b1g');
  update manywolf.jobs set workspace_id = v_w2 where id = v_b.id;
  if manywolf.acquire_run(v_r, v_b.id, v_b.claim_token) or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a.claim_token then
    raise exception 'FALHOU 1g: job de outro workspace';
  end if;
  -- 1h. apontando outro run
  select * into v_b from pg_temp.mw_job(pg_temp.mw_run(v_t, v_w1, v_tag || '_cm1h'), v_tag || '_b1h');
  if manywolf.acquire_run(v_r, v_b.id, v_b.claim_token) or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a.claim_token then
    raise exception 'FALHOU 1h: job de outro run';
  end if;
  -- 1i. de outro kind
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_b1i');
  update manywolf.jobs set kind = 'process_event' where id = v_b.id;
  if manywolf.acquire_run(v_r, v_b.id, v_b.claim_token) or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a.claim_token then
    raise exception 'FALHOU 1i: job de outro kind';
  end if;

  -- 2. as 9 funções recusam quem não é dono (B, outro job vivo, e A com o claim antigo), sem erro e sem efeito;
  --    a mesma chamada com o claim atual de A aplica
  v_r := pg_temp.mw_run(v_t, v_w1, v_tag || '_cm2');
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_a2');
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_b2');
  perform manywolf.acquire_run(v_r, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'm1', 'running', null, null, null, v_a.id, v_a.claim_token);
  v_a2 := pg_temp.mw_reclaim(v_a.id);
  perform manywolf.acquire_run(v_r, v_a.id, v_a2);

  -- Cada chamada que altera roda num comando e a conferência do estado no comando seguinte: uma subquery no mesmo
  -- comando lê o snapshot de antes da função e não vê o que ela gravou.

  -- 2a. create_outbound_message
  if manywolf.create_outbound_message(v_r, 'm1', 'Olá', '[]'::jsonb, v_b.id, v_b.claim_token) is distinct from v_no
     or manywolf.create_outbound_message(v_r, 'm1', 'Olá', '[]'::jsonb, v_a.id, v_a.claim_token) is distinct from v_no then
    raise exception 'FALHOU 2a: create_outbound_message';
  end if;
  if exists (select 1 from manywolf.messages m where m.run_id = v_r) then
    raise exception 'FALHOU 2a: mensagem criada por quem não é dono';
  end if;
  v_m := (manywolf.create_outbound_message(v_r, 'm1', 'Olá', '[]'::jsonb, v_a.id, v_a2)->>'message_id')::uuid;
  if v_m is null then raise exception 'FALHOU 2a: o dono não criou'; end if;

  -- 2b. claim_outbound_send
  if manywolf.claim_outbound_send(v_m, v_b.id, v_b.claim_token) or manywolf.claim_outbound_send(v_m, v_a.id, v_a.claim_token) then
    raise exception 'FALHOU 2b: claim_outbound_send';
  end if;
  if (select m.status from manywolf.messages m where m.id = v_m) is distinct from 'pending' then
    raise exception 'FALHOU 2b: status mudou';
  end if;
  if not manywolf.claim_outbound_send(v_m, v_a.id, v_a2) then raise exception 'FALHOU 2b: o dono não pegou'; end if;

  -- 2c. apply_send_outcome
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  v_res := jsonb_build_object('kind', 'sent', 'mid', v_tag || '_mid2', 'via_private_reply', false,
    'step_status', 'completed', 'next_node_id', 'pr1', 'run_status', 'running');
  if manywolf.apply_send_outcome(v_m, v_r, 'm1', v_res, v_b.id, v_b.claim_token) is distinct from v_no_done
     or manywolf.apply_send_outcome(v_m, v_r, 'm1', v_res, v_a.id, v_a.claim_token) is distinct from v_no_done then
    raise exception 'FALHOU 2c: apply_send_outcome';
  end if;
  if (select m.status from manywolf.messages m where m.id = v_m) is distinct from 'sending'
     or (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'm1'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps then
    raise exception 'FALHOU 2c: estado mudou';
  end if;
  if manywolf.apply_send_outcome(v_m, v_r, 'm1', v_res, v_a.id, v_a2)->>'applied' is distinct from 'true' then
    raise exception 'FALHOU 2c: o dono não aplicou';
  end if;
  if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'pr1' then
    raise exception 'FALHOU 2c: o run não avançou';
  end if;

  -- 2d. mark_private_reply_sent
  if manywolf.mark_private_reply_sent(v_r, v_b.id, v_b.claim_token)
     or manywolf.mark_private_reply_sent(v_r, v_a.id, v_a.claim_token) then
    raise exception 'FALHOU 2d: mark_private_reply_sent';
  end if;
  if (select r.private_reply_sent_at from manywolf.flow_runs r where r.id = v_r) is not null then
    raise exception 'FALHOU 2d: marcou sem ser dono';
  end if;
  if not manywolf.mark_private_reply_sent(v_r, v_a.id, v_a2) then raise exception 'FALHOU 2d: o dono não marcou'; end if;
  if (select r.private_reply_sent_at from manywolf.flow_runs r where r.id = v_r) is null then
    raise exception 'FALHOU 2d: horário não gravado';
  end if;

  -- 2e. create_public_reply
  if manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_b.id, v_b.claim_token) is distinct from v_no
     or manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_a.id, v_a.claim_token) is distinct from v_no then
    raise exception 'FALHOU 2e: create_public_reply';
  end if;
  if exists (select 1 from manywolf.public_replies p where p.run_id = v_r) then
    raise exception 'FALHOU 2e: resposta criada por quem não é dono';
  end if;
  v_pr := (manywolf.create_public_reply(v_r, 'pr1', 'Olá', v_a.id, v_a2)->>'public_reply_id')::uuid;
  if v_pr is null then raise exception 'FALHOU 2e: o dono não criou'; end if;

  -- 2f. claim_public_reply
  if manywolf.claim_public_reply(v_pr, v_b.id, v_b.claim_token) or manywolf.claim_public_reply(v_pr, v_a.id, v_a.claim_token) then
    raise exception 'FALHOU 2f: claim_public_reply';
  end if;
  if (select p.status from manywolf.public_replies p where p.id = v_pr) is distinct from 'pending' then
    raise exception 'FALHOU 2f: status mudou';
  end if;
  if not manywolf.claim_public_reply(v_pr, v_a.id, v_a2) then raise exception 'FALHOU 2f: o dono não pegou'; end if;

  -- 2g. apply_public_reply_outcome
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  v_res := jsonb_build_object('kind', 'sent', 'reply_id', v_tag || '_rp2', 'next_node_id', 'a1', 'run_status', 'running');
  if manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', v_res, v_b.id, v_b.claim_token) is distinct from v_no_done
     or manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', v_res, v_a.id, v_a.claim_token) is distinct from v_no_done then
    raise exception 'FALHOU 2g: apply_public_reply_outcome';
  end if;
  if (select p.status from manywolf.public_replies p where p.id = v_pr) is distinct from 'sending'
     or (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'pr1'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps then
    raise exception 'FALHOU 2g: estado mudou';
  end if;
  if manywolf.apply_public_reply_outcome(v_pr, v_r, 'pr1', v_res, v_a.id, v_a2)->>'applied' is distinct from 'true' then
    raise exception 'FALHOU 2g: o dono não aplicou';
  end if;
  if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'a1' then
    raise exception 'FALHOU 2g: o run não avançou';
  end if;

  -- 2h. apply_flow_action
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  v_res := jsonb_build_object('kind', 'notify', 'message', 'Novo lead');
  if manywolf.apply_flow_action(v_r, 'a1', v_res, 'x1', v_b.id, v_b.claim_token)->>'applied' is distinct from 'false'
     or manywolf.apply_flow_action(v_r, 'a1', v_res, 'x1', v_a.id, v_a.claim_token)->>'applied' is distinct from 'false' then
    raise exception 'FALHOU 2h: apply_flow_action';
  end if;
  if exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'flow_notify')
     or (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'a1'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps then
    raise exception 'FALHOU 2h: estado mudou';
  end if;
  if manywolf.apply_flow_action(v_r, 'a1', v_res, 'x1', v_a.id, v_a2)->>'applied' is distinct from 'true' then
    raise exception 'FALHOU 2h: o dono não aplicou';
  end if;

  -- 2i. advance_run
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  if manywolf.advance_run(v_r, 'x1', 'completed', null, 'completed', null, null, null, v_b.id, v_b.claim_token)
     or manywolf.advance_run(v_r, 'x1', 'completed', null, 'completed', null, null, null, v_a.id, v_a.claim_token) then
    raise exception 'FALHOU 2i: advance_run';
  end if;
  if (select r.status || ':' || r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'running:x1'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps then
    raise exception 'FALHOU 2i: estado mudou';
  end if;
  if not manywolf.advance_run(v_r, 'x1', 'completed', null, 'completed', null, null, null, v_a.id, v_a2) then
    raise exception 'FALHOU 2i: o dono não avançou';
  end if;

  -- 3. caminho 1 do Codex: A levou o run a p1 e criou a continuação B; o finish_job de A falhou (A segue vivo)
  v_r := pg_temp.mw_run(v_t, v_w1, v_tag || '_cm3');
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_a3');
  perform manywolf.acquire_run(v_r, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'p1', 'running', null, null, null, v_a.id, v_a.claim_token);
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_b3');
  -- B não pega o run nem cria a resposta pública (não chega ao 368)
  if manywolf.acquire_run(v_r, v_b.id, v_b.claim_token)
     or manywolf.create_public_reply(v_r, 'p1', 'Olá', v_b.id, v_b.claim_token) is distinct from v_no then
    raise exception 'FALHOU 3: B com A vivo';
  end if;
  -- 10 min depois A é recuperado; A e B pegos juntos no fim da pausa: A pega o run, B não
  v_a2 := pg_temp.mw_reclaim(v_a.id);
  v_b2 := pg_temp.mw_reclaim(v_b.id);
  if not manywolf.acquire_run(v_r, v_a.id, v_a2) or manywolf.acquire_run(v_r, v_b.id, v_b2) then
    raise exception 'FALHOU 3: acquire depois da recuperação';
  end if;
  -- só A faz o claim; A com o claim antigo também não
  v_pr := (manywolf.create_public_reply(v_r, 'p1', 'Olá', v_a.id, v_a2)->>'public_reply_id')::uuid;
  if manywolf.claim_public_reply(v_pr, v_b.id, v_b2) or manywolf.claim_public_reply(v_pr, v_a.id, v_a.claim_token)
     or not manywolf.claim_public_reply(v_pr, v_a.id, v_a2) then
    raise exception 'FALHOU 3: claim';
  end if;
  if (select count(*) || ':' || min(p.status) from manywolf.public_replies p where p.run_id = v_r) is distinct from '1:sending'
     or pg_temp.mw_owner(v_r) is distinct from v_a.id || ':' || v_a2 then
    raise exception 'FALHOU 3: estado';
  end if;

  -- 3b. ordem invertida: A recuperado ainda não pegou o run de novo e B pega (o claim gravado de A venceu)
  v_r := pg_temp.mw_run(v_t, v_w1, v_tag || '_cm3b');
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_a3b');
  perform manywolf.acquire_run(v_r, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'p1', 'running', null, null, null, v_a.id, v_a.claim_token);
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_b3b');
  v_a2 := pg_temp.mw_reclaim(v_a.id);
  if not manywolf.acquire_run(v_r, v_b.id, v_b.claim_token) or manywolf.acquire_run(v_r, v_a.id, v_a2) then
    raise exception 'FALHOU 3b: acquire';
  end if;
  v_pr := (manywolf.create_public_reply(v_r, 'p1', 'Olá', v_b.id, v_b.claim_token)->>'public_reply_id')::uuid;
  if manywolf.create_public_reply(v_r, 'p1', 'Olá', v_a.id, v_a2) is distinct from v_no
     or manywolf.claim_public_reply(v_pr, v_a.id, v_a2)
     or not manywolf.claim_public_reply(v_pr, v_b.id, v_b.claim_token) then
    raise exception 'FALHOU 3b: create e claim';
  end if;
  if (select count(*) || ':' || min(p.status) from manywolf.public_replies p where p.run_id = v_r) is distinct from '1:sending'
     or pg_temp.mw_owner(v_r) is distinct from v_b.id || ':' || v_b.claim_token then
    raise exception 'FALHOU 3b: estado';
  end if;

  -- 4. caminho 2 do Codex: o start S levou o run a m1 e deixou esperando; o finish_job de S falhou (S segue vivo)
  v_r := pg_temp.mw_run(v_t, v_w1, v_tag || '_cm4');
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_s4');
  perform manywolf.acquire_run(v_r, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'm1', 'running', null, null, null, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'm1', 'entered', 'm1', 'waiting_input', null, now() + interval '1 day', null,
    v_a.id, v_a.claim_token);
  -- a retomada R pega o run esperando com S vivo, avança para p1 e faz o claim da resposta pública
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_r4');
  if not manywolf.acquire_run(v_r, v_b.id, v_b.claim_token)
     or not manywolf.advance_run(v_r, 'm1', 'completed', 'p1', 'running', null, null, null, v_b.id, v_b.claim_token) then
    raise exception 'FALHOU 4: retomada com S vivo';
  end if;
  v_pr := (manywolf.create_public_reply(v_r, 'p1', 'Olá', v_b.id, v_b.claim_token)->>'public_reply_id')::uuid;
  if not manywolf.claim_public_reply(v_pr, v_b.id, v_b.claim_token) then raise exception 'FALHOU 4: claim de R'; end if;
  -- S recuperado (claim novo) roda com R no public_reply: não pega o run; S com o claim antigo também é recusado
  v_a2 := pg_temp.mw_reclaim(v_a.id);
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  if manywolf.acquire_run(v_r, v_a.id, v_a2)
     or manywolf.create_public_reply(v_r, 'p1', 'Olá', v_a.id, v_a2) is distinct from v_no
     or manywolf.claim_public_reply(v_pr, v_a.id, v_a2)
     or manywolf.claim_public_reply(v_pr, v_a.id, v_a.claim_token)
     or manywolf.advance_run(v_r, 'p1', 'completed', null, 'completed', null, null, null, v_a.id, v_a.claim_token) then
    raise exception 'FALHOU 4: S depois da recuperação';
  end if;
  if (select count(*) || ':' || min(p.status) from manywolf.public_replies p where p.run_id = v_r) is distinct from '1:sending'
     or (select r.status || ':' || r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'running:p1'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps
     or pg_temp.mw_owner(v_r) is distinct from v_b.id || ':' || v_b.claim_token then
    raise exception 'FALHOU 4: estado';
  end if;

  -- 4b. caminho 2 na ordem inversa: S recuperado roda primeiro, com o run esperando em m1. Sem input de retomada o
  --     engine não chama acquire_run e conclui; com o claim novo S não altera nada. Depois R retoma: um envio; R
  --     recuperado (retomada reprocessada) pega o run parado e nada mais se aplica
  v_r := pg_temp.mw_run(v_t, v_w1, v_tag || '_cm4b');
  select * into v_a from pg_temp.mw_job(v_r, v_tag || '_s4b');
  perform manywolf.acquire_run(v_r, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'gatilho', 'completed', 'm1', 'running', null, null, null, v_a.id, v_a.claim_token);
  perform manywolf.advance_run(v_r, 'm1', 'entered', 'm1', 'waiting_input', null, now() + interval '1 day', null,
    v_a.id, v_a.claim_token);
  v_a2 := pg_temp.mw_reclaim(v_a.id);
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  if manywolf.advance_run(v_r, 'm1', 'completed', 'p1', 'running', null, null, null, v_a.id, v_a2)
     or manywolf.create_public_reply(v_r, 'p1', 'Olá', v_a.id, v_a2) is distinct from v_no
     or manywolf.finish_job(v_a.id, v_a2, true) is distinct from 'done' then
    raise exception 'FALHOU 4b: S recuperado';
  end if;
  if (select r.status || ':' || r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'waiting_input:m1'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps
     or exists (select 1 from manywolf.public_replies p where p.run_id = v_r) then
    raise exception 'FALHOU 4b: estado depois de S';
  end if;
  -- R retoma e envia a resposta pública uma vez
  select * into v_b from pg_temp.mw_job(v_r, v_tag || '_r4b');
  if not manywolf.acquire_run(v_r, v_b.id, v_b.claim_token)
     or not manywolf.advance_run(v_r, 'm1', 'completed', 'p1', 'running', null, null, null, v_b.id, v_b.claim_token) then
    raise exception 'FALHOU 4b: retomada';
  end if;
  v_pr := (manywolf.create_public_reply(v_r, 'p1', 'Olá', v_b.id, v_b.claim_token)->>'public_reply_id')::uuid;
  if not manywolf.claim_public_reply(v_pr, v_b.id, v_b.claim_token) then raise exception 'FALHOU 4b: claim de R'; end if;
  v_res := jsonb_build_object('kind', 'sent', 'reply_id', v_tag || '_rp4b', 'next_node_id', null, 'run_status', 'completed');
  if manywolf.apply_public_reply_outcome(v_pr, v_r, 'p1', v_res, v_b.id, v_b.claim_token)->>'applied' is distinct from 'true' then
    raise exception 'FALHOU 4b: envio de R';
  end if;
  -- repetição
  v_b2 := pg_temp.mw_reclaim(v_b.id);
  select count(*) into v_steps from manywolf.flow_run_steps s where s.run_id = v_r;
  if not manywolf.acquire_run(v_r, v_b.id, v_b2)
     or manywolf.advance_run(v_r, 'm1', 'completed', 'p1', 'running', null, null, null, v_b.id, v_b2)
     or manywolf.claim_public_reply(v_pr, v_b.id, v_b2)
     or manywolf.apply_public_reply_outcome(v_pr, v_r, 'p1', v_res, v_b.id, v_b2) is distinct from v_no_done then
    raise exception 'FALHOU 4b: repetição';
  end if;
  if (select count(*) || ':' || min(p.status) from manywolf.public_replies p where p.run_id = v_r) is distinct from '1:sent'
     or (select r.status from manywolf.flow_runs r where r.id = v_r) is distinct from 'completed'
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r) is distinct from v_steps then
    raise exception 'FALHOU 4b: estado';
  end if;

  -- 5. colunas do dono, uma versão de cada função e nenhuma assinatura antiga
  select count(*) into v_n from information_schema.columns c
  where c.table_schema = 'manywolf' and c.table_name = 'flow_runs' and c.column_name in ('owner_job_id', 'owner_claim_token');
  if v_n is distinct from 2 then raise exception 'FALHOU 5: % colunas', v_n; end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('acquire_run', 'is_run_owner', 'advance_run', 'create_outbound_message',
    'mark_private_reply_sent', 'claim_outbound_send', 'apply_send_outcome', 'apply_flow_action', 'create_public_reply',
    'claim_public_reply', 'apply_public_reply_outcome');
  if v_n is distinct from 11 then raise exception 'FALHOU 5: % versões', v_n; end if;
  if to_regprocedure('manywolf.advance_run(uuid, text, text, text, text, timestamptz, timestamptz, text)') is not null
     or to_regprocedure('manywolf.create_outbound_message(uuid, text, text, jsonb)') is not null
     or to_regprocedure('manywolf.mark_private_reply_sent(uuid)') is not null
     or to_regprocedure('manywolf.claim_outbound_send(uuid)') is not null
     or to_regprocedure('manywolf.apply_send_outcome(uuid, uuid, text, jsonb)') is not null
     or to_regprocedure('manywolf.apply_flow_action(uuid, text, jsonb, text)') is not null
     or to_regprocedure('manywolf.create_public_reply(uuid, text, text)') is not null
     or to_regprocedure('manywolf.claim_public_reply(uuid)') is not null
     or to_regprocedure('manywolf.apply_public_reply_outcome(uuid, uuid, text, jsonb)') is not null then
    raise exception 'FALHOU 5: assinatura antiga';
  end if;

  -- 6. authenticated não executa acquire_run nem is_run_owner
  set local role authenticated;
  begin
    perform manywolf.acquire_run(v_r, v_b.id, v_b.claim_token);
    raise exception 'FALHOU 6: acquire_run';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.is_run_owner(v_r, v_b.id, v_b.claim_token);
    raise exception 'FALHOU 6: is_run_owner';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: acquire_run, recusa de quem não é dono nas 9 funções, caminho 1 do Codex nas duas ordens, caminho 2 do Codex, versões e permissões passaram (rollback proposital)';
end
$$;
