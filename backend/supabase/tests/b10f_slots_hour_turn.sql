-- 750 respostas privadas por hora por conta, atravessando a virada da hora (B10f; ressalva do Codex na B10b), sem
-- migration. Com 749 na hora atual, a 750ª reserva passa e a 751ª (claim_outbound_send_until com a conta na vaga)
-- volta slots_full sem mexer na mensagem nem no contador; a reschedule_job devolve a tentativa e marca a hora
-- seguinte. A virada é feita movendo a linha cheia e o job reagendado 1 hora para trás (o now() é fixo na transação):
-- o job volta a ser pego, a hora nova tem vaga, o claim passa e reserva nela (1), a hora velha fica em 750,
-- e o 2º claim da mesma mensagem não reserva (1 envio só). B10f3 (Codex na B10f2): um run_flow vencido de outro
-- workspace (a isca, como um job real do banco) não pode ser pego pelo teste: status, token, tentativas e
-- locked_at dele ficam iguais. B10f4 (Codex na B10f3): o teste não chama a claim_jobs, que trava jobs reais do banco
-- dividido (p_limit * 5 run_flow e a recuperação global dos presos); pega a posse só do próprio job, com as mesmas
-- condições da claim_jobs (pending, vencido, tentativas abaixo do máximo), e a isca não fica nem travada (xmax 0).
-- Como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_hour timestamptz := date_trunc('hour', now());
  v_w uuid; v_w2 uuid; v_isca bigint; v_acc uuid; v_ct uuid; v_f uuid; v_v uuid; v_t uuid; v_run uuid; v_msg uuid;
  v_job bigint; v_tok uuid := gen_random_uuid(); v_tok2 uuid;
  v_slot timestamptz;
  v_r jsonb;
  v_e jsonb := '{}'::jsonb;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  -- a isca: run_flow pendente e vencido há 1 min, como os do worker
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, next_run_at, attempts, max_attempts)
  values (v_w2, 'run_flow', jsonb_build_object('run_id', gen_random_uuid()), 'mwteste_isca:' || v_tag, 'pending',
    now() - interval '1 minute', 0, 5)
  returning id into v_isca;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  v_ct := manywolf.upsert_ig_contact(v_w, v_tag || '_c', 'c');
  insert into manywolf.flows (workspace_id, name, status) values (v_w, 'fluxo b10f', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  -- run do comentário em msg1 (private reply), com o job run_flow na última tentativa (5 de 5)
  v_run := (manywolf.start_flow_run(v_t, v_ct, v_tag || '_cm')->>'run_id')::uuid;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at, attempts,
    max_attempts)
  values (v_w, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_750:' || v_run, 'running', v_tok, now(), 5, 5)
  returning id into v_job;
  perform manywolf.acquire_run(v_run, v_job, v_tok);
  perform manywolf.advance_run(v_run, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok);
  v_msg := (manywolf.create_outbound_message(v_run, 'msg1', 'Olá', '[]'::jsonb, v_job, v_tok)->>'message_id')::uuid;

  -- 1) 749 na hora atual: a 750ª passa
  insert into manywolf.ig_rate_counters (ig_account_id, window_start, count) values (v_acc, v_hour, 749);
  v_slot := manywolf.reserve_private_reply_slot(v_acc);
  v_e := v_e || jsonb_build_object('vaga_750', v_slot = v_hour,
    'contador_750', (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_acc and r.window_start = v_hour));

  -- 2) a 751ª: slots_full, a mensagem segue pending e o contador não sobe
  v_r := manywolf.claim_outbound_send_until(v_msg, now() + interval '1 hour', v_acc, v_job, v_tok);
  v_e := v_e || jsonb_build_object('claim_751', v_r->>'reason',
    'mensagem_751', (select m.status from manywolf.messages m where m.id = v_msg),
    'contador_751', (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_acc and r.window_start = v_hour));

  -- 3) reschedule para a hora seguinte, sem gastar tentativa
  v_e := v_e || jsonb_build_object('reschedule', manywolf.reschedule_job(v_job, v_tok, v_hour + interval '1 hour'));
  -- leitura num comando à parte (o mesmo comando não vê o que a função acabou de gravar)
  v_e := v_e || jsonb_build_object('job_reagendado', (select j.status || ':' || j.attempts || ':' || (j.next_run_at = v_hour + interval '1 hour')
                       from manywolf.jobs j where j.id = v_job));

  -- 4) virada: a linha cheia vira a da hora anterior e o job reagendado fica vencido (o now() é fixo); o job
  --    é pego de novo e volta a ser o dono
  update manywolf.ig_rate_counters set window_start = window_start - interval '1 hour'
  where ig_account_id = v_acc and window_start = v_hour;
  --    (B10f4: só este job, pelo id, com as condições e as colunas da claim_jobs; nenhum job real é lido nem travado)
  update manywolf.jobs set next_run_at = next_run_at - interval '1 hour' where id = v_job;
  update manywolf.jobs j set status = 'running', locked_at = now(), attempts = j.attempts + 1,
    claim_token = gen_random_uuid(), updated_at = now()
  where j.id = v_job and j.status = 'pending' and j.next_run_at <= now() and j.attempts < j.max_attempts
  returning j.claim_token into v_tok2;
  if v_tok2 is null then
    raise exception 'FALHOU 2: o job reagendado não ficou pronto para ser pego na hora seguinte';
  end if;
  perform manywolf.acquire_run(v_run, v_job, v_tok2);
  v_r := manywolf.claim_outbound_send_until(v_msg, now() + interval '1 hour', v_acc, v_job, v_tok2);
  v_e := v_e || jsonb_build_object('claim_hora_nova', (v_r->>'claimed') || ':' || ((v_r->>'slot_window_start')::timestamptz = v_hour),
    'contador_hora_nova', (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_acc and r.window_start = v_hour),
    'contador_hora_velha', (select r.count from manywolf.ig_rate_counters r
                            where r.ig_account_id = v_acc and r.window_start = v_hour - interval '1 hour'),
    'mensagem_hora_nova', (select m.status from manywolf.messages m where m.id = v_msg),
    'tentativas', (select j.attempts || '/' || j.max_attempts from manywolf.jobs j where j.id = v_job),
    'isca', (select j.status || ':' || j.attempts || ':' || (j.claim_token is null) || ':' || (j.locked_at is null)
             || ':' || (j.xmax::text = '0') from manywolf.jobs j where j.id = v_isca));

  -- 5) 2º claim da mesma mensagem: não reserva nem envia de novo
  v_r := manywolf.claim_outbound_send_until(v_msg, now() + interval '1 hour', v_acc, v_job, v_tok2);
  v_e := v_e || jsonb_build_object('segundo_claim', v_r->>'reason',
    'contador_final', (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_acc and r.window_start = v_hour));

  if v_e is distinct from jsonb_build_object(
      'vaga_750', true, 'contador_750', 750,
      'claim_751', 'slots_full', 'mensagem_751', 'pending', 'contador_751', 750,
      'reschedule', 'pending', 'job_reagendado', 'pending:4:true',
      'claim_hora_nova', 'true:true', 'contador_hora_nova', 1, 'contador_hora_velha', 750,
      'mensagem_hora_nova', 'sending', 'tentativas', '5/5', 'isca', 'pending:0:true:true:true',
      'segundo_claim', 'not_claimed', 'contador_final', 1) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  raise exception 'OK: B10f: 750ª passa, 751ª slots_full sem mexer na mensagem nem no contador, reschedule sem gastar tentativa, na hora seguinte o claim reserva na hora nova (1) com a velha em 750, e o 2º claim não reserva passaram (rollback proposital)';
end
$$;
