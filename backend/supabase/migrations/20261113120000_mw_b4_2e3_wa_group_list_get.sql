begin;

-- B4.2e3: disparo em grupo, parte 3 (só banco; desenho em docs/design/B4.2-grupos-whatsapp.md seções 4.3 e 7, divisão
-- em docs/pendencias-tecnicas.md, seção B4.2e1, item a; padrão do sino, B3.26, e das campanhas, B5.4a):
-- - list_wa_group_broadcasts e get_wa_group_broadcast (todo membro; P0002 fora do workspace): por RPC porque a lista
--   leva as contagens por grupo e o detalhe junta grupos, partes e o arquivo; a leitura direta pela RLS continua para
--   o Realtime e para leituras simples. Página de 1 a 100 (padrão 50), ordem created_at desc e id desc, cursor pelo par
--   (created_at, id) da última linha (sem repetir nem pular com created_at igual).
-- - Status de um grupo (as partes juntas): sending, pending, failed, unknown, canceled, skipped ou sent, nessa ordem de
--   prioridade (wa_group_send_rollup).
-- - O front nunca vê attempt_token, error_detail, created_by_email, provider_message_id (id da mensagem na Evolution) nem
--   o group_jid pelas RPCs; provider_message_id sai do grant de select do authenticated (era visível desde a B4.2e1).
-- - Aviso de pausado: trigger em wa_group_broadcasts, a cada passagem a paused com motivo diferente de user (o
--   usuário que pausa não é avisado), um aviso do workspace (user_id nulo) com kind wa_group_broadcast_paused e o texto
--   do motivo. Insert direto, não notify_workspace: o notify_workspace engole o mesmo kind não lido de até 24 h e a
--   regra aqui é um aviso por pausa. Pega todos os caminhos (claim, resultado e release) sem trocar nenhuma função.
-- - Realtime: wa_group_broadcasts entra na publicação supabase_realtime (INSERT e UPDATE com filtro workspace_id; o
--   front nunca assina DELETE nem "*"), com REPLICA IDENTITY DEFAULT: o DELETE (só em cascata, ao apagar o workspace)
--   leva só o id. wa_group_broadcast_sends fica fora: o detalhe é relido pelo get (a cada 15 s em sending, desenho 7).
-- Nenhuma função existente é trocada.

-- a) guarda: a e2 está no banco; nada desta parte existe; publicação como a B3.26 e a B5.4a esperam
do $$
declare
  v_all boolean;
begin
  if (select count(*) from information_schema.columns c
      where c.table_schema = 'manywolf' and c.table_name = 'wa_group_broadcasts'
        and c.column_name in ('media_asset_id', 'revision')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('update_wa_group_broadcast', 'release_wa_group_send', 'wa_group_media_type')) <> 3 then
    raise exception 'A B4.2e2 não está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf'
               and p.proname in ('list_wa_group_broadcasts', 'get_wa_group_broadcast', 'wa_group_send_rollup',
                 'wa_group_broadcast_paused_notify'))
     or exists (select 1 from pg_catalog.pg_trigger t
                where t.tgrelid = 'manywolf.wa_group_broadcasts'::regclass and not t.tgisinternal)
     or exists (select 1 from pg_catalog.pg_publication_tables t
                where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf'
                  and t.tablename = 'wa_group_broadcasts')
     or (select c.relreplident from pg_catalog.pg_class c where c.oid = 'manywolf.wa_group_broadcasts'::regclass) <> 'd'
  then
    raise exception 'A B4.2e3 já está (em parte) no banco, ou wa_group_broadcasts não está como a B4.2e2 deixou; nada foi aplicado.';
  end if;
  select p.puballtables into v_all from pg_catalog.pg_publication p where p.pubname = 'supabase_realtime';
  if not found then
    raise exception 'A publicação supabase_realtime não existe; nada foi aplicado.';
  end if;
  if v_all then
    raise exception 'A publicação supabase_realtime é FOR ALL TABLES; nada foi aplicado.';
  end if;
end
$$;

-- b) o id da mensagem na Evolution sai do alcance do front
revoke select (provider_message_id) on manywolf.wa_group_broadcast_sends from authenticated;

-- c) status de um grupo a partir das partes
create function manywolf.wa_group_send_rollup(p_statuses text[])
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when 'sending' = any (p_statuses) then 'sending'
    when 'pending' = any (p_statuses) then 'pending'
    when 'failed' = any (p_statuses) then 'failed'
    when 'unknown' = any (p_statuses) then 'unknown'
    when 'canceled' = any (p_statuses) then 'canceled'
    when 'skipped' = any (p_statuses) then 'skipped'
    else 'sent'
  end
$$;

-- d) lista do workspace (todo membro). p_status nulo = todos; senão de 1 a 6 status da lista. Cursor: os dois nulos
-- (primeira página) ou os dois preenchidos com created_at e id da última linha recebida.
-- Erros: P0002 → 22023
create function manywolf.list_wa_group_broadcasts(p_workspace_id uuid, p_status text[] default null,
  p_limit int default 50, p_before_created_at timestamptz default null, p_before_id uuid default null)
