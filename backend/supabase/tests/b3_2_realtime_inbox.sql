-- Caixa de entrada em tempo real (B3.2): publicação, replica identity, enum, media_type gerado, grant, RLS de A e B e
-- preview da mídia na lista. Dois usuários que já existem em auth.users viram membros, um de w1 e outro de w2. As
-- leituras como authenticated guardam o resultado; as conferências rodam depois do reset role.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_now timestamptz := date_trunc('second', now());
  v_u1 uuid;
  v_u2 uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc1 uuid;
  v_accb uuid;
  v_k1 uuid; v_k2 uuid; v_k3 uuid; v_k4 uuid; v_k5 uuid; v_k6 uuid; v_kb uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_c4 uuid; v_c5 uuid; v_c6 uuid; v_cb uuid;
  v_m2 uuid;
  v_m3 uuid;
  v_case record;
  -- resultados guardados
  v_list jsonb;
  v_a_msgs int; v_a_type text;
  v_b_msgs int; v_b_conv int; v_b_media int;
  v_n int;
  -- colunas de manywolf.messages que authenticated pode ler (20260924182200:251 e 20260929200000:63)
  v_cols_expected text[] := array['attachments', 'body', 'conversation_id', 'created_at', 'direction', 'error_message',
    'id', 'media_type', 'sent_at', 'sent_by', 'status', 'workspace_id'];
  v_cols text[];
  v_cols_extra text[];
  v_cols_missing text[];
