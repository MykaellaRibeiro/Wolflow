-- Caixa de entrada (B3.1): abas, filtros, busca, paginação, origem, contadores, RLS e permissões. B3.7: workspace
-- obrigatório e conferido (P0002), membro de dois workspaces sem mistura, pasta por post e lista por fluxo ou post sem
-- aba batendo com a pasta. O usuário é um que já existe em auth.users; vira membro de w1, de w3 (vazio) e de w4. As
-- chamadas das funções rodam como authenticated e guardam o resultado; as conferências rodam depois do reset role.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_now timestamptz := date_trunc('second', now());
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_w3 uuid;
  v_w4 uuid;
  v_acc1 uuid;
  v_acc2 uuid;
  v_acc3 uuid;
  v_accb uuid;
  v_acc4 uuid;
  v_acc5 uuid;
  v_ka uuid; v_kb uuid; v_kc uuid; v_kd uuid; v_ke uuid; v_kf uuid; v_kg uuid; v_kh uuid; v_ks1 uuid; v_ks2 uuid;
  v_k4a uuid;
  v_ca uuid; v_cb uuid; v_cc uuid; v_cd uuid; v_ce uuid; v_cs1 uuid; v_cs2 uuid; v_cg uuid; v_c4a uuid;
  v_f1 uuid; v_f2 uuid; v_f3 uuid; v_f4 uuid;
  v_v1 uuid; v_v2 uuid; v_v3 uuid; v_v4 uuid;
  v_t1 uuid; v_t2 uuid; v_t3 uuid; v_t4 uuid;
  v_tag1 uuid;
  v_tag2 uuid;
  -- resultados guardados
  v_all_acc1 jsonb; v_await jsonb; v_repl jsonb; v_serv jsonb; v_resol jsonb; v_acc2_list jsonb;
  v_by_f1 jsonb; v_by_f2 jsonb; v_by_m1 jsonb; v_by_m2 jsonb; v_by_f1_res jsonb; v_by_m1_res jsonb;
  v_by_tag1 jsonb; v_by_tags jsonb;
  v_s_joao jsonb; v_s_avila jsonb; v_s_pct jsonb; v_s_ana jsonb; v_s_ana4 jsonb; v_s_hidden jsonb;
  v_f1_tabs int; v_f2_tabs int;
  v_counters jsonb; v_ws1 jsonb; v_ws4 jsonb; v_list_w4 jsonb;
  v_counters3 jsonb; v_counters_w3 jsonb; v_list_w3 jsonb;
  v_list_tabs jsonb := '{}'::jsonb;
  v_acc uuid;
  v_tab text;
  v_total int;
  v_unread int;
  v_tab_pages int;
  v_sql text;
  v_msg text;
  v_who uuid;
  v_sub uuid;
  v_zero jsonb := '{"tabs": {"awaiting_lead": {"total": 0, "unread": 0}, "lead_replied": {"total": 0, "unread": 0},
    "in_service": {"total": 0, "unread": 0}, "resolved": {"total": 0, "unread": 0}}, "folders": [],
    "post_folders": []}'::jsonb;
  v_pages jsonb := '[]'::jsonb;
  v_npages int := 0;
  v_cursor text;
  v_j jsonb;
  v_n int;
  v_graph jsonb := '{"schema_version": 1, "nodes": [], "edges": []}'::jsonb;
