-- Espelho dos posts (B1.10): fila por janela de 30 min, get_ig_token_for_sync, upsert_ig_media, ig_list_media com
-- RLS e cursor, cron, versões e permissões. enqueue_ig_media_sync olha todas as contas do projeto: as contagens de
-- job são só das contas do teste. O usuário é um que já existe em auth.users; vira membro só de w1.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_win text := to_char(date_bin('30 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI');
  v_base timestamptz := date_trunc('minute', now());
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_acc1 uuid;
  v_rc uuid;
  v_dc uuid;
  v_acc2 uuid;
  v_items jsonb;
  v_j jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_p3 jsonb;
  v_n int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  select s.ig_account_id into v_acc1
  from manywolf.save_ig_connection(v_w1, v_tag || '_ig1', null, null, null, null, 'token-1', now() + interval '60 days') s;
  select s.ig_account_id into v_rc
  from manywolf.save_ig_connection(v_w1, v_tag || '_igrc', null, null, null, null, 'token-rc', now() + interval '60 days') s;
  update manywolf.ig_accounts set status = 'needs_reconnect' where id = v_rc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w1, v_tag || '_igdc', 'disconnected')
  returning id into v_dc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_ig2') returning id into v_acc2;

  -- 1. fila: uma vez por janela de 30 min, só conta connected
  perform manywolf.enqueue_ig_media_sync();
  if (select count(*) from manywolf.jobs j
      where j.dedupe_key = 'ig_media_sync:' || v_acc1 || ':' || v_win and j.kind = 'ig_media_sync'
        and j.workspace_id = v_w1 and j.payload = jsonb_build_object('ig_account_id', v_acc1) and j.status = 'pending')
     is distinct from 1::bigint then
    raise exception 'FALHOU 1: conta connected fora da fila';
  end if;
  v_n := manywolf.enqueue_ig_media_sync();
  if v_n <> 0 or (select count(*) from manywolf.jobs j where j.payload->>'ig_account_id' = v_acc1::text) is distinct from 1::bigint then
    raise exception 'FALHOU 1: 2ª chamada na mesma janela criou % jobs', v_n;
  end if;
  if exists (select 1 from manywolf.jobs j
             where j.kind = 'ig_media_sync' and j.payload->>'ig_account_id' in (v_rc::text, v_dc::text)) then
    raise exception 'FALHOU 1: conta fora de connected na fila';
  end if;

  -- 2. get_ig_token_for_sync: token e emissão só de conta connected
  v_j := manywolf.get_ig_token_for_sync(v_acc1);
  if v_j->>'token' is distinct from 'token-1' or (v_j->>'token_issued_at')::timestamptz is distinct from now() then
    raise exception 'FALHOU 2: conta connected devolveu %', v_j - 'token';
  end if;
  if manywolf.get_ig_token_for_sync(v_rc) is not null or manywolf.get_ig_token_for_sync(gen_random_uuid()) is not null then
    raise exception 'FALHOU 2: conta needs_reconnect ou inexistente devolveu token';
  end if;

  -- 3. upsert_ig_media: 65 posts (o 30 e o 31 com o mesmo horário), caption de 3000 caracteres, timestamp da Meta
  -- (+0000), item repetido, sem id, sem timestamp e que não é objeto
  select jsonb_agg(jsonb_build_object(
      'id', v_tag || '_m' || lpad(g::text, 2, '0'),
      'media_type', 'IMAGE',
      'caption', case when g = 1 then repeat('a', 3000) else 'post ' || g end,
      'media_url', 'https://exemplo.com/' || g || '.jpg',
      'permalink', 'https://www.instagram.com/p/' || g,
      'timestamp', to_char((v_base - make_interval(mins => case when g = 31 then 30 else g end)) at time zone 'UTC',
        'YYYY-MM-DD"T"HH24:MI:SS') || '+0000')
    order by g)
  into v_items from generate_series(1, 65) g;
  v_items := v_items || jsonb_build_array(v_items->1, jsonb_build_object('caption', 'sem id', 'timestamp', '2026-01-01T00:00:00+0000'),
    jsonb_build_object('id', v_tag || '_semts'), to_jsonb('texto'::text));
  -- media_id de outra conta: nunca é tomado
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, caption, posted_at)
  values (v_w2, v_acc2, v_tag || '_de_w2', 'de w2', v_base);
  v_items := v_items || jsonb_build_array(jsonb_build_object('id', v_tag || '_de_w2', 'caption', 'tomado', 'timestamp',
    '2026-01-01T00:00:00+0000'));

  v_n := manywolf.upsert_ig_media(v_acc1, v_items);
  if v_n is distinct from 65 then raise exception 'FALHOU 3: gravou % posts', v_n; end if;
  if (select count(*) from manywolf.ig_media m where m.ig_account_id = v_acc1 and m.workspace_id = v_w1 and m.synced_at = now())
     is distinct from 65::bigint
     or (select length(m.caption) from manywolf.ig_media m where m.media_id = v_tag || '_m01') is distinct from 2200
     or (select m.posted_at from manywolf.ig_media m where m.media_id = v_tag || '_m01') is distinct from v_base - interval '1 minute'
     or (select m.ig_account_id::text || ':' || m.caption from manywolf.ig_media m where m.media_id = v_tag || '_de_w2')
        is distinct from v_acc2::text || ':de w2' then
    raise exception 'FALHOU 3: estado depois do upsert';
  end if;
  -- repetir não duplica e atualiza (m03, que não tem cópia na lista)
  v_items := jsonb_set(v_items, '{2,caption}', to_jsonb('editado'::text));
  v_n := manywolf.upsert_ig_media(v_acc1, v_items);
  if v_n is distinct from 65
     or (select count(*) from manywolf.ig_media m where m.ig_account_id = v_acc1) is distinct from 65::bigint
     or (select m.caption from manywolf.ig_media m where m.media_id = v_tag || '_m03') is distinct from 'editado' then
    raise exception 'FALHOU 3: repetição gravou %', v_n;
  end if;
  begin
    perform manywolf.upsert_ig_media(v_acc1, '{}'::jsonb);
    raise exception 'FALHOU 3: lista que não é array';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.upsert_ig_media(gen_random_uuid(), '[]'::jsonb);
    raise exception 'FALHOU 3: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 4. ig_list_media como membro de w1: 30 por página, mais novos primeiro, sem repetir; w2 não aparece
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_p1 := manywolf.ig_list_media(v_acc1, null);
  v_p2 := manywolf.ig_list_media(v_acc1, v_p1->>'next_cursor');
  v_p3 := manywolf.ig_list_media(v_acc1, v_p2->>'next_cursor');
  if jsonb_array_length(v_p1->'items') <> 30 or jsonb_array_length(v_p2->'items') <> 30
     or jsonb_array_length(v_p3->'items') <> 5 or v_p3->'next_cursor' is distinct from 'null'::jsonb
     or v_p1->'items'->0->>'media_id' is distinct from v_tag || '_m01'
     or v_p3->'items'->4->>'media_id' is distinct from v_tag || '_m65' then
    raise exception 'FALHOU 4: páginas %, %, %', jsonb_array_length(v_p1->'items'), jsonb_array_length(v_p2->'items'),
      jsonb_array_length(v_p3->'items');
  end if;
  select count(distinct x->>'id') into v_n
  from jsonb_array_elements((v_p1->'items') || (v_p2->'items') || (v_p3->'items')) x;
  if v_n <> 65 then raise exception 'FALHOU 4: % posts distintos nas 3 páginas', v_n; end if;
  if not (v_p1->'items'->0 ?& array['id', 'media_id', 'media_type', 'media_url', 'thumbnail_url', 'caption', 'permalink',
    'posted_at']) then
    raise exception 'FALHOU 4: campos do item';
  end if;
  -- B10e (20261227120000): conta de w2 dá P0002 "Conta do Instagram não encontrada.", não a lista vazia
  begin
    v_j := manywolf.ig_list_media(v_acc2, null);
    raise exception 'FALHOU 4: posts de w2 visíveis';
  exception when sqlstate 'P0002' then
    if sqlerrm <> 'Conta do Instagram não encontrada.' then raise exception 'FALHOU 4: posts de w2 visíveis'; end if;
  end;
  begin
    perform manywolf.ig_list_media(v_acc1, 'zz');
    raise exception 'FALHOU 4: cursor que não é hex';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.ig_list_media(v_acc1, encode(convert_to('x|y', 'UTF8'), 'hex'));
    raise exception 'FALHOU 4: cursor com conteúdo inválido';
  exception when sqlstate '22023' then null;
  end;

  -- 5. authenticated só executa ig_list_media
  begin
    perform manywolf.enqueue_ig_media_sync();
    raise exception 'FALHOU 5: enqueue_ig_media_sync';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.get_ig_token_for_sync(v_acc1);
    raise exception 'FALHOU 5: get_ig_token_for_sync';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.upsert_ig_media(v_acc1, '[]'::jsonb);
    raise exception 'FALHOU 5: upsert_ig_media';
  exception when insufficient_privilege then null;
  end;
  reset role;
  set local role anon;
  begin
    perform manywolf.ig_list_media(v_acc1, null);
    raise exception 'FALHOU 5: anon executou ig_list_media';
  exception when insufficient_privilege then null;
  end;
  reset role;

  -- 6. ig_list_media é security invoker; uma versão de cada função; cron a cada 30 min chamando direto
  if (select p.prosecdef from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ig_list_media') is distinct from false then
    raise exception 'FALHOU 6: ig_list_media não é security invoker';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('enqueue_ig_media_sync', 'get_ig_token_for_sync', 'upsert_ig_media', 'ig_list_media');
  if v_n is distinct from 4 then raise exception 'FALHOU 6: % versões', v_n; end if;
  if (select count(*) from cron.job c
      where c.jobname = 'mw-ig-media-sync' and c.schedule = '*/30 * * * *'
        and c.command = 'select manywolf.enqueue_ig_media_sync()' and c.active) is distinct from 1::bigint then
    raise exception 'FALHOU 6: cron';
  end if;

  raise exception 'OK: fila uma vez por janela e só connected, token só de conta connected, upsert com 65 posts, caption cortada, timestamp da Meta, repetição sem duplicar, media_id de outra conta preservado, ig_list_media com 30, 30 e 5 sem repetir e só do workspace do usuário, cursor inválido recusado, permissões, security invoker, versões e cron passaram (rollback proposital)';
end
$$;
