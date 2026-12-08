-- Campos da coluna no item da lista (B3.16): em cada uma das 4 abas, lida como membro (agent) página a página, todo
-- item traz status, automation_paused, assigned_to e lead_engaged_at iguais aos da linha de conversations, e tab igual
-- à aba pedida e à conversation_tab desses 4 campos; totais e não lidas = inbox_counters. Campos antigos: a B3.15 copiada
-- em pg_temp (corpo do arquivo 20261006200000:142-255) devolve, página a página, sem aba e em cada aba, os mesmos itens
-- menos status e lead_engaged_at e o mesmo cursor. Erros, execute só de authenticated (B3.7) e uma versão só.
-- O usuário é um que já existe em auth.users (agent em w1); w2 é de outro time.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_tab text;
  v_tabs text[] := array['awaiting_lead', 'lead_replied', 'in_service', 'resolved'];
  v_cursor text;
  v_j jsonb;
  v_old jsonb;
  v_pages int;
  v_total int;
  v_unread int;
  v_bad int := 0;
  v_diff int := 0;
  v_list_tabs jsonb := '{}'::jsonb;
  v_counters jsonb;
  v_seen jsonb := '{}'::jsonb;
  v_n int;
  v_code text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc;

  -- 45 conversas (2 páginas sem aba): g % 9 = 0 closed (com marca e atribuída: resolved vence); g % 9 = 1 pausada;
  -- g % 9 = 2 atribuída; g % 9 in (3, 4) engajada; o resto aguardando. Não lidas em g ímpar
  insert into manywolf.contacts (workspace_id, name, username)
  select v_w1, 'Lista ' || g, v_tag || '_l' || g from generate_series(1, 45) g;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status, automation_paused, assigned_to, lead_engaged_at)
  select v_w1, ct.id, 'instagram', v_acc, now() - make_interval(mins => g), now() - make_interval(mins => g + (g % 2)),
    g % 2, case when g % 9 = 0 then 'closed' else 'open' end, g % 9 = 1,
    case when g % 9 in (0, 2) then v_user end,
    case when g % 9 in (0, 3, 4) then now() - make_interval(mins => g + 1) end
  from generate_series(1, 45) g
  join manywolf.contacts ct on ct.workspace_id = v_w1 and ct.username = v_tag || '_l' || g;

  -- a lista da B3.15, do arquivo, para comparar os campos antigos
  create function pg_temp.mw_list_b3_15(p_workspace_id uuid, p_account_id uuid default null,
    p_tab text default null, p_flow_id uuid default null, p_media_id text default null, p_tag_ids uuid[] default null,
    p_search text default null, p_cursor text default null)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $b315$
  declare
    v_search text := nullif(btrim(p_search), '');
    v_like text;
    v_at timestamptz;
    v_id uuid;
    v_items jsonb;
    v_n int;
    v_next text;
  begin
    -- workspace nulo, inexistente ou de quem não é membro: a mesma resposta; a conta, quando vem, é do workspace
    if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if p_account_id is not null and not exists (
        select 1 from manywolf.ig_accounts a where a.id = p_account_id and a.workspace_id = p_workspace_id) then
      raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
    end if;
    if p_tab is not null and p_tab not in ('awaiting_lead', 'lead_replied', 'in_service', 'resolved') then
      raise exception 'Aba inválida.' using errcode = '22023';
    end if;
    if length(v_search) > 100 then
      raise exception 'A busca pode ter até 100 caracteres.' using errcode = '22023';
    end if;
    if v_search is not null then
      v_like := '%' || replace(replace(replace(manywolf.search_fold(v_search), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    end if;
    if p_cursor is not null then
      begin
        v_at := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
        v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
      exception when others then
        raise exception 'Cursor inválido.' using errcode = '22023';
      end;
    end if;

    -- 31 linhas: a 31ª só diz se há próxima página; tags e origem só das linhas da página
    with page as materialized (
      select c.id, c.workspace_id, c.contact_id, c.channel, c.ig_account_id, c.last_message_preview, c.last_message_at,
        c.last_inbound_at, c.unread_count, c.assigned_to, c.automation_paused,
        manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at) as tab
      from manywolf.conversations c
      where c.workspace_id = p_workspace_id
        and c.channel = 'instagram'
        and c.last_message_at is not null
        and (p_account_id is null or c.ig_account_id = p_account_id)
        and (p_tab is null
          or manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at) = p_tab)
        and (p_tab is not null or (p_flow_id is null and p_media_id is null) or c.status = 'open')
        and (v_at is null or (c.last_message_at, c.id) < (v_at, v_id))
        and (p_tag_ids is null or cardinality(p_tag_ids) = 0 or exists (
          select 1 from manywolf.contact_tags x
          where x.contact_id = c.contact_id and x.workspace_id = c.workspace_id and x.tag_id = any (p_tag_ids)))
        and (v_like is null or exists (
          select 1 from manywolf.contacts ct
          where ct.id = c.contact_id and ct.workspace_id = c.workspace_id
            and (manywolf.search_fold(ct.name) like v_like or manywolf.search_fold(ct.username) like v_like)))
        and (p_flow_id is null
          or (manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id)->>'flow_id')::uuid = p_flow_id)
        and (p_media_id is null
          or manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id)->>'media_id' = p_media_id)
      order by c.last_message_at desc, c.id desc
      limit 31
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id,
        'contact_id', p.contact_id,
        'contact_name', ct.name,
        'username', ct.username,
        'avatar_url', ct.avatar_url,
        'channel', p.channel,
        'ig_account_id', p.ig_account_id,
        'last_message_preview', coalesce(nullif(p.last_message_preview, ''),
          (select case m.media_type when 'image' then 'Foto' when 'audio' then 'Áudio' when 'video' then 'Vídeo'
                    when 'sticker' then 'Figurinha' when 'share' then 'Compartilhamento'
                    when 'story_mention' then 'Menção no story' when 'template' then 'Mensagem com botão'
                    when 'unknown' then 'Mensagem' end
           from manywolf.messages m
           where m.conversation_id = p.id and m.workspace_id = p.workspace_id and m.sent_at = p.last_message_at
           order by m.created_at desc, m.id desc
           limit 1),
          'Mensagem'),
        'last_message_at', p.last_message_at,
        'last_direction', case when p.last_inbound_at >= p.last_message_at then 'inbound' else 'outbound' end,
        'unread_count', p.unread_count,
        'assigned_to', p.assigned_to,
        'automation_paused', p.automation_paused,
        'window_open', coalesce(p.last_inbound_at > now() - interval '24 hours', false),
        'tab', p.tab,
        'tags', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name, t.id), '[]'::jsonb)
                 from manywolf.contact_tags x
                 join manywolf.tags t on t.id = x.tag_id and t.workspace_id = x.workspace_id
                 where x.contact_id = p.contact_id and x.workspace_id = p.workspace_id),
        'origin', manywolf.conversation_origin(p.workspace_id, p.contact_id, p.ig_account_id))
      order by p.last_message_at desc, p.id desc), '[]'::jsonb), count(*)
      into v_items, v_n
    from page p
    left join manywolf.contacts ct on ct.id = p.contact_id and ct.workspace_id = p.workspace_id;

    if v_n > 30 then
      v_items := v_items - 30;
      v_next := encode(convert_to((v_items->29->>'last_message_at') || '|' || (v_items->29->>'id'), 'UTF8'), 'hex');
    end if;
    return jsonb_build_object('items', v_items, 'next_cursor', v_next);
  end
  $b315$;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1. como membro: cada aba página a página, os 5 campos do item conferidos com a linha
  set local role authenticated;
  foreach v_tab in array v_tabs loop
    v_cursor := null; v_total := 0; v_unread := 0; v_pages := 0;
    loop
      v_j := manywolf.conversations_list(v_w1, null, v_tab, null, null, null, null, v_cursor);
      v_total := v_total + jsonb_array_length(v_j->'items');
      v_unread := v_unread + (select count(*) from jsonb_array_elements(v_j->'items') x where (x->>'unread_count')::int > 0);
      v_bad := v_bad + (
        select count(*)
        from jsonb_array_elements(v_j->'items') x
        left join manywolf.conversations c on c.id = (x->>'id')::uuid and c.workspace_id = v_w1
        where c.id is null
          or not (x ?& array['status', 'automation_paused', 'assigned_to', 'lead_engaged_at', 'tab'])
          or x->>'status' is distinct from c.status
          or x->'automation_paused' is distinct from to_jsonb(c.automation_paused)
          or (x->>'assigned_to')::uuid is distinct from c.assigned_to
          or (x->>'lead_engaged_at')::timestamptz is distinct from c.lead_engaged_at
          or x->>'tab' is distinct from v_tab
          or manywolf.conversation_tab(x->>'status', (x->>'automation_paused')::boolean, (x->>'assigned_to')::uuid,
               (x->>'lead_engaged_at')::timestamptz) is distinct from v_tab);
      v_cursor := v_j->>'next_cursor';
      v_pages := v_pages + 1;
      exit when v_cursor is null or v_pages > 20;
    end loop;
    v_list_tabs := v_list_tabs || jsonb_build_object(v_tab, jsonb_build_object('total', v_total, 'unread', v_unread));
  end loop;
  v_counters := manywolf.inbox_counters(v_w1, null);
  reset role;
  if v_bad <> 0 then raise exception 'FALHOU 1: % itens com campo da coluna errado', v_bad; end if;
  -- de 9 em 9: 0 resolvida, 1 pausada e 2 atribuída, 3 e 4 engajadas, 5 a 8 aguardando
  if (v_list_tabs->'resolved'->>'total')::int <> 5 or (v_list_tabs->'in_service'->>'total')::int <> 10
     or (v_list_tabs->'lead_replied'->>'total')::int <> 10 or (v_list_tabs->'awaiting_lead'->>'total')::int <> 20 then
    raise exception 'FALHOU 1: totais por aba %', v_list_tabs;
  end if;
  if v_counters->'tabs' is distinct from v_list_tabs then
    raise exception 'FALHOU 1: contadores % e lista %', v_counters->'tabs', v_list_tabs;
  end if;

  -- 2. campos antigos: sem aba e em cada aba, a página nova sem status e lead_engaged_at = a página da B3.15, com as
  -- chaves da B3.15 mais as 2 novas e o mesmo cursor
  foreach v_tab in array array[null::text] || v_tabs loop
    v_cursor := null; v_pages := 0;
    loop
      v_j := manywolf.conversations_list(v_w1, null, v_tab, null, null, null, null, v_cursor);
      v_old := pg_temp.mw_list_b3_15(v_w1, null, v_tab, null, null, null, null, v_cursor);
      if (select coalesce(jsonb_agg(x.v - 'status' - 'lead_engaged_at' order by x.i), '[]'::jsonb)
          from jsonb_array_elements(v_j->'items') with ordinality x(v, i)) is distinct from v_old->'items'
         or v_j->'next_cursor' is distinct from v_old->'next_cursor'
         or jsonb_array_length(v_j->'items') = 0 then
        v_diff := v_diff + 1;
      end if;
      if exists (select 1 from jsonb_array_elements(v_j->'items') with ordinality x(v, i)
                 where (select array_agg(k order by k) from jsonb_object_keys(x.v) k)
                   is distinct from (select array_agg(s.k order by s.k) from (
                     select jsonb_object_keys(v_old->'items'->(x.i::int - 1)) as k
                     union all select 'status' union all select 'lead_engaged_at') s)) then
        v_diff := v_diff + 1;
      end if;
      v_cursor := v_j->>'next_cursor';
      v_pages := v_pages + 1;
      exit when v_cursor is null or v_pages > 20;
    end loop;
    v_seen := v_seen || jsonb_build_object(coalesce(v_tab, 'sem_aba'), v_pages);
  end loop;
  if v_diff <> 0 or (v_seen->>'sem_aba')::int <> 2 then
    raise exception 'FALHOU 2: % páginas diferentes da B3.15; páginas por aba %', v_diff, v_seen;
  end if;

  -- 3. erros na mesma ordem: workspace de outro time P0002, aba inválida 22023
  set local role authenticated;
  begin
    perform manywolf.conversations_list(v_w2);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> 'P0002' then
    reset role;
    raise exception 'FALHOU 3: outro workspace deu %', v_code;
  end if;
  begin
    perform manywolf.conversations_list(v_w1, null, 'todas');
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  reset role;
  if v_code <> '22023' then raise exception 'FALHOU 3: aba inválida deu %', v_code; end if;

  -- 4. uma versão, atributos e grants mantidos
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'conversations_list';
  if v_n <> 1 or not exists (
      select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'conversations_list'
        and p.provolatile = 's' and not p.prosecdef and p.proconfig = array['search_path=""']
        and position('''lead_engaged_at'', p.lead_engaged_at' in p.prosrc) > 0) then
    raise exception 'FALHOU 4: versões ou atributos da conversations_list (%)', v_n;
  end if;
  -- só authenticated executa, desde a B3.7 (20261002120000:221-225), como no b3_1_inbox_list.sql
  select string_agg(r || '=' || has_function_privilege(r,
           'manywolf.conversations_list(uuid, uuid, text, uuid, text, uuid[], text, text)', 'execute'), ', ' order by r)
    into v_code
  from unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'anon=false, authenticated=true, service_role=false' then
    raise exception 'FALHOU 4: grants esperados anon=false, authenticated=true, service_role=false; obtidos %', v_code;
  end if;

  raise exception 'OK: nas 4 abas, como membro e página a página, status, automation_paused, assigned_to e lead_engaged_at iguais aos da linha e tab igual à aba e à conversation_tab dos 4 campos (resolved vencendo marca e atribuição), totais 5/10/10/20 iguais ao inbox_counters, itens sem aba e por aba iguais aos da B3.15 sem os 2 campos novos, com as mesmas chaves e o mesmo cursor, erros P0002 e 22023, uma versão, atributos e só authenticated executando passaram (rollback proposital)';
end
$$;
