-- Exclusão de dados do Instagram em 30 dias (B27, 20270159120000). Antes dela: PENDENTE. Depois, com o workspace W1
-- (contas A e B) e o W2 (conta C):
-- a) disconnect_ig_account: não membro, editor e conta inexistente dão 42501 com o mesmo texto; o admin desconecta
--    (status, data, token de A fora do Vault; o de B fica); 2ª chamada devolve a mesma data;
-- b) ig_data_retention: com 29 dias nada sai; com 31 dias, rodando 2 vezes: o contato só de A sai (conversa,
--    mensagens, comentário, run com passo e resposta pública, eventos do webhook); o contato de A com WhatsApp fica sem
--    o vínculo com o Instagram (canal, username e foto), com o WhatsApp e o telefone; os contatos de A e B (um com run
--    em B, outro só com conversa) ficam com tudo de B (o run de B perde só o ponteiro de interrupção para o de A); comentário sem contato e eventos da conta A
--    saem; B e W2 ficam; a linha da conta A fica; conta reconectada antes da rotina não é apagada;
-- c) ig_contact_erase: @ com maiúscula e arroba acha o contato em W1 e W2; a prévia devolve o que sairia e não muda
--    nada; aplicar apaga nos dois; @ inválido e aplicar nulo dão 22023;
-- d) versões, atributos, privilégios e o cron diário.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_a uuid; v_b uuid; v_c uuid; v_f uuid; v_v uuid; v_ta uuid; v_tb uuid; v_tc uuid;
  v_only uuid; v_wa uuid; v_both uuid; v_both2 uuid; v_x1 uuid; v_x2 uuid;
  v_run_only uuid; v_run_both_a uuid; v_run_both_b uuid;
  v_sec_a uuid; v_sec_b uuid;
  v_res jsonb; v_res2 jsonb;
  v_state text; v_err text;
  v_n int;
  v_snap jsonb;
  v_graph constant jsonb := jsonb_build_object('schema_version', 1,
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'gatilho', 'type', 'trigger', 'data', jsonb_build_object('kind', 'ig_comment')),
      jsonb_build_object('id', 'm1', 'type', 'send_message', 'data', jsonb_build_object('text', 'oi'))),
    'edges', jsonb_build_array(jsonb_build_object('id', 'e1', 'source', 'gatilho', 'target', 'm1')));
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ig_data_retention') then
    raise exception 'PENDENTE: exclusão de dados do Instagram em 30 dias ainda não aplicada (antes da 20270159120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  select s.ig_account_id into v_a from manywolf.save_ig_connection(v_w1, v_tag || '_ga', 'conta_a', 'A', null, 'BUSINESS',
    'token-a', now() + interval '50 days') s;
  select s.ig_account_id into v_b from manywolf.save_ig_connection(v_w1, v_tag || '_gb', 'conta_b', 'B', null, 'BUSINESS',
    'token-b', now() + interval '50 days') s;
  select s.ig_account_id into v_c from manywolf.save_ig_connection(v_w2, v_tag || '_gc', 'conta_c', 'C', null, 'BUSINESS',
    'token-c', now() + interval '50 days') s;
  select a.vault_secret_id into v_sec_a from manywolf.ig_accounts a where a.id = v_a;
  select a.vault_secret_id into v_sec_b from manywolf.ig_accounts a where a.id = v_b;

  -- gatilhos de comentário das 3 contas (uma versão por workspace)
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'fluxo b27', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f, 1, v_graph)
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_a, true) returning id into v_ta;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w1, v_f, v_v, 'ig_comment', v_b, true) returning id into v_tb;

  -- contatos de W1: só de A; de A com WhatsApp; de A e de B
  v_only := manywolf.upsert_ig_contact(v_w1, v_tag || '_s1', v_tag || '_u1');
  v_wa := manywolf.upsert_ig_contact(v_w1, v_tag || '_s2', v_tag || '_u2');
  v_both := manywolf.upsert_ig_contact(v_w1, v_tag || '_s3', v_tag || '_u3');
  -- de A e B só por conversa (sem run em B)
  v_both2 := manywolf.upsert_ig_contact(v_w1, v_tag || '_s4', v_tag || '_u4');
  update manywolf.contacts set avatar_url = 'https://exemplo.com/f.jpg', phone = '+5581999990000' where id = v_wa;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w1, v_wa, 'whatsapp', v_tag || '_wa');

  -- conversa com 2 mensagens em A para os 3; em B para o de A e B (1 mensagem)
  create function pg_temp.mw_conv(p_w uuid, p_acc uuid, p_c uuid, p_n int) returns uuid language plpgsql as $f$
  declare v_cv uuid;
  begin
    v_cv := manywolf.upsert_ig_conversation(p_w, p_acc, p_c);
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
      sent_at)
    select p_w, v_cv, 'inbound', 'oi', 'received', 'instagram', 'mid_' || gen_random_uuid(), now()
    from generate_series(1, p_n);
    return v_cv;
  end $f$;
  perform pg_temp.mw_conv(v_w1, v_a, v_only, 2);
  perform pg_temp.mw_conv(v_w1, v_a, v_wa, 2);
  perform pg_temp.mw_conv(v_w1, v_a, v_both, 2);
  perform pg_temp.mw_conv(v_w1, v_b, v_both, 1);
  perform pg_temp.mw_conv(v_w1, v_a, v_both2, 1);
  perform pg_temp.mw_conv(v_w1, v_b, v_both2, 1);

  -- comentários em A: do contato só de A e um sem contato
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, contact_id, text, commented_at)
  values (v_w1, v_a, v_tag || '_cm1', v_only, 'quero', now()), (v_w1, v_a, v_tag || '_cm0', null, 'x', now());

  -- runs: o do contato só de A (com passo e resposta pública); os do contato de A e B, o de B interrompendo o de A
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status)
  values (v_w1, v_v, v_ta, v_only, v_tag || '_cm1', 'completed') returning id into v_run_only;
  insert into manywolf.flow_run_steps (workspace_id, run_id, node_id, status) values (v_w1, v_run_only, 'm1', 'completed');
  insert into manywolf.public_replies (workspace_id, run_id, node_id, comment_id, body, status)
  values (v_w1, v_run_only, 'p1', v_tag || '_cm1', 'oi', 'pending');
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status)
  values (v_w1, v_v, v_tb, v_both, v_tag || '_rb', 'completed') returning id into v_run_both_b;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status)
  values (v_w1, v_v, v_ta, v_both, v_tag || '_ra', 'completed') returning id into v_run_both_a;
  update manywolf.flow_runs set status = 'interrupted', interrupted_by_run_id = v_run_both_a where id = v_run_both_b;

  -- eventos do webhook: mensagem e comentário do contato só de A, leitura sem contato em A, mensagem do de A e B em B
  insert into manywolf.webhook_events (provider, event_id, payload, status)
  values
    ('instagram', v_tag || ':e1', jsonb_build_object('entry_id', v_tag || '_ga', 'event',
       jsonb_build_object('sender', jsonb_build_object('id', v_tag || '_s1'))), 'processed'),
    ('instagram', v_tag || ':e2', jsonb_build_object('entry_id', v_tag || '_ga', 'event',
       jsonb_build_object('value', jsonb_build_object('from', jsonb_build_object('id', v_tag || '_s1')))), 'processed'),
    ('instagram', v_tag || ':e3', jsonb_build_object('entry_id', v_tag || '_ga', 'event', '{}'::jsonb), 'processed'),
    ('instagram', v_tag || ':e4', jsonb_build_object('entry_id', v_tag || '_gb', 'event',
       jsonb_build_object('sender', jsonb_build_object('id', v_tag || '_s3'))), 'processed');

  -- W2: o mesmo @ do x1 de W1 (para o pedido por e-mail), na conta C
  v_x1 := manywolf.upsert_ig_contact(v_w1, v_tag || '_x1', v_tag || '_pedido');
  v_x2 := manywolf.upsert_ig_contact(v_w2, v_tag || '_x2', v_tag || '_PEDIDO');
  perform pg_temp.mw_conv(v_w1, v_b, v_x1, 1);
  perform pg_temp.mw_conv(v_w2, v_c, v_x2, 3);

  -- a) desconectar: não membro, editor e inexistente recusam com o mesmo texto; o admin desconecta
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  for v_n in 1 .. 3 loop
    if v_n = 2 then
      insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
    end if;
    v_state := null;
    set local role authenticated;
    begin
      perform manywolf.disconnect_ig_account(case when v_n = 3 then gen_random_uuid() else v_a end);
    exception when others then
      v_state := sqlstate;
      v_err := sqlerrm;
    end;
    reset role;
    if v_state is distinct from '42501' or v_err is distinct from 'Sem permissão para desconectar esta conta.' then
      raise exception 'FALHOU a: caso % deu %', v_n, coalesce(v_state, 'sucesso');
    end if;
  end loop;
  if (select a.status from manywolf.ig_accounts a where a.id = v_a) <> 'connected'
     or not exists (select 1 from vault.secrets s where s.id = v_sec_a) then
    raise exception 'FALHOU a: a recusa mexeu na conta';
  end if;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;
  set local role authenticated;
  v_res := manywolf.disconnect_ig_account(v_a);
  v_res2 := manywolf.disconnect_ig_account(v_a);
  reset role;
  -- B42c (20270181120000): o token de A fica no Vault só até o job ig_unsubscribe (que entra na fila) e a get_ig_token
  -- já não o devolve; antes dela, o token sai na hora
  if v_res is distinct from v_res2 or (v_res ->> 'disconnected')::boolean is not true
     or (v_res ->> 'purge_after')::timestamptz <> now() + interval '30 days'
     or (select jsonb_build_array(a.status, a.disconnected_at = now(), a.vault_secret_id, a.token_expires_at)
         from manywolf.ig_accounts a where a.id = v_a) is distinct from jsonb_build_array('disconnected', true,
           case when to_regprocedure('manywolf.ig_unsubscribe_target(uuid, uuid)') is null then null else v_sec_a end, null)
     or (to_regprocedure('manywolf.ig_unsubscribe_target(uuid, uuid)') is null
         and exists (select 1 from vault.secrets s where s.id = v_sec_a))
     or (to_regprocedure('manywolf.ig_unsubscribe_target(uuid, uuid)') is not null
         and (manywolf.get_ig_token(v_a) is not null
              or (select count(*) from manywolf.jobs j where j.kind = 'ig_unsubscribe' and j.workspace_id = v_w1
                  and j.payload ->> 'ig_account_id' = v_a::text and j.status = 'pending') <> 1))
     or not exists (select 1 from vault.secrets s where s.id = v_sec_b)
     or (select a.status from manywolf.ig_accounts a where a.id = v_b) <> 'connected' then
    raise exception 'FALHOU a: desconexão deu % e %', v_res, v_res2;
  end if;

  -- b) 29 dias: nada sai
  create function pg_temp.mw_snap(p_w1 uuid, p_w2 uuid, p_a uuid, p_b uuid, p_tag text) returns jsonb language sql as $f$
    select jsonb_build_object(
      'contatos', (select count(*) from manywolf.contacts c where c.workspace_id = p_w1),
      'conv_a', (select count(*) from manywolf.conversations c where c.ig_account_id = p_a),
      'msg_a', (select count(*) from manywolf.messages m join manywolf.conversations c on c.id = m.conversation_id
                where c.ig_account_id = p_a),
      'conv_b', (select count(*) from manywolf.conversations c where c.ig_account_id = p_b),
      'msg_b', (select count(*) from manywolf.messages m join manywolf.conversations c on c.id = m.conversation_id
                where c.ig_account_id = p_b),
      'coment_a', (select count(*) from manywolf.ig_comments ic where ic.ig_account_id = p_a),
      'runs', (select count(*) from manywolf.flow_runs r where r.workspace_id = p_w1),
      'passos', (select count(*) from manywolf.flow_run_steps s where s.workspace_id = p_w1),
      'respostas', (select count(*) from manywolf.public_replies pr where pr.workspace_id = p_w1),
      'eventos_a', (select count(*) from manywolf.webhook_events e where e.payload ->> 'entry_id' = p_tag || '_ga'),
      'eventos_b', (select count(*) from manywolf.webhook_events e where e.payload ->> 'entry_id' = p_tag || '_gb'),
      'w2', (select count(*) from manywolf.messages m where m.workspace_id = p_w2));
  $f$;
  v_snap := pg_temp.mw_snap(v_w1, v_w2, v_a, v_b, v_tag);
  update manywolf.ig_accounts set disconnected_at = now() - interval '29 days' where id = v_a;
  perform manywolf.ig_data_retention();
  if pg_temp.mw_snap(v_w1, v_w2, v_a, v_b, v_tag) is distinct from v_snap
     or v_snap is distinct from jsonb_build_object('contatos', 5, 'conv_a', 4, 'msg_a', 7, 'conv_b', 3, 'msg_b', 3,
       'coment_a', 2, 'runs', 3, 'passos', 1, 'respostas', 1, 'eventos_a', 3, 'eventos_b', 1, 'w2', 3) then
    raise exception 'FALHOU b: com 29 dias % virou %', v_snap, pg_temp.mw_snap(v_w1, v_w2, v_a, v_b, v_tag);
  end if;

  -- b) 31 dias, 2 vezes
  update manywolf.ig_accounts set disconnected_at = now() - interval '31 days' where id = v_a;
  v_n := manywolf.ig_data_retention();
  perform manywolf.ig_data_retention();
  v_snap := pg_temp.mw_snap(v_w1, v_w2, v_a, v_b, v_tag);
  if v_n < 1 or v_snap is distinct from jsonb_build_object('contatos', 4, 'conv_a', 0, 'msg_a', 0, 'conv_b', 3,
       'msg_b', 3, 'coment_a', 0, 'runs', 1, 'passos', 0, 'respostas', 0, 'eventos_a', 0, 'eventos_b', 1, 'w2', 3) then
    raise exception 'FALHOU b: com 31 dias (% contas) deu %', v_n, v_snap;
  end if;
  if exists (select 1 from manywolf.contacts c where c.id = v_only)
     or (select jsonb_build_array(c.username, c.avatar_url, c.phone) from manywolf.contacts c where c.id = v_wa)
        is distinct from jsonb_build_array(null, null, '+5581999990000')
     or (select jsonb_agg(cc.channel order by cc.channel) from manywolf.contact_channels cc where cc.contact_id = v_wa)
        is distinct from '["whatsapp"]'::jsonb
     or (select jsonb_build_array(c.username, (select count(*) from manywolf.contact_channels cc
                                               where cc.contact_id = c.id and cc.channel = 'instagram'))
         from manywolf.contacts c where c.id = v_both) is distinct from jsonb_build_array(v_tag || '_u3', 1)
     or (select jsonb_build_array(c.username, (select count(*) from manywolf.contact_channels cc
                                               where cc.contact_id = c.id and cc.channel = 'instagram'))
         from manywolf.contacts c where c.id = v_both2) is distinct from jsonb_build_array(v_tag || '_u4', 1)
     or (select jsonb_build_array(r.contact_id, r.interrupted_by_run_id) from manywolf.flow_runs r where r.id = v_run_both_b)
        is distinct from jsonb_build_array(v_both, null)
     or (select a.status from manywolf.ig_accounts a where a.id = v_a) is distinct from 'disconnected' then
    raise exception 'FALHOU b: contatos depois da rotina';
  end if;

  -- b) reconectada antes da rotina: a conta B, desconectada há 31 dias e reconectada, volta para connected com outro
  -- token e a rotina não pega a conta
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '31 days' where id = v_b;
  perform manywolf.save_ig_connection(v_w1, v_tag || '_gb', 'conta_b', 'B', null, 'BUSINESS', 'token-b2',
    now() + interval '50 days');
  perform manywolf.ig_data_retention();
  if (select a.status from manywolf.ig_accounts a where a.id = v_b) <> 'connected'
     or (select a.vault_secret_id from manywolf.ig_accounts a where a.id = v_b) is null
     or (select count(*) from manywolf.conversations c where c.ig_account_id = v_b) <> 3 then
    raise exception 'FALHOU b: a conta reconectada foi apagada';
  end if;

  -- c) pedido por e-mail: prévia sem mudança e depois aplicar, nos 2 workspaces
  v_snap := jsonb_build_object('x1', (select count(*) from manywolf.contacts c where c.id in (v_x1, v_x2)),
    'msgs', (select count(*) from manywolf.messages m join manywolf.conversations c on c.id = m.conversation_id
             where c.contact_id in (v_x1, v_x2)));
  v_res := manywolf.ig_contact_erase('  @' || upper(v_tag) || '_Pedido ', false);
  if v_res is distinct from jsonb_build_object('username', v_tag || '_pedido', 'applied', false, 'contacts',
       jsonb_build_array(
         jsonb_build_object('workspace', v_tag || '_w1', 'contact_id', left(v_x1::text, 8), 'contact', 'deleted',
           'webhook_events', 0, 'runs', 0, 'conversations', 1, 'messages', 1, 'comments', 0),
         jsonb_build_object('workspace', v_tag || '_w2', 'contact_id', left(v_x2::text, 8), 'contact', 'deleted',
           'webhook_events', 0, 'runs', 0, 'conversations', 1, 'messages', 3, 'comments', 0)))
     or v_snap is distinct from jsonb_build_object('x1', 2, 'msgs', 4)
     or (select count(*) from manywolf.contacts c where c.id in (v_x1, v_x2)) <> 2
     or (select count(*) from manywolf.messages m join manywolf.conversations c on c.id = m.conversation_id
         where c.contact_id in (v_x1, v_x2)) <> 4 then
    raise exception 'FALHOU c: prévia deu %', v_res;
  end if;
  v_res2 := manywolf.ig_contact_erase(v_tag || '_pedido', true);
  if v_res2 is distinct from jsonb_set(v_res, '{applied}', 'true')
     or exists (select 1 from manywolf.contacts c where c.id in (v_x1, v_x2))
     or not exists (select 1 from manywolf.contacts c where c.id = v_both) then
    raise exception 'FALHOU c: aplicar deu %', v_res2;
  end if;
  foreach v_err in array array['a b', '', 'x' || repeat('y', 30), 'nome;drop'] loop
    v_state := null;
    begin
      perform manywolf.ig_contact_erase(v_err, true);
    exception when others then
      v_state := sqlstate;
    end;
    if v_state is distinct from '22023' then raise exception 'FALHOU c: @ "%" deu %', v_err, coalesce(v_state, 'sucesso'); end if;
  end loop;
  v_state := null;
  begin
    perform manywolf.ig_contact_erase(v_tag, null);
  exception when others then
    v_state := sqlstate;
  end;
  if v_state is distinct from '22023' then raise exception 'FALHOU c: aplicar nulo deu %', coalesce(v_state, 'sucesso'); end if;

  -- d) versões, atributos, privilégios e o cron
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('disconnect_ig_account', 'ig_erase_contact_data', 'ig_account_purge',
        'ig_data_retention', 'ig_contact_erase') and p.prosecdef and p.proconfig = array['search_path=""']) <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('disconnect_ig_account', 'ig_erase_contact_data',
           'ig_account_purge', 'ig_data_retention', 'ig_contact_erase')) <> 5
     or not has_function_privilege('authenticated', 'manywolf.disconnect_ig_account(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.disconnect_ig_account(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.ig_erase_contact_data(uuid, uuid, uuid[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ig_erase_contact_data(uuid, uuid, uuid[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ig_account_purge(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ig_data_retention()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ig_contact_erase(text, boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.ig_contact_erase(text, boolean)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ig_account_purge(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ig_data_retention()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ig_contact_erase(text, boolean)', 'execute')
     or has_column_privilege('authenticated', 'manywolf.ig_accounts', 'disconnected_at', 'select') then
    raise exception 'FALHOU d: versões, atributos ou privilégios';
  end if;
  if (select count(*) from cron.job c where c.jobname = 'mw-ig-data-retention' and c.schedule = '29 5 * * *'
        and c.command = 'select manywolf.ig_data_retention()') <> 1 then
    raise exception 'FALHOU d: cron mw-ig-data-retention';
  end if;

  raise exception 'OK: B27: desconectar (não membro, editor e inexistente 42501; admin com data e token fora, 2ª igual); rotina com 29 dias sem efeito e com 31 dias 2 vezes (contato só de A sai, com WhatsApp perde o Instagram, de A e B fica com B, comentário sem contato e eventos de A saem, B e W2 ficam, reconectada fica); pedido pelo @ com prévia sem mudança e aplicado em 2 workspaces, @ inválido 22023; versões, privilégios e cron passaram (rollback proposital)';
end
$$;
