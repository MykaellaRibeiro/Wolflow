-- Isolamento entre workspaces (B10f; cobertura pelo catálogo na B10f2), sem migration. 02-TRD: "workspace A nunca lê
-- dado de B, teste por tabela". A lista nasce do catálogo: toda tabela e view de manywolf com coluna workspace_id, mais
-- workspaces, ig_rate_counters e webhook_events (dado de um workspace sem a coluna). Cada uma ganha 1 linha de w1 como
-- postgres, menos as exceções internas (sem nenhum privilégio para authenticated, cada uma com o motivo); uma relação
-- nova com workspace_id faz o teste falhar até ganhar linha na montagem ou entrar nas exceções. Como authenticated,
-- membro só de w2: cada relação devolve 0 linhas de w1 (pela RLS) ou recusa a leitura com 42501; INSERT de uma linha
-- válida com o workspace_id de w1 é recusado (42501); UPDATE e DELETE sem WHERE (só a policy de escrita filtra) não
-- tocam em nenhuma linha de w1 (conferido pelo ctid, como postgres). Depois, com um usuário que não é membro de nada,
-- nenhuma relação com leitura mostra linha nenhuma. O raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_other uuid;
  v_w1 uuid; v_w2 uuid;
  v_acc uuid; v_ct uuid; v_cv uuid; v_tagid uuid; v_field uuid; v_f uuid; v_v uuid; v_t uuid; v_run uuid;
  v_job bigint; v_tok uuid := gen_random_uuid(); v_asset uuid := gen_random_uuid(); v_imp uuid;
  v_wa uuid; v_g uuid; v_camp uuid; v_bc uuid; v_asset2 uuid := gen_random_uuid();
  v_phone text := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  v_rel text;
  v_oid oid;
  v_cols text;
  v_col text;
  v_rels text[];
  v_row jsonb;
  v_list jsonb;
  v_model jsonb := '{}'::jsonb;
  v_ctids jsonb := '{}'::jsonb;
  v_read jsonb := '{}'::jsonb;
  v_write jsonb := '{}'::jsonb;
  v_moved jsonb := '{}'::jsonb;
  v_none jsonb := '{}'::jsonb;
  v_n bigint;
  -- dado de um workspace sem a coluna workspace_id: a linha de w1 é achada pela conta ou pelo id
  v_no_ws text[] := array['ig_rate_counters', 'webhook_events', 'workspaces'];
  -- exceções: relações internas com workspace_id e sem linha de w1 na montagem. Só valem sem nenhum privilégio para
  -- authenticated (conferido abaixo): a leitura e a escrita são recusadas pelo grant, com ou sem linha
  v_internal jsonb := jsonb_build_object(
    'email_campaign_batches', 'interna do envio de e-mail (worker, service_role)',
    'email_campaign_exclusions', 'interna dos tirados da campanha de e-mail (B31; só pelas RPCs da campanha)',
    'email_campaign_recipients', 'interna do envio de e-mail (worker, service_role)',
    'email_campaign_snapshots', 'interna do envio de e-mail (worker, service_role)',
    'email_domain_root_grants', 'interna da verificação de domínio (service_role)',
    'email_events', 'interna dos eventos do provedor de e-mail (webhook, service_role)',
    'email_send_quota', 'interna da cota de envio (service_role)',
    'email_send_releases', 'interna da liberação do envio por workspace (B23; só pelas RPCs e pelo script da Wolf)',
    'email_suppressions', 'interna da lista de supressão (service_role)',
    'email_test_sends', 'interna do envio de teste (service_role)',
    'public_links', 'interna dos nomes dos links públicos (B39; só pelas RPCs e pelas Edges públicas)',
    'meta_capi_sends', 'interna dos envios ao Meta (B20b; só pelas RPCs)',
    'meta_capi_settings', 'interna da configuração do Meta (B20b; só pelas RPCs)',
    'sales', 'interna das vendas (B20a; só pelas RPCs)',
    'sales_sources', 'interna das fontes de vendas (B20a; só pelas RPCs)',
    'wa_group_activity', 'interna de quem interagiu nos grupos (B17; só pelas RPCs da aba Resultados)',
    'wa_entry_link_clicks', 'interna dos cliques no link de entrada (B19; só pelas RPCs dos grupos automáticos)',
    'wa_group_create_attempts', 'interna das tentativas de criação de grupo (auditoria 14/11; só pelas RPCs dos grupos)',
    'wa_group_poll_votes', 'interna dos votos das enquetes (webhook, service_role)',
    'wa_rotation_groups', 'interna dos grupos de um grupo automático (B19; só pelas RPCs dos grupos automáticos)',
    'wa_rotations', 'interna dos grupos automáticos (B19; só pelas RPCs dos grupos automáticos)',
    'wa_link_clicks', 'interna dos cliques nos links (service_role)',
    'wa_results_links', 'interna dos links de resultados (B22; só pelas RPCs e pela Edge mw-results-link)',
    'wa_tracked_links', 'interna dos links rastreados (service_role)',
    'workspace_access_log', 'interna do registro de acesso às contas (B38; só pelas RPCs da equipe Wolf)',
    'public_name_changes', 'interna das trocas de endereço e de nome de link (B42; só pelas RPCs dos links)',
    'workspace_deletions', 'interna da exclusão de empresas (B40; fila e auditoria, só pelas RPCs da equipe Wolf e do worker)',
    'workspace_slugs', 'interna dos endereços das empresas (B39; só pelas RPCs e pelas Edges públicas)');
  -- exceções novas com a migration que cria a tabela: enquanto a migration não for aplicada, a tabela falta e a
  -- exceção é pulada (scripts/b10f-excecoes.test.ts confere que a migration existe, cria a tabela e que nenhuma a
  -- apaga). Exceção fora do catálogo que não está aqui (velha, que saiu, ou inventada) falha
  v_since jsonb := jsonb_build_object(
    'email_campaign_exclusions', '20270170120000',
    'email_send_releases', '20270136120000',
    'meta_capi_sends', '20270130120000',
    'meta_capi_settings', '20270130120000',
    'wa_results_links', '20270132120000',
    'wa_group_create_attempts', '20270165120000',
    'workspace_access_log', '20270176120000',
    'workspace_deletions', '20270178120000',
    'public_name_changes', '20270179120000',
    'public_links', '20270177120000',
    'workspace_slugs', '20270177120000');
  v_waiting text[];
  -- exceção registrada (B18c, decisão da dona e do tech lead de 05/11): tabela global da Wolf, sem workspace_id e sem
  -- dado de workspace, fora da lista acima. Só vale sem a coluna e sem nenhum privilégio para anon e authenticated (só
  -- pelas RPCs); antes da migration que a cria, à espera
  v_global jsonb := jsonb_build_object(
    'wa_launch_manuals', 'global da Wolf: o manual de disparos com versões (B18c-1, 20270138120000; editado só pelos '
      || 'admins do workspace da Wolf, pelas RPCs)');
  v_goid oid;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  -- outro usuário, só para a linha de memberships de w1 (se existir)
  select u.id into v_other from auth.users u where u.id <> v_user order by u.created_at limit 1;

  -- montagem como postgres: 1 linha de w1 em cada tabela; o usuário é admin só de w2
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  -- B16: a UTM do workspace (só com a tabela no banco)
  if to_regclass('manywolf.workspace_utm') is not null then
    execute 'insert into manywolf.workspace_utm (workspace_id) values ($1)' using v_w1;
  end if;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w2, v_user, 'admin');
  if v_other is not null then
    insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_other, 'admin');
  end if;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w1, v_tag || '_ig', 'connected')
  returning id into v_acc;
  v_ct := manywolf.upsert_ig_contact(v_w1, v_tag || '_c', 'c');
  v_cv := manywolf.upsert_ig_conversation(v_w1, v_acc, v_ct);
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_cv, 'inbound', 'oi', 'received');
  insert into manywolf.tags (workspace_id, name) values (v_w1, v_tag) returning id into v_tagid;
  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id) values (v_w1, v_ct, v_tagid);
  insert into manywolf.custom_fields (workspace_id, key, label, field_type) values (v_w1, 'k' || substr(v_tag, 8), 'Campo', 'text')
  returning id into v_field;
  insert into manywolf.contact_field_values (workspace_id, contact_id, field_id, value) values (v_w1, v_ct, v_field, '"x"');
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo b10f', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'msg1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'msg1'))))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc, true) returning id into v_t;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  v_run := (manywolf.start_flow_run(v_t, v_ct, v_tag || '_cm')->>'run_id')::uuid;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at)
  values (v_w1, 'run_flow', jsonb_build_object('run_id', v_run), 'mwteste_iso:' || v_run, 'running', v_tok, now())
  returning id into v_job;
  perform manywolf.acquire_run(v_run, v_job, v_tok);
  perform manywolf.advance_run(v_run, 'gatilho', 'completed', 'msg1', 'running', null, null, null, v_job, v_tok);
  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body)
  values (v_w1, v_run, 'msg1', v_tag || '_cm', 'oi');
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, commented_at)
  values (v_w1, v_acc, v_tag || '_cm', now());
  perform manywolf.upsert_ig_media(v_acc, jsonb_build_array(jsonb_build_object('id', v_tag || '_m', 'media_type', 'IMAGE',
    'timestamp', '2026-10-01T10:00:00+0000')));
  perform manywolf.reserve_private_reply_slot(v_acc);
  insert into manywolf.notifications (workspace_id, kind, body) values (v_w1, v_tag, 'aviso');
  insert into manywolf.pending_message_states (workspace_id, provider, provider_message_id, state)
  values (v_w1, 'instagram', v_tag || '_mid', 'read');
  insert into manywolf.webhook_events (provider, event_id, payload) values ('instagram', v_tag || '_ev', '{}'::jsonb);
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text) values (v_w1, 'roteiro', 'roteiro');
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by)
  values (v_asset, v_w1, 'image', 'image/png', 10, repeat('a', 64), 'foto.png', v_w1 || '/' || v_asset || '.png', v_user);
  insert into manywolf.contact_imports (workspace_id, created_by, file_name, file_sha256, file_size, total_rows, mapping,
    encoding)
  values (v_w1, v_user, 'lista.csv', repeat('b', 64), 10, 1, '{}'::jsonb, 'utf-8') returning id into v_imp;
  insert into manywolf.contact_import_issues (workspace_id, import_id, line_no, reason)
  values (v_w1, v_imp, 1, 'email_invalid');
  insert into manywolf.contact_import_purge (import_id, workspace_id) values (v_imp, v_w1);
  insert into manywolf.contact_email_consents (workspace_id, contact_id, import_id, source, granted_by, granted_at,
    terms_version, terms_sha256, email)
  values (v_w1, v_ct, v_imp, 'import', v_user, now(), 'v1', repeat('c', 64), v_tag || '@exemplo.com');

  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_wa;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa, v_tag || '1@g.us', 'G1', true) returning id into v_g;
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, is_base, changed_at)
  values (v_w1, v_g, v_tag || 'd@s.whatsapp.net', false, now());
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, action, occurred_at)
  values (v_w1, v_g, (floor(random() * 1e12))::bigint, v_tag || 'd@s.whatsapp.net', 'add', now());
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w1, v_wa, 'C1', array[v_g]) returning id into v_camp;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
  values (v_w1, v_camp, now() + interval '1 hour', 'text', 'Oi');
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w1, v_wa, v_phone, 'sending', now(), 'Veja', 1) returning id into v_bc;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_w1, v_bc, v_g, 'text', 1);
  insert into manywolf.email_campaigns (workspace_id, name, subject) values (v_w1, 'B10f2', 'Assunto');
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address) values (v_w1, 'Loja', 'Rua 1');
  insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id, created_by)
  values (v_w1, 'https://www.figma.com/design/AbCdEfGhIj12/Nome?node-id=1-1', 'AbCdEfGhIj12', '1:1', v_user);
  insert into manywolf.email_assets (id, workspace_id, sha256, content_type, bytes, path, created_by)
  values (v_asset2, v_w1, repeat('d', 64), 'image/png', 10, v_asset2::text || '.png', v_user);
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (v_w1, 'a-' || v_tag || '.com.br', v_tag || '-rs1', 'pending');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w1, 'Prova', 'html', '<p>p</p>', '<p>p</p>', 'p', v_user, v_user);

  -- cobertura pelo catálogo: toda tabela e view de manywolf com workspace_id, mais as 3 sem a coluna
  select array_agg(c.relname::text order by c.relname) into v_rels
  from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'manywolf' and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.oid and a.attname = 'workspace_id'
                and not a.attisdropped);
  v_rels := v_rels || v_no_ws;
  if exists (select 1 from jsonb_object_keys(v_internal) k where k <> all (v_rels) and not v_since ? k) then
    raise exception 'FALHOU 0: exceção que não está mais no catálogo (%)',
      (select string_agg(k, ', ' order by k) from jsonb_object_keys(v_internal) k where k <> all (v_rels)
         and not v_since ? k);
  end if;
  -- as que esperam a migration saem da conta
  select coalesce(array_agg(k || ' (' || (v_since ->> k) || ')' order by k), '{}') into v_waiting
  from jsonb_object_keys(v_internal) k where k <> all (v_rels);
  v_internal := v_internal - array(select k from jsonb_object_keys(v_internal) k where k <> all (v_rels));

  -- 0g) as globais da Wolf: sem workspace_id e sem nenhum privilégio para anon e authenticated
  for v_rel in select k from jsonb_object_keys(v_global) k order by k loop
    v_goid := to_regclass('manywolf.' || quote_ident(v_rel));
    if v_goid is null then
      v_waiting := v_waiting || (v_rel || ' (global)');
      continue;
    end if;
    if exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = v_goid and a.attname = 'workspace_id'
               and not a.attisdropped) then
      raise exception 'FALHOU 0: a global % tem workspace_id', v_rel;
    end if;
    if has_any_column_privilege('authenticated', v_goid, 'SELECT') or has_any_column_privilege('authenticated', v_goid, 'INSERT')
       or has_any_column_privilege('authenticated', v_goid, 'UPDATE') or has_table_privilege('authenticated', v_goid, 'DELETE')
       or has_any_column_privilege('anon', v_goid, 'SELECT') or has_any_column_privilege('anon', v_goid, 'INSERT')
       or has_any_column_privilege('anon', v_goid, 'UPDATE') or has_table_privilege('anon', v_goid, 'DELETE') then
      raise exception 'FALHOU 0: a global % tem privilégio para anon ou authenticated', v_rel;
    end if;
  end loop;

  -- 0) cada relação tem linha de w1 (como postgres) ou é exceção interna sem nenhum privilégio; guarda o ctid das linhas
  --    de w1 e uma delas como modelo do INSERT (com o workspace_id de w1)
  foreach v_rel in array v_rels loop
    v_oid := ('manywolf.' || quote_ident(v_rel))::regclass;
    execute format('select count(*), %s, (array_agg(to_jsonb(r)))[1] from manywolf.%I r where %s', case when pg_catalog.pg_relation_is_updatable(v_oid, false) = 0 then '''[]''::jsonb'
      else 'coalesce(jsonb_agg(r.ctid::text order by r.ctid), ''[]''::jsonb)' end, v_rel, case v_rel when 'workspaces' then 'r.id = $1' when 'ig_rate_counters' then 'r.ig_account_id = $2'
      when 'webhook_events' then 'r.event_id = $3' else 'r.workspace_id = $1' end)
    into v_n, v_list, v_row using v_w1, v_acc, v_tag || '_ev';
    if v_internal ? v_rel then
      if has_any_column_privilege('authenticated', v_oid, 'SELECT') or has_any_column_privilege('authenticated', v_oid, 'INSERT')
         or has_any_column_privilege('authenticated', v_oid, 'UPDATE') or has_table_privilege('authenticated', v_oid, 'DELETE') then
        raise exception 'FALHOU 0: a exceção % tem privilégio para authenticated', v_rel;
      end if;
    elsif v_n < 1 and not (v_rel = 'memberships' and v_other is null) then
      raise exception 'FALHOU 0: % tem workspace_id e não tem linha de w1 na montagem nem está nas exceções', v_rel;
    end if;
    v_ctids := v_ctids || jsonb_build_object(v_rel, v_list);
    v_model := v_model || jsonb_build_object(v_rel, coalesce(v_row, '{}'::jsonb)
      || case when v_rel = any (v_no_ws) then '{}'::jsonb else jsonb_build_object('workspace_id', v_w1) end);
  end loop;

  -- 1) membro só de w2: 0 linhas de w1 ou leitura recusada; INSERT com o workspace_id de w1 recusado; UPDATE e DELETE
  --    sem WHERE (sem ler coluna, então só a policy de escrita filtra) só podem dar 42501 ou passar sem tocar em w1
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  foreach v_rel in array v_rels loop
    v_oid := ('manywolf.' || quote_ident(v_rel))::regclass;
    begin
      execute format('select count(*) from manywolf.%I r where %s', v_rel, case v_rel when 'workspaces' then 'r.id = $1' when 'ig_rate_counters' then 'r.ig_account_id = $2'
      when 'webhook_events' then 'r.event_id = $3' else 'r.workspace_id = $1' end) into v_n
      using v_w1, v_acc, v_tag || '_ev';
      v_read := v_read || jsonb_build_object(v_rel, v_n::text);
    exception when insufficient_privilege then
      v_read := v_read || jsonb_build_object(v_rel, '42501');
    end;
    if pg_catalog.pg_relation_is_updatable(v_oid, false) = 0 then continue; end if;
    -- INSERT: workspace_id (de w1) e as colunas com grant de insert, com os valores da linha de w1
    select string_agg(quote_ident(a.attname), ', ' order by a.attnum) into v_cols
    from pg_catalog.pg_attribute a
    where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = '' and a.attidentity <> 'a'
      and (a.attname = 'workspace_id' or has_column_privilege('authenticated', v_oid, a.attnum, 'INSERT'));
    begin
      if v_cols is null then
        execute format('insert into manywolf.%I default values', v_rel);
      else
        execute format('insert into manywolf.%I (%s) select %s from jsonb_populate_record(null::manywolf.%I, $1) r',
          v_rel, v_cols, v_cols, v_rel) using v_model->v_rel;
      end if;
      v_write := v_write || jsonb_build_object(v_rel || ':insert', 'aceito');
    exception when insufficient_privilege then null;
      when others then v_write := v_write || jsonb_build_object(v_rel || ':insert', sqlstate);
    end;
    -- UPDATE: a 1ª coluna com grant de update (senão workspace_id, senão a 1ª), com o valor da linha de w1
    select a.attname into v_col
    from pg_catalog.pg_attribute a
    where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped and a.attgenerated = ''
    order by has_column_privilege('authenticated', v_oid, a.attnum, 'UPDATE') desc, a.attname = 'workspace_id' desc,
             a.attnum
    limit 1;
    begin
      execute format('update manywolf.%I set %I = (jsonb_populate_record(null::manywolf.%I, $1)).%I',
        v_rel, v_col, v_rel, v_col) using v_model->v_rel;
    exception when insufficient_privilege then null;
      when others then v_write := v_write || jsonb_build_object(v_rel || ':update', sqlstate);
    end;
    begin
      execute format('delete from manywolf.%I', v_rel);
    exception when insufficient_privilege then null;
      when others then v_write := v_write || jsonb_build_object(v_rel || ':delete', sqlstate);
    end;
  end loop;

  -- 2) usuário que não é membro de nada: nenhuma linha de nenhum workspace em nenhuma relação com leitura
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  foreach v_rel in array v_rels loop
    if not has_any_column_privilege('authenticated', ('manywolf.' || quote_ident(v_rel))::regclass, 'SELECT') then
      continue;
    end if;
    begin
      execute format('select count(*) from manywolf.%I', v_rel) into v_n;
      if v_n <> 0 then v_none := v_none || jsonb_build_object(v_rel, v_n::text); end if;
    exception when insufficient_privilege then
      v_none := v_none || jsonb_build_object(v_rel, '42501');
    end;
  end loop;
  reset role;

  -- as linhas de w1 continuam as mesmas (como postgres): nenhum INSERT, UPDATE ou DELETE do membro de w2 tocou nelas
  foreach v_rel in array v_rels loop
    v_oid := ('manywolf.' || quote_ident(v_rel))::regclass;
    execute format('select %s from manywolf.%I r where %s', case when pg_catalog.pg_relation_is_updatable(v_oid, false) = 0 then '''[]''::jsonb'
      else 'coalesce(jsonb_agg(r.ctid::text order by r.ctid), ''[]''::jsonb)' end, v_rel, case v_rel when 'workspaces' then 'r.id = $1' when 'ig_rate_counters' then 'r.ig_account_id = $2'
      when 'webhook_events' then 'r.event_id = $3' else 'r.workspace_id = $1' end) into v_list using v_w1, v_acc, v_tag || '_ev';
    if v_list <> v_ctids->v_rel then
      v_moved := v_moved || jsonb_build_object(v_rel, 'linha de w1 mudou');
    end if;
  end loop;

  if (select count(*) from jsonb_each_text(v_read) e where e.value not in ('0', '42501')) > 0
     or (select count(*) from jsonb_object_keys(v_read)) <> cardinality(v_rels) then
    raise exception 'FALHOU 1: leitura de w1 por membro de w2 %', v_read;
  end if;
  if v_write <> '{}'::jsonb or v_moved <> '{}'::jsonb then
    raise exception 'FALHOU 2: escrita em w1 aceita ou com outro erro % %', v_write, v_moved;
  end if;
  if v_none <> '{}'::jsonb then
    raise exception 'FALHOU 3: usuário sem workspace vê linhas %', v_none;
  end if;

  raise exception 'OK: B10f2: % tabelas e views do catálogo (% com linha de w1, % exceções internas sem privilégio%): membro de w2 lê 0 linhas de w1 (ou não tem leitura), INSERT com o workspace_id de w1 recusado, UPDATE e DELETE sem tocar em w1; usuário sem workspace não vê linha nenhuma passaram (rollback proposital)',
    cardinality(v_rels), cardinality(v_rels) - (select count(*) from jsonb_object_keys(v_internal)),
    (select count(*) from jsonb_object_keys(v_internal)),
    case when v_other is null then '; memberships sem linha de w1: só 1 usuário em auth.users' else '' end
      || case when cardinality(v_waiting) > 0 then '; à espera da migration: ' || array_to_string(v_waiting, ', ')
         else '' end;
end
$$;
