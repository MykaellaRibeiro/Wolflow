begin;

-- B9b: enquete no disparo avulso (06-PLANO B9b; decisões da dona de 26/10). O envio não muda: o claim da B9 já devolve
-- a enquete de qualquer disparo e o mw-wa-worker a manda pelo sendPoll.
-- - create e update ganham p_poll_question, p_poll_options e p_poll_multi, com default e no fim (drop e create, como a
--   B1; mesmos grants). Enquete: as regras da etapa de campanha (wa_group_poll_problem: pergunta de 1 a 255, de 2 a 10
--   opções de até 100 caracteres, sem repetir), sem texto nem arquivo; partes pela wa_group_step_parts (poll, e text
--   "@all" logo depois com "Marcar todos").
-- - update sem os 3 campos novos (todos nulos, o chamador de antes): a enquete do disparo fica como está. Para tirar a
--   enquete, o front manda p_poll_multi (true ou false) com a pergunta e as opções nulas.
-- - get_wa_group_broadcast: o corpo da B4.2e3 com poll_question, poll_options e poll_multi e, na enquete, votos
--   [{opcao, total}] na ordem das opções somados nos grupos, votantes e leitura "ativa", como o wa_group_campaign_report
--   (B9v); sem enquete, votos, votantes e leitura null. Quem votou nunca aparece.
-- Corpos de antes: create da B1 (20261220120000:39-138), update da B9 (20261228120000:982-1083), get da B4.2e3
-- (20261113120000:137-176).

-- a) guarda: uma versão de cada, com o corpo de antes (md5 de pg_get_functiondef com CRLF em LF)
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('create_wa_group_broadcast', 'update_wa_group_broadcast', 'get_wa_group_broadcast')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and (p.proname, md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))) in (
             ('create_wa_group_broadcast', 'b996b3daeef90c8eb184a42f61d112d3'),
             ('update_wa_group_broadcast', 'a667e1949105b0303322d98b3a953021'),
             ('get_wa_group_broadcast', 'df59be78aa18faf3bdb414bb253c3ce2'))) <> 3 then
    raise exception 'A B9b já foi aplicada, ou a create, a update ou o get do disparo em grupo não estão como a B9 deixou; nada foi aplicado.';
  end if;
end
$$;

-- b) criar disparo (admin e editor), com a enquete
drop function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid);

create function manywolf.create_wa_group_broadcast(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text, p_mention_all boolean, p_media_asset_id uuid default null,
  p_poll_question text default null, p_poll_options text[] default null, p_poll_multi boolean default null)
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
  v_poll boolean := p_poll_question is not null or p_poll_options is not null;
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
  -- B9b: enquete com as regras da etapa de campanha, sem texto nem arquivo
  if v_poll and manywolf.wa_group_poll_problem(p_poll_question, p_poll_options) is not null then
    raise exception 'A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.'
      using errcode = '22023';
  end if;
  if v_poll and (p_media_asset_id is not null or btrim(coalesce(p_text, '')) <> '') then
    raise exception 'A enquete vai sem texto e sem arquivo.' using errcode = '22023';
  end if;
  if not v_poll and p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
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
    media_asset_id, poll_question, poll_options, poll_multi, group_count, created_by, created_by_email)
  values (p_workspace_id, p_wa_account_id, v_phone, p_scheduled_at, v_text, p_mention_all,
    p_media_asset_id, case when v_poll then p_poll_question end, case when v_poll then p_poll_options end,
    v_poll and coalesce(p_poll_multi, false), cardinality(p_group_ids), auth.uid(),
    (select u.email from auth.users u where u.id = auth.uid()))
  returning id into v_id;
  -- trava 4: envios (a FK trava os grupos em key share: trava 5). Partes: sem mídia, text; imagem, vídeo e PDF, media;
  -- áudio, media e text (se houver texto ou "Marcar todos"); enquete, poll e text (se "Marcar todos")
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select p_workspace_id, v_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_poll then manywolf.wa_group_step_parts('poll', false, p_mention_all)
                         when v_type is null then array['text']
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_id;
end
$$;

-- c) editar disparo (admin e editor), com a enquete; sem os 3 campos novos, a enquete do disparo fica
drop function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid);

