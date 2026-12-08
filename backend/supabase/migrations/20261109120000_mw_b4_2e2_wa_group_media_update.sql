begin;

-- B4.2e2: disparo em grupo, parte 2 (só banco; desenho em docs/design/B4.2-grupos-whatsapp.md seções 3.2, 4.3, 6 e 7,
-- divisão da B4.2e em docs/pendencias-tecnicas.md, seção B4.2e1, item a). Plano aprovado em 14/10:
-- - mídia pela flow_assets (a mesma da B3.20: upload, confirmação, dedupe e cota de 1 GB pela mw-flow-asset), no lugar
--   do bucket mw-wa-media e da Edge mw-wa-media-upload do desenho (a B4.2f deixa de existir). O disparo guarda só
--   media_asset_id, sem FK (a FK criaria gatilhos dentro da flow_assets); create, update e claim conferem o arquivo.
--   Nenhum caminho da API apaga flow_assets (20261019120000:17-18); a limpeza de arquivos velhos (L.36) terá de
--   respeitar quem usa o arquivo num disparo.
-- - Aceito no WhatsApp (tabela de mídia da Meta; a Evolution não fixa limite), dentro do que a flow_assets aceita, em
--   bytes decimais: imagem png e jpeg até 5000000; vídeo mp4 até 16000000; áudio aac e m4a (audio/mp4) até
--   16000000; PDF (kind file) como documento até 16000000; legenda de imagem, vídeo e PDF até 1024 caracteres.
-- - Partes por tipo: sem mídia, text; imagem, vídeo e PDF, só media (o texto vai na legenda, opcional); áudio, media e
--   depois text (texto opcional, até 4096). O texto só pode faltar com mídia.
-- - create_wa_group_broadcast ganha p_media_asset_id (drop e create, uma versão só, mesmos grants).
-- - update_wa_group_broadcast (front): só scheduled ou paused e nenhuma parte em sending, sent ou unknown; revision
--   como na email_templates e conflito como na publish_flow_version (40001); refaz as partes e zera started_at.
-- - release_wa_group_send (worker): a parte que não saiu volta a pending (canceled, se o disparo foi cancelado), sem
--   furar o teto (desconta só o que foi contado no mesmo dia) nem o intervalo (group_send_next_at nunca volta; no 429,
--   pelo menos agora + 5 min); account_disconnected e provider_error pausam.
-- - claim_wa_group_send: a parte media antes da text; a mídia no retorno (sem get_wa_send_media); arquivo que não
--   serve mais pausa o disparo (media_invalid) sem marcar nada.
-- - apply_wa_group_send_outcome: failed media_invalid pausa o disparo (media_invalid).

-- a) guarda: as 3 funções trocadas são as da B4.2e1 (20261028120000), uma versão de cada, corpo pelo md5 do prosrc com
-- CRLF convertido em LF; nada desta parte existe
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('create_wa_group_broadcast', 'claim_wa_group_send', 'apply_wa_group_send_outcome')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and ((p.proname = 'create_wa_group_broadcast'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_wa_account_id uuid, '
                   || 'p_group_ids uuid[], p_scheduled_at timestamp with time zone, p_text text'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '756a3c1c37573dd55a5e921e8a5eb598')
             or (p.proname = 'claim_wa_group_send'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid)
                   = 'p_wa_account_id uuid, p_job_id bigint, p_claim_token uuid'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'a16585b7dc38ddd1e9c5b67afd1212eb')
             or (p.proname = 'apply_wa_group_send_outcome'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_send_id bigint, p_attempt_token uuid, '
                   || 'p_outcome text, p_provider_message_id text, p_error_code text, p_error_detail text'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '2ba0e7cb8933c1c01e334b730919c770'))) <> 3
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('update_wa_group_broadcast', 'release_wa_group_send', 'wa_group_media_type',
                    'wa_group_media_problem', 'wa_group_media_check'))
     or exists (select 1 from information_schema.columns c
                where c.table_schema = 'manywolf' and c.table_name = 'wa_group_broadcasts'
                  and c.column_name in ('media_asset_id', 'revision')) then
    raise exception 'A B4.2e1 no banco não é a esperada, ou a B4.2e2 já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- b) disparo: arquivo (sem FK) e revisão; o texto pode faltar só com mídia