begin
  create function pg_temp.item(j jsonb, p_id uuid) returns jsonb language sql as $f$
    select x from jsonb_array_elements(j->'items') x where (x->>'id')::uuid = p_id $f$;

  -- 1. publicação e replica identity
  select count(*) into v_n from pg_catalog.pg_publication_tables t
  where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf' and t.tablename in ('conversations', 'messages');
  if v_n <> 2 then raise exception 'FALHOU 1: % tabelas na publicação', v_n; end if;
  select count(*) into v_n from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'manywolf' and c.relname in ('conversations', 'messages') and c.relreplident = 'd';
  if v_n <> 2 then raise exception 'FALHOU 1: replica identity diferente de default'; end if;

  -- 2. enum com os 8 valores, nessa ordem
  if (select array_agg(e.enumlabel::text order by e.enumsortorder) from pg_catalog.pg_enum e
      where e.enumtypid = 'manywolf.media_type'::regtype)
     is distinct from array['image', 'audio', 'video', 'sticker', 'share', 'story_mention', 'template', 'unknown'] then
    raise exception 'FALHOU 2: valores do enum';
  end if;

  -- 3. mapeamento e formas quebradas sem erro
  for v_case in
    select * from (values
      ('[{"type": "image", "payload": {"url": "https://exemplo.com/a.jpg"}}]'::jsonb, 'image'),
      ('[{"type": "image", "payload": {"url": "https://exemplo.com/s.png", "sticker_id": 369239263222822}}]', 'sticker'),
      ('[{"type": "image", "payload": {"sticker_id": "123"}}]', 'sticker'),
      ('[{"type": "image", "payload": {"sticker_id": null}}]', 'image'),
      ('[{"type": "audio", "payload": {"url": "https://exemplo.com/a.mp4"}}]', 'audio'),
      ('[{"type": "video"}]', 'video'),
      ('[{"type": "ig_reel"}]', 'share'),
      ('[{"type": "reel"}]', 'share'),
      ('[{"type": "ig_post"}]', 'share'),
      ('[{"type": "share", "payload": {"url": "https://exemplo.com/p"}}]', 'share'),
      ('[{"type": "story_mention", "payload": {"url": "https://exemplo.com/st"}}]', 'story_mention'),
      ('[{"type": "template", "payload": {"template_type": "button"}}]', 'template'),
      ('[{"type": "file"}]', 'unknown'),
      ('[{"payload": {}}]', 'unknown'),
      ('["image"]', 'unknown'),
      ('[{"type": "audio"}, {"type": "image"}]', 'audio'),
      ('[]', null),
      ('{"type": "image"}', null),
      ('"image"', null),
      ('null', null),
      (null, null)
    ) v(att, expected)
  loop
    if manywolf.message_media_type(v_case.att)::text is distinct from v_case.expected then
      raise exception 'FALHOU 3: % deu %', v_case.att, manywolf.message_media_type(v_case.att);
    end if;
  end loop;

  -- dados: w1 com 6 conversas (foto, texto com foto, sem nada, figurinha, menção no story, template); w2 com 1
  select u.id into v_u1 from auth.users u order by u.created_at, u.id limit 1;
  select u.id into v_u2 from auth.users u order by u.created_at, u.id offset 1 limit 1;
  if v_u2 is null then raise exception 'FALHOU: o teste precisa de 2 usuários em auth.users'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u1, 'viewer'), (v_w2, v_u2, 'viewer');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_igb') returning id into v_accb;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_k1') returning id into v_k1;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_k2') returning id into v_k2;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_k3') returning id into v_k3;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_k4') returning id into v_k4;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_k5') returning id into v_k5;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_k6') returning id into v_k6;
  insert into manywolf.contacts (workspace_id, username) values (v_w2, v_tag || '_kb') returning id into v_kb;

  -- o preview da conversa é o que o ingest grava: left(body, 120), null sem texto
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview)
  values (v_w1, v_k1, 'instagram', v_acc1, v_now - interval '1 minute', v_now - interval '1 minute', null)
  returning id into v_c1;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview)
  values (v_w1, v_k2, 'instagram', v_acc1, v_now - interval '2 minutes', v_now - interval '2 minutes', 'oi com foto')
  returning id into v_c2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview)
  values (v_w1, v_k3, 'instagram', v_acc1, v_now - interval '3 minutes', v_now - interval '3 minutes', null)
  returning id into v_c3;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview)
  values (v_w1, v_k4, 'instagram', v_acc1, v_now - interval '4 minutes', v_now - interval '4 minutes', null)
  returning id into v_c4;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview)
  values (v_w1, v_k5, 'instagram', v_acc1, v_now - interval '5 minutes', v_now - interval '5 minutes', null)
  returning id into v_c5;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    last_message_preview)
  values (v_w1, v_k6, 'instagram', v_acc1, v_now - interval '6 minutes', v_now - interval '7 minutes', null)
  returning id into v_c6;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at)
  values (v_w2, v_kb, 'instagram', v_accb, v_now - interval '1 minute', v_now - interval '1 minute')
  returning id into v_cb;

  -- c1: texto antigo e a foto que é a última; c2: texto com foto; c3: sem texto e sem anexo; c4: figurinha;
  -- c5: menção no story recebida; c6: template enviado
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status, provider,
    provider_message_id, sent_at)
  values
    (v_w1, v_c1, 'inbound', 'antiga', '[]', 'received', 'instagram', v_tag || '_m1a', v_now - interval '10 minutes'),
    (v_w1, v_c1, 'inbound', null, '[{"type": "image", "payload": {"url": "https://exemplo.com/a.jpg"}}]', 'received',
     'instagram', v_tag || '_m1', v_now - interval '1 minute'),
    (v_w1, v_c4, 'inbound', null, '[{"type": "image", "payload": {"url": "https://exemplo.com/s.png", "sticker_id": 1}}]',
     'received', 'instagram', v_tag || '_m4', v_now - interval '4 minutes'),
    (v_w1, v_c5, 'inbound', null, '[{"type": "story_mention", "payload": {"url": "https://exemplo.com/st"}}]',
     'received', 'instagram', v_tag || '_m5', v_now - interval '5 minutes'),
    (v_w1, v_c6, 'outbound', null, '[{"type": "template", "payload": {"template_type": "button"}}]',
     'sent', 'instagram', v_tag || '_m6', v_now - interval '6 minutes'),
    (v_w2, v_cb, 'inbound', null, '[{"type": "image", "payload": {"url": "https://exemplo.com/b.jpg"}}]', 'received',
     'instagram', v_tag || '_mb', v_now - interval '1 minute');
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status, provider,
    provider_message_id, sent_at)
  values (v_w1, v_c2, 'inbound', 'oi com foto', '[{"type": "image", "payload": {"url": "https://exemplo.com/c.jpg"}}]',
    'received', 'instagram', v_tag || '_m2', v_now - interval '2 minutes')
  returning id into v_m2;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
    sent_at)
  values (v_w1, v_c3, 'inbound', null, 'received', 'instagram', v_tag || '_m3', v_now - interval '3 minutes')
  returning id into v_m3;

  -- leituras como membro de w1
  perform set_config('request.jwt.claims', json_build_object('sub', v_u1, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*), max(m.media_type::text) filter (where m.conversation_id = v_c1 and m.body is null)
    into v_a_msgs, v_a_type
  from manywolf.messages m
  where m.conversation_id in (v_c1, v_c2, v_c3, v_c4, v_cb);
  v_list := manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, null);
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, 'todos', null, null, null, null, null);
    raise exception 'FALHOU 8: aba inválida aceita';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, 'zz');
    raise exception 'FALHOU 8: cursor que não é hex';
  exception when sqlstate '22023' then null;
  end;
  reset role;

  -- a mesma leitura como membro de w2
  perform set_config('request.jwt.claims', json_build_object('sub', v_u2, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_b_msgs from manywolf.messages m where m.conversation_id in (v_c1, v_c2, v_c3, v_c4);
  select count(*) into v_b_conv from manywolf.conversations c where c.id in (v_c1, v_c2, v_c3, v_c4);
  -- projeta media_type: sem o grant da coluna, o erro de permissão derruba o teste
  select count(*) into v_b_media from (select m.media_type from manywolf.messages m where m.workspace_id = v_w1) x;
  reset role;

  -- 4. coluna gerada: texto com anexo mantém o texto e ganha o tipo; sem anexo, null; linhas antigas calculadas
  if (select a.attgenerated from pg_catalog.pg_attribute a
      where a.attrelid = 'manywolf.messages'::regclass and a.attname = 'media_type') is distinct from 's' then
    raise exception 'FALHOU 4: media_type não é coluna gerada stored';
  end if;
  if (select m.body from manywolf.messages m where m.id = v_m2) is distinct from 'oi com foto'
     or (select m.media_type::text from manywolf.messages m where m.id = v_m2) is distinct from 'image'
     or (select m.media_type from manywolf.messages m where m.id = v_m3) is not null then
    raise exception 'FALHOU 4: coluna gerada no insert';
  end if;
  select count(*) into v_n from manywolf.messages m
  where m.media_type is distinct from manywolf.message_media_type(m.attachments);
  if v_n <> 0 then raise exception 'FALHOU 4: % linhas com media_type diferente de attachments', v_n; end if;

  -- 5. função pura: immutable, search_path vazio, uma versão
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'message_media_type'
                   and p.provolatile = 'i' and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 5: message_media_type sem immutable ou search_path vazio';
  end if;

  -- 6. grant: authenticated lê media_type; raw_payload continua oculto; SELECT exatamente nas colunas da whitelist
  if not has_column_privilege('authenticated', 'manywolf.messages', 'media_type', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.messages', 'raw_payload', 'SELECT') then
    raise exception 'FALHOU 6: grant de coluna';
  end if;
  select coalesce(array_agg(distinct cp.column_name::text), '{}') into v_cols
  from information_schema.column_privileges cp
  where cp.table_schema = 'manywolf' and cp.table_name = 'messages' and cp.grantee = 'authenticated'
    and cp.privilege_type = 'SELECT'
    -- run_id: liberada pela B24a (20270146120000) e conferida no b24a_messages_run_id
    and cp.column_name <> 'run_id';
  v_cols_extra := array(select unnest(v_cols) except select unnest(v_cols_expected) order by 1);
  v_cols_missing := array(select unnest(v_cols_expected) except select unnest(v_cols) order by 1);
  if cardinality(v_cols_extra) > 0 or cardinality(v_cols_missing) > 0 then
    raise exception 'FALHOU 6: SELECT de authenticated em messages: a mais %, faltando %', v_cols_extra, v_cols_missing;
  end if;

  -- 7. RLS: membro de w1 vê as 5 mensagens de w1 e não a de w2; membro de w2 não vê nada de w1, nem com media_type
  if v_a_msgs <> 5 or v_a_type is distinct from 'image' then
    raise exception 'FALHOU 7: membro de w1 viu % mensagens, tipo %', v_a_msgs, v_a_type;
  end if;
  if v_b_msgs <> 0 or v_b_conv <> 0 or v_b_media <> 0 then
    raise exception 'FALHOU 7: membro de w2 viu % mensagens, % conversas e % media_type de w1', v_b_msgs, v_b_conv,
      v_b_media;
  end if;

  -- 8. preview na lista: foto sem texto, texto quando há texto, nada, figurinha, menção no story, template
  if pg_temp.item(v_list, v_c1)->>'last_message_preview' is distinct from 'Foto'
     or pg_temp.item(v_list, v_c2)->>'last_message_preview' is distinct from 'oi com foto'
     or pg_temp.item(v_list, v_c3)->>'last_message_preview' is distinct from 'Mensagem'
     or pg_temp.item(v_list, v_c4)->>'last_message_preview' is distinct from 'Figurinha'
     or pg_temp.item(v_list, v_c5)->>'last_message_preview' is distinct from 'Menção no story'
     or pg_temp.item(v_list, v_c6)->>'last_message_preview' is distinct from 'Mensagem com botão'
     or jsonb_array_length(v_list->'items') <> 6 then
    raise exception 'FALHOU 8: previews %', v_list->'items';
  end if;

  -- 9. permissões e versões: anon não executa a lista; uma versão de cada, security invoker
  set local role anon;
  begin
    perform manywolf.conversations_list(v_w1, v_acc1, null, null, null, null, null, null);
    raise exception 'FALHOU 9: anon executou conversations_list';
  exception when insufficient_privilege then null;
  end;
  reset role;
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('conversations_list', 'message_media_type');
  if v_n <> 2 then raise exception 'FALHOU 9: % versões', v_n; end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'conversations_list' and p.prosecdef) then
    raise exception 'FALHOU 9: conversations_list security definer';
  end if;

  raise exception 'OK: publicação com as duas tabelas, replica identity default, enum com 8 valores, mapeamento e formas quebradas, coluna gerada com texto e anexo, linhas antigas calculadas, função immutable, SELECT de authenticated só nas 12 colunas da whitelist, membro de w1 vê e de w2 não (nem com media_type), previews Foto, texto, Mensagem, Figurinha, Menção no story e Mensagem com botão, aba e cursor inválidos recusados, permissões e versões passaram (rollback proposital)';
end
$$;