create function manywolf.update_wa_group_broadcast(p_broadcast_id uuid, p_expected_revision int, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text, p_mention_all boolean, p_media_asset_id uuid default null,
  p_poll_question text default null, p_poll_options text[] default null, p_poll_multi boolean default null)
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
  v_question text;
  v_options text[];
  v_multi boolean;
  v_poll boolean;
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
  if manywolf.is_wa_group_campaign_broadcast(p_broadcast_id) then
    raise exception 'Este disparo é de uma campanha. Controle pela campanha.' using errcode = '22023';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status, b.revision, b.poll_question, b.poll_options, b.poll_multi
  into v_status, v_rev, v_question, v_options, v_multi
  from manywolf.wa_group_broadcasts b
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
  -- B9b: sem os 3 campos da enquete (o chamador de antes), a enquete do disparo fica como está
  if p_poll_question is not null or p_poll_options is not null or p_poll_multi is not null then
    v_question := p_poll_question;
    v_options := p_poll_options;
    v_multi := coalesce(p_poll_multi, false);
  end if;
  v_poll := v_question is not null or v_options is not null;
  if v_poll and manywolf.wa_group_poll_problem(v_question, v_options) is not null then
    raise exception 'A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.'
      using errcode = '22023';
  end if;
  if v_poll and (p_media_asset_id is not null or btrim(coalesce(p_text, '')) <> '') then
    raise exception 'A enquete vai sem texto e sem arquivo.' using errcode = '22023';
  end if;
  if not v_poll and p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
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
      media_asset_id = p_media_asset_id, poll_question = case when v_poll then v_question end,
      poll_options = case when v_poll then v_options end, poll_multi = v_poll and coalesce(v_multi, false),
      group_count = cardinality(p_group_ids), started_at = null, revision = b.revision + 1, updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws
  returning b.revision into v_rev;
  -- trava 4: envios (nenhum saiu: as partes são refeitas; a FK trava os grupos em key share: trava 5)
  delete from manywolf.wa_group_broadcast_sends s where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select v_ws, p_broadcast_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_poll then manywolf.wa_group_step_parts('poll', false, p_mention_all)
                         when v_type is null then array['text']
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_rev;
end
$$;

-- d) detalhe de um disparo (todo membro): o corpo da B4.2e3 com a enquete e, nela, votos por opção, votantes e
-- leitura "ativa" (como o wa_group_campaign_report); sem enquete, null. Fora do workspace, inexistente ou nulo: P0002
create or replace function manywolf.get_wa_group_broadcast(p_broadcast_id uuid)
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
  v_votes jsonb;
  v_voters int;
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
  -- B9b: votos da enquete, só deste disparo (o voto retirado não conta)
  if v_b.poll_question is not null then
    select coalesce(jsonb_agg(jsonb_build_object('opcao', o.opt, 'total', (
        select count(*) from manywolf.wa_group_poll_votes v
        where v.broadcast_id = v_b.id and v.workspace_id = v_b.workspace_id and o.opt = any (v.options))::int)
      order by o.ord), '[]'::jsonb)
    into v_votes
    from unnest(v_b.poll_options) with ordinality o(opt, ord);
    select count(*)::int into v_voters from manywolf.wa_group_poll_votes v
    where v.broadcast_id = v_b.id and v.workspace_id = v_b.workspace_id and cardinality(v.options) > 0;
  end if;
  return jsonb_build_object('id', v_b.id, 'workspace_id', v_b.workspace_id, 'wa_account_id', v_b.wa_account_id,
    'status', v_b.status, 'pause_reason', v_b.pause_reason, 'failed_reason', v_b.failed_reason,
    'scheduled_at', v_b.scheduled_at, 'started_at', v_b.started_at, 'finished_at', v_b.finished_at,
    'canceled_at', v_b.canceled_at, 'text', v_b.text, 'mention_all', v_b.mention_all, 'media', v_media,
    'poll_question', v_b.poll_question, 'poll_options', v_b.poll_options, 'poll_multi', v_b.poll_multi,
    'votos', v_votes, 'votantes', v_voters,
    'leitura', case when v_b.poll_question is not null then 'ativa' end,
    'group_count', v_b.group_count, 'revision', v_b.revision, 'created_by', v_b.created_by,
    'created_at', v_b.created_at, 'updated_at', v_b.updated_at, 'groups', v_groups);
end
$$;

-- e) permissões: as mesmas de antes (front para authenticated; ninguém mais); o get mantém as dele
revoke execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid,
  text, text[], boolean) from public, anon;
revoke execute on function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid,
  text, text[], boolean) from public, anon;
grant execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid,
  text, text[], boolean) to authenticated;
grant execute on function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid,
  text, text[], boolean) to authenticated;

commit;
