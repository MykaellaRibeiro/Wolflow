-- Lista dos disparos com a pergunta da enquete (B9b2, 20270106120000). Sem a migration: FALHOU. Depois: cada item da
-- list_wa_group_broadcasts traz poll_question (a do próprio disparo; null no disparo de texto e de mídia) e só as
-- chaves de antes mais essa (nenhum voto, votante, voter_hash nem opção); paginação, filtro de status e erros como
-- hoje; viewer lê; outro workspace e nulo P0002; uma versão, security definer, search_path vazio, authenticated sim e
-- anon não. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_keys text[] := array['canceled_at', 'created_at', 'created_by', 'failed_reason', 'finished_at', 'group_count',
    'groups_canceled', 'groups_failed', 'groups_pending', 'groups_sending', 'groups_sent', 'groups_skipped',
    'groups_unknown', 'id', 'media_asset_id', 'media_name', 'media_type', 'mention_all', 'pause_reason', 'poll_question',
    'revision', 'scheduled_at', 'started_at', 'status', 'text', 'updated_at', 'wa_account_id'];
  v_hash text := md5('voto') || md5('isca');
  v_phone text;
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid;
  v_g uuid;
  v_png uuid := gen_random_uuid();
  v_bp uuid; v_bp2 uuid; v_bt uuid; v_bm uuid;
  v_send bigint;
  v_rows jsonb;
  v_res jsonb;
  v_page uuid[];
  v_seen uuid[] := '{}';
  v_expected uuid[];
  v_cur_at timestamptz;
  v_cur_id uuid;
  v_err text;
  v_txt text;
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts'
                   and 'poll_question' = any (p.proargnames)) then
    raise exception 'FALHOU 0: a lista dos disparos ainda não traz poll_question';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true) returning id into v_g;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  values (v_png, v_w, 'image', 'image/png', 1000, md5(random()::text) || md5(random()::text), 'foto.png',
    v_w::text || '/' || v_png::text || '.' || manywolf.flow_asset_ext('image', 'image/png'), v_user, now());
  -- 2 enquetes, 1 texto e 1 imagem; um voto na 1ª enquete
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, poll_question,
    poll_options, group_count)
  values (v_w, v_a, v_phone, now() + interval '10 minutes', 'Qual dia?', array['Seg', 'Ter'], 1) returning id into v_bp;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, poll_question,
    poll_options, poll_multi, group_count)
  values (v_w, v_a, v_phone, now() + interval '10 minutes', 'Vem?', array['Sim', 'Não'], true, 1) returning id into v_bp2;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, group_count)
  values (v_w, v_a, v_phone, now() + interval '10 minutes', 'Oi', 1) returning id into v_bt;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, media_asset_id,
    group_count)
  values (v_w, v_a, v_phone, now() + interval '10 minutes', v_png, 1) returning id into v_bm;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_w, v_bp, v_g, 'poll', 1), (v_w, v_bp2, v_g, 'poll', 1), (v_w, v_bt, v_g, 'text', 1),
    (v_w, v_bm, v_g, 'media', 1);
  select s.id into v_send from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bp;
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at)
  values (v_w, v_send, v_bp, v_g, v_hash, array['Seg'], now());
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- a) e b) a pergunta do próprio disparo; null no texto e na mídia; só as chaves de antes mais poll_question, sem voto
  set local role authenticated;
  select jsonb_object_agg(l.id, to_jsonb(l)) into v_rows from manywolf.list_wa_group_broadcasts(v_w, null, 100) l;
  reset role;
  if v_rows->v_bp::text->>'poll_question' is distinct from 'Qual dia?'
     or v_rows->v_bp2::text->>'poll_question' is distinct from 'Vem?' then
    raise exception 'FALHOU a: enquete na lista %', v_rows;
  end if;
  if v_rows->v_bt::text->'poll_question' is distinct from 'null'::jsonb
     or v_rows->v_bm::text->'poll_question' is distinct from 'null'::jsonb
     or v_rows->v_bm::text->>'media_type' is distinct from 'image' or v_rows->v_bt::text->>'text' is distinct from 'Oi' then
    raise exception 'FALHOU b: texto e mídia na lista %', v_rows;
  end if;
  for v_txt in select jsonb_object_keys(v_rows) loop
    if (select array_agg(k order by k) from jsonb_object_keys(v_rows->v_txt) k) is distinct from v_keys then
      raise exception 'FALHOU b2: chaves do item %', (select array_agg(k order by k) from jsonb_object_keys(v_rows->v_txt) k);
    end if;
  end loop;
  if strpos(v_rows::text, v_hash) > 0 or strpos(v_rows::text, 'Seg') > 0 or strpos(v_rows::text, 'votos') > 0
     or strpos(v_rows::text, 'votantes') > 0 then
    raise exception 'FALHOU b3: voto, votante ou opção na lista';
  end if;

  -- c) paginação de 2 em 2 (2, 2 e 0, sem repetir nem pular), filtro de status e erros com o texto de hoje
  select array_agg(b.id order by b.created_at desc, b.id desc) into v_expected
  from manywolf.wa_group_broadcasts b where b.workspace_id = v_w;
  set local role authenticated;
  for i in 1..3 loop
    select array_agg(l.id order by l.created_at desc, l.id desc) into v_page
    from manywolf.list_wa_group_broadcasts(v_w, null, 2, v_cur_at, v_cur_id) l;
    v_page := coalesce(v_page, '{}');
    if v_page is distinct from coalesce(v_expected[(i - 1) * 2 + 1:least(i * 2, 4)], '{}') then
      raise exception 'FALHOU c1: página % = %', i, v_page;
    end if;
    v_seen := v_seen || v_page;
    select l.created_at, l.id into v_cur_at, v_cur_id
    from manywolf.list_wa_group_broadcasts(v_w, null, 2, v_cur_at, v_cur_id) l
    order by l.created_at, l.id limit 1;
  end loop;
  reset role;
  if cardinality(v_seen) <> 4 or (select count(distinct x) from unnest(v_seen) x) <> 4 then
    raise exception 'FALHOU c2: % ids vistos', cardinality(v_seen);
  end if;
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'user' where b.id = v_bp2;
  set local role authenticated;
  select jsonb_agg(l.poll_question) into v_res from manywolf.list_wa_group_broadcasts(v_w, array['paused']) l;
  if v_res is distinct from '["Vem?"]'::jsonb then raise exception 'FALHOU c3: filtro paused %', v_res; end if;
  foreach v_txt in array array['limite0', 'limite101', 'status_x', 'cursor_meio'] loop
    v_err := null;
    begin
      perform manywolf.list_wa_group_broadcasts(v_w, case v_txt when 'status_x' then array['x'] end,
        case v_txt when 'limite0' then 0 when 'limite101' then 101 else 50 end,
        case v_txt when 'cursor_meio' then now() end, null);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from (case
         when v_txt like 'limite%' then '22023 Escolha de 1 a 100 disparos por página.'
         when v_txt like 'status%' then '22023 Filtro de status inválido.'
         else '22023 Cursor da página inválido.' end) then
      raise exception 'FALHOU c4 (%): %', v_txt, v_err;
    end if;
  end loop;
  reset role;

  -- d) viewer lê a pergunta; outro workspace e nulo P0002
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_user;
  set local role authenticated;
  select l.poll_question into v_txt from manywolf.list_wa_group_broadcasts(v_w) l where l.id = v_bp;
  if v_txt is distinct from 'Qual dia?' then raise exception 'FALHOU d1: viewer %', v_txt; end if;
  foreach v_txt in array array['w2', 'nulo'] loop
    v_err := null;
    begin
      perform manywolf.list_wa_group_broadcasts(case v_txt when 'w2' then v_w2 end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Workspace não encontrado.' then raise exception 'FALHOU d2 (%): %', v_txt, v_err; end if;
  end loop;
  reset role;

  -- e) uma versão, security definer, search_path vazio, authenticated sim e anon não
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts' and p.prosecdef
        and p.proconfig = array['search_path=""']) <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts') <> 1
     or not has_function_privilege('authenticated',
       'manywolf.list_wa_group_broadcasts(uuid, text[], integer, timestamptz, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.list_wa_group_broadcasts(uuid, text[], integer, timestamptz, uuid)',
       'execute') then
    raise exception 'FALHOU e: versão, atributos ou grants';
  end if;

  raise exception 'OK: B9b2: a lista traz poll_question do próprio disparo (null no texto e na mídia) e só as chaves de antes mais essa, sem voto, votante nem opção; paginação 2, 2 e 0 sem repetir nem pular; filtro de status e erros com o texto de hoje; viewer lê; outro workspace e nulo P0002; uma versão, security definer, search_path vazio, authenticated sim e anon não (rollback proposital)';
end
$$;
