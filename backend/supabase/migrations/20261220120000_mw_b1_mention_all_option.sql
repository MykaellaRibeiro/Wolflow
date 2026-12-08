begin;

-- B1: "Marcar todos" passa a ser a opção sim/não p_mention_all (01-PRD R8, 03-FLUXO 8b), obrigatória na create e na
-- update; o mention_all vem só dela e o "@todos" no texto deixa de ter efeito. O envio é o @all nativo (mw-wa-worker:
-- mentionsAll e " @all" no fim do texto ou da legenda, se ainda não tiver "@all"; Evolution com o patch
-- infra/evolution). Com "Marcar todos" e o texto sem "@all", reserva 5 caracteres para o " @all" (texto até 4091,
-- legenda de imagem, vídeo ou PDF até 1019). Áudio sem texto com "Marcar todos" ganha a parte text (o envio manda só
-- "@all"). Corpos da create da B4.2e2 (20261109120000:148-233) e da update da B4.2e5 (20261126120000:25-109) com só
-- isso mudado. Assinatura nova (p_mention_all antes do p_media_asset_id, que tem default): drop e create, sem overload;
-- mesmos atributos e grants. Disparos já criados: o mention_all fica como está.

-- a) guarda: uma versão de cada, com a assinatura e o corpo de antes (md5 do prosrc com CRLF em LF)
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'create_wa_group_broadcast') <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'create_wa_group_broadcast'
                      and pg_catalog.pg_get_function_identity_arguments(p.oid)
                        = 'p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[], '
                          || 'p_scheduled_at timestamp with time zone, p_text text, p_media_asset_id uuid'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '37ea7f87e4b94518369935e77ac02340')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast'
                      and pg_catalog.pg_get_function_identity_arguments(p.oid)
                        = 'p_broadcast_id uuid, p_expected_revision integer, p_group_ids uuid[], '
                          || 'p_scheduled_at timestamp with time zone, p_text text, p_media_asset_id uuid'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ee715fbb0c78e08162741b05e8f8c642') then
    raise exception 'A create ou a update de disparo no banco não é a esperada (B4.2e2 e B4.2e5); nada foi aplicado.';
  end if;
end
$$;

-- b) criar disparo (admin e editor), com o "Marcar todos" vindo do p_mention_all
drop function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, uuid);

create function manywolf.create_wa_group_broadcast(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text, p_mention_all boolean, p_media_asset_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_live constant int := 20;
  v_status text;
  v_phone text;
  v_id uuid;
  v_n int;
  v_text text;
  v_type text;
  v_reserve boolean;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- trava 1: workspace (o limite de disparos vivos)
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || p_workspace_id::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_status, v_phone
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null
  for update;
  if not found then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_ids is not null and exists (
       select 1 from unnest(p_group_ids) gid
       where gid is null or not exists (select 1 from manywolf.wa_groups g
         where g.id = gid and g.wa_account_id = p_wa_account_id and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_media_asset_id is not null and not exists (select 1 from manywolf.flow_assets a
       where a.id = p_media_asset_id and a.workspace_id = p_workspace_id) then
    raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if v_status <> 'connected' or v_phone is null then
    raise exception 'Conecte o número antes de agendar o disparo.' using errcode = '22023';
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
  if p_mention_all is null then
    raise exception 'Informe se é para marcar todos.' using errcode = '22023';
  end if;
  if p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  -- B1: o envio acrescenta " @all" (5 caracteres) quando o texto ainda não tem "@all"
  v_reserve := p_mention_all and v_text is not null and strpos(v_text, '@all') = 0;
  if v_reserve and char_length(v_text) > 4091 then
    raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
      using errcode = '22023';
  end if;
  if p_media_asset_id is not null then
    v_type := manywolf.wa_group_media_check(p_workspace_id, p_media_asset_id, v_text);
    if v_reserve and v_type <> 'audio' and char_length(v_text) > 1019 then
      raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
        'acrescenta " @all" no fim).' using errcode = '22023';
    end if;
  end if;
  select count(*) into v_n from manywolf.wa_group_broadcasts b
  where b.workspace_id = p_workspace_id and b.status in ('scheduled', 'sending', 'paused');
  if v_n >= c_max_live then
    raise exception 'Este workspace já tem 20 disparos agendados, pausados ou em envio.' using errcode = '22023';
  end if;

  -- trava 3: disparo (novo)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, mention_all,
    media_asset_id, group_count, created_by, created_by_email)
  values (p_workspace_id, p_wa_account_id, v_phone, p_scheduled_at, v_text, p_mention_all,
    p_media_asset_id, cardinality(p_group_ids), auth.uid(), (select u.email from auth.users u where u.id = auth.uid()))
  returning id into v_id;
  -- trava 4: envios (a FK trava os grupos em key share: trava 5). Partes: sem mídia, text; imagem, vídeo e PDF, media;
  -- áudio, media e text (se houver texto ou "Marcar todos")
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select p_workspace_id, v_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_type is null then array['text']
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_id;
end
$$;

-- c) editar disparo (admin e editor), com o "Marcar todos" vindo do p_mention_all e as regras da create
drop function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, uuid);

create function manywolf.update_wa_group_broadcast(p_broadcast_id uuid, p_expected_revision int, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text, p_mention_all boolean, p_media_asset_id uuid default null)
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
  v_reserve boolean;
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
  if p_mention_all is null then
    raise exception 'Informe se é para marcar todos.' using errcode = '22023';
  end if;
  if p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  -- B1: o envio acrescenta " @all" (5 caracteres) quando o texto ainda não tem "@all"
  v_reserve := p_mention_all and v_text is not null and strpos(v_text, '@all') = 0;
  if v_reserve and char_length(v_text) > 4091 then
    raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
      using errcode = '22023';
  end if;
  if p_media_asset_id is not null then
    v_type := manywolf.wa_group_media_check(v_ws, p_media_asset_id, v_text);
    if v_reserve and v_type <> 'audio' and char_length(v_text) > 1019 then
      raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
        'acrescenta " @all" no fim).' using errcode = '22023';
    end if;
  end if;

  update manywolf.wa_group_broadcasts b
  set scheduled_at = p_scheduled_at, text = v_text, mention_all = p_mention_all,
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
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_rev;
end
$$;

-- d) permissões: as mesmas de antes (front para authenticated; ninguém mais)
revoke execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid)
  from public, anon;
revoke execute on function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid)
  from public, anon;
grant execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid)
  to authenticated;
grant execute on function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid)
  to authenticated;

commit;
