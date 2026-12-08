-- 2 admins no "tentar de novo" do mesmo job: só 1 vale (B10f; SUGGESTION do Codex na B10e), sem migration. O 1º clique
-- devolve requeued true e dá 1 tentativa a mais; o 2º (o outro admin, ou o mesmo se só houver 1 usuário) devolve
-- requeued false e não muda o job. A retry_job relê o job com "for update" antes de conferir o status: na corrida real
-- (2 sessões, scripts/prova-b10f-retry-concorrente.ts) o 2º espera o 1º e vê o job já pending. Montagem como postgres;
-- os cliques como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_a uuid; v_b uuid;
  v_w uuid; v_acc uuid; v_ct uuid; v_cv uuid; v_msg uuid; v_job bigint;
  v_before jsonb; v_after1 jsonb; v_after2 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_src text;
begin
  select u.id into v_a from auth.users u order by u.created_at limit 1;
  if v_a is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  select coalesce((select u.id from auth.users u where u.id <> v_a order by u.created_at limit 1), v_a) into v_b;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_a, 'admin');
  if v_b <> v_a then
    insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_b, 'admin');
  end if;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w, v_tag || '_ig', 'connected')
  returning id into v_acc;
  v_ct := manywolf.upsert_ig_contact(v_w, v_tag || '_c', 'c');
  v_cv := manywolf.upsert_ig_conversation(v_w, v_acc, v_ct);
  update manywolf.conversations set last_inbound_at = now() - interval '1 hour' where id = v_cv;
  -- envio manual que é certo que não saiu (pending), com o job dele dead
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, client_message_id)
  values (v_w, v_cv, 'outbound', 'oi', 'pending', gen_random_uuid()) returning id into v_msg;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts)
  values (v_w, 'send_manual_message', jsonb_build_object('message_id', v_msg), 'mwteste_dois:' || v_msg, 'dead', 5, 5)
  returning id into v_job;
  select to_jsonb(j) - 'updated_at' into v_before from manywolf.jobs j where j.id = v_job;

  -- 1º admin
  perform set_config('request.jwt.claims', json_build_object('sub', v_a, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := v_e || jsonb_build_object('admin_1', manywolf.retry_job(v_job)->>'requeued');
  reset role;
  select to_jsonb(j) - 'updated_at' into v_after1 from manywolf.jobs j where j.id = v_job;

  -- 2º admin, logo depois
  perform set_config('request.jwt.claims', json_build_object('sub', v_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_e := v_e || jsonb_build_object('admin_2', manywolf.retry_job(v_job)->>'requeued');
  reset role;
  select to_jsonb(j) - 'updated_at' into v_after2 from manywolf.jobs j where j.id = v_job;

  v_e := v_e || jsonb_build_object(
    'job_depois_do_1', (v_after1->>'status') || ':' || (v_after1->>'attempts') || '/' || (v_after1->>'max_attempts'),
    'job_igual_depois_do_2', v_after2 = v_after1,
    'mensagem', (select m.status from manywolf.messages m where m.id = v_msg));
  if v_e is distinct from jsonb_build_object('admin_1', 'true', 'admin_2', 'false', 'job_depois_do_1', 'pending:5/6',
      'job_igual_depois_do_2', true, 'mensagem', 'pending') then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) a releitura do job com trava vem antes da conferência do status (a corrida real espera o 1º)
  select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'retry_job';
  if strpos(v_src, 'for update') = 0 or strpos(v_src, 'for update') > strpos(v_src, 'if v_status not in') then
    raise exception 'FALHOU 2: a retry_job não trava o job antes de conferir o status';
  end if;

  raise exception 'OK: B10f: 2 admins no tentar de novo do mesmo job%: o 1º vale (pending, 1 tentativa a mais), o 2º devolve requeued false sem mudar o job; a retry_job trava o job antes de conferir o status passaram (rollback proposital)',
    case when v_b = v_a then ' (rodou com 1 usuário só: os 2 cliques do mesmo admin)' else '' end;
end
$$;
