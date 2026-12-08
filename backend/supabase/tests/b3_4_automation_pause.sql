-- Pausa da automação (B3.4): set_automation_paused e mark_conversation_read com papel certo e negado, outro workspace,
-- inexistente, não-membro e validação, nesta ordem; repetição sem UPDATE (ctid igual); end_paused_run com o run em
-- waiting_input, waiting_delay e running (pending vira failed, sending fica, 0 mensagem nova, passo skipped), quem não é
-- dono, nó errado e repetição sem efeito; retomar não reabre run; start_flow_run pausado e depois de retomar;
-- get_run_context com automation_paused; permissões e versões. B3.4b: end_paused_run relê a pausa sob o lock (as
-- conversas dos runs encerrados ficam pausadas) e, com a pausa desfeita, devolve ended false sem mudar nada.
-- O usuário é um que já existe em auth.users; o papel dele em w1 muda entre as chamadas. Os jobs são linhas do teste;
-- não chama claim_jobs.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_reason text := 'Automação pausada na conversa; o fluxo foi encerrado.';
  v_not_sent text := 'Não enviada: a automação foi pausada nesta conversa.';
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_accb uuid;
  v_k1 uuid; v_k2 uuid; v_k3 uuid; v_k4 uuid; v_k5 uuid; v_k6 uuid; v_k7 uuid; v_kb uuid;
  v_c1 uuid; v_c2 uuid; v_c4 uuid; v_cb uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r1 uuid; v_r2 uuid; v_r3 uuid; v_r4 uuid; v_r5 uuid; v_r6 uuid; v_r7 uuid;
  v_a1 manywolf.jobs; v_b1 manywolf.jobs; v_a2 manywolf.jobs; v_a3 manywolf.jobs; v_a4 manywolf.jobs;
  v_a5 manywolf.jobs; v_c5 manywolf.jobs;
  v_m3 uuid; v_m4 uuid; v_p3 uuid;
  v_ok jsonb := '{"applied": true, "run_status": "completed", "next_node_id": "gatilho"}'::jsonb;
  v_res jsonb; v_res_a1 jsonb; v_res_b1 jsonb; v_res_a2 jsonb; v_res_a3 jsonb; v_res_a4 jsonb;
  v_res_c5 jsonb; v_res_node jsonb; v_res_again jsonb;
  v_r5_before jsonb;
  v_r1_before jsonb;
  v_msgs_before int;
  v_ctid_before tid;
  v_ctid_after tid;
  v_s1 boolean; v_s1b boolean; v_s2 boolean; v_s2b boolean; v_s3 boolean; v_s4 boolean;
  v_l1 boolean; v_l1b boolean; v_l2 boolean;
  v_e_viewer_p text; v_e_viewer_l text; v_e_editor_p text; v_e_editor_l text;
  v_e_nm_p text; v_e_nm_l text; v_e_cb_p text; v_e_cb_l text; v_e_none_p text; v_e_none_l text;
  v_e_null_conv text; v_e_null text; v_e_nm_null text; v_e_viewer_null text; v_e_run text;
  v_start jsonb;
  v_n int;
  v_k8 uuid; v_c8 uuid; v_r8 uuid; v_a8 manywolf.jobs; v_m8 uuid; v_p8 uuid;
  v_r8_before jsonb; v_res8 jsonb; v_s8a boolean; v_s8b boolean;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_igb') returning id into v_accb;
  v_k1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k1', v_tag || 'k1');
  v_k2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k2', v_tag || 'k2');
  v_k3 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k3', v_tag || 'k3');
  v_k4 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k4', v_tag || 'k4');
  v_k5 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k5', v_tag || 'k5');
  v_k6 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k6', v_tag || 'k6');
  v_k7 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k7', v_tag || 'k7');
  v_kb := manywolf.upsert_ig_contact(v_w2, v_tag || '_kb', v_tag || 'kb');

  -- c1 das RPCs com 3 não lidas; c2 do run r1, pausada; c4 do start_flow_run, pausada; cb de w2
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count)
  values (v_w1, v_k1, 'instagram', v_acc, now() - interval '1 hour', now() - interval '1 hour', 3) returning id into v_c1;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, automation_paused)
  values (v_w1, v_k2, 'instagram', v_acc, now() - interval '1 hour', true) returning id into v_c2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, automation_paused)
  values (v_w1, v_k4, 'instagram', v_acc, now() - interval '1 hour', true) returning id into v_c4;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, unread_count)
  values (v_w2, v_kb, 'instagram', v_accb, now() - interval '1 hour', 2) returning id into v_cb;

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

  -- job do run em execução, como o claim_jobs deixa (B2.8c)
  create function pg_temp.mw_job(p_run uuid, p_key text) returns manywolf.jobs
  language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), p_key, 'running', gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;

  -- 1. RPCs do atendente como agent: pausa, repetição, retoma, repetição; marca como lida e repetição
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_s1 := manywolf.set_automation_paused(v_c1, true);
  reset role;
  select c.ctid into v_ctid_before from manywolf.conversations c where c.id = v_c1;
  set local role authenticated;
  v_s1b := manywolf.set_automation_paused(v_c1, true);
  reset role;
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_c1;
  if v_s1 is not true or v_s1b is not false or v_ctid_after is distinct from v_ctid_before
     or (select c.automation_paused from manywolf.conversations c where c.id = v_c1) is not true then
    raise exception 'FALHOU 1: pausa % e repetição % (ctid % → %)', v_s1, v_s1b, v_ctid_before, v_ctid_after;
  end if;
  if (select manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at)
      from manywolf.conversations c where c.id = v_c1) is distinct from 'in_service' then
    raise exception 'FALHOU 1: pausada fora de in_service';
  end if;

  set local role authenticated;
  v_s2 := manywolf.set_automation_paused(v_c1, false);
  reset role;
  select c.ctid into v_ctid_before from manywolf.conversations c where c.id = v_c1;
  set local role authenticated;
  v_s2b := manywolf.set_automation_paused(v_c1, false);
  reset role;
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_c1;
  if v_s2 is not true or v_s2b is not false or v_ctid_after is distinct from v_ctid_before
     or (select c.automation_paused from manywolf.conversations c where c.id = v_c1) is not false then
    raise exception 'FALHOU 1: retomada % e repetição %', v_s2, v_s2b;
  end if;

  set local role authenticated;
  v_l1 := manywolf.mark_conversation_read(v_c1);
  reset role;
  select c.ctid into v_ctid_before from manywolf.conversations c where c.id = v_c1;
  set local role authenticated;
  v_l1b := manywolf.mark_conversation_read(v_c1);
  reset role;
  select c.ctid into v_ctid_after from manywolf.conversations c where c.id = v_c1;
  if v_l1 is not true or v_l1b is not false or v_ctid_after is distinct from v_ctid_before
     or (select c.unread_count from manywolf.conversations c where c.id = v_c1) <> 0 then
    raise exception 'FALHOU 1: lida % e repetição %', v_l1, v_l1b;
  end if;

  -- 2. validação depois de papel e de não encontrado
  set local role authenticated;
  begin perform manywolf.set_automation_paused(v_c1, null); v_e_null := 'ok';
  exception when others then v_e_null := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_automation_paused(null, true); v_e_null_conv := 'ok';
  exception when others then v_e_null_conv := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_automation_paused(v_cb, true); v_e_cb_p := 'ok';
  exception when others then v_e_cb_p := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.mark_conversation_read(v_cb); v_e_cb_l := 'ok';
  exception when others then v_e_cb_l := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_automation_paused(gen_random_uuid(), true); v_e_none_p := 'ok';
  exception when others then v_e_none_p := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.mark_conversation_read(gen_random_uuid()); v_e_none_l := 'ok';
  exception when others then v_e_none_l := sqlstate || ' ' || sqlerrm; end;

  -- 3. quem não é membro, também com p_paused null (não encontrado vem antes da validação)
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  begin perform manywolf.set_automation_paused(v_c1, true); v_e_nm_p := 'ok';
  exception when others then v_e_nm_p := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.mark_conversation_read(v_c1); v_e_nm_l := 'ok';
  exception when others then v_e_nm_l := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_automation_paused(v_c1, null); v_e_nm_null := 'ok';
  exception when others then v_e_nm_null := sqlstate || ' ' || sqlerrm; end;
  reset role;

  -- 4. viewer e editor recusados (viewer também com null: papel antes da validação); admin pausa, retoma e marca
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  update manywolf.conversations c set unread_count = 2 where c.id = v_c1;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.set_automation_paused(v_c1, true); v_e_viewer_p := 'ok';
  exception when others then v_e_viewer_p := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.mark_conversation_read(v_c1); v_e_viewer_l := 'ok';
  exception when others then v_e_viewer_l := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.set_automation_paused(v_c1, null); v_e_viewer_null := 'ok';
  exception when others then v_e_viewer_null := sqlstate || ' ' || sqlerrm; end;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.set_automation_paused(v_c1, true); v_e_editor_p := 'ok';
  exception when others then v_e_editor_p := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.mark_conversation_read(v_c1); v_e_editor_l := 'ok';
  exception when others then v_e_editor_l := sqlstate || ' ' || sqlerrm; end;
  reset role;
  if (select c.automation_paused::text || ':' || c.unread_count from manywolf.conversations c where c.id = v_c1)
     is distinct from 'false:2' then
    raise exception 'FALHOU 4: recusa mudou a conversa';
  end if;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_s3 := manywolf.set_automation_paused(v_c1, true);
  v_s4 := manywolf.set_automation_paused(v_c1, false);
  v_l2 := manywolf.mark_conversation_read(v_c1);
  reset role;

  if v_e_null <> '22023 Informe se a automação fica pausada ou não.' then
    raise exception 'FALHOU 2: p_paused null %', v_e_null;
  end if;
  if v_e_cb_p <> 'P0002 Conversa não encontrada.' or v_e_cb_l <> v_e_cb_p or v_e_none_p <> v_e_cb_p
     or v_e_none_l <> v_e_cb_p or v_e_null_conv <> v_e_cb_p then
    raise exception 'FALHOU 2: outro workspace % | % inexistente % | % nulo %', v_e_cb_p, v_e_cb_l, v_e_none_p, v_e_none_l,
      v_e_null_conv;
  end if;
  if v_e_nm_p <> 'P0002 Conversa não encontrada.' or v_e_nm_l <> v_e_nm_p or v_e_nm_null <> v_e_nm_p then
    raise exception 'FALHOU 3: não-membro % | % | null %', v_e_nm_p, v_e_nm_l, v_e_nm_null;
  end if;
  if v_e_viewer_p <> '42501 Seu papel neste workspace não permite pausar ou retomar a automação.'
     or v_e_editor_p <> v_e_viewer_p or v_e_viewer_null <> v_e_viewer_p
     or v_e_viewer_l <> '42501 Seu papel neste workspace não permite marcar a conversa como lida.'
     or v_e_editor_l <> v_e_viewer_l then
    raise exception 'FALHOU 4: viewer % | % | null % editor % | %', v_e_viewer_p, v_e_viewer_l, v_e_viewer_null,
      v_e_editor_p, v_e_editor_l;
  end if;
  if v_s3 is not true or v_s4 is not true or v_l2 is not true
     or (select c.automation_paused::text || ':' || c.unread_count from manywolf.conversations c where c.id = v_c1)
        is distinct from 'false:0'
     or (select c.automation_paused::text || ':' || c.unread_count from manywolf.conversations c where c.id = v_cb)
        is distinct from 'false:2' then
    raise exception 'FALHOU 4: admin % % % ou conversa de w2 mudou', v_s3, v_s4, v_l2;
  end if;

  -- 5. end_paused_run. r1 (k2, conversa pausada) em waiting_input: a retomada B1 pega o run; A1, que deixou de ser
  -- dono, não encerra; B1 encerra. r2 (k3) em waiting_delay. r3 (k5) em running com mensagem e resposta pública pending
  -- no nó. r4 (k6) em running com a mensagem em sending. r5 (k7) em running: outro job vivo e nó errado sem efeito
  v_r1 := (manywolf.start_flow_run(v_t, v_k2, v_tag || '_cm1')->>'run_id')::uuid;
  v_r2 := (manywolf.start_flow_run(v_t, v_k3, v_tag || '_cm2')->>'run_id')::uuid;
  v_r3 := (manywolf.start_flow_run(v_t, v_k5, v_tag || '_cm3')->>'run_id')::uuid;
  v_r4 := (manywolf.start_flow_run(v_t, v_k6, v_tag || '_cm4')->>'run_id')::uuid;
  v_r5 := (manywolf.start_flow_run(v_t, v_k7, v_tag || '_cm5')->>'run_id')::uuid;
  -- r1 começa com a conversa c2 pausada: skipped_paused; montado em running aqui para o motor encerrar
  if (select r.status from manywolf.flow_runs r where r.id = v_r1) is distinct from 'skipped_paused' then
    raise exception 'FALHOU 5: start_flow_run com a conversa pausada não deu skipped_paused';
  end if;
  update manywolf.flow_runs r set status = 'running', finished_at = null where r.id = v_r1;
  if (select count(*) from manywolf.flow_runs r where r.id in (v_r1, v_r2, v_r3, v_r4, v_r5) and r.status = 'running') <> 5 then
    raise exception 'FALHOU 5: runs não montados';
  end if;

  select * into v_a1 from pg_temp.mw_job(v_r1, v_tag || '_a1');
  select * into v_a2 from pg_temp.mw_job(v_r2, v_tag || '_a2');
  select * into v_a3 from pg_temp.mw_job(v_r3, v_tag || '_a3');
  select * into v_a4 from pg_temp.mw_job(v_r4, v_tag || '_a4');
  select * into v_a5 from pg_temp.mw_job(v_r5, v_tag || '_a5');
  select * into v_c5 from pg_temp.mw_job(v_r5, v_tag || '_c5');
  if not manywolf.acquire_run(v_r1, v_a1.id, v_a1.claim_token) or not manywolf.acquire_run(v_r2, v_a2.id, v_a2.claim_token)
     or not manywolf.acquire_run(v_r3, v_a3.id, v_a3.claim_token) or not manywolf.acquire_run(v_r4, v_a4.id, v_a4.claim_token)
     or not manywolf.acquire_run(v_r5, v_a5.id, v_a5.claim_token) then
    raise exception 'FALHOU 5: acquire_run';
  end if;
  if not manywolf.advance_run(v_r1, 'gatilho', 'entered', 'gatilho', 'waiting_input', null, now() + interval '1 day', null,
       v_a1.id, v_a1.claim_token)
     or not manywolf.advance_run(v_r2, 'gatilho', 'entered', 'gatilho', 'waiting_delay', now() + interval '5 minutes', null,
       null, v_a2.id, v_a2.claim_token) then
    raise exception 'FALHOU 5: esperas não montadas';
  end if;
  v_m3 := (manywolf.create_outbound_message(v_r3, 'gatilho', 'texto r3', '[]'::jsonb, v_a3.id, v_a3.claim_token)
    ->>'message_id')::uuid;
  v_p3 := (manywolf.create_public_reply(v_r3, 'gatilho', 'resposta r3', v_a3.id, v_a3.claim_token)->>'public_reply_id')::uuid;
  v_m4 := (manywolf.create_outbound_message(v_r4, 'gatilho', 'texto r4', '[]'::jsonb, v_a4.id, v_a4.claim_token)
    ->>'message_id')::uuid;
  if not manywolf.claim_outbound_send(v_m4, v_a4.id, v_a4.claim_token) then
    raise exception 'FALHOU 5: claim da mensagem de r4';
  end if;

  -- B3.4b: end_paused_run relê a pausa sob o lock da conversa; as conversas de r2 (k3), r3 (k5) e r4 (k6) ficam
  -- pausadas (a de k5 e a de k6 nasceram no create_outbound_message)
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, automation_paused)
  values (v_w1, v_k3, 'instagram', v_acc, now() - interval '1 hour', true);
  update manywolf.conversations c set automation_paused = true where c.workspace_id = v_w1 and c.contact_id in (v_k5, v_k6);

  select count(*) into v_msgs_before from manywolf.messages m where m.workspace_id = v_w1;
  select * into v_b1 from pg_temp.mw_job(v_r1, v_tag || '_b1');
  if not manywolf.acquire_run(v_r1, v_b1.id, v_b1.claim_token) then
    raise exception 'FALHOU 5: a retomada não pegou o run esperando';
  end if;
  select to_jsonb(r) into v_r1_before from manywolf.flow_runs r where r.id = v_r1;
  v_res_a1 := manywolf.end_paused_run(v_r1, 'gatilho', v_a1.id, v_a1.claim_token);
  if (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r1) is distinct from v_r1_before then
    raise exception 'FALHOU 5: quem deixou de ser dono mudou r1';
  end if;
  v_res_b1 := manywolf.end_paused_run(v_r1, 'gatilho', v_b1.id, v_b1.claim_token);
  v_res_a2 := manywolf.end_paused_run(v_r2, 'gatilho', v_a2.id, v_a2.claim_token);
  v_res_a3 := manywolf.end_paused_run(v_r3, 'gatilho', v_a3.id, v_a3.claim_token);
  v_res_a4 := manywolf.end_paused_run(v_r4, 'gatilho', v_a4.id, v_a4.claim_token);
  select to_jsonb(r) into v_r5_before from manywolf.flow_runs r where r.id = v_r5;
  v_res_c5 := manywolf.end_paused_run(v_r5, 'gatilho', v_c5.id, v_c5.claim_token);
  v_res_node := manywolf.end_paused_run(v_r5, 'outro', v_a5.id, v_a5.claim_token);
  v_res_again := manywolf.end_paused_run(v_r1, 'gatilho', v_b1.id, v_b1.claim_token);
  begin perform manywolf.end_paused_run(gen_random_uuid(), 'gatilho', v_a5.id, v_a5.claim_token); v_e_run := 'ok';
  exception when others then v_e_run := sqlstate || ' ' || sqlerrm; end;

  if v_res_a1 is distinct from '{"applied": false, "run_status": "waiting_input", "next_node_id": "gatilho"}'::jsonb
     or v_res_b1 is distinct from v_ok or v_res_a2 is distinct from v_ok or v_res_a3 is distinct from v_ok
     or v_res_a4 is distinct from v_ok then
    raise exception 'FALHOU 5: retornos % % % % %', v_res_a1, v_res_b1, v_res_a2, v_res_a3, v_res_a4;
  end if;
  -- terminado: completed, finished_at, motivo, sem prazo, o dono de antes
  if (select count(*) from manywolf.flow_runs r
      where r.id in (v_r1, v_r2, v_r3, v_r4) and r.status = 'completed' and r.current_node_id = 'gatilho'
        and r.finished_at is not null and r.last_error = v_reason and r.next_run_at is null and r.waiting_until is null) <> 4
     or (select r.owner_job_id from manywolf.flow_runs r where r.id = v_r1) is distinct from v_b1.id then
    raise exception 'FALHOU 5: runs não terminaram completed com o motivo';
  end if;
  -- um passo skipped com o motivo em cada run
  if (select count(*) from manywolf.flow_run_steps s
      where s.run_id in (v_r1, v_r2, v_r3, v_r4) and s.status = 'skipped' and s.node_id = 'gatilho'
        and s.error_message = v_reason) <> 4
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r5) <> 0 then
    raise exception 'FALHOU 5: passos skipped';
  end if;
  -- nenhuma mensagem nova; pending de r3 failed sem mid, sending de r4 intacta, resposta pública de r3 failed
  if (select count(*) from manywolf.messages m where m.workspace_id = v_w1) <> v_msgs_before then
    raise exception 'FALHOU 5: mensagem nova';
  end if;
  if (select m.status || ':' || m.error_code || ':' || m.error_message || ':' || (m.provider_message_id is null)::text
      from manywolf.messages m where m.id = v_m3)
     is distinct from 'failed:automation_paused:' || v_not_sent || ':true'
     or (select m.status || ':' || (m.error_code is null)::text from manywolf.messages m where m.id = v_m4)
        is distinct from 'sending:true'
     or (select p.status || ':' || p.error_code || ':' || p.error_message from manywolf.public_replies p where p.id = v_p3)
        is distinct from 'failed:automation_paused:' || v_not_sent then
    raise exception 'FALHOU 5: mensagens e resposta pública';
  end if;
  -- quem não é dono, nó errado, repetição e inexistente
  if v_res_c5 is distinct from '{"applied": false, "run_status": "running", "next_node_id": "gatilho"}'::jsonb
     or v_res_node is distinct from v_res_c5
     or (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r5) is distinct from v_r5_before then
    raise exception 'FALHOU 5: não dono % ou nó errado % mudaram r5', v_res_c5, v_res_node;
  end if;
  if v_res_again is distinct from '{"applied": false, "run_status": "completed", "next_node_id": "gatilho"}'::jsonb
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r1 and s.status = 'skipped') <> 1 then
    raise exception 'FALHOU 5: repetição %', v_res_again;
  end if;
  if v_e_run <> 'P0002 Execução não encontrada.' then
    raise exception 'FALHOU 5: run inexistente %', v_e_run;
  end if;

  -- 6. get_run_context com automation_paused da conversa do run: c2 pausada; r5 sem conversa
  if (manywolf.get_run_context(v_r1)->'conversation'->>'automation_paused') is distinct from 'true'
     or (manywolf.get_run_context(v_r1)->'conversation'->>'id')::uuid is distinct from v_c2
     or manywolf.get_run_context(v_r5)->'conversation' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 6: contexto %', manywolf.get_run_context(v_r1)->'conversation';
  end if;

  -- 7. retomar (agent) não reabre r1; o mesmo fluxo não recomeça para k2 (already_served). c4 pausada:
  -- start_flow_run skipped_paused; retomada: running
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w1 and m.user_id = v_user;
  select to_jsonb(r) into v_r1_before from manywolf.flow_runs r where r.id = v_r1;
  v_start := manywolf.start_flow_run(v_t, v_k4, v_tag || '_cm6');
  v_r6 := (v_start->>'run_id')::uuid;
  if v_start->>'reason' is distinct from 'paused'
     or (select r.status from manywolf.flow_runs r where r.id = v_r6) is distinct from 'skipped_paused' then
    raise exception 'FALHOU 7: start_flow_run pausado %', v_start;
  end if;
  set local role authenticated;
  v_s1 := manywolf.set_automation_paused(v_c2, false);
  v_s2 := manywolf.set_automation_paused(v_c4, false);
  reset role;
  if v_s1 is not true or v_s2 is not true
     or (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r1) is distinct from v_r1_before then
    raise exception 'FALHOU 7: retomar % % mudou r1', v_s1, v_s2;
  end if;
  v_start := manywolf.start_flow_run(v_t, v_k2, v_tag || '_cm7');
  if v_start is distinct from '{"run_id": null, "created": false, "reason": "already_served"}'::jsonb then
    raise exception 'FALHOU 7: o mesmo fluxo recomeçou para k2 %', v_start;
  end if;
  v_start := manywolf.start_flow_run(v_t, v_k4, v_tag || '_cm8');
  v_r7 := (v_start->>'run_id')::uuid;
  if v_start->>'created' is distinct from 'true' or v_start->>'reason' is not null
     or (select r.status from manywolf.flow_runs r where r.id = v_r7) is distinct from 'running' then
    raise exception 'FALHOU 7: start_flow_run depois de retomar %', v_start;
  end if;

  -- 7b. B3.4b: pausa e retomada (agent) entre a leitura do motor e o lock: r8 (k8) em running, com mensagem e resposta
  -- pública pending no nó; end_paused_run devolve ended false e nada muda
  v_k8 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k8', v_tag || 'k8');
  v_r8 := (manywolf.start_flow_run(v_t, v_k8, v_tag || '_cm9')->>'run_id')::uuid;
  select * into v_a8 from pg_temp.mw_job(v_r8, v_tag || '_a8');
  if not manywolf.acquire_run(v_r8, v_a8.id, v_a8.claim_token) then raise exception 'FALHOU 7b: acquire_run'; end if;
  v_m8 := (manywolf.create_outbound_message(v_r8, 'gatilho', 'texto r8', '[]'::jsonb, v_a8.id, v_a8.claim_token)
    ->>'message_id')::uuid;
  v_p8 := (manywolf.create_public_reply(v_r8, 'gatilho', 'resposta r8', v_a8.id, v_a8.claim_token)->>'public_reply_id')::uuid;
  select c.id into v_c8 from manywolf.conversations c where c.workspace_id = v_w1 and c.contact_id = v_k8;
  set local role authenticated;
  v_s8a := manywolf.set_automation_paused(v_c8, true);
  v_s8b := manywolf.set_automation_paused(v_c8, false);
  reset role;
  select to_jsonb(r) into v_r8_before from manywolf.flow_runs r where r.id = v_r8;
  select count(*) into v_msgs_before from manywolf.messages m where m.workspace_id = v_w1;
  v_res8 := manywolf.end_paused_run(v_r8, 'gatilho', v_a8.id, v_a8.claim_token);
  if v_s8a is not true or v_s8b is not true
     or v_res8 is distinct from '{"ended": false, "reason": "not_paused"}'::jsonb then
    raise exception 'FALHOU 7b: pausa % retomada % end_paused_run %', v_s8a, v_s8b, v_res8;
  end if;
  if (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r8) is distinct from v_r8_before
     or (select count(*) from manywolf.flow_run_steps s where s.run_id = v_r8) <> 0
     or (select count(*) from manywolf.messages m where m.workspace_id = v_w1) <> v_msgs_before
     or (select m.status || ':' || (m.error_code is null)::text from manywolf.messages m where m.id = v_m8)
        is distinct from 'pending:true'
     or (select p.status || ':' || (p.error_code is null)::text from manywolf.public_replies p where p.id = v_p8)
        is distinct from 'pending:true' then
    raise exception 'FALHOU 7b: pausa desfeita mudou run, passo, mensagem ou resposta pública';
  end if;

  -- 8. permissões, uma versão de cada, security definer com search_path vazio; as RPCs do atendente não citam runs
  if not has_function_privilege('authenticated', 'manywolf.set_automation_paused(uuid, boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.mark_conversation_read(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.set_automation_paused(uuid, boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.mark_conversation_read(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.end_paused_run(uuid, text, bigint, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.end_paused_run(uuid, text, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.end_paused_run(uuid, text, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.get_run_context(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.get_run_context(uuid)', 'execute') then
    raise exception 'FALHOU 8: permissões';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('end_paused_run', 'set_automation_paused', 'mark_conversation_read', 'get_run_context')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 4 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('end_paused_run', 'set_automation_paused', 'mark_conversation_read',
                      'get_run_context')) <> 4 then
    raise exception 'FALHOU 8: versões';
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('set_automation_paused', 'mark_conversation_read')
               and p.prosrc ~* 'flow_runs') then
    raise exception 'FALHOU 8: RPC do atendente cita flow_runs';
  end if;

  raise exception 'OK: pausa, retomada e lida do agent e do admin, repetição sem UPDATE, pausada em in_service, p_paused null, outro workspace, inexistente, nulo e não-membro com P0002 antes da validação, viewer e editor com 42501 antes da validação e sem mudar a conversa, end_paused_run em waiting_input, waiting_delay e running com completed, passo skipped e motivo, pending e resposta pública failed, sending intacta e 0 mensagem nova, quem deixou de ser dono, outro job vivo, nó errado, repetição e inexistente sem efeito, contexto com automation_paused, retomar sem reabrir run, mesmo fluxo sem recomeçar, start_flow_run skipped_paused pausado e running depois de retomar, B3.4b: pausa desfeita antes do lock com ended false e run, passo, mensagem e resposta pública intactos, permissões e versões passaram (rollback proposital)';
end
$$;