returns table (id uuid, wa_account_id uuid, status text, pause_reason text, failed_reason text,
  scheduled_at timestamptz, started_at timestamptz, finished_at timestamptz, canceled_at timestamptz, text text,
  mention_all boolean, media_asset_id uuid, media_type text, media_name text, group_count int, groups_sent int,
  groups_failed int, groups_unknown int, groups_skipped int, groups_canceled int, groups_pending int,
  groups_sending int, revision int, created_by uuid, created_at timestamptz, updated_at timestamptz)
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
    b.created_by, b.created_at, b.updated_at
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
  order by b.created_at desc, b.id desc
  limit p_limit;
end
$$;

-- e) detalhe de um disparo (todo membro): o disparo, o arquivo (sem path) e um item por grupo, na ordem do disparo,
-- com o status do grupo e as partes (media antes de text). Fora do workspace, inexistente ou nulo: P0002
create function manywolf.get_wa_group_broadcast(p_broadcast_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_b manywolf.wa_group_broadcasts;
  v_media jsonb;
  v_groups jsonb;
begin
  select * into v_b from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if not found or not manywolf.has_role(v_b.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if v_b.media_asset_id is not null then
    select jsonb_build_object('asset_id', v_b.media_asset_id, 'type', manywolf.wa_group_media_type(a.kind, a.mime),
      'mime', a.mime, 'name', a.original_name, 'size_bytes', a.size_bytes)
    into v_media
    from (select 1) one
    left join manywolf.flow_assets a on a.id = v_b.media_asset_id and a.workspace_id = v_b.workspace_id;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('group_id', x.group_id, 'subject', g.subject,
      'picture_url', g.picture_url, 'position', x.pos, 'status', x.st, 'parts', x.parts) order by x.pos), '[]'::jsonb)
  into v_groups
  from (select s.group_id, min(s.position) as pos, manywolf.wa_group_send_rollup(array_agg(s.status)) as st,
          jsonb_agg(jsonb_build_object('part', s.part, 'status', s.status, 'error_code', s.error_code,
            'sent_at', s.sent_at) order by s.part = 'text') as parts
        from manywolf.wa_group_broadcast_sends s
        where s.broadcast_id = v_b.id and s.workspace_id = v_b.workspace_id
        group by s.group_id) x
  join manywolf.wa_groups g on g.id = x.group_id and g.workspace_id = v_b.workspace_id;
  return jsonb_build_object('id', v_b.id, 'workspace_id', v_b.workspace_id, 'wa_account_id', v_b.wa_account_id,
    'status', v_b.status, 'pause_reason', v_b.pause_reason, 'failed_reason', v_b.failed_reason,
    'scheduled_at', v_b.scheduled_at, 'started_at', v_b.started_at, 'finished_at', v_b.finished_at,
    'canceled_at', v_b.canceled_at, 'text', v_b.text, 'mention_all', v_b.mention_all, 'media', v_media,
    'group_count', v_b.group_count, 'revision', v_b.revision, 'created_by', v_b.created_by,
    'created_at', v_b.created_at, 'updated_at', v_b.updated_at, 'groups', v_groups);
end
$$;

-- f) aviso de pausado: um por passagem a paused com motivo do sistema; data e hora do agendamento no fuso do workspace
create function manywolf.wa_group_broadcast_paused_notify()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_when text;
begin
  select to_char(new.scheduled_at at time zone w.timezone, 'DD/MM "às" HH24:MI') into v_when
  from manywolf.workspaces w where w.id = new.workspace_id;
  insert into manywolf.notifications (workspace_id, kind, body)
  values (new.workspace_id, 'wa_group_broadcast_paused', 'O disparo em grupo de ' || v_when || ' foi pausado '
    || case new.pause_reason
         when 'account_disconnected' then 'porque o número de WhatsApp desconectou. Reconecte o número e retome o disparo.'
         when 'number_changed' then 'porque o número conectado não é o mesmo do disparo. Conecte o número do disparo e retome.'
         when 'media_invalid' then 'porque o arquivo não pode ser enviado. Troque o arquivo e retome o disparo.'
         else 'porque o WhatsApp não respondeu. Retome o disparo mais tarde.' end);
  return null;
end
$$;

create trigger wa_group_broadcasts_paused_notify
  after update of status on manywolf.wa_group_broadcasts
  for each row
  when (new.status = 'paused' and old.status is distinct from 'paused' and new.pause_reason is distinct from 'user')
  execute function manywolf.wa_group_broadcast_paused_notify();

-- g) Realtime (INSERT e UPDATE pela RLS de select; REPLICA IDENTITY DEFAULT)
do $$
begin
  if not exists (select 1 from pg_catalog.pg_publication_tables t
                 where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf'
                   and t.tablename = 'wa_group_broadcasts') then
    alter publication supabase_realtime add table manywolf.wa_group_broadcasts;
  end if;
end
$$;

-- h) permissões: list e get para authenticated; as internas para ninguém
revoke execute on function manywolf.wa_group_send_rollup(text[]) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_group_broadcast_paused_notify() from public, anon, authenticated, service_role;
revoke execute on function manywolf.list_wa_group_broadcasts(uuid, text[], int, timestamptz, uuid) from public, anon;
revoke execute on function manywolf.get_wa_group_broadcast(uuid) from public, anon;
grant execute on function manywolf.list_wa_group_broadcasts(uuid, text[], int, timestamptz, uuid) to authenticated;
grant execute on function manywolf.get_wa_group_broadcast(uuid) to authenticated;

commit;
