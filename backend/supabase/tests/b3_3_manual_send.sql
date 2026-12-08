-- Envio manual (B3.3): sucesso com agent e admin, repetição do client_message_id, papéis, não-membro, outro
-- workspace, janela de 24 h, texto, pausa com e sem run, run intacto, chamada ao worker, resultado do worker
-- (apply_manual_send_outcome com o claim do job) e permissões. B3.3b: conta fora de connected, contato sem igsid,
-- conversa resolvida reaberta e a varredura fail_orphan_manual_messages.
-- O usuário é um que já existe em auth.users; o papel dele em w1 muda entre as chamadas. As chamadas do atendente
-- rodam como authenticated e guardam o resultado; as conferências rodam como postgres. Não chama claim_jobs.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_worker_url text := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker';
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_accb uuid;
  v_k1 uuid; v_k2 uuid; v_k3 uuid; v_k4 uuid; v_kb uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_c4 uuid; v_cb uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r uuid;
  v_run_before jsonb;
  v_cm1 uuid := gen_random_uuid();
  v_cm2 uuid := gen_random_uuid();
  v_cm3 uuid := gen_random_uuid();
  v_cm4 uuid := gen_random_uuid();
  v_r1 jsonb; v_r1b jsonb; v_r2 jsonb; v_r3 jsonb; v_r4 jsonb;
  -- fila do pg_net só desta transação. O net.http_post roda no bloco com exception do send_manual_message, uma
  -- subtransação (PostgreSQL 17, pl_exec.c:1777), então o xmin da linha não é o xid do topo. Linha visível com xmin
  -- "in progress" é desta transação ou de subtransação dela (xid8funcs.c:663, procarray.c:1442, xact.c:992); a de
  -- outra transação, como o POST do cron, só fica visível depois do commit. v_top dá a época do xid8 montado do xmin
  v_top bigint := pg_current_xact_id()::text::bigint;
  v_q1 int; v_q2 int;
  v_e_c3 text; v_e_c4 text; v_e_empty text; v_e_space text; v_e_uspace text; v_e_null text; v_e_1001 text;
  v_e_cmid text; v_e_cb text; v_e_none text; v_e_nm text; v_e_viewer text; v_e_editor text;
  v_m1 uuid; v_m2 uuid; v_m3 uuid; v_in uuid;
  v_j1 manywolf.jobs;
  v_j2 manywolf.jobs;
  v_j3 manywolf.jobs;
  v_ctx jsonb;
  v_res jsonb;
  v_no jsonb := '{"applied": false, "job_action": "done"}'::jsonb;
  v_n int;
  v_acc2 uuid;
  v_k5 uuid; v_k6 uuid; v_k7 uuid;
  v_c5 uuid; v_c6 uuid; v_c7 uuid;
  v_r5 jsonb;
  v_e_nr text; v_e_disc text; v_e_noig text;
  v_jobs_before int;
  v_mo1 uuid; v_mo2 uuid; v_mo3 uuid; v_mo4 uuid; v_mo5 uuid; v_mo6 uuid; v_mo7 uuid; v_mo8 uuid;
  v_n1 int; v_n2 int;
  v_orphan text := 'Não confirmamos o envio. Confira no Instagram antes de reenviar.';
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
  v_kb := manywolf.upsert_ig_contact(v_w2, v_tag || '_kb', v_tag || 'kb');

  -- c1 sem run, janela aberta por 1 s; c2 com run esperando resposta; c3 no limite exato de 24 h; c4 sem inbound;
  -- cb de w2, janela aberta
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_k1, 'instagram', v_acc, now() - interval '23 hours 59 minutes 59 seconds',
    now() - interval '23 hours 59 minutes 59 seconds')
  returning id into v_c1;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_k2, 'instagram', v_acc, now() - interval '1 hour', now() - interval '1 hour') returning id into v_c2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_k3, 'instagram', v_acc, now() - interval '24 hours', now() - interval '24 hours') returning id into v_c3;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_k4, 'instagram', v_acc, now() - interval '1 hour', null) returning id into v_c4;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w2, v_kb, 'instagram', v_accb, now() - interval '1 hour', now() - interval '1 hour') returning id into v_cb;

  -- run do contato de c2 em waiting_input, com dono gravado
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo teste', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', '{}'::jsonb)),
    'edges', '[]'::jsonb))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_r := (manywolf.start_flow_run(v_t, v_k2, v_tag || '_cm')->>'run_id')::uuid;
  update manywolf.flow_runs r
  set status = 'waiting_input', waiting_until = now() + interval '1 hour', owner_job_id = -1,
      owner_claim_token = gen_random_uuid()
  where r.id = v_r;
  select to_jsonb(r) into v_run_before from manywolf.flow_runs r where r.id = v_r;
  if v_run_before->>'status' is distinct from 'waiting_input' then raise exception 'FALHOU: run de c2 não montado'; end if;

  -- 1. agent envia em c1 (janela aberta por 1 s) e em c2 (run ativo)
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r1 := manywolf.send_manual_message(v_c1, 'Olá, tudo bem?', v_cm1);
  reset role;
  select count(*) into v_q1 from net.http_request_queue q
  where q.url = v_worker_url
    and pg_xact_status((v_top + (q.xmin::text::bigint - v_top % 4294967296 + 6442450944) % 4294967296
                        - 2147483648)::text::xid8) = 'in progress';
  set local role authenticated;
  -- repetição com outro texto: a mesma mensagem, sem chamada nova ao worker
  v_r1b := manywolf.send_manual_message(v_c1, 'outro texto', v_cm1);
  reset role;
  select count(*) into v_q2 from net.http_request_queue q
  where q.url = v_worker_url
    and pg_xact_status((v_top + (q.xmin::text::bigint - v_top % 4294967296 + 6442450944) % 4294967296
                        - 2147483648)::text::xid8) = 'in progress';
  set local role authenticated;
  v_r2 := manywolf.send_manual_message(v_c2, 'Com run ativo', v_cm2);
  -- 1000 code points (4000 bytes) passam
  v_r3 := manywolf.send_manual_message(v_c1, repeat('😀', 1000), v_cm3);

  -- 2. recusas do agent
  begin perform manywolf.send_manual_message(v_c3, 'x', gen_random_uuid()); v_e_c3 := 'ok';
  exception when others then v_e_c3 := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(v_c4, 'x', gen_random_uuid()); v_e_c4 := 'ok';
  exception when others then v_e_c4 := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(v_c1, '', gen_random_uuid()); v_e_empty := 'ok';
  exception when others then v_e_empty := sqlstate || ' ' || sqlerrm; end;
  -- espaço, tab, LF, CR, FF e VT
  begin
    perform manywolf.send_manual_message(v_c1, ' ' || chr(9) || chr(10) || chr(13) || chr(12) || chr(11) || ' ',
      gen_random_uuid());
    v_e_space := 'ok';
  exception when others then v_e_space := sqlstate || ' ' || sqlerrm; end;
  -- espaços Unicode do \s do JS: NBSP, ideográfico, BOM, U+2000 e U+200A
  begin
    perform manywolf.send_manual_message(v_c1, chr(160) || chr(12288) || chr(65279) || chr(8192) || chr(8202),
      gen_random_uuid());
    v_e_uspace := 'ok';
  exception when others then v_e_uspace := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(v_c1, null, gen_random_uuid()); v_e_null := 'ok';
  exception when others then v_e_null := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(v_c1, repeat('a', 1001), gen_random_uuid()); v_e_1001 := 'ok';
  exception when others then v_e_1001 := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(v_c1, 'x', null); v_e_cmid := 'ok';
  exception when others then v_e_cmid := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(v_cb, 'x', gen_random_uuid()); v_e_cb := 'ok';
  exception when others then v_e_cb := sqlstate || ' ' || sqlerrm; end;
  begin perform manywolf.send_manual_message(gen_random_uuid(), 'x', gen_random_uuid()); v_e_none := 'ok';
  exception when others then v_e_none := sqlstate || ' ' || sqlerrm; end;

  -- 3. quem não é membro
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  begin perform manywolf.send_manual_message(v_c1, 'x', gen_random_uuid()); v_e_nm := 'ok';
  exception when others then v_e_nm := sqlstate || ' ' || sqlerrm; end;

  -- 4. viewer e editor recusados; admin envia
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.send_manual_message(v_c1, 'x', gen_random_uuid()); v_e_viewer := 'ok';
  exception when others then v_e_viewer := sqlstate || ' ' || sqlerrm; end;
  reset role;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.send_manual_message(v_c1, 'x', gen_random_uuid()); v_e_editor := 'ok';
  exception when others then v_e_editor := sqlstate || ' ' || sqlerrm; end;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_r4 := manywolf.send_manual_message(v_c1, 'admin envia', v_cm4);
  reset role;

  -- conferências de 1: linha pending sem run, com sent_by e client_message_id, e um job por mensagem
  v_m1 := (v_r1->>'message_id')::uuid;
  v_m2 := (v_r2->>'message_id')::uuid;
  v_m3 := (v_r3->>'message_id')::uuid;
  if v_r1 - 'message_id' is distinct from '{"status": "pending", "existed": false}'::jsonb
     or v_r1b is distinct from jsonb_build_object('message_id', v_m1, 'status', 'pending', 'existed', true)
     or v_r2 - 'message_id' is distinct from '{"status": "pending", "existed": false}'::jsonb
     or v_r3 - 'message_id' is distinct from '{"status": "pending", "existed": false}'::jsonb
     or v_r4 - 'message_id' is distinct from '{"status": "pending", "existed": false}'::jsonb then
    raise exception 'FALHOU 1: retornos % % % % %', v_r1, v_r1b, v_r2, v_r3, v_r4;
  end if;
  if (select count(*) from manywolf.messages m
      where m.id = v_m1 and m.workspace_id = v_w1 and m.conversation_id = v_c1 and m.direction = 'outbound'
        and m.status = 'pending' and m.body = 'Olá, tudo bem?' and m.provider = 'instagram' and m.run_id is null
        and m.sent_by = v_user and m.client_message_id = v_cm1 and m.provider_message_id is null) <> 1 then
    raise exception 'FALHOU 1: linha da mensagem';
  end if;
  if (select count(*) from manywolf.messages m where m.conversation_id = v_c1 and m.client_message_id = v_cm1) <> 1
     or (select count(*) from manywolf.messages m where m.conversation_id = v_c1) <> 3
     or (select count(*) from manywolf.messages m where m.conversation_id = v_c2) <> 1 then
    raise exception 'FALHOU 1: repetição criou mensagem';
  end if;
  if (select count(*) from manywolf.jobs j
      where j.dedupe_key = 'manual_send:' || v_m1 and j.kind = 'send_manual_message' and j.workspace_id = v_w1
        and j.status = 'pending' and j.payload = jsonb_build_object('message_id', v_m1)) <> 1
     or (select count(*) from manywolf.jobs j where j.payload->>'message_id' = v_m1::text) <> 1
     or (select count(*) from manywolf.jobs j where j.kind = 'send_manual_message' and j.workspace_id = v_w1) <> 4 then
    raise exception 'FALHOU 1: jobs';
  end if;
  if char_length((select m.body from manywolf.messages m where m.id = v_m3)) <> 1000 then
    raise exception 'FALHOU 1: texto de 1000 code points';
  end if;

  -- chamada ao worker: uma por mensagem nova, nenhuma na repetição; a mesma URL, header e segredo do cron. Só as
  -- linhas desta transação (v_top): o POST do cron não entra
  if v_q1 <> 1 or v_q2 <> 1 then
    raise exception 'FALHOU 1: chamadas ao worker % e % (esperado 1 e 1)', v_q1, v_q2;
  end if;
  select count(*) into v_n
  from net.http_request_queue q
  where q.url = v_worker_url and q.method::text = 'POST' and q.timeout_milliseconds = 55000
    and q.headers->>'Content-Type' = 'application/json'
    and q.headers->>'x-mw-cron-secret' = (select s.decrypted_secret from vault.decrypted_secrets s
                                         where s.name = 'mw_cron_secret')
    and pg_xact_status((v_top + (q.xmin::text::bigint - v_top % 4294967296 + 6442450944) % 4294967296
                        - 2147483648)::text::xid8) = 'in progress';
  if v_n <> 4 then raise exception 'FALHOU 1: % chamadas ao worker no formato do cron (esperado 4)', v_n; end if;

  -- conferências de 2, 3 e 4: recusas legíveis, sem linha nem job
  if v_e_c3 <> '22023 A janela de 24 horas fechou. O contato precisa mandar mensagem antes.'
     or v_e_c4 <> '22023 A janela de 24 horas fechou. O contato precisa mandar mensagem antes.' then
    raise exception 'FALHOU 2: janela % | %', v_e_c3, v_e_c4;
  end if;
  if v_e_empty <> '22023 Escreva a mensagem antes de enviar.' or v_e_space <> v_e_empty or v_e_uspace <> v_e_empty
     or v_e_null <> v_e_empty then
    raise exception 'FALHOU 2: texto vazio % | % | % | %', v_e_empty, v_e_space, v_e_uspace, v_e_null;
  end if;
  if v_e_1001 <> '22023 A mensagem pode ter até 1000 caracteres.'
     or v_e_cmid <> '22023 O identificador da mensagem é obrigatório.' then
    raise exception 'FALHOU 2: limite % | %', v_e_1001, v_e_cmid;
  end if;
  if v_e_cb <> 'P0002 Conversa não encontrada.' or v_e_none <> v_e_cb or v_e_nm <> v_e_cb then
    raise exception 'FALHOU 3: outro workspace % | inexistente % | não-membro %', v_e_cb, v_e_none, v_e_nm;
  end if;
  if v_e_viewer <> '42501 Seu papel neste workspace não permite enviar mensagens.' or v_e_editor <> v_e_viewer then
    raise exception 'FALHOU 4: viewer % | editor %', v_e_viewer, v_e_editor;
  end if;
  if (select count(*) from manywolf.messages m where m.conversation_id in (v_c3, v_c4, v_cb)) <> 0
     or (select count(*) from manywolf.messages m where m.conversation_id = v_c1 and m.body in ('x', 'outro texto')) <> 0
     or (select count(*) from manywolf.messages m where m.id = (v_r4->>'message_id')::uuid and m.sent_by = v_user) <> 1 then
    raise exception 'FALHOU 4: recusa gravou mensagem ou admin não gravou';
  end if;

  -- 5. pausa em todo envio, com e sem run; recusa não pausa; o run de c2 fica como estava
  if (select count(*) from manywolf.conversations c where c.id in (v_c1, v_c2) and c.automation_paused) <> 2
     or (select count(*) from manywolf.conversations c where c.id in (v_c3, v_c4, v_cb) and c.automation_paused) <> 0 then
    raise exception 'FALHOU 5: pausa das conversas';
  end if;
  if (select manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at)
      from manywolf.conversations c where c.id = v_c1) is distinct from 'in_service' then
    raise exception 'FALHOU 5: c1 fora de in_service';
  end if;
  if (select to_jsonb(r) from manywolf.flow_runs r where r.id = v_r) is distinct from v_run_before then
    raise exception 'FALHOU 5: run de c2 mudou';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('send_manual_message', 'get_manual_send_context', 'apply_manual_send_outcome',
      'fail_orphan_manual_messages')
    and p.prosrc ~* 'flow_runs';
  if v_n <> 0 then raise exception 'FALHOU 5: % funções novas citam flow_runs', v_n; end if;

  -- 6. contexto do worker
  v_ctx := manywolf.get_manual_send_context(v_m1);
  if v_ctx->>'status' is distinct from 'pending' or (v_ctx->>'manual')::boolean is not true
     or v_ctx->>'igsid' is distinct from v_tag || '_k1' or (v_ctx->>'ig_account_id')::uuid is distinct from v_acc
     or v_ctx->>'body' is distinct from 'Olá, tudo bem?' or v_ctx->>'workspace_id' is distinct from v_w1::text
     or (v_ctx->>'last_inbound_at')::timestamptz is distinct from now() - interval '23 hours 59 minutes 59 seconds'
     or manywolf.get_manual_send_context(gen_random_uuid()) is not null then
    raise exception 'FALHOU 6: contexto %', v_ctx - 'body';
  end if;

  -- 7. resultado do worker: jobs em running com claim, como o claim_jobs deixa
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), locked_at = now(), attempts = 1
  where j.dedupe_key = 'manual_send:' || v_m1 returning * into v_j1;
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), locked_at = now(), attempts = 1
  where j.dedupe_key = 'manual_send:' || v_m2 returning * into v_j2;
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), locked_at = now(), attempts = 1
  where j.dedupe_key = 'manual_send:' || v_m3 returning * into v_j3;

  -- 7a. claim errado e job de outra mensagem: applied false, nada muda
  if manywolf.apply_manual_send_outcome(v_m1, '{"kind": "final", "before_send": true, "last_error": "x"}', v_j1.id,
       gen_random_uuid()) is distinct from v_no
     or manywolf.apply_manual_send_outcome(v_m1, '{"kind": "final", "before_send": true, "last_error": "x"}', v_j2.id,
       v_j2.claim_token) is distinct from v_no
     or (select m.status from manywolf.messages m where m.id = v_m1) is distinct from 'pending' then
    raise exception 'FALHOU 7a: quem não é dono aplicou';
  end if;

  -- 7b. claim sem run e sent: mid, sent_at e preview gravados; repetir não aplica
  if manywolf.claim_outbound_send(v_m1, v_j1.id, v_j1.claim_token) is not true then
    raise exception 'FALHOU 7b: claim da mensagem sem run';
  end if;
  v_res := manywolf.apply_manual_send_outcome(v_m1, jsonb_build_object('kind', 'sent', 'mid', v_tag || '_mid1'),
    v_j1.id, v_j1.claim_token);
  if v_res is distinct from '{"applied": true, "job_action": "done"}'::jsonb
     or (select m.status || ':' || m.provider_message_id || ':' || (m.sent_at = now())::text
         from manywolf.messages m where m.id = v_m1) is distinct from 'sent:' || v_tag || '_mid1:true'
     or (select c.last_message_preview from manywolf.conversations c where c.id = v_c1) is distinct from 'Olá, tudo bem?'
     or manywolf.apply_manual_send_outcome(v_m1, jsonb_build_object('kind', 'sent', 'mid', v_tag || '_mid1'),
          v_j1.id, v_j1.claim_token) is distinct from v_no then
    raise exception 'FALHOU 7b: sent %', v_res;
  end if;

  -- 7c. retry devolve para pending; 368 pausa a conta, avisa e reagenda para o fim da pausa
  perform manywolf.claim_outbound_send(v_m2, v_j2.id, v_j2.claim_token);
  v_res := manywolf.apply_manual_send_outcome(v_m2, '{"kind": "retry"}', v_j2.id, v_j2.claim_token);
  if v_res is distinct from '{"applied": true, "job_action": "retry"}'::jsonb
     or (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'pending' then
    raise exception 'FALHOU 7c: retry %', v_res;
  end if;
  perform manywolf.claim_outbound_send(v_m2, v_j2.id, v_j2.claim_token);
  v_res := manywolf.apply_manual_send_outcome(v_m2,
    jsonb_build_object('kind', 'retry', 'pause_until', date_trunc('second', now()) + interval '1 hour'),
    v_j2.id, v_j2.claim_token);
  if v_res is distinct from jsonb_build_object('applied', true, 'job_action', 'reschedule',
       'run_at', date_trunc('second', now()) + interval '1 hour')
     or (select m.status from manywolf.messages m where m.id = v_m2) is distinct from 'pending'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1 and n.kind = 'ig_account_paused') <> 1 then
    raise exception 'FALHOU 7c: 368 %', v_res;
  end if;

  -- 7d. final depois do HTTP: failed com o motivo, conta para reconectar e aviso
  perform manywolf.claim_outbound_send(v_m2, v_j2.id, v_j2.claim_token);
  v_res := manywolf.apply_manual_send_outcome(v_m2, jsonb_build_object('kind', 'final', 'error_code', '190',
    'last_error', 'A conexão com o Instagram expirou. Reconecte a conta.', 'reconnect', true, 'unreachable', false,
    'notify_kind', 'ig_account_needs_reconnect'), v_j2.id, v_j2.claim_token);
  if v_res is distinct from '{"applied": true, "job_action": "done"}'::jsonb
     or (select m.status || ':' || m.error_code || ':' || m.error_message from manywolf.messages m where m.id = v_m2)
        is distinct from 'failed:190:A conexão com o Instagram expirou. Reconecte a conta.'
     or (select a.status from manywolf.ig_accounts a where a.id = v_acc) is distinct from 'needs_reconnect'
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'ig_account_needs_reconnect') <> 1 then
    raise exception 'FALHOU 7d: final %', v_res;
  end if;

  -- 7e. final antes do HTTP só com pending; sending recusado
  perform manywolf.claim_outbound_send(v_m3, v_j3.id, v_j3.claim_token);
  if manywolf.apply_manual_send_outcome(v_m3, '{"kind": "final", "before_send": true, "error_code": "window_closed",
       "last_error": "janela"}', v_j3.id, v_j3.claim_token) is distinct from v_no then
    raise exception 'FALHOU 7e: before_send com sending aplicou';
  end if;
  perform manywolf.release_outbound_send(v_m3);
  v_res := manywolf.apply_manual_send_outcome(v_m3, '{"kind": "final", "before_send": true, "error_code": "window_closed",
    "last_error": "janela"}', v_j3.id, v_j3.claim_token);
  if v_res is distinct from '{"applied": true, "job_action": "done"}'::jsonb
     or (select m.status from manywolf.messages m where m.id = v_m3) is distinct from 'failed' then
    raise exception 'FALHOU 7e: before_send %', v_res;
  end if;

  -- 7f. validação e mensagem que não é de envio manual
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider)
  values (v_w1, v_c1, 'inbound', 'do lead', 'received', 'instagram') returning id into v_in;
  begin
    perform manywolf.apply_manual_send_outcome(v_m1, '{"kind": "outro"}', v_j1.id, v_j1.claim_token);
    raise exception 'FALHOU 7f: kind inválido aceito';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.apply_manual_send_outcome(v_m1, '{"kind": "sent"}', v_j1.id, v_j1.claim_token);
    raise exception 'FALHOU 7f: sent sem mid aceito';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.apply_manual_send_outcome(v_in, '{"kind": "final", "last_error": "x"}', v_j1.id, v_j1.claim_token);
    raise exception 'FALHOU 7f: mensagem recebida aceita';
  exception when invalid_parameter_value then null;
  end;

  -- 8. índice, permissões, colunas liberadas, Realtime com UPDATE, uma versão de cada função
  if not exists (select 1 from pg_indexes i where i.schemaname = 'manywolf' and i.tablename = 'messages'
                 and i.indexname = 'messages_conversation_client_message_key' and i.indexdef ~* 'unique') then
    raise exception 'FALHOU 8: índice único';
  end if;
  if has_function_privilege('anon', 'manywolf.send_manual_message(uuid, text, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.send_manual_message(uuid, text, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.get_manual_send_context(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.get_manual_send_context(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.apply_manual_send_outcome(uuid, jsonb, bigint, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.apply_manual_send_outcome(uuid, jsonb, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.get_manual_send_context(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.apply_manual_send_outcome(uuid, jsonb, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.fail_orphan_manual_messages()', 'execute')
     or has_function_privilege('anon', 'manywolf.fail_orphan_manual_messages()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.fail_orphan_manual_messages()', 'execute') then
    raise exception 'FALHOU 8: permissões';
  end if;
  if not has_column_privilege('authenticated', 'manywolf.messages', 'status', 'select')
     or not has_column_privilege('authenticated', 'manywolf.messages', 'sent_by', 'select')
     or has_column_privilege('authenticated', 'manywolf.messages', 'client_message_id', 'select')
     or not (select p.pubupdate from pg_publication p where p.pubname = 'supabase_realtime') then
    raise exception 'FALHOU 8: colunas ou publicação';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('send_manual_message', 'get_manual_send_context', 'apply_manual_send_outcome',
      'fail_orphan_manual_messages')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 4 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('send_manual_message', 'get_manual_send_context', 'apply_manual_send_outcome',
                      'fail_orphan_manual_messages')) <> 4 then
    raise exception 'FALHOU 8: versões';
  end if;

  -- 9. B3.3b, com o admin: conta 2 de w1 connected; c5 com contato sem igsid (contacts sem contact_channels), c6 comum e
  -- c7 resolvida, todas com a janela aberta
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig2') returning id into v_acc2;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || 'k5') returning id into v_k5;
  v_k6 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k6', v_tag || 'k6');
  v_k7 := manywolf.upsert_ig_contact(v_w1, v_tag || '_k7', v_tag || 'k7');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_k5, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '1 hour') returning id into v_c5;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_k6, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '1 hour') returning id into v_c6;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    status)
  values (v_w1, v_k7, 'instagram', v_acc2, now() - interval '1 hour', now() - interval '1 hour', 'closed')
  returning id into v_c7;
  select count(*) into v_jobs_before from manywolf.jobs j where j.workspace_id = v_w1;

  -- 9a. contato sem igsid recusado; envio na conversa resolvida
  set local role authenticated;
  begin perform manywolf.send_manual_message(v_c5, 'x', gen_random_uuid()); v_e_noig := 'ok';
  exception when others then v_e_noig := sqlstate || ' ' || sqlerrm; end;
  v_r5 := manywolf.send_manual_message(v_c7, 'reabre', gen_random_uuid());
  reset role;

  -- 9b. conta em needs_reconnect e em disconnected recusadas
  update manywolf.ig_accounts a set status = 'needs_reconnect' where a.id = v_acc2;
  set local role authenticated;
  begin perform manywolf.send_manual_message(v_c6, 'x', gen_random_uuid()); v_e_nr := 'ok';
  exception when others then v_e_nr := sqlstate || ' ' || sqlerrm; end;
  reset role;
  update manywolf.ig_accounts a set status = 'disconnected' where a.id = v_acc2;
  set local role authenticated;
  begin perform manywolf.send_manual_message(v_c6, 'x', gen_random_uuid()); v_e_disc := 'ok';
  exception when others then v_e_disc := sqlstate || ' ' || sqlerrm; end;
  reset role;

  if v_e_noig <> '22023 Esse contato só comentou. Responda pelo comentário ou espere ele mandar uma mensagem direta.' then
    raise exception 'FALHOU 9a: contato sem igsid %', v_e_noig;
  end if;
  if v_e_nr <> '22023 A conta do Instagram precisa ser reconectada antes de enviar.' or v_e_disc <> v_e_nr then
    raise exception 'FALHOU 9b: needs_reconnect % | disconnected %', v_e_nr, v_e_disc;
  end if;
  -- recusas sem linha, sem job e sem pausa; só o envio de c7 gravou
  if (select count(*) from manywolf.messages m where m.conversation_id in (v_c5, v_c6)) <> 0
     or (select count(*) from manywolf.jobs j where j.workspace_id = v_w1) <> v_jobs_before + 1
     or (select count(*) from manywolf.conversations c where c.id in (v_c5, v_c6) and c.automation_paused) <> 0 then
    raise exception 'FALHOU 9b: recusa gravou linha, job ou pausa';
  end if;
  -- c7 reaberta e pausada no mesmo envio: aba in_service
  if v_r5 - 'message_id' is distinct from '{"status": "pending", "existed": false}'::jsonb
     or (select c.status || ':' || c.automation_paused::text from manywolf.conversations c where c.id = v_c7)
        is distinct from 'open:true'
     or (select manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at)
         from manywolf.conversations c where c.id = v_c7) is distinct from 'in_service' then
    raise exception 'FALHOU 9a: conversa resolvida %', v_r5;
  end if;

  -- 9c. varredura, mensagens manuais de c6: mo1 sending com job dead e mo2 pending sem job, com 11 min, fecham; mo3
  -- sending com job done, mo4 pending com job pending (conta pausada), mo5 pending sem job com 5 min, mo6 do motor
  -- (sem client_message_id) sem job, com 11 min, mo7 sending com job running há 11 min e mo8 sending com run e
  -- client_message_id, sem job, com 11 min, ficam
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    created_at)
  values (v_w1, v_c6, 'outbound', 'o1', 'sending', 'instagram', gen_random_uuid(), now() - interval '11 minutes')
  returning id into v_mo1;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    created_at)
  values (v_w1, v_c6, 'outbound', 'o2', 'pending', 'instagram', gen_random_uuid(), now() - interval '11 minutes')
  returning id into v_mo2;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    created_at)
  values (v_w1, v_c6, 'outbound', 'o3', 'sending', 'instagram', gen_random_uuid(), now() - interval '11 minutes')
  returning id into v_mo3;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    created_at)
  values (v_w1, v_c6, 'outbound', 'o4', 'pending', 'instagram', gen_random_uuid(), now() - interval '11 minutes')
  returning id into v_mo4;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    created_at)
  values (v_w1, v_c6, 'outbound', 'o5', 'pending', 'instagram', gen_random_uuid(), now() - interval '5 minutes')
  returning id into v_mo5;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, created_at)
  values (v_w1, v_c6, 'outbound', 'o6', 'sending', 'instagram', now() - interval '11 minutes')
  returning id into v_mo6;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    created_at)
  values (v_w1, v_c6, 'outbound', 'o7', 'sending', 'instagram', gen_random_uuid(), now() - interval '11 minutes')
  returning id into v_mo7;
  -- run de c2 (v_r): a barreira é o run_id, não a falta de client_message_id
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, client_message_id,
    run_id, created_at)
  values (v_w1, v_c6, 'outbound', 'o8', 'sending', 'instagram', gen_random_uuid(), v_r, now() - interval '11 minutes')
  returning id into v_mo8;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status)
  values (v_w1, 'send_manual_message', jsonb_build_object('message_id', v_mo1), 'manual_send:' || v_mo1, 'dead'),
    (v_w1, 'send_manual_message', jsonb_build_object('message_id', v_mo3), 'manual_send:' || v_mo3, 'done'),
    (v_w1, 'send_manual_message', jsonb_build_object('message_id', v_mo4), 'manual_send:' || v_mo4, 'pending');
  -- job preso em running, como o claim_jobs deixa até a recuperação
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, locked_at, claim_token)
  values (v_w1, 'send_manual_message', jsonb_build_object('message_id', v_mo7), 'manual_send:' || v_mo7, 'running', 1,
    now() - interval '11 minutes', gen_random_uuid());

  -- v_n1 conta também órfãs reais do banco, se houver; a repetição não fecha nada
  v_n1 := manywolf.fail_orphan_manual_messages();
  v_n2 := manywolf.fail_orphan_manual_messages();
  if v_n1 < 2 or v_n2 <> 0 then
    raise exception 'FALHOU 9c: varredura % e repetição % (esperado ao menos 2 e 0)', v_n1, v_n2;
  end if;
  if (select count(*) from manywolf.messages m
      where m.id in (v_mo1, v_mo2) and m.status = 'failed' and m.error_code = 'unconfirmed'
        and m.error_message = v_orphan) <> 2 then
    raise exception 'FALHOU 9c: órfãs sem failed ou sem o texto';
  end if;
  if (select count(*) from manywolf.messages m
      where m.id in (v_mo3, v_mo4, v_mo5, v_mo6, v_mo7, v_mo8) and m.error_code is null and m.error_message is null
        and m.status = case when m.id in (v_mo4, v_mo5) then 'pending' else 'sending' end) <> 6 then
    raise exception 'FALHOU 9c: a varredura tocou mensagem com job done, pending ou running, recente, do motor ou com run';
  end if;
  if (select string_agg(j.status, ',' order by j.id) from manywolf.jobs j
      where j.dedupe_key in ('manual_send:' || v_mo1, 'manual_send:' || v_mo3, 'manual_send:' || v_mo4,
        'manual_send:' || v_mo7))
     is distinct from 'dead,done,pending,running' then
    raise exception 'FALHOU 9c: a varredura mudou job';
  end if;

  raise exception 'OK: envio do agent e do admin com sent_by e job, repetição com 1 linha e 1 job, 1000 code points, chamada ao worker no formato do cron só em mensagem nova (fila contada só nesta transação), janela no limite e sem inbound, texto vazio, espaços e 1001 recusados, outro workspace, inexistente e não-membro, viewer e editor recusados, pausa com e sem run e run intacto, contexto, claim errado e job de outra mensagem, sent, retry, 368, final, before_send, validação, índice, permissões, colunas, publicação e versões, conta needs_reconnect e disconnected e contato sem igsid recusados sem linha, job nem pausa, conversa resolvida reaberta e pausada, varredura fechando sending com job dead e pending sem job com o texto, job done, job pending, job running, mensagem recente, do motor e com run e client_message_id intactos, repetição da varredura sem efeito passaram (rollback proposital)';
end
$$;
