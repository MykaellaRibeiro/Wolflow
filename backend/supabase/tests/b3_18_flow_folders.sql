-- Pastas por fluxo = qualquer execução (B3.18): como membro (agent), a pasta de um fluxo e a lista filtrada por
-- p_flow_id têm as conversas abertas com pelo menos um run daquele fluxo na conta da conversa, fora skipped_paused.
-- Contato com runs de 2 fluxos nas 2 pastas e nas 2 listas; só skipped_paused fora; run de outra conta fora; fluxo
-- apagado fora das pastas e a lista dele pela regra nova; 41 conversas numa pasta com total e não lidas iguais à
-- lista página a página; origin do item igual à conversation_origin. Sem mudança: abas e post_folders iguais aos da
-- B3.15 e a lista sem p_flow_id igual à da B3.16 (as duas copiadas dos arquivos em pg_temp). Erros 42501, P0002 e
-- 22023, só authenticated executa e uma versão de cada.
-- O usuário é um que já existe em auth.users (agent em w1); w2 é de outro time.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_graph jsonb := '{"schema_version": 1, "nodes": [], "edges": []}'::jsonb;
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_acc1 uuid; v_acc2 uuid;
  v_fa uuid; v_fb uuid; v_fc uuid; v_fd uuid;
  v_va uuid; v_vb uuid; v_vc uuid; v_vd uuid;
  v_ta uuid; v_ta2 uuid; v_tb uuid; v_tc uuid; v_td uuid;
  v_k_two uuid; v_k_skip uuid; v_k_acc2 uuid; v_k_del uuid; v_k_closed uuid;
  v_c_two uuid; v_c_skip uuid; v_c_acc2 uuid; v_c_del uuid; v_c_closed uuid;
  v_now timestamptz := now();
  v_flow uuid;
  v_tab text;
  v_cursor text;
  v_j jsonb;
  v_old jsonb;
  v_pages int;
  v_ids uuid[];
  v_lists jsonb := '{}'::jsonb;
  v_counters jsonb;
  v_counters1 jsonb;
  v_old_counters jsonb;
  v_old_counters1 jsonb;
  v_expected uuid[];
  v_bad int := 0;
  v_diff int := 0;
  v_n int;
  v_code text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'agent');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig2') returning id into v_acc2;

  -- fluxos: FA comentário (gatilhos em acc1 e acc2), FB comentário em acc1, FC apagado, FD só com skipped_paused
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' FA', 'active') returning id into v_fa;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' FB', 'active') returning id into v_fb;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' FC', 'active') returning id into v_fc;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, v_tag || ' FD', 'active') returning id into v_fd;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_fa, 1, v_graph) returning id into v_va;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_fb, 1, v_graph) returning id into v_vb;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_fc, 1, v_graph) returning id into v_vc;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_fd, 1, v_graph) returning id into v_vd;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_fa, v_va, 'ig_comment', v_acc1) returning id into v_ta;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_fa, v_va, 'ig_comment', v_acc2) returning id into v_ta2;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_fb, v_vb, 'ig_comment', v_acc1) returning id into v_tb;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_fc, v_vc, 'ig_comment', v_acc1) returning id into v_tc;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_fd, v_vd, 'ig_comment', v_acc1) returning id into v_td;

  -- contatos e conversas em acc1: two (FA e depois FB, 1 não lida, comentário no post M1), skip (FD e FA só
  -- skipped_paused), acc2 (FA só pelo gatilho de acc2), del (FA e FC; FC apagado depois), closed (FA, resolvida)
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Dois', v_tag || '_two') returning id into v_k_two;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Pausa', v_tag || '_skip') returning id into v_k_skip;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Outra', v_tag || '_acc2') returning id into v_k_acc2;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Apagado', v_tag || '_del') returning id into v_k_del;
  insert into manywolf.contacts (workspace_id, name, username) values (v_w1, 'Fechada', v_tag || '_closed') returning id into v_k_closed;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  values (v_w1, v_k_two, 'instagram', v_acc1, v_now - interval '1 minute', v_now - interval '1 minute', 1, 'open')
  returning id into v_c_two;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  values (v_w1, v_k_skip, 'instagram', v_acc1, v_now - interval '2 minutes', v_now - interval '2 minutes', 1, 'open')
  returning id into v_c_skip;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  values (v_w1, v_k_acc2, 'instagram', v_acc1, v_now - interval '3 minutes', v_now - interval '3 minutes', 1, 'open')
  returning id into v_c_acc2;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  values (v_w1, v_k_del, 'instagram', v_acc1, v_now - interval '4 minutes', v_now - interval '5 minutes', 0, 'open')
  returning id into v_c_del;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  values (v_w1, v_k_closed, 'instagram', v_acc1, v_now - interval '6 minutes', v_now - interval '6 minutes', 1, 'closed')
  returning id into v_c_closed;
  insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, media_id, contact_id)
  values (v_w1, v_acc1, v_tag || '_ctwo', v_tag || '_M1', v_k_two);
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at) values
    (v_w1, v_va, v_ta, v_k_two, v_tag || '_two_a', 'completed', v_now - interval '20 minutes'),
    (v_w1, v_vb, v_tb, v_k_two, v_tag || '_ctwo', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_vd, v_td, v_k_skip, v_tag || '_skip_d', 'skipped_paused', v_now - interval '20 minutes'),
    (v_w1, v_va, v_ta, v_k_skip, v_tag || '_skip_a', 'skipped_paused', v_now - interval '10 minutes'),
    (v_w1, v_va, v_ta2, v_k_acc2, v_tag || '_acc2_a', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_vc, v_tc, v_k_del, v_tag || '_del_c', 'completed', v_now - interval '20 minutes'),
    (v_w1, v_va, v_ta, v_k_del, v_tag || '_del_a', 'completed', v_now - interval '10 minutes'),
    (v_w1, v_va, v_ta, v_k_closed, v_tag || '_closed_a', 'completed', v_now - interval '10 minutes');

  -- 40 conversas abertas com FB (g % 5 = 0 com 2 runs de FB); g % 3 = 0 também FA, mais novo (origem FA);
  -- não lidas em g ímpar. Pasta FB: 41 (40 + two), 21 não lidas; pasta FA: two, del e 13 de g % 3 = 0, 8 não lidas
  insert into manywolf.contacts (workspace_id, name, username)
  select v_w1, 'Lote ' || g, v_tag || '_l' || g from generate_series(1, 40) g;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at, last_inbound_at,
    unread_count, status)
  select v_w1, ct.id, 'instagram', v_acc1, v_now - make_interval(mins => 10 + g), v_now - make_interval(mins => 10 + g),
    g % 2, 'open'
  from generate_series(1, 40) g
  join manywolf.contacts ct on ct.workspace_id = v_w1 and ct.username = v_tag || '_l' || g;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  select v_w1, v_vb, v_tb, ct.id, v_tag || '_lb' || g || '_' || n, 'completed', v_now - make_interval(hours => 2, mins => n)
  from generate_series(1, 40) g
  cross join generate_series(1, 2) n
  join manywolf.contacts ct on ct.workspace_id = v_w1 and ct.username = v_tag || '_l' || g
  where n = 1 or g % 5 = 0;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, created_at)
  select v_w1, v_va, v_ta, ct.id, v_tag || '_la' || g, 'completed', v_now - interval '1 hour'
  from generate_series(1, 40) g
  join manywolf.contacts ct on ct.workspace_id = v_w1 and ct.username = v_tag || '_l' || g
  where g % 3 = 0;
  update manywolf.flows set status = 'archived', deleted_at = v_now where id = v_fc;

  -- contadores da B3.15 e lista da B3.16, dos arquivos, para comparar o que não muda
  create function pg_temp.mw_counters_b3_15(p_workspace_id uuid, p_account_id uuid default null)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $b315$
  declare
    v_result jsonb;
  begin
    if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if p_account_id is not null and not exists (
        select 1 from manywolf.ig_accounts a where a.id = p_account_id and a.workspace_id = p_workspace_id) then
      raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
    end if;

    with conv as (
      select c.unread_count,
        manywolf.conversation_tab(c.status, c.automation_paused, c.assigned_to, c.lead_engaged_at) as tab,
        case when c.status = 'open'
          then manywolf.conversation_origin(c.workspace_id, c.contact_id, c.ig_account_id) end as origin
      from manywolf.conversations c
      where c.workspace_id = p_workspace_id and c.channel = 'instagram' and c.last_message_at is not null
        and (p_account_id is null or c.ig_account_id = p_account_id)
    )
    select jsonb_build_object(
      'tabs', (select jsonb_object_agg(k.tab, jsonb_build_object(
          'total', (select count(*) from conv o where o.tab = k.tab),
          'unread', (select count(*) from conv o where o.tab = k.tab and o.unread_count > 0)))
        from unnest(array['awaiting_lead', 'lead_replied', 'in_service', 'resolved']) k(tab)),
      'folders', (select coalesce(jsonb_agg(jsonb_build_object('flow_id', g.flow_id, 'flow_name', g.flow_name,
          'total', g.total, 'unread', g.unread) order by g.flow_name, g.flow_id), '[]'::jsonb)
        from (select (o.origin->>'flow_id')::uuid as flow_id, o.origin->>'flow_name' as flow_name, count(*) as total,
                count(*) filter (where o.unread_count > 0) as unread
              from conv o
              join manywolf.flows f on f.id = (o.origin->>'flow_id')::uuid and f.workspace_id = p_workspace_id
              where o.origin is not null and f.deleted_at is null
              group by 1, 2) g),
      'post_folders', (select coalesce(jsonb_agg(jsonb_build_object('media_id', g.media_id, 'total', g.total,
          'unread', g.unread) order by g.total desc, g.media_id), '[]'::jsonb)
        from (select o.origin->>'media_id' as media_id, count(*) as total,
                count(*) filter (where o.unread_count > 0) as unread
              from conv o
              where o.origin->>'media_id' is not null
              group by 1) g))
      into v_result;
    return v_result;
  end
  $b315$;
  create function pg_temp.mw_list_b3_16(p_workspace_id uuid, p_account_id uuid default null,
    p_tab text default null, p_flow_id uuid default null, p_media_id text default null, p_tag_ids uuid[] default null,
    p_search text default null, p_cursor text default null)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $b316$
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
        c.last_inbound_at, c.unread_count, c.assigned_to, c.automation_paused, c.status, c.lead_engaged_at,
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
        'status', p.status,
        'lead_engaged_at', p.lead_engaged_at,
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
  $b316$;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1. como membro: pastas e, para cada fluxo, a lista sem aba página a página
  set local role authenticated;
  v_counters := manywolf.inbox_counters(v_w1, null);
  v_counters1 := manywolf.inbox_counters(v_w1, v_acc1);
  foreach v_flow in array array[v_fa, v_fb, v_fc, v_fd] loop
    v_cursor := null; v_pages := 0; v_ids := '{}';
    loop
      v_j := manywolf.conversations_list(v_w1, v_acc1, null, v_flow, null, null, null, v_cursor);
      v_ids := v_ids || array(select (x->>'id')::uuid from jsonb_array_elements(v_j->'items') x);
      v_bad := v_bad + (select count(*) from jsonb_array_elements(v_j->'items') x
                        where x->'origin' is distinct from manywolf.conversation_origin(v_w1, (x->>'contact_id')::uuid, v_acc1));
      v_cursor := v_j->>'next_cursor';
      v_pages := v_pages + 1;
      exit when v_cursor is null or v_pages > 20;
    end loop;
    v_lists := v_lists || jsonb_build_object(v_flow::text, jsonb_build_object('pages', v_pages,
      'ids', to_jsonb(v_ids), 'total', cardinality(v_ids),
      'unread', (select count(*) from manywolf.conversations c where c.id = any (v_ids) and c.unread_count > 0)));
  end loop;
  reset role;
  if v_bad <> 0 then raise exception 'FALHOU 1: % itens com origin diferente da conversation_origin', v_bad; end if;

  -- pastas: FA e FB, em ordem de nome; FC apagado e FD só com skipped_paused fora; a conta inteira = acc1
  if v_counters->'folders' is distinct from jsonb_build_array(
       jsonb_build_object('flow_id', v_fa, 'flow_name', v_tag || ' FA', 'total', 15, 'unread', 8),
       jsonb_build_object('flow_id', v_fb, 'flow_name', v_tag || ' FB', 'total', 41, 'unread', 21))
     or v_counters1->'folders' is distinct from v_counters->'folders' then
    raise exception 'FALHOU 1: pastas % e da conta %', v_counters->'folders', v_counters1->'folders';
  end if;
  -- cada pasta = a lista do fluxo página a página (FB em 2 páginas)
  foreach v_flow in array array[v_fa, v_fb] loop
    if (select jsonb_build_object('total', f->'total', 'unread', f->'unread')
        from jsonb_array_elements(v_counters->'folders') f where f->>'flow_id' = v_flow::text)
       is distinct from jsonb_build_object('total', v_lists->v_flow::text->'total', 'unread', v_lists->v_flow::text->'unread') then
      raise exception 'FALHOU 1: pasta % diferente da lista %', v_flow, v_lists->v_flow::text;
    end if;
  end loop;
  if (v_lists->v_fb::text->>'pages')::int <> 2 then
    raise exception 'FALHOU 1: lista de FB em % páginas', v_lists->v_fb::text->>'pages';
  end if;

  -- 2. quem entra: two nas 2 listas; skip, acc2 e closed fora de FA; del em FA e na lista do apagado FC; FD vazia
  v_expected := array(select c.id from manywolf.conversations c
                      join manywolf.contacts ct on ct.id = c.contact_id and ct.workspace_id = c.workspace_id
                      where c.workspace_id = v_w1
                        and ct.username = any (array(select v_tag || '_l' || g from generate_series(3, 39, 3) g)))
                || array[v_c_two, v_c_del];
  if not (v_lists->v_fa::text->'ids' @> to_jsonb(v_expected) and to_jsonb(v_expected) @> (v_lists->v_fa::text->'ids'))
     or (v_lists->v_fa::text->>'total')::int <> 15
     or not (v_lists->v_fb::text->'ids' ? v_c_two::text) or (v_lists->v_fb::text->>'total')::int <> 41
     or v_lists->v_fa::text->'ids' ?| array[v_c_skip::text, v_c_acc2::text, v_c_closed::text]
     or v_lists->v_fc::text->'ids' is distinct from jsonb_build_array(v_c_del)
     or (v_lists->v_fd::text->>'total')::int <> 0 then
    raise exception 'FALHOU 2: listas por fluxo %', v_lists;
  end if;
  -- origem sem mudança: two com origem FB (o mais novo) e post M1; skip com origem FA (conta skipped_paused) fora de FA
  if manywolf.conversation_origin(v_w1, v_k_two, v_acc1)->>'flow_id' <> v_fb::text
     or manywolf.conversation_origin(v_w1, v_k_two, v_acc1)->>'media_id' <> v_tag || '_M1'
     or manywolf.conversation_origin(v_w1, v_k_skip, v_acc1)->>'flow_id' <> v_fa::text then
    raise exception 'FALHOU 2: origem de two % e de skip %', manywolf.conversation_origin(v_w1, v_k_two, v_acc1),
      manywolf.conversation_origin(v_w1, v_k_skip, v_acc1);
  end if;
  -- a aba resolved com fluxo traz a fechada
  set local role authenticated;
  v_j := manywolf.conversations_list(v_w1, v_acc1, 'resolved', v_fa, null, null, null, null);
  reset role;
  if array(select (x->>'id')::uuid from jsonb_array_elements(v_j->'items') x) is distinct from array[v_c_closed] then
    raise exception 'FALHOU 2: aba resolved com FA %', v_j->'items';
  end if;

  -- 3. sem mudança: abas e pastas por post = B3.15, sem conta e com acc1
  v_old_counters := pg_temp.mw_counters_b3_15(v_w1, null);
  v_old_counters1 := pg_temp.mw_counters_b3_15(v_w1, v_acc1);
  if v_counters - 'folders' is distinct from v_old_counters - 'folders'
     or v_counters1 - 'folders' is distinct from v_old_counters1 - 'folders'
     or jsonb_array_length(v_counters->'post_folders') <> 1 then
    raise exception 'FALHOU 3: abas ou pastas por post % e da B3.15 %', v_counters - 'folders', v_old_counters - 'folders';
  end if;
  -- a lista sem p_flow_id = B3.16 página a página: sem aba, em cada aba, por post, por busca e por tag vazia
  foreach v_tab in array array[null::text, 'awaiting_lead', 'lead_replied', 'in_service', 'resolved', 'post', 'busca'] loop
    v_cursor := null; v_pages := 0;
    loop
      if v_tab = 'post' then
        set local role authenticated;
        v_j := manywolf.conversations_list(v_w1, v_acc1, null, null, v_tag || '_M1', null, null, v_cursor);
        reset role;
        v_old := pg_temp.mw_list_b3_16(v_w1, v_acc1, null, null, v_tag || '_M1', null, null, v_cursor);
      elsif v_tab = 'busca' then
        set local role authenticated;
        v_j := manywolf.conversations_list(v_w1, null, null, null, null, '{}', 'lote', v_cursor);
        reset role;
        v_old := pg_temp.mw_list_b3_16(v_w1, null, null, null, null, '{}', 'lote', v_cursor);
      else
        set local role authenticated;
        v_j := manywolf.conversations_list(v_w1, null, v_tab, null, null, null, null, v_cursor);
        reset role;
        v_old := pg_temp.mw_list_b3_16(v_w1, null, v_tab, null, null, null, null, v_cursor);
      end if;
      if v_j is distinct from v_old then v_diff := v_diff + 1; end if;
      v_cursor := v_j->>'next_cursor';
      v_pages := v_pages + 1;
      exit when v_cursor is null or v_pages > 20;
    end loop;
  end loop;
  if v_diff <> 0 then raise exception 'FALHOU 3: % páginas diferentes da B3.16', v_diff; end if;

  -- 4. erros na ordem: anon 42501; workspace de outro time P0002 antes da aba inválida; aba inválida 22023
  set local role anon;
  begin
    perform manywolf.conversations_list(v_w1, null, null, v_fa);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  reset role;
  if v_code <> '42501' then raise exception 'FALHOU 4: anon na lista deu %', v_code; end if;
  set local role anon;
  begin
    perform manywolf.inbox_counters(v_w1);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  reset role;
  if v_code <> '42501' then raise exception 'FALHOU 4: anon nos contadores deu %', v_code; end if;
  set local role authenticated;
  begin
    perform manywolf.conversations_list(v_w2, null, 'todas', v_fa);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> 'P0002' then
    reset role;
    raise exception 'FALHOU 4: outro workspace com aba inválida deu %', v_code;
  end if;
  begin
    perform manywolf.inbox_counters(v_w2);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  if v_code <> 'P0002' then
    reset role;
    raise exception 'FALHOU 4: contadores de outro workspace deram %', v_code;
  end if;
  begin
    perform manywolf.conversations_list(v_w1, null, 'todas', v_fa);
    v_code := 'nenhum';
  exception when others then v_code := sqlstate;
  end;
  reset role;
  if v_code <> '22023' then raise exception 'FALHOU 4: aba inválida com fluxo deu %', v_code; end if;

  -- 5. uma versão de cada, atributos e só authenticated executando (B3.7, 20261002120000:221-226)
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('conversations_list', 'inbox_counters')
    and p.provolatile = 's' and not p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 2 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname in ('conversations_list', 'inbox_counters')) <> 2 then
    raise exception 'FALHOU 5: versões ou atributos (%)', v_n;
  end if;
  select string_agg(r || '=' || has_function_privilege(r,
           'manywolf.conversations_list(uuid, uuid, text, uuid, text, uuid[], text, text)', 'execute')
           || '/' || has_function_privilege(r, 'manywolf.inbox_counters(uuid, uuid)', 'execute'), ', ' order by r)
    into v_code
  from unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'anon=false/false, authenticated=true/true, service_role=false/false' then
    raise exception 'FALHOU 5: grants esperados anon=false/false, authenticated=true/true, service_role=false/false; obtidos %', v_code;
  end if;

  raise exception 'OK: como membro, contato com runs de 2 fluxos nas 2 pastas e nas 2 listas, só skipped_paused fora, run de outra conta fora, fechada fora da pasta e na aba resolved com fluxo, fluxo apagado fora das pastas e a lista dele pela regra nova, pastas FA 15/8 e FB 41/21 iguais à lista página a página (FB em 2 páginas) e iguais com e sem conta, origin do item igual à conversation_origin (two com origem FB nas pastas FA e FB), abas e pastas por post iguais às da B3.15, lista sem p_flow_id igual à da B3.16 sem aba, nas 4 abas, por post e por busca, erros 42501, P0002 antes de 22023 e 22023, uma versão de cada e só authenticated executando passaram (rollback proposital)';
end
$$;
