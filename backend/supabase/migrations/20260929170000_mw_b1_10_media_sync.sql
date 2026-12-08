begin;

-- Espelho dos posts da conta em manywolf.ig_media (B1.10) e ig_list_media para o seletor de post do gatilho.
-- O mw-job-worker lê /me/media (kind ig_media_sync) e grava tudo numa chamada (upsert_ig_media).

-- a) fila: um job por conta connected a cada janela de 30 min UTC (rodar duas vezes na janela não duplica)
create function manywolf.enqueue_ig_media_sync()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select a.workspace_id, 'ig_media_sync', jsonb_build_object('ig_account_id', a.id),
    'ig_media_sync:' || a.id::text || ':'
      || to_char(date_bin('30 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI')
  from manywolf.ig_accounts a
  where a.status = 'connected'
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- b) token e emissão para a leitura dos posts, só de conta connected; senão null. A emissão vai para o
-- fail_ig_token_refresh no 190 (mesma regra da renovação: reconexão no meio não é marcada)
create function manywolf.get_ig_token_for_sync(p_ig_account_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('token', s.decrypted_secret, 'token_issued_at', a.token_issued_at)
  from manywolf.ig_accounts a
  join vault.decrypted_secrets s on s.id = a.vault_secret_id
  where a.id = p_ig_account_id and a.status = 'connected'
$$;

-- c) gravação dos posts lidos numa transação: upsert por media_id com o workspace da conta, caption até 2200,
-- synced_at = now(). Item repetido conta uma vez; sem id ou sem timestamp fica de fora; media_id de outra conta
-- nunca é tomado. Devolve quantos posts gravou
create function manywolf.upsert_ig_media(p_ig_account_id uuid, p_items jsonb)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_n int;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'A lista de posts é obrigatória.' using errcode = '22023';
  end if;
  select a.workspace_id into v_workspace_id from manywolf.ig_accounts a where a.id = p_ig_account_id;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  insert into manywolf.ig_media as m (workspace_id, ig_account_id, media_id, media_type, caption, media_url,
    thumbnail_url, permalink, posted_at, synced_at)
  select distinct on (i->>'id') v_workspace_id, p_ig_account_id, i->>'id', i->>'media_type', left(i->>'caption', 2200),
    i->>'media_url', i->>'thumbnail_url', i->>'permalink', (i->>'timestamp')::timestamptz, now()
  from jsonb_array_elements(p_items) i
  where jsonb_typeof(i) = 'object' and btrim(coalesce(i->>'id', '')) <> '' and i->>'timestamp' is not null
  order by i->>'id'
  on conflict (media_id) do update
  set media_type = excluded.media_type,
      caption = excluded.caption,
      media_url = excluded.media_url,
      thumbnail_url = excluded.thumbnail_url,
      permalink = excluded.permalink,
      posted_at = excluded.posted_at,
      synced_at = excluded.synced_at
  where m.ig_account_id = excluded.ig_account_id and m.workspace_id = excluded.workspace_id;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- d) seletor de post: 30 por página, mais novos primeiro, cursor opaco (hex de posted_at|id). Security invoker:
-- a RLS de ig_media só mostra o workspace do usuário. Devolve { items: [...], next_cursor }
create function manywolf.ig_list_media(p_ig_account_id uuid, p_cursor text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_ts timestamptz;
  v_id uuid;
  v_items jsonb;
  v_n int;
  v_next text;
begin
  if p_cursor is not null then
    begin
      v_ts := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
      v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
    exception when others then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end;
  end if;

  -- 31 linhas: a 31ª só diz se há próxima página
  select coalesce(jsonb_agg(to_jsonb(p) order by p.posted_at desc, p.id desc), '[]'::jsonb), count(*)
    into v_items, v_n
  from (
    select m.id, m.media_id, m.media_type, m.media_url, m.thumbnail_url, m.caption, m.permalink, m.posted_at
    from manywolf.ig_media m
    where m.ig_account_id = p_ig_account_id
      and m.posted_at is not null
      and (v_ts is null or (m.posted_at, m.id) < (v_ts, v_id))
    order by m.posted_at desc, m.id desc
    limit 31
  ) p;

  if v_n > 30 then
    v_items := v_items - 30;
    v_next := encode(convert_to((v_items->29->>'posted_at') || '|' || (v_items->29->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

revoke execute on function manywolf.enqueue_ig_media_sync() from public, anon, authenticated;
revoke execute on function manywolf.get_ig_token_for_sync(uuid) from public, anon, authenticated;
revoke execute on function manywolf.upsert_ig_media(uuid, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.ig_list_media(uuid, text) from public, anon;
grant execute on function manywolf.enqueue_ig_media_sync() to service_role;
grant execute on function manywolf.get_ig_token_for_sync(uuid) to service_role;
grant execute on function manywolf.upsert_ig_media(uuid, jsonb) to service_role;
grant execute on function manywolf.ig_list_media(uuid, text) to authenticated, service_role;

-- e) a cada 30 min, direto no banco (sem HTTP); o mw-job-worker processa os jobs no minuto seguinte
select cron.schedule('mw-ig-media-sync', '*/30 * * * *', $$select manywolf.enqueue_ig_media_sync()$$);

commit;
