begin;

-- B4.2e5: conflito de revisão da update_wa_group_broadcast (B4.2e2) passa de 40001 para PT409, com a mesma mensagem.
-- Regra do projeto (registrada pela [B]): conflito em função chamada pelo PostgREST usa PT409 (o PostgREST devolve
-- HTTP 409 com o código no corpo), nunca 40001 nem 40P01. O corpo é o da B4.2e2 com só o errcode trocado; assinatura
-- e grants não mudam (create or replace).

-- a) guarda: a update do banco é a da B4.2e2 (20261109120000), uma versão, corpo pelo md5 do prosrc com CRLF em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast'
                      and pg_catalog.pg_get_function_identity_arguments(p.oid)
                        = 'p_broadcast_id uuid, p_expected_revision integer, p_group_ids uuid[], '
                          || 'p_scheduled_at timestamp with time zone, p_text text, p_media_asset_id uuid'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd3ae3129579cab3cb2e1ca2274bd1611') then
    raise exception 'A update_wa_group_broadcast no banco não é a da B4.2e2; nada foi aplicado.';
  end if;
end
$$;

-- b) a update da B4.2e2 (20261109120000:235-238) com o conflito em PT409
create or replace function manywolf.update_wa_group_broadcast(p_broadcast_id uuid, p_expected_revision int, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text, p_media_asset_id uuid default null)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
  v_rev int;
  v_text text;
  v_type text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_ids is not null and exists (
       select 1 from unnest(p_group_ids) gid
       where gid is null or not exists (select 1 from manywolf.wa_groups g
         where g.id = gid and g.wa_account_id = v_acc and g.workspace_id = v_ws)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_media_asset_id is not null and not exists (select 1 from manywolf.flow_assets a
       where a.id = p_media_asset_id and a.workspace_id = v_ws) then
    raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status, b.revision into v_status, v_rev from manywolf.wa_group_broadcasts b
  where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status not in ('scheduled', 'paused') then
    raise exception 'Só dá para editar disparo agendado ou pausado.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_group_broadcast_sends s
             where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws
               and s.status in ('sending', 'sent', 'unknown')) then
    raise exception 'O disparo já começou a enviar e não pode mais ser editado.' using errcode = '22023';
  end if;
  if v_rev is distinct from p_expected_revision then
    raise exception 'O disparo foi alterado por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  if p_group_ids is null or cardinality(p_group_ids) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(p_group_ids) gid) <> cardinality(p_group_ids) then
    raise exception 'Grupo repetido no disparo.' using errcode = '22023';
  end if;
  if p_scheduled_at is null or p_scheduled_at < now() + interval '2 minutes'
     or p_scheduled_at > now() + interval '60 days' then
    raise exception 'O horário precisa ser de 2 minutos a 60 dias a partir de agora.' using errcode = '22023';
  end if;
  if p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  if p_media_asset_id is not null then
    v_type := manywolf.wa_group_media_check(v_ws, p_media_asset_id, v_text);
  end if;

  update manywolf.wa_group_broadcasts b
  set scheduled_at = p_scheduled_at, text = v_text, mention_all = coalesce(v_text ~* '@todos', false),
      media_asset_id = p_media_asset_id, group_count = cardinality(p_group_ids), started_at = null,
      revision = b.revision + 1, updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws
  returning b.revision into v_rev;
  -- trava 4: envios (nenhum saiu: as partes são refeitas; a FK trava os grupos em key share: trava 5)
  delete from manywolf.wa_group_broadcast_sends s where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select v_ws, p_broadcast_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_type is null then array['text']
                         when v_type = 'audio' and v_text is not null then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_rev;
end
$$;

commit;
