begin;

-- B9b2: a lista dos disparos avulsos traz a pergunta da enquete (decisões da dona de 26/10). list_wa_group_broadcasts:
-- o corpo da B9 (20261228120000:926-978) com poll_question no fim de cada item (null no disparo sem enquete). Opções e
-- votos continuam só no detalhe (get_wa_group_broadcast); a lista não ganha voto nenhum. Mesmos parâmetros, paginação,
-- filtros, erros e grants. O retorno muda: drop e create, sem overload.

-- a) guarda: uma versão, com o corpo de antes (md5 de pg_get_functiondef com CRLF em LF)
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts'
                      and md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))
                        = 'e941dcf9fd90e601d5de8396ce2af8db') then
    raise exception 'A B9b2 já foi aplicada, ou a lista dos disparos não está como a B9 deixou; nada foi aplicado.';
  end if;
end
$$;

-- b) lista do avulso (todo membro): o corpo da B9 com a pergunta da enquete
drop function manywolf.list_wa_group_broadcasts(uuid, text[], int, timestamptz, uuid);

create function manywolf.list_wa_group_broadcasts(p_workspace_id uuid, p_status text[] default null,
  p_limit int default 50, p_before_created_at timestamptz default null, p_before_id uuid default null)
returns table (id uuid, wa_account_id uuid, status text, pause_reason text, failed_reason text,
  scheduled_at timestamptz, started_at timestamptz, finished_at timestamptz, canceled_at timestamptz, text text,
  mention_all boolean, media_asset_id uuid, media_type text, media_name text, group_count int, groups_sent int,
  groups_failed int, groups_unknown int, groups_skipped int, groups_canceled int, groups_pending int,
  groups_sending int, revision int, created_by uuid, created_at timestamptz, updated_at timestamptz,
  poll_question text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Escolha de 1 a 100 disparos por página.' using errcode = '22023';
  end if;
  if p_status is not null and (cardinality(p_status) not between 1 and 6 or exists (
       select 1 from unnest(p_status) st
       where st is null or st not in ('scheduled', 'sending', 'paused', 'done', 'failed', 'canceled'))) then
    raise exception 'Filtro de status inválido.' using errcode = '22023';
  end if;
  if (p_before_created_at is null) <> (p_before_id is null) then
    raise exception 'Cursor da página inválido.' using errcode = '22023';
  end if;
  return query
  select b.id, b.wa_account_id, b.status, b.pause_reason, b.failed_reason, b.scheduled_at, b.started_at,
    b.finished_at, b.canceled_at, b.text, b.mention_all, b.media_asset_id, manywolf.wa_group_media_type(a.kind, a.mime),
    a.original_name, b.group_count, coalesce(c.sent, 0), coalesce(c.failed, 0), coalesce(c.unknown, 0),
    coalesce(c.skipped, 0), coalesce(c.canceled, 0), coalesce(c.pending, 0), coalesce(c.sending, 0), b.revision,
    b.created_by, b.created_at, b.updated_at, b.poll_question
  from manywolf.wa_group_broadcasts b
  left join manywolf.flow_assets a on a.id = b.media_asset_id and a.workspace_id = b.workspace_id
  left join lateral (
    select count(*) filter (where g.st = 'sent')::int as sent, count(*) filter (where g.st = 'failed')::int as failed,
      count(*) filter (where g.st = 'unknown')::int as unknown, count(*) filter (where g.st = 'skipped')::int as skipped,
      count(*) filter (where g.st = 'canceled')::int as canceled, count(*) filter (where g.st = 'pending')::int as pending,
      count(*) filter (where g.st = 'sending')::int as sending
    from (select manywolf.wa_group_send_rollup(array_agg(s.status)) as st
          from manywolf.wa_group_broadcast_sends s
          where s.broadcast_id = b.id and s.workspace_id = b.workspace_id
          group by s.group_id) g
  ) c on true
  where b.workspace_id = p_workspace_id
    and (p_status is null or b.status = any (p_status))
    and (p_before_created_at is null or (b.created_at, b.id) < (p_before_created_at, p_before_id))
    and not exists (select 1 from manywolf.wa_group_campaign_steps st where st.broadcast_id = b.id)
  order by b.created_at desc, b.id desc
  limit p_limit;
end
$$;

-- c) permissões: as mesmas de antes (authenticated sim; anon não)
revoke execute on function manywolf.list_wa_group_broadcasts(uuid, text[], int, timestamptz, uuid) from public, anon;
grant execute on function manywolf.list_wa_group_broadcasts(uuid, text[], int, timestamptz, uuid) to authenticated;

commit;