alter table manywolf.wa_group_broadcasts
  add column media_asset_id uuid,
  add column revision int not null default 1,
  alter column text drop not null,
  drop constraint wa_group_broadcasts_text_check,
  add constraint wa_group_broadcasts_text_check
    check (text is null or (char_length(text) between 1 and 4096 and btrim(text) <> '')),
  add constraint wa_group_broadcasts_content_check check (text is not null or media_asset_id is not null),
  add constraint wa_group_broadcasts_revision_check check (revision >= 1);
grant select (media_asset_id, revision) on manywolf.wa_group_broadcasts to authenticated;

-- c) tipo no WhatsApp para o par (kind, mime) da flow_assets; nulo = o WhatsApp não aceita
create function manywolf.wa_group_media_type(p_kind text, p_mime text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_kind || ':' || p_mime
    when 'image:image/png' then 'image'
    when 'image:image/jpeg' then 'image'
    when 'video:video/mp4' then 'video'
    when 'audio:audio/aac' then 'audio'
    when 'audio:audio/mp4' then 'audio'
    when 'file:application/pdf' then 'document'
  end
$$;

-- d) o que impede o arquivo de sair num disparo: nulo (pode sair), missing (não existe no workspace), not_uploaded,
-- type ou size
create function manywolf.wa_group_media_problem(p_workspace_id uuid, p_asset_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when a.id is null then 'missing'
    when a.uploaded_at is null then 'not_uploaded'
    when manywolf.wa_group_media_type(a.kind, a.mime) is null then 'type'
    when a.size_bytes > case manywolf.wa_group_media_type(a.kind, a.mime) when 'image' then 5000000 else 16000000 end
      then 'size'
  end
  from (select 1) one
  left join manywolf.flow_assets a on a.id = p_asset_id and a.workspace_id = p_workspace_id
$$;

-- e) 22023 do arquivo e da legenda para create e update (o P0002 do arquivo de fora vem antes, no chamador); devolve
-- o tipo no WhatsApp
create function manywolf.wa_group_media_check(p_workspace_id uuid, p_asset_id uuid, p_text text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_problem text := manywolf.wa_group_media_problem(p_workspace_id, p_asset_id);
  v_type text;
begin
  if v_problem = 'missing' then
    raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
  end if;
  if v_problem = 'not_uploaded' then
    raise exception 'O arquivo ainda não terminou de enviar.' using errcode = '22023';
  end if;
  if v_problem = 'type' then
    raise exception 'Use imagem PNG ou JPG, vídeo MP4, áudio AAC ou M4A, ou PDF.' using errcode = '22023';
  end if;
  if v_problem = 'size' then
    raise exception 'A imagem pode ter até 5 MB; vídeo, áudio e PDF, até 16 MB.' using errcode = '22023';
  end if;
  select manywolf.wa_group_media_type(a.kind, a.mime) into v_type
  from manywolf.flow_assets a where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  if v_type <> 'audio' and char_length(p_text) > 1024 then
    raise exception 'Com imagem, vídeo ou PDF, o texto pode ter até 1024 caracteres.' using errcode = '22023';
  end if;
  return v_type;
end
$$;

-- f) criar disparo (admin e editor). Texto de 1 a 4096 sem mídia; com mídia, opcional (vazio vira nulo) e até 1024
-- na legenda de imagem, vídeo e PDF; 1 a 50 grupos da conta, sem repetir; horário de agora + 2 min a agora + 60 dias;
-- conta connected; até 20 disparos vivos no workspace (contados com o lock do workspace). mention_all quando o texto
-- tem @todos (sem diferenciar maiúscula); o texto sai como foi escrito
drop function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text);

