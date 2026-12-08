-- Tempo sem resposta no banco e arbitragem do toque com o prazo (B3.28c, 20261129120000). Antes dela: PENDENTE.
-- Depois: (a) a save_flow_draft (editor, authenticated) e a publish_flow_version (service_role) chamadas direto recusam
-- timeout_minutes 0, 1381, 1,5, negativo, texto, nulo, booleano e objeto no nó de mensagem com 22023 e o texto, sem
-- gravar (lido depois, em outro comando), e aceitam 1, 1380, 1.0 e o nó sem o campo; o wait_reply não muda; (b) a
-- advance_message_wait, com dois jobs donos do run como o motor (acquire_run antes), nas duas ordens: toque antes do
-- prazo e exatamente no prazo ganham do prazo; toque depois do prazo perde; toque de antes da espera, de outra marca ou
-- de outro contato não conta; quem não é dono e retomada inválida não andam; (c) uma versão de cada, a ordem dos locks
-- (run e depois conversa), atributos e grants. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_acc uuid;
  v_f uuid;
  v_v uuid;
  v_t uuid;
  v_r uuid;
  v_rev bigint;
  v_graph jsonb;
  v_val jsonb;
  v_err text;
  v_state text;
  v_res jsonb;
  v_res2 jsonb;
  v_a manywolf.jobs;
  v_b manywolf.jobs;
  v_case record;
  v_n int;
  v_msg text := 'O tempo sem resposta do nó de mensagem precisa ser um número inteiro de 1 a 1380 minutos.';
  v_mark text := 'p' || substr(md5(random()::text), 1, 20);
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'advance_message_wait') then
    raise exception 'PENDENTE: tempo sem resposta no banco e arbitragem do prazo ainda não aplicados (antes da 20261129120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;

  -- grafo de DM: gatilho → m1 (botão b1, tempo sem resposta T) → m2 pelo b1, m3 pela saída "timeout"
  create function pg_temp.mw_graph(p_acc uuid, p_timeout jsonb) returns jsonb language sql as $f$
    select jsonb_build_object('schema_version', 1,
      'nodes', jsonb_build_array(
        jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object(
          'kind', 'ig_dm_keyword', 'ig_account_id', p_acc, 'keywords', jsonb_build_array('guia'), 'match_mode', 'contains')),
        jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object(
          'text', 'Quer o guia?', 'buttons', jsonb_build_array(jsonb_build_object('id', 'b1', 'title', 'Quero')))
          || case when p_timeout is null then '{}'::jsonb else jsonb_build_object('timeout_minutes', p_timeout) end),
        jsonb_build_object('id', 'm2', 'type', 'send_message', 'data', jsonb_build_object('text', 'tocou')),
        jsonb_build_object('id', 'm3', 'type', 'send_message', 'data', jsonb_build_object('text', 'lembrete')),
        jsonb_build_object('id', 'w1', 'type', 'wait_reply', 'data', jsonb_build_object('timeout_minutes', 1440))),
      'edges', jsonb_build_array(
        jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1'),
        jsonb_build_object('id', 'e2', 'source', 'm1', 'target', 'm2', 'sourceHandle', 'b1'),
        jsonb_build_object('id', 'e3', 'source', 'm1', 'target', 'm3', 'sourceHandle', 'timeout')))
  $f$;

  -- (a) save pelo editor: inválidos recusam com 22023 e o texto, sem gravar; válidos gravam
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_f := manywolf.create_flow(v_w1, 'Fluxo B3.28c');
  foreach v_val in array array['0', '1381', '1.5', '-1', '"5"', 'null', 'true', '{}']::jsonb[] loop
    v_state := null;
    begin
      perform manywolf.save_flow_draft(v_f, pg_temp.mw_graph(v_acc, v_val));
    exception when others then
      v_state := sqlstate;
      v_err := sqlerrm;
    end;
    if v_state is distinct from '22023' or v_err is distinct from v_msg then
      raise exception 'FALHOU a: save com timeout_minutes % deu %', v_val, coalesce(v_state, 'sucesso');
    end if;
  end loop;
  reset role;
  select f.draft_revision into v_rev from manywolf.flows f where f.id = v_f;
  if v_rev is distinct from 0 then raise exception 'FALHOU a: a recusa gravou (revisão %)', v_rev; end if;
  set local role authenticated;
  foreach v_val in array array['1', '1380', '1.0']::jsonb[] loop
    perform manywolf.save_flow_draft(v_f, pg_temp.mw_graph(v_acc, v_val));
  end loop;
  perform manywolf.save_flow_draft(v_f, pg_temp.mw_graph(v_acc, null));
  reset role;
  select f.draft_revision, f.draft_graph into v_rev, v_graph from manywolf.flows f where f.id = v_f;
  if v_rev is distinct from 4 or v_graph is distinct from pg_temp.mw_graph(v_acc, null) then
    raise exception 'FALHOU a: os válidos não gravaram (revisão %)', v_rev;
  end if;

  -- (a) publish pela service_role: inválidos recusam com 22023 e o texto, sem versão; válidos publicam
  set local role service_role;
  foreach v_val in array array['0', '1381', '1.5', '"5"', 'null']::jsonb[] loop
    v_state := null;
    begin
      perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_graph(v_acc, v_val), 4);
    exception when others then
      v_state := sqlstate;
      v_err := sqlerrm;
    end;
    if v_state is distinct from '22023' or v_err is distinct from v_msg then
      raise exception 'FALHOU a: publish com timeout_minutes % deu %', v_val, coalesce(v_state, 'sucesso');
    end if;
  end loop;
  reset role;
  if exists (select 1 from manywolf.flow_versions fv where fv.flow_id = v_f) then
    raise exception 'FALHOU a: publish recusado criou versão';
  end if;
  set local role service_role;
  perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_graph(v_acc, '1380'::jsonb), 4);
  perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_graph(v_acc, '1'::jsonb), 4);
  reset role;
  select count(*) into v_n from manywolf.flow_versions fv where fv.flow_id = v_f;
  if v_n <> 2 then raise exception 'FALHOU a: os válidos não publicaram (% versões)', v_n; end if;

  -- (a2) anexos na publish direta: 11 imagens, imagem + vídeo, 2 vídeos e lista vazia recusam com 22023 e o texto, sem
  -- versão; 10 imagens, 1 vídeo e 1 PDF publicam. Arquivos enviados deste workspace (a conferência da B3.20c vem antes)
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select g.id, v_w1, g.kind, g.mime, 100, md5(g.id::text) || md5(g.id::text || 'b'), 'x', v_w1::text || '/' || g.id::text || g.ext,
    v_user, now()
  from (select gen_random_uuid() as id, k.kind, k.mime, k.ext
        from generate_series(1, 11) s
        cross join (values ('image', 'image/png', '.png')) k(kind, mime, ext)
        union all select gen_random_uuid(), 'video', 'video/mp4', '.mp4' from generate_series(1, 2)
        union all select gen_random_uuid(), 'file', 'application/pdf', '.pdf') g;
  create function pg_temp.mw_att(p_acc uuid, p_w uuid, p_images int, p_videos int, p_files int) returns jsonb
  language sql as $f$
    select jsonb_build_object('schema_version', 1,
      'nodes', jsonb_build_array(
        jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object(
          'kind', 'ig_dm_keyword', 'ig_account_id', p_acc, 'keywords', jsonb_build_array('guia'), 'match_mode', 'contains')),
        jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object('attachments', coalesce((
          select jsonb_agg(jsonb_build_object('type', a.kind, 'asset_id', a.id) order by a.kind desc, a.id)
          from (select fa.kind, fa.id, row_number() over (partition by fa.kind order by fa.id) as n
                from manywolf.flow_assets fa where fa.workspace_id = p_w) a
          where (a.kind = 'image' and a.n <= p_images) or (a.kind = 'video' and a.n <= p_videos)
             or (a.kind = 'file' and a.n <= p_files)), '[]'::jsonb)))),
      'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1')))
  $f$;
  set local role service_role;
  for v_case in select * from (values (11, 0, 0), (1, 1, 0), (0, 2, 0), (0, 0, 0), (1, 0, 1)) c(i, v, f) loop
    v_state := null;
    begin
      perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_att(v_acc, v_w1, v_case.i, v_case.v, v_case.f), 4);
    exception when others then
      v_state := sqlstate;
      v_err := sqlerrm;
    end;
    if v_state is distinct from '22023'
       or v_err is distinct from 'A mensagem pode ter de 1 a 10 imagens ou um único vídeo, áudio ou PDF.' then
      raise exception 'FALHOU a2: % imagens, % vídeos e % PDF deram %', v_case.i, v_case.v, v_case.f, coalesce(v_state, 'sucesso');
    end if;
  end loop;
  reset role;
  select count(*) into v_n from manywolf.flow_versions fv where fv.flow_id = v_f;
  if v_n <> 2 then raise exception 'FALHOU a2: a recusa criou versão (% versões)', v_n; end if;
  set local role service_role;
  perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_att(v_acc, v_w1, 10, 0, 0), 4);
  perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_att(v_acc, v_w1, 0, 1, 0), 4);
  perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_att(v_acc, v_w1, 0, 0, 1), 4);
  reset role;
  select count(*) into v_n from manywolf.flow_versions fv where fv.flow_id = v_f;
  if v_n <> 5 then raise exception 'FALHOU a2: os válidos não publicaram (% versões)', v_n; end if;
  -- volta a última versão para a do grafo com o botão (a arbitragem abaixo usa o gatilho dela)
  set local role service_role;
  perform manywolf.publish_flow_version(v_f, v_user, pg_temp.mw_graph(v_acc, '1'::jsonb), 4);
  reset role;

  -- (b) arbitragem: fluxo publicado direto nas tabelas, run de DM de um contato novo posto em espera no m1 (prazo em
  -- now() - 1 min; o passo entered do m1 em now() - 2 min); o toque gravado como a ingest grava (messages.sent_at = horário da
  -- Meta, o payload do botão no raw_payload)
  select fv.id into v_v from manywolf.flow_versions fv where fv.flow_id = v_f order by fv.version desc limit 1;
  select t.id into v_t from manywolf.flow_triggers t where t.flow_version_id = v_v;
  create function pg_temp.mw_job(p_run uuid, p_key text) returns manywolf.jobs language sql as $f$
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
    select r.workspace_id, 'run_flow', jsonb_build_object('run_id', r.id), p_key, 'running', gen_random_uuid(), now()
    from manywolf.flow_runs r where r.id = p_run
    returning *;
  $f$;
  create function pg_temp.mw_wait(p_t uuid, p_w uuid, p_acc uuid, p_src text) returns uuid language plpgsql as $f$
  declare v_c uuid; v_run uuid;
  begin
    v_c := manywolf.upsert_ig_contact(p_w, p_src, p_src);
    perform manywolf.upsert_ig_conversation(p_w, p_acc, v_c);
    v_run := (manywolf.start_flow_run(p_t, v_c, p_src)->>'run_id')::uuid;
    -- entrou na espera há 2 min; o prazo venceu há 1 min (o job do prazo só existe depois do prazo)
    update manywolf.flow_runs r set status = 'waiting_input', current_node_id = 'm1',
      waiting_until = now() - interval '1 minute' where r.id = v_run;
    insert into manywolf.flow_run_steps (workspace_id, run_id, node_id, status, created_at)
    values (p_w, v_run, 'm1', 'entered', now() - interval '2 minutes');
    return v_run;
  end $f$;
  create function pg_temp.mw_tap(p_run uuid, p_mark text, p_offset interval) returns void language plpgsql as $f$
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
    values (v_w, v_conv, 'inbound', 'Quero', 'received', 'instagram', 'mid_' || gen_random_uuid(), now() + p_offset,
      jsonb_build_object('postback', jsonb_build_object('title', 'Quero', 'payload', p_mark)));
  end $f$;
  -- como o motor chama: os destinos das duas saídas (a marca do botão b1 → m2; timeout → m3) e a marca do toque
  create function pg_temp.mw_call(p_run uuid, p_job manywolf.jobs, p_input text, p_mark text) returns jsonb
  language plpgsql as $f$
  begin
    if not manywolf.acquire_run(p_run, p_job.id, p_job.claim_token) then
      return jsonb_build_object('acquired', false);
    end if;
    return manywolf.advance_message_wait(p_run, 'm1', jsonb_build_object(p_mark, 'm2', 'timeout', 'm3'), p_input,
      case when p_input = 'reply' then p_mark end, p_job.id, p_job.claim_token);
  end $f$;

  -- toque 30 s antes do prazo, no prazo e 30 s depois (o prazo é now() - 1 min); nas duas ordens de execução dos jobs
  for v_case in
    select * from (values ('antes', interval '-90 seconds', 'm2'), ('no prazo', interval '-60 seconds', 'm2'),
                          ('depois', interval '-30 seconds', 'm3')) c(nome, quando, destino)
    cross join (values ('prazo primeiro'), ('toque primeiro')) o(ordem)
  loop
    v_r := pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_' || replace(v_case.nome, ' ', '') || left(v_case.ordem, 1));
    perform pg_temp.mw_tap(v_r, v_mark, v_case.quando);
    v_a := pg_temp.mw_job(v_r, v_tag || ':prazo:' || v_r);
    v_b := pg_temp.mw_job(v_r, v_tag || ':toque:' || v_r);
    if v_case.ordem = 'prazo primeiro' then
      v_res := pg_temp.mw_call(v_r, v_a, 'timeout', v_mark);
      v_res2 := pg_temp.mw_call(v_r, v_b, 'reply', v_mark);
    else
      v_res2 := pg_temp.mw_call(v_r, v_b, 'reply', v_mark);
      v_res := pg_temp.mw_call(v_r, v_a, 'timeout', v_mark);
    end if;
    select count(*) into v_n from manywolf.flow_run_steps s where s.run_id = v_r and s.node_id = 'm1'
      and s.status = 'completed';
    if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from v_case.destino
       or (select r.status from manywolf.flow_runs r where r.id = v_r) is distinct from 'running' or v_n <> 1 then
      raise exception 'FALHOU b: toque %, %: run em % (esperado %), % passos completed; prazo %, toque %', v_case.nome,
        v_case.ordem, (select r.current_node_id from manywolf.flow_runs r where r.id = v_r), v_case.destino, v_n,
        v_res, v_res2;
    end if;
    -- quem chama primeiro move o run para o destino de quem ganha (mesmo que não seja o seu); o 2º não muda nada
    if (case v_case.ordem when 'prazo primeiro' then v_res else v_res2 end)
         is distinct from jsonb_build_object('moved', true, 'decided', case v_case.destino when 'm2' then 'reply' else 'timeout' end,
                                             'next_node_id', v_case.destino)
       or (case v_case.ordem when 'prazo primeiro' then v_res2 else v_res end)
         not in ('{"moved": false}'::jsonb, '{"acquired": false}'::jsonb) then
      raise exception 'FALHOU b: toque %, %: prazo %, toque %', v_case.nome, v_case.ordem, v_res, v_res2;
    end if;
  end loop;

  -- tentar furar: toque de antes da entrada na espera, toque com outra marca (outro nó ou outro run) e toque de outro
  -- contato não contam: o prazo anda
  for v_case in select * from (values ('antes da espera'), ('outra marca'), ('outro contato')) c(nome) loop
    v_r := pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_f' || replace(v_case.nome, ' ', ''));
    if v_case.nome = 'antes da espera' then
      perform pg_temp.mw_tap(v_r, v_mark, interval '-3 minutes');
    elsif v_case.nome = 'outra marca' then
      perform pg_temp.mw_tap(v_r, 'p' || substr(md5(v_mark), 1, 20), interval '-90 seconds');
    else
      perform pg_temp.mw_tap(pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_foutro2'), v_mark, interval '-90 seconds');
    end if;
    v_a := pg_temp.mw_job(v_r, v_tag || ':prazo:' || v_r);
    v_res := pg_temp.mw_call(v_r, v_a, 'timeout', v_mark);
    if v_res is distinct from '{"moved": true, "decided": "timeout", "next_node_id": "m3"}'::jsonb
       or (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'm3' then
      raise exception 'FALHOU b: toque % contou (%)', v_case.nome, v_res;
    end if;
  end loop;

  -- quem não é dono não anda; retomada inválida recusa
  v_r := pg_temp.mw_wait(v_t, v_w1, v_acc, v_tag || '_dono');
  v_a := pg_temp.mw_job(v_r, v_tag || ':dono:' || v_r);
  v_b := pg_temp.mw_job(v_r, v_tag || ':outro:' || v_r);
  perform manywolf.acquire_run(v_r, v_a.id, v_a.claim_token);
  v_res := manywolf.advance_message_wait(v_r, 'm1', jsonb_build_object('timeout', 'm3'), 'timeout', null, v_b.id,
    v_b.claim_token);
  if v_res is distinct from '{"moved": false}'::jsonb then raise exception 'FALHOU b: quem não é dono devolveu %', v_res; end if;
  v_state := null;
  begin
    perform manywolf.advance_message_wait(v_r, 'm1', jsonb_build_object('timeout', 'm3'), 'delay_done', null, v_a.id,
      v_a.claim_token);
  exception when others then
    v_state := sqlstate;
  end;
  if v_state is distinct from '22023' then raise exception 'FALHOU b: retomada inválida deu %', coalesce(v_state, 'sucesso'); end if;
  if (select r.current_node_id from manywolf.flow_runs r where r.id = v_r) is distinct from 'm1' then
    raise exception 'FALHOU b: o run andou sem dono';
  end if;

  -- (c) uma versão de cada, atributos, ordem dos locks (run antes da conversa) e grants
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('save_flow_draft', 'publish_flow_version', 'flow_message_timeouts_ok', 'advance_message_wait');
  if v_n <> 4 or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'advance_message_wait' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position('for update' in p.prosrc) > 0
         and position('for update' in p.prosrc)
             < position('pg_advisory_xact_lock(hashtextextended(v_account_id::text || '':'' || v_contact_id::text, 0))' in p.prosrc))
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('save_flow_draft', 'publish_flow_version') and p.prosecdef
           and position('PT409' in p.prosrc) > 0 and position('flow_message_timeouts_ok(p_graph)' in p.prosrc) > 0) <> 2 then
    raise exception 'FALHOU c: versões, atributos ou ordem dos locks (% funções)', v_n;
  end if;
  if not has_function_privilege('service_role', 'manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.flow_message_timeouts_ok(jsonb)', 'execute')
     or has_function_privilege('service_role', 'manywolf.flow_message_timeouts_ok(jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.save_flow_draft(uuid, jsonb, bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.publish_flow_version(uuid, uuid, jsonb, bigint)', 'execute') then
    raise exception 'FALHOU c: grants';
  end if;

  raise exception 'OK: save e publish direto recusam tempo sem resposta 0, 1381, 1,5, negativo, texto, nulo, booleano e objeto com 22023 sem gravar e aceitam 1, 1380 e 1.0; publish direto recusa 11 imagens, imagem com vídeo, 2 vídeos e lista vazia e aceita 10 imagens, 1 vídeo e 1 PDF; toque antes e no prazo ganha do prazo e depois perde, nas duas ordens; toque de antes da espera, de outra marca e de outro contato não conta; sem dono não anda; versões, ordem dos locks, atributos e grants passaram (rollback proposital)';
end
$$;