begin
  create function pg_temp.ids(j jsonb) returns uuid[] language sql as $f$
    select coalesce(array_agg((x->>'id')::uuid order by (x->>'id')::uuid), '{}')
    from jsonb_array_elements(j->'items') x $f$;
  create function pg_temp.sorted(a uuid[]) returns uuid[] language sql as $f$
    select coalesce(array_agg(u order by u), '{}') from unnest(a) u $f$;
  create function pg_temp.item(j jsonb, p_id uuid) returns jsonb language sql as $f$
    select x from jsonb_array_elements(j->'items') x where (x->>'id')::uuid = p_id $f$;
  -- total e não lidas de uma página da lista, no formato da pasta
  create function pg_temp.tally(j jsonb) returns jsonb language sql as $f$
    select jsonb_build_object('total', count(*), 'unread', count(*) filter (where (x->>'unread_count')::int > 0))
    from jsonb_array_elements(j->'items') x $f$;
  -- total e não lidas da pasta cuja chave k vale v
  create function pg_temp.folder(a jsonb, k text, v text) returns jsonb language sql as $f$
    select f - 'flow_id' - 'flow_name' - 'media_id' from jsonb_array_elements(a) f where f->>k = v $f$;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w3') returning id into v_w3;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w3, v_user, 'viewer');
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w4, v_user, 'viewer');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig2') returning id into v_acc2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig3') returning id into v_acc3;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_igb') returning id into v_accb;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w3, v_tag || '_ig4') returning id into v_acc4;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w4, v_tag || '_ig5') returning id into v_acc5;

  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Ana Souza', v_tag || 'ana') returning id into v_ka;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'João Ávila', v_tag || 'jx') returning id into v_kb;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Carla', v_tag || 'carla') returning id into v_kc;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Duda', v_tag || 'duda') returning id into v_kd;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Edu', v_tag || 'edu') returning id into v_ke;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Fê', v_tag || 'fe') returning id into v_kf;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Gil', v_tag || 'gil') returning id into v_kg;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Cem', v_tag || 'cem%off') returning id into v_ks1;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Cemx', v_tag || 'cemxoff') returning id into v_ks2;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w2, 'Ana Hidden', v_tag || 'hidden') returning id into v_kh;
  -- w4: a busca de w1 por <tag>ana pegaria este contato se os workspaces se misturassem
  insert into manywolf.contacts (workspace_id, name, username) values (v_w4, 'Ana Quatro', v_tag || 'ana4') returning id into v_k4a;

  -- conversas de acc1: uma por aba, in_service vencendo lead_replied e awaiting_lead, fechada pausada, sem mensagem
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview, unread_count, assigned_to, automation_paused, status)
  values (v_w1, v_ka, 'instagram', v_acc1, v_now - interval '1 minute', v_now - interval '2 hours', 'nossa', 0, null, false, 'open')
  returning id into v_ca;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview, unread_count, assigned_to, automation_paused, status, lead_engaged_at)
  values (v_w1, v_kb, 'instagram', v_acc1, v_now - interval '2 minutes', v_now - interval '2 minutes', 'do lead', 2, null, false, 'open',
    v_now - interval '2 minutes')
  returning id into v_cb;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview, unread_count, assigned_to, automation_paused, status)
  values (v_w1, v_kc, 'instagram', v_acc1, v_now - interval '3 minutes', v_now - interval '3 minutes', 'pausada', 0, null, true, 'open')
  returning id into v_cc;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview, unread_count, assigned_to, automation_paused, status)
  values (v_w1, v_kd, 'instagram', v_acc1, v_now - interval '4 minutes', v_now - interval '30 hours', 'atribuída', 1, v_user, false, 'open')
  returning id into v_cd;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview, unread_count, assigned_to, automation_paused, status)
  values (v_w1, v_ke, 'instagram', v_acc1, v_now - interval '5 minutes', v_now - interval '5 minutes', 'fechada', 3, null, true, 'closed')
  returning id into v_ce;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_kf, 'instagram', v_acc1, null, null);
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview, unread_count)
  values (v_w1, v_ks1, 'instagram', v_acc1, v_now - interval '6 minutes', v_now - interval '7 minutes', 'cem', 1)
  returning id into v_cs1;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w1, v_ks2, 'instagram', v_acc1, v_now - interval '7 minutes', null) returning id into v_cs2;
  -- outra conta do mesmo workspace e outro workspace
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    lead_engaged_at)
  values (v_w1, v_kg, 'instagram', v_acc2, v_now - interval '1 minute', v_now - interval '1 minute', v_now - interval '1 minute')
  returning id into v_cg;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w2, v_kh, 'instagram', v_accb, v_now - interval '1 minute', v_now - interval '1 minute');
  -- w4: lead_replied com 1 não lida
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, lead_engaged_at)
  values (v_w4, v_k4a, 'instagram', v_acc5, v_now - interval '1 minute', v_now - interval '1 minute', 1,
    v_now - interval '1 minute') returning id into v_c4a;

  -- 200 conversas em acc3 para paginar, em pares com o mesmo horário (desempate por id)
  with k as (
    insert into manywolf.contacts (workspace_id, name, username)
    select v_w1, 'Pag ' || g, v_tag || '_p' || g from generate_series(1, 200) g
    returning id, username
  )
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at)
  select v_w1, k.id, 'instagram', v_acc3,
    v_now - interval '1 hour' - make_interval(secs => (split_part(k.username, '_p', 2)::int + 1) / 2)
  from k;

  -- tags
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_vip') returning id into v_tag1;
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag || '_lead') returning id into v_tag2;
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values (v_w1, v_ka, v_tag1), (v_w1, v_kb, v_tag2);

  -- fluxos: F1 comentário em acc1, F2 DM em acc1, F3 comentário em acc2, F4 comentário em acc5 (w4)
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' F1', 'active') returning id into v_f1;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' F2', 'active') returning id into v_f2;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' F3', 'active') returning id into v_f3;
  insert into manywolf.flows (workspace_id, name, status) values (v_w4, v_tag || ' F4', 'active') returning id into v_f4;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f1, 1, v_graph) returning id into v_v1;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f2, 1, v_graph) returning id into v_v2;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f3, 1, v_graph) returning id into v_v3;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w4, v_f4, 1, v_graph) returning id into v_v4;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_f1, v_v1, 'ig_comment', v_acc1) returning id into v_t1;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_f2, v_v2, 'ig_dm_keyword', v_acc1) returning id into v_t2;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_f3, v_v3, 'ig_comment', v_acc2) returning id into v_t3;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w4, v_f4, v_v4, 'ig_comment', v_acc5) returning id into v_t4;
  -- B3.7: ke (resolvida) comentou em M1 e kd (in_service, 1 não lida) em M2
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, media_id, contact_id)
  values (v_w1, v_acc1, v_tag || '_cka', v_tag || '_M1', v_ka), (v_w1, v_acc1, v_tag || '_ckc', v_tag || '_M2', v_kc),
         (v_w1, v_acc2, v_tag || '_cka2', v_tag || '_M3', v_ka), (v_w1, v_acc1, v_tag || '_cke', v_tag || '_M1', v_ke),
         (v_w1, v_acc1, v_tag || '_ckd', v_tag || '_M2', v_kd), (v_w4, v_acc5, v_tag || '_ck4a', v_tag || '_M4', v_k4a);
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, permalink, thumbnail_url)
  values (v_w1, v_acc1, v_tag || '_M1', 'https://www.instagram.com/p/m1', 'https://exemplo.com/m1.jpg');
  -- ka: DM antiga de F2, comentário de F1 mais novo (vence) e um run ainda mais novo em acc2 (outra conta, não conta)
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at) values
    (v_w1, v_v2, v_t2, v_ka, v_tag || '_mid_old', 'completed', v_now - interval '20 minutes'),
    (v_w1, v_v1, v_t1, v_ka, v_tag || '_cka', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_v3, v_t3, v_ka, v_tag || '_cka2', 'completed', v_now - interval '5 minutes'),
    (v_w1, v_v2, v_t2, v_kb, v_tag || '_mid_kb', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_v1, v_t1, v_kc, v_tag || '_ckc', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_v1, v_t1, v_ke, v_tag || '_cke', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_v1, v_t1, v_kd, v_tag || '_ckd', 'completed', v_now - interval '10 minutes'),
    (v_w4, v_v4, v_t4, v_k4a, v_tag || '_ck4a', 'completed', v_now - interval '10 minutes');

  -- chamadas como membro de w1, w3 e w4
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_all_acc1 := manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, null);
  v_await := manywolf.conversations_list(v_w1, v_acc1, 'awaiting_lead', null, null, null, null, null);
  v_repl := manywolf.conversations_list(v_w1, v_acc1, 'lead_replied', null, null, null, null, null);
  v_serv := manywolf.conversations_list(v_w1, v_acc1, 'in_service', null, null, null, null, null);
  v_resol := manywolf.conversations_list(v_w1, v_acc1, 'resolved', null, null, null, null, null);
  v_acc2_list := manywolf.conversations_list(v_w1, v_acc2, null, null, null, null, null, null);
  v_by_f1 := manywolf.conversations_list(v_w1, v_acc1, null, v_f1, null, null, null, null);
  v_by_f2 := manywolf.conversations_list(v_w1, v_acc1, null, v_f2, null, null, null, null);
  v_by_m1 := manywolf.conversations_list(v_w1, v_acc1, null, null, v_tag || '_M1', null, null, null);
  v_by_m2 := manywolf.conversations_list(v_w1, v_acc1, null, null, v_tag || '_M2', null, null, null);
  v_by_f1_res := manywolf.conversations_list(v_w1, v_acc1, 'resolved', v_f1, null, null, null, null);
  v_by_m1_res := manywolf.conversations_list(v_w1, v_acc1, 'resolved', null, v_tag || '_M1', null, null, null);
  v_by_tag1 := manywolf.conversations_list(v_w1, v_acc1, null, null, null, array[v_tag1], null, null);
  v_by_tags := manywolf.conversations_list(v_w1, v_acc1, null, null, null, array[v_tag1, v_tag2], null, null);
  v_s_joao := manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, 'joao', null);
  v_s_avila := manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, '  ÁVILA ', null);
  v_s_pct := manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, '%', null);
  -- sem conta: o workspace inteiro; o username com a marca do teste não pega contato real
  v_s_ana := manywolf.conversations_list(v_w1, null, null, null, null, null, v_tag || 'ana', null);
  v_s_ana4 := manywolf.conversations_list(v_w4, null, null, null, null, null, v_tag || 'ana', null);
  v_s_hidden := manywolf.conversations_list(v_w1, null, null, null, null, null, v_tag || 'hidden', null);
  select sum(jsonb_array_length(manywolf.conversations_list(v_w1, v_acc1, t, v_f1, null, null, null, null)->'items'))
    into v_f1_tabs from unnest(array['awaiting_lead', 'lead_replied', 'in_service']) t;
  select sum(jsonb_array_length(manywolf.conversations_list(v_w1, v_acc1, t, v_f2, null, null, null, null)->'items'))
    into v_f2_tabs from unnest(array['awaiting_lead', 'lead_replied', 'in_service']) t;
  v_counters := manywolf.inbox_counters(v_w1, v_acc1);
  v_ws1 := manywolf.inbox_counters(v_w1);
  v_ws4 := manywolf.inbox_counters(v_w4);
  v_list_w4 := manywolf.conversations_list(v_w4);
  loop
    v_j := manywolf.conversations_list(v_w1, v_acc3, null, null, null, null, null, v_cursor);
    v_pages := v_pages || (v_j->'items');
    v_npages := v_npages + 1;
    v_cursor := v_j->>'next_cursor';
    exit when v_cursor is null or v_npages > 10;
  end loop;
  v_counters3 := manywolf.inbox_counters(v_w1, v_acc3);
  v_counters_w3 := manywolf.inbox_counters(v_w3, v_acc4);
  v_list_w3 := manywolf.conversations_list(v_w3, v_acc4, null, null, null, null, null, null);
  -- cada aba de acc1 e acc3 percorrida página a página: { conta: { aba: { total, unread } } }
  foreach v_acc in array array[v_acc1, v_acc3] loop
    foreach v_tab in array array['awaiting_lead', 'lead_replied', 'in_service', 'resolved'] loop
      v_cursor := null; v_total := 0; v_unread := 0; v_tab_pages := 0;
      loop
        v_j := manywolf.conversations_list(v_w1, v_acc, v_tab, null, null, null, null, v_cursor);
        v_total := v_total + jsonb_array_length(v_j->'items');
        v_unread := v_unread + (select count(*) from jsonb_array_elements(v_j->'items') x where (x->>'unread_count')::int > 0);
        v_cursor := v_j->>'next_cursor';
        v_tab_pages := v_tab_pages + 1;
        exit when v_cursor is null or v_tab_pages > 20;
      end loop;
      v_list_tabs := v_list_tabs || jsonb_build_object(v_acc::text, coalesce(v_list_tabs->(v_acc::text), '{}'::jsonb)
        || jsonb_build_object(v_tab, jsonb_build_object('total', v_total, 'unread', v_unread)));
    end loop;
  end loop;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, 'todos', null, null, null, null, null);
    raise exception 'FALHOU 9: aba inválida aceita';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, repeat('a', 101), null);
    raise exception 'FALHOU 9: busca de 101 caracteres aceita';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, 'zz');
    raise exception 'FALHOU 9: cursor que não é hex';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, encode(convert_to('x|y', 'UTF8'), 'hex'));
    raise exception 'FALHOU 9: cursor com conteúdo inválido';
  exception when sqlstate '22023' then null;
  end;
  -- 11. B3.7: P0002 com o texto do caso, antes das validações (aba inválida junto); os dois últimos por um
  -- authenticated sem nenhuma membership (sub novo)
  v_who := gen_random_uuid();
  for v_sql, v_msg, v_sub in
    select x->>0, x->>1, (x->>2)::uuid from jsonb_array_elements(jsonb_build_array(
      jsonb_build_array(format('select manywolf.conversations_list(%L)', v_w2), 'Workspace não encontrado.', v_user),
      jsonb_build_array(format('select manywolf.inbox_counters(%L)', v_w2), 'Workspace não encontrado.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L)', gen_random_uuid()), 'Workspace não encontrado.', v_user),
      jsonb_build_array(format('select manywolf.inbox_counters(%L)', gen_random_uuid()), 'Workspace não encontrado.', v_user),
      jsonb_build_array('select manywolf.conversations_list(null)', 'Workspace não encontrado.', v_user),
      jsonb_build_array('select manywolf.inbox_counters(null)', 'Workspace não encontrado.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L, null, %L)', v_w2, 'todos'), 'Workspace não encontrado.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L, %L)', v_w1, v_accb), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.inbox_counters(%L, %L)', v_w1, v_accb), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L, %L)', v_w1, v_acc5), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.inbox_counters(%L, %L)', v_w1, v_acc5), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L, %L)', v_w1, gen_random_uuid()), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.inbox_counters(%L, %L)', v_w1, gen_random_uuid()), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L, %L, %L)', v_w1, v_accb, 'todos'), 'Conta do Instagram não encontrada.', v_user),
      jsonb_build_array(format('select manywolf.conversations_list(%L)', v_w1), 'Workspace não encontrado.', v_who),
      jsonb_build_array(format('select manywolf.inbox_counters(%L, %L)', v_w1, v_acc1), 'Workspace não encontrado.', v_who))) x
  loop
    perform set_config('request.jwt.claims', json_build_object('sub', v_sub, 'role', 'authenticated')::text, true);
    begin
      execute v_sql;
      raise exception 'FALHOU 11: aceito: %', v_sql;
    exception when sqlstate 'P0002' then
      if sqlerrm is distinct from v_msg then
        raise exception 'FALHOU 11: % com %', v_sql, sqlerrm;
      end if;
    end;
  end loop;
  reset role;

  -- 1. abas, com in_service vencendo e a conversa sem mensagem fora
  if pg_temp.ids(v_all_acc1) is distinct from pg_temp.sorted(array[v_ca, v_cb, v_cc, v_cd, v_ce, v_cs1, v_cs2]) then
    raise exception 'FALHOU 1: lista da conta';
  end if;
  if (select string_agg(x->>'id', ',' order by o) from jsonb_array_elements(v_all_acc1->'items') with ordinality e(x, o))
     is distinct from concat_ws(',', v_ca, v_cb, v_cc, v_cd, v_ce, v_cs1, v_cs2) then
    raise exception 'FALHOU 1: ordem da lista';
  end if;
  if pg_temp.ids(v_await) is distinct from pg_temp.sorted(array[v_ca, v_cs1, v_cs2])
     or pg_temp.ids(v_repl) is distinct from array[v_cb]
     or pg_temp.ids(v_serv) is distinct from pg_temp.sorted(array[v_cc, v_cd])
     or pg_temp.ids(v_resol) is distinct from array[v_ce] then
    raise exception 'FALHOU 1: abas';
  end if;
  if pg_temp.item(v_all_acc1, v_ca)->>'tab' is distinct from 'awaiting_lead'
     or pg_temp.item(v_all_acc1, v_cc)->>'tab' is distinct from 'in_service'
     or pg_temp.item(v_all_acc1, v_ce)->>'tab' is distinct from 'resolved'
     or pg_temp.item(v_all_acc1, v_ca)->>'last_direction' is distinct from 'outbound'
     or pg_temp.item(v_all_acc1, v_cb)->>'last_direction' is distinct from 'inbound'
     or (pg_temp.item(v_all_acc1, v_ca)->>'window_open')::boolean is distinct from true
     or (pg_temp.item(v_all_acc1, v_cd)->>'window_open')::boolean is distinct from false
     or (pg_temp.item(v_all_acc1, v_cs2)->>'window_open')::boolean is distinct from false
     or pg_temp.item(v_all_acc1, v_cb)->>'contact_name' is distinct from 'João Ávila'
     or (pg_temp.item(v_all_acc1, v_cd)->>'assigned_to')::uuid is distinct from v_user
     or (pg_temp.item(v_all_acc1, v_cb)->>'unread_count')::int is distinct from 2 then
    raise exception 'FALHOU 1: campos do item';
  end if;

  -- 2. filtros por conta, fluxo, post e tag; por fluxo e por post sem aba, a resolvida ce (F1 em M1) fica de fora
  if pg_temp.ids(v_acc2_list) is distinct from array[v_cg]
     or pg_temp.ids(v_by_f1) is distinct from pg_temp.sorted(array[v_ca, v_cc, v_cd])
     or pg_temp.ids(v_by_f2) is distinct from pg_temp.sorted(array[v_ca, v_cb])
     or pg_temp.ids(v_by_m1) is distinct from array[v_ca]
     or pg_temp.ids(v_by_m2) is distinct from pg_temp.sorted(array[v_cc, v_cd])
     or pg_temp.ids(v_by_tag1) is distinct from array[v_ca]
     or pg_temp.ids(v_by_tags) is distinct from pg_temp.sorted(array[v_ca, v_cb]) then
    raise exception 'FALHOU 2: filtros';
  end if;
  if pg_temp.item(v_all_acc1, v_ca)->'tags' is distinct from jsonb_build_array(jsonb_build_object('id', v_tag1, 'name', v_tag || '_vip')) then
    raise exception 'FALHOU 2: tags do item';
  end if;

  -- 3. busca sem acento e com % literal
  if pg_temp.ids(v_s_joao) is distinct from array[v_cb] or pg_temp.ids(v_s_avila) is distinct from array[v_cb]
     or pg_temp.ids(v_s_pct) is distinct from array[v_cs1] or pg_temp.ids(v_s_ana) is distinct from array[v_ca] then
    raise exception 'FALHOU 3: busca';
  end if;

  -- 4. origem: comentário (post e permalink) e DM; o run mais recente da conta vence; sem run, null
  if pg_temp.item(v_all_acc1, v_ca)->'origin' is distinct from jsonb_build_object('flow_id', v_f1, 'flow_name', v_tag || ' F1',
       'media_id', v_tag || '_M1', 'permalink', 'https://www.instagram.com/p/m1', 'thumbnail_url', 'https://exemplo.com/m1.jpg')
     or pg_temp.item(v_all_acc1, v_cb)->'origin' is distinct from jsonb_build_object('flow_id', v_f2, 'flow_name', v_tag || ' F2',
       'media_id', null, 'permalink', null, 'thumbnail_url', null)
     or pg_temp.item(v_all_acc1, v_cc)->'origin'->>'media_id' is distinct from v_tag || '_M2'
     or pg_temp.item(v_all_acc1, v_cc)->'origin'->'permalink' is distinct from 'null'::jsonb
     or pg_temp.item(v_all_acc1, v_cs1)->'origin' is distinct from 'null'::jsonb then
    raise exception 'FALHOU 4: origem';
  end if;

  -- 5. 200 conversas: 7 páginas, sem repetir, em ordem estrita de (last_message_at, id)
  select count(distinct x->>'id') into v_n from jsonb_array_elements(v_pages) x;
  if v_npages <> 7 or jsonb_array_length(v_pages) <> 200 or v_n <> 200 then
    raise exception 'FALHOU 5: % páginas, % itens, % distintos', v_npages, jsonb_array_length(v_pages), v_n;
  end if;
  select count(*) into v_n from (
    select (x->>'last_message_at')::timestamptz as at, (x->>'id')::uuid as id,
      lag((x->>'last_message_at')::timestamptz) over (order by o) as prev_at, lag((x->>'id')::uuid) over (order by o) as prev_id
    from jsonb_array_elements(v_pages) with ordinality e(x, o)
  ) s
  where s.prev_at is not null and not ((s.at, s.id) < (s.prev_at, s.prev_id));
  if v_n <> 0 then raise exception 'FALHOU 5: % itens fora de ordem', v_n; end if;

  -- 6. contadores das quatro abas batendo com a lista percorrida página a página (a fechada conta em resolved; unread =
  -- conversas com unread_count > 0); a soma das abas é o total da lista da conta
  if v_counters->'tabs' is distinct from jsonb_build_object(
       'awaiting_lead', jsonb_build_object('total', 3, 'unread', 1),
       'lead_replied', jsonb_build_object('total', 1, 'unread', 1),
       'in_service', jsonb_build_object('total', 2, 'unread', 1),
       'resolved', jsonb_build_object('total', 1, 'unread', 1))
     or v_counters->'tabs' is distinct from v_list_tabs->(v_acc1::text) then
    raise exception 'FALHOU 6: abas % e lista %', v_counters->'tabs', v_list_tabs->(v_acc1::text);
  end if;
  if v_counters3->'tabs' is distinct from jsonb_build_object(
       'awaiting_lead', jsonb_build_object('total', 200, 'unread', 0),
       'lead_replied', jsonb_build_object('total', 0, 'unread', 0),
       'in_service', jsonb_build_object('total', 0, 'unread', 0),
       'resolved', jsonb_build_object('total', 0, 'unread', 0))
     or v_counters3->'tabs' is distinct from v_list_tabs->(v_acc3::text) then
    raise exception 'FALHOU 6: abas de acc3 % e lista %', v_counters3->'tabs', v_list_tabs->(v_acc3::text);
  end if;
  if (select sum((v->>'total')::int) from jsonb_each(v_counters->'tabs') e(k, v)) <> jsonb_array_length(v_all_acc1->'items')
     or (select sum((v->>'total')::int) from jsonb_each(v_counters3->'tabs') e(k, v)) <> jsonb_array_length(v_pages) then
    raise exception 'FALHOU 6: soma das abas diferente do total da lista';
  end if;
  if v_counters->'folders' is distinct from jsonb_build_array(
       jsonb_build_object('flow_id', v_f1, 'flow_name', v_tag || ' F1', 'total', v_f1_tabs, 'unread', 1),
       jsonb_build_object('flow_id', v_f2, 'flow_name', v_tag || ' F2', 'total', v_f2_tabs, 'unread', 1))
     or v_f1_tabs <> 3 or v_f2_tabs <> 2 then
    raise exception 'FALHOU 6: pastas %', v_counters->'folders';
  end if;

  -- 7. workspace A não vê B
  if jsonb_array_length(v_s_hidden->'items') <> 0 then
    raise exception 'FALHOU 7: w2 visível';
  end if;

  -- 8. permissões: só authenticated executa (anon e service_role não); as duas são security invoker; uma versão de
  -- cada função, as duas com a assinatura da B3.7
  set local role anon;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, null);
    raise exception 'FALHOU 8: anon executou conversations_list';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.inbox_counters(v_w1, v_acc1);
    raise exception 'FALHOU 8: anon executou inbox_counters';
  exception when insufficient_privilege then null;
  end;
  reset role;
  if not has_function_privilege('authenticated',
           'manywolf.conversations_list(uuid, uuid, text, uuid, text, uuid[], text, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.inbox_counters(uuid, uuid)', 'execute')
     or has_function_privilege('service_role',
           'manywolf.conversations_list(uuid, uuid, text, uuid, text, uuid[], text, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.inbox_counters(uuid, uuid)', 'execute') then
    raise exception 'FALHOU 8: grants';
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('conversations_list', 'inbox_counters', 'conversation_origin')
               and p.prosecdef) then
    raise exception 'FALHOU 8: função security definer';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('conversation_tab', 'conversation_origin', 'search_fold', 'conversations_list', 'inbox_counters');
  if v_n is distinct from 5 then raise exception 'FALHOU 8: % versões', v_n; end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proconfig = array['search_path=""']
    and ((p.proname = 'conversations_list' and pg_get_function_identity_arguments(p.oid)
            = 'p_workspace_id uuid, p_account_id uuid, p_tab text, p_flow_id uuid, p_media_id text, p_tag_ids uuid[], p_search text, p_cursor text')
      or (p.proname = 'inbox_counters'
          and pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_account_id uuid'));
  if v_n <> 2 then raise exception 'FALHOU 8: assinaturas da B3.7 (% de 2)', v_n; end if;

  -- 10. as quatro abas sempre presentes com zero, sem erro, no workspace vazio
  if v_counters_w3 is distinct from v_zero or v_list_w3 is distinct from jsonb_build_object('items', '[]'::jsonb, 'next_cursor', null) then
    raise exception 'FALHOU 10: workspace vazio % e lista %', v_counters_w3, v_list_w3;
  end if;

  -- 12. B3.7: pasta por post só das open com post na origem, da maior para a menor; a lista por fluxo ou por post sem
  -- aba bate com a pasta (total e não lidas); com a aba resolved, a resolvida ce
  if v_counters->'post_folders' is distinct from jsonb_build_array(
       jsonb_build_object('media_id', v_tag || '_M2', 'total', 2, 'unread', 1),
       jsonb_build_object('media_id', v_tag || '_M1', 'total', 1, 'unread', 0)) then
    raise exception 'FALHOU 12: pastas por post %', v_counters->'post_folders';
  end if;
  if pg_temp.tally(v_by_f1) is distinct from pg_temp.folder(v_counters->'folders', 'flow_id', v_f1::text)
     or pg_temp.tally(v_by_f2) is distinct from pg_temp.folder(v_counters->'folders', 'flow_id', v_f2::text)
     or pg_temp.tally(v_by_m1) is distinct from pg_temp.folder(v_counters->'post_folders', 'media_id', v_tag || '_M1')
     or pg_temp.tally(v_by_m2) is distinct from pg_temp.folder(v_counters->'post_folders', 'media_id', v_tag || '_M2') then
    raise exception 'FALHOU 12: lista por fluxo ou post diferente da pasta';
  end if;
  if pg_temp.ids(v_by_f1_res) is distinct from array[v_ce] or pg_temp.ids(v_by_m1_res) is distinct from array[v_ce] then
    raise exception 'FALHOU 12: aba resolved com fluxo % e com post %', pg_temp.ids(v_by_f1_res), pg_temp.ids(v_by_m1_res);
  end if;

  -- 13. B3.7: membro de w1 e de w4 vê só o workspace pedido, na lista, na busca, nas abas e nas pastas
  if pg_temp.ids(v_s_ana4) is distinct from array[v_c4a] or pg_temp.ids(v_list_w4) is distinct from array[v_c4a] then
    raise exception 'FALHOU 13: lista de w4 % e busca %', pg_temp.ids(v_list_w4), pg_temp.ids(v_s_ana4);
  end if;
  if v_ws4 is distinct from jsonb_build_object(
       'tabs', jsonb_build_object(
         'awaiting_lead', jsonb_build_object('total', 0, 'unread', 0),
         'lead_replied', jsonb_build_object('total', 1, 'unread', 1),
         'in_service', jsonb_build_object('total', 0, 'unread', 0),
         'resolved', jsonb_build_object('total', 0, 'unread', 0)),
       'folders', jsonb_build_array(jsonb_build_object('flow_id', v_f4, 'flow_name', v_tag || ' F4', 'total', 1, 'unread', 1)),
       'post_folders', jsonb_build_array(jsonb_build_object('media_id', v_tag || '_M4', 'total', 1, 'unread', 1))) then
    raise exception 'FALHOU 13: contadores de w4 %', v_ws4;
  end if;
  -- w1 inteiro: acc1 (7), acc2 (cg em lead_replied) e acc3 (200 em awaiting_lead); pastas só as de acc1
  if v_ws1 is distinct from jsonb_build_object(
       'tabs', jsonb_build_object(
         'awaiting_lead', jsonb_build_object('total', 203, 'unread', 1),
         'lead_replied', jsonb_build_object('total', 2, 'unread', 1),
         'in_service', jsonb_build_object('total', 2, 'unread', 1),
         'resolved', jsonb_build_object('total', 1, 'unread', 1)),
       'folders', v_counters->'folders', 'post_folders', v_counters->'post_folders') then
    raise exception 'FALHOU 13: contadores de w1 %', v_ws1;
  end if;

  raise exception 'OK: abas com in_service vencendo e conversa sem mensagem fora, filtros por conta, fluxo, post e tag, busca sem acento e com %% literal, 200 conversas em 7 páginas sem repetir, cursor, aba e busca inválidos recusados, origem por comentário e DM, contadores das quatro abas (resolved com a fechada) batendo com a lista percorrida página a página e somando o total da conta, workspace A sem ver B, permissões e versões, abas zeradas no workspace vazio; B3.7: workspace nulo, inexistente, de quem não é membro e sem membership e conta de outro workspace (inclusive do outro workspace do mesmo membro) e inexistente com P0002 antes das validações, pasta por post com total e não lidas da maior para a menor, lista por fluxo e por post sem aba só com open e batendo com a pasta, aba resolved com fluxo e com post, membro de dois workspaces vendo só o pedido na lista, na busca, nas abas e nas pastas, só authenticated executa, uma versão de cada com a assinatura nova passaram (rollback proposital)';
end
$$;