create function manywolf.create_wa_group_broadcast(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text, p_media_asset_id uuid default null)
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
  if p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  if p_media_asset_id is not null then
    v_type := manywolf.wa_group_media_check(p_workspace_id, p_media_asset_id, v_text);
  end if;
  select count(*) into v_n from manywolf.wa_group_broadcasts b
  where b.workspace_id = p_workspace_id and b.status in ('scheduled', 'sending', 'paused');
  if v_n >= c_max_live then
    raise exception 'Este workspace já tem 20 disparos agendados, pausados ou em envio.' using errcode = '22023';
  end if;

  -- trava 3: disparo (novo)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, mention_all,
    media_asset_id, group_count, created_by, created_by_email)
  values (p_workspace_id, p_wa_account_id, v_phone, p_scheduled_at, v_text, coalesce(v_text ~* '@todos', false),
    p_media_asset_id, cardinality(p_group_ids), auth.uid(), (select u.email from auth.users u where u.id = auth.uid()))
  returning id into v_id;
  -- trava 4: envios (a FK trava os grupos em key share: trava 5). Partes: sem mídia, text; imagem, vídeo e PDF, media;
  -- áudio, media e text (se houver texto)
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select p_workspace_id, v_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_type is null then array['text']
                         when v_type = 'audio' and v_text is not null then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_id;
end
$$;

-- g) editar disparo (admin e editor): grupos, horário, texto e arquivo (a conta não muda), com as regras da create.
-- Só scheduled ou paused e nenhuma parte em sending, sent ou unknown (nada saiu nem está saindo; failed e skipped não
-- saíram). p_expected_revision é a revision lida pelo front: outra = alguém editou no meio (40001). Mantém o status
-- (pausado continua pausado), zera started_at (o horário novo vale no resume), refaz as partes e devolve a revision nova
create function manywolf.update_wa_group_broadcast(p_broadcast_id uuid, p_expected_revision int, p_group_ids uuid[],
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
    raise exception 'O disparo foi alterado por outra pessoa. Recarregue.' using errcode = '40001';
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

-- h) worker: pega o próximo grupo da conta, numa transação com as travas na ordem. Confere o dono do job
-- (wa_group_send, running, claim_token); gate closed não envia; conta fora de connected pausa os disparos sending
-- (account_disconnected); número diferente do sender_phone pausa o disparo (number_changed); arquivo que não serve
-- mais (sumiu, não enviado, tipo ou tamanho fora do WhatsApp) pausa o disparo (media_invalid); antes de
-- group_send_next_at espera; teto de 200 por dia no fuso do workspace (virada do dia zera; estourou, o próximo envio fica
-- para 00:00 do dia seguinte nesse fuso). Grupo a grupo (disparo mais antigo por scheduled_at, depois position): com o
-- gate test, nome fora de "MW teste" vira skipped (out_of_filter); número que não é membro, skipped (not_member);
-- grupo só de admin sem o número admin, skipped (not_admin); skipped não conta no teto. O grupo escolhido tem as partes
-- marcadas sending com attempt_token novo (commitado antes do HTTP), soma no teto e sorteia o próximo de 60 a 180 s.
-- Devolve as partes na ordem de envio (media antes de text) e a mídia (tipo no WhatsApp, mime, nome, bucket e path
-- para a URL assinada) ou nulo
create or replace function manywolf.claim_wa_group_send(p_wa_account_id uuid, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_test_prefix constant text := 'MW teste';
  c_daily_limit constant int := 200;
  v_gate text;
  v_ws uuid;
  v_status text;
  v_phone text;
  v_next timestamptz;
  v_day date;
  v_count int;
  v_tz text;
  v_today date;
  v_send record;
  v_group record;
  v_media jsonb;
  v_token uuid;
  v_parts jsonb;
  v_n int;
begin
  if not exists (select 1 from manywolf.jobs j
                 where j.id = p_job_id and j.kind = 'wa_group_send' and j.status = 'running'
                   and j.claim_token = p_claim_token and j.payload->>'wa_account_id' = p_wa_account_id::text) then
    return jsonb_build_object('result', 'not_owner');
  end if;
  select g.mode into v_gate from manywolf.wa_group_send_gate g where g.id;
  if v_gate is distinct from 'test' and v_gate is distinct from 'open' then
    return jsonb_build_object('result', 'gate_closed');
  end if;

  -- trava 2: conta, for update
  select a.workspace_id, a.status, a.phone, a.group_send_next_at, a.group_send_day, a.group_send_count, w.timezone
  into v_ws, v_status, v_phone, v_next, v_day, v_count, v_tz
  from manywolf.wa_accounts a
  join manywolf.workspaces w on w.id = a.workspace_id
  where a.id = p_wa_account_id and a.removed_at is null
  for update of a;
  if v_ws is null then
    return jsonb_build_object('result', 'no_account');
  end if;
  if v_status <> 'connected' then
    -- trava 3: disparos
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'account_disconnected', updated_at = now()
    where b.wa_account_id = p_wa_account_id and b.workspace_id = v_ws and b.status = 'sending';
    return jsonb_build_object('result', 'account_disconnected');
  end if;
  if v_next is not null and v_next > now() then
    return jsonb_build_object('result', 'wait', 'next_at', v_next);
  end if;
  v_today := (now() at time zone v_tz)::date;
  if v_day is distinct from v_today then
    v_count := 0;
    update manywolf.wa_accounts a set group_send_day = v_today, group_send_count = 0
    where a.id = p_wa_account_id and a.workspace_id = v_ws;
  end if;
  if v_count >= c_daily_limit then
    v_next := (v_today + 1)::timestamp at time zone v_tz;
    update manywolf.wa_accounts a set group_send_next_at = v_next where a.id = p_wa_account_id and a.workspace_id = v_ws;
    return jsonb_build_object('result', 'daily_limit', 'next_at', v_next);
  end if;

  loop
    -- trava 3: disparo (o mais antigo com pending), depois trava 4: envios
    select s.broadcast_id, s.group_id, s.position, b.sender_phone, b.text, b.mention_all, b.media_asset_id into v_send
    from manywolf.wa_group_broadcasts b
    join manywolf.wa_group_broadcast_sends s on s.broadcast_id = b.id and s.status = 'pending'
    where b.wa_account_id = p_wa_account_id and b.workspace_id = v_ws and b.status = 'sending'
    order by b.scheduled_at, b.id, s.position, s.id
    limit 1;
    if not found then
      return jsonb_build_object('result', 'empty');
    end if;
    perform 1 from manywolf.wa_group_broadcasts b where b.id = v_send.broadcast_id and b.status = 'sending' for update;
    if not found then
      continue;
    end if;
    if v_send.sender_phone is distinct from v_phone then
      update manywolf.wa_group_broadcasts b
      set status = 'paused', pause_reason = 'number_changed', updated_at = now()
      where b.id = v_send.broadcast_id;
      continue;
    end if;
    v_media := null;
    if v_send.media_asset_id is not null then
      if manywolf.wa_group_media_problem(v_ws, v_send.media_asset_id) is not null then
        update manywolf.wa_group_broadcasts b
        set status = 'paused', pause_reason = 'media_invalid', updated_at = now()
        where b.id = v_send.broadcast_id;
        continue;
      end if;
      select jsonb_build_object('type', manywolf.wa_group_media_type(a.kind, a.mime), 'mime', a.mime,
        'file_name', a.original_name, 'bucket', 'mw-flow-assets', 'path', a.path) into v_media
      from manywolf.flow_assets a where a.id = v_send.media_asset_id and a.workspace_id = v_ws;
    end if;
    perform 1 from manywolf.wa_group_broadcast_sends s
    where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending' for update;
    -- trava 5: grupo
    select g.group_jid, g.subject, g.self_is_member, g.self_is_admin, g.announce into v_group
    from manywolf.wa_groups g where g.id = v_send.group_id and g.workspace_id = v_ws for share;
    if v_gate = 'test' and (v_group.subject is null or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix)
       or v_group.self_is_member is not true
       or (v_group.announce is true and v_group.self_is_admin is not true) then
      update manywolf.wa_group_broadcast_sends s
      set status = 'skipped', updated_at = now(),
          error_code = case
            when v_gate = 'test' and (v_group.subject is null
              or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix) then 'out_of_filter'
            when v_group.self_is_member is not true then 'not_member'
            else 'not_admin' end
      where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending';
      perform manywolf.finish_wa_group_broadcast_if_done(v_send.broadcast_id);
      continue;
    end if;

    v_token := gen_random_uuid();
    with marked as (
      update manywolf.wa_group_broadcast_sends s
      set status = 'sending', attempt_token = v_token, sending_at = now(), updated_at = now()
      where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending'
      returning s.id, s.part
    )
    select jsonb_agg(jsonb_build_object('send_id', m.id, 'part', m.part) order by m.part = 'text'), count(*)::int
    into v_parts, v_n from marked m;
    v_next := now() + make_interval(secs => 60 + floor(random() * 121)::int);
    update manywolf.wa_accounts a
    set group_send_next_at = v_next, group_send_count = v_count + v_n
    where a.id = p_wa_account_id and a.workspace_id = v_ws;
    return jsonb_build_object('result', 'claimed', 'broadcast_id', v_send.broadcast_id, 'group_id', v_send.group_id,
      'group_jid', v_group.group_jid, 'text', v_send.text, 'mention_all', v_send.mention_all, 'media', v_media,
      'attempt_token', v_token, 'parts', v_parts, 'next_at', v_next);
  end loop;
end
$$;

-- i) worker: resultado de uma parte, só de quem tem o attempt_token e com a parte em sending (senão not_owner).
-- sent grava sent_at e provider_message_id; failed e unknown gravam o código (lista fechada) e o detalhe técnico
-- (oculto); failed com not_member ou not_admin desliga self_is_member ou self_is_admin do grupo; failed com
-- media_invalid pausa o disparo (os outros grupos falhariam igual; o usuário troca o arquivo e retoma). Disparo sem
-- pending nem sending vai a done
create or replace function manywolf.apply_wa_group_send_outcome(p_send_id bigint, p_attempt_token uuid, p_outcome text,
  p_provider_message_id text, p_error_code text, p_error_detail text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_broadcast uuid;
  v_group uuid;
  v_status text;
  v_token uuid;
begin
  if p_outcome is null or p_outcome not in ('sent', 'failed', 'unknown')
     or (p_outcome = 'sent' and p_error_code is not null)
     or (p_outcome <> 'sent' and (p_error_code is null or p_error_code not in ('not_member', 'not_admin',
       'media_invalid', 'account_disconnected', 'provider_error', 'not_confirmed'))) then
    raise exception 'apply_wa_group_send_outcome: resultado sent, failed ou unknown com código da lista'
      using errcode = '22023';
  end if;
  select s.workspace_id, b.wa_account_id, s.broadcast_id, s.group_id into v_ws, v_acc, v_broadcast, v_group
  from manywolf.wa_group_broadcast_sends s join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id
  where s.id = p_send_id;
  if v_ws is null then
    return 'not_owner';
  end if;
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  perform 1 from manywolf.wa_group_broadcasts b where b.id = v_broadcast and b.workspace_id = v_ws for update;
  -- trava 4: envio
  select s.status, s.attempt_token into v_status, v_token
  from manywolf.wa_group_broadcast_sends s where s.id = p_send_id and s.workspace_id = v_ws for update;
  if v_status <> 'sending' or v_token is distinct from p_attempt_token or p_attempt_token is null then
    return 'not_owner';
  end if;
  update manywolf.wa_group_broadcast_sends s
  set status = p_outcome, sent_at = case when p_outcome = 'sent' then now() end,
      provider_message_id = case when p_outcome = 'sent' then left(p_provider_message_id, 200) end,
      error_code = p_error_code, error_detail = left(p_error_detail, 500), updated_at = now()
  where s.id = p_send_id and s.workspace_id = v_ws;
  -- trava 5: grupo
  if p_outcome = 'failed' and p_error_code = 'not_member' then
    update manywolf.wa_groups g set self_is_member = false, self_is_admin = false, updated_at = now()
    where g.id = v_group and g.workspace_id = v_ws;
  elsif p_outcome = 'failed' and p_error_code = 'not_admin' then
    update manywolf.wa_groups g set self_is_admin = false, updated_at = now()
    where g.id = v_group and g.workspace_id = v_ws;
  end if;
  if p_outcome = 'failed' and p_error_code = 'media_invalid' then
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'media_invalid', updated_at = now()
    where b.id = v_broadcast and b.workspace_id = v_ws and b.status = 'sending';
  end if;
  perform manywolf.finish_wa_group_broadcast_if_done(v_broadcast);
  return p_outcome;
end
$$;

-- j) worker: devolve as partes de um claim que não saíram (a chamada de envio não foi feita, ou voltou 429), só de
-- quem tem o attempt_token e com as partes em sending (senão not_owner). Todas as partes do grupo com esse token e
-- ainda em sending voltam a pending (canceled, se o disparo foi cancelado no meio). Teto: desconta as partes devolvidas
-- só se o claim as contou no dia gravado na conta. Intervalo: group_send_next_at nunca volta; rate_limited (429) leva a
-- pelo menos agora + 5 min. Motivos: retry (a Evolution falhou antes do envio; o job tenta de novo), rate_limited,
-- account_disconnected (connectionState fora de open: pausa os disparos sending da conta) e provider_error (as
-- tentativas acabaram: pausa o disparo). Devolve released, canceled ou not_owner
create function manywolf.release_wa_group_send(p_send_id bigint, p_attempt_token uuid, p_reason text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_broadcast uuid;
  v_group uuid;
  v_day date;
  v_tz text;
  v_n int;
  v_sending_at timestamptz;
  v_owner boolean;
  v_bstatus text;
  v_final text;
begin
  if p_reason is null or p_reason not in ('retry', 'rate_limited', 'account_disconnected', 'provider_error') then
    raise exception 'release_wa_group_send: motivo retry, rate_limited, account_disconnected ou provider_error'
      using errcode = '22023';
  end if;
  select s.workspace_id, b.wa_account_id, s.broadcast_id, s.group_id into v_ws, v_acc, v_broadcast, v_group
  from manywolf.wa_group_broadcast_sends s join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id
  where s.id = p_send_id;
  if v_ws is null or p_attempt_token is null then
    return 'not_owner';
  end if;
  -- trava 2: conta, for update (quem muda envios da conta passa antes por ela: a leitura abaixo não muda até o fim)
  select a.group_send_day, w.timezone into v_day, v_tz
  from manywolf.wa_accounts a join manywolf.workspaces w on w.id = a.workspace_id
  where a.id = v_acc and a.workspace_id = v_ws
  for update of a;
  select count(*)::int, min(s.sending_at), bool_or(s.id = p_send_id) into v_n, v_sending_at, v_owner
  from manywolf.wa_group_broadcast_sends s
  where s.broadcast_id = v_broadcast and s.group_id = v_group and s.workspace_id = v_ws and s.status = 'sending'
    and s.attempt_token = p_attempt_token;
  if v_owner is not true then
    return 'not_owner';
  end if;
  -- trava 3: disparo
  select b.status into v_bstatus from manywolf.wa_group_broadcasts b
  where b.id = v_broadcast and b.workspace_id = v_ws for update;
  if p_reason = 'account_disconnected' then
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'account_disconnected', updated_at = now()
    where b.wa_account_id = v_acc and b.workspace_id = v_ws and b.status = 'sending';
  elsif p_reason = 'provider_error' then
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'provider_error', updated_at = now()
    where b.id = v_broadcast and b.workspace_id = v_ws and b.status = 'sending';
  end if;
  v_final := case when v_bstatus in ('scheduled', 'sending', 'paused') then 'pending' else 'canceled' end;
  -- trava 4: envios
  update manywolf.wa_group_broadcast_sends s
  set status = v_final, attempt_token = null, sending_at = null,
      error_code = case when v_final = 'canceled' then 'canceled' end, updated_at = now()
  where s.broadcast_id = v_broadcast and s.group_id = v_group and s.workspace_id = v_ws and s.status = 'sending'
    and s.attempt_token = p_attempt_token;
  update manywolf.wa_accounts a
  set group_send_count = case when a.group_send_day = (v_sending_at at time zone v_tz)::date
                              then greatest(a.group_send_count - v_n, 0) else a.group_send_count end,
      group_send_next_at = case when p_reason = 'rate_limited'
                                then greatest(coalesce(a.group_send_next_at, now()), now() + interval '5 minutes')
                                else a.group_send_next_at end
  where a.id = v_acc and a.workspace_id = v_ws;
  return case when v_final = 'pending' then 'released' else 'canceled' end;
end
$$;

-- k) permissões: front para authenticated; worker só service_role; as internas para ninguém. A create recriada recebe
-- os grants da anterior; claim e outcome mantêm os seus (create or replace sem mudar a assinatura)
revoke execute on function manywolf.wa_group_media_type(text, text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_group_media_problem(uuid, uuid) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_group_media_check(uuid, uuid, text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, uuid)
  from public, anon;
revoke execute on function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, uuid)
  from public, anon;
revoke execute on function manywolf.release_wa_group_send(bigint, uuid, text) from public, anon, authenticated;
grant execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, uuid)
  to authenticated;
grant execute on function manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, uuid)
  to authenticated;
grant execute on function manywolf.release_wa_group_send(bigint, uuid, text) to service_role;

commit;
