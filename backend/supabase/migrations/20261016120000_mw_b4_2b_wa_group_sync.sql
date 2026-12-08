begin;

-- B4.2b: sincronização de grupos do WhatsApp (docs/design/B4.2-grupos-whatsapp.md, seções 3.1, 4.1 e 4.2; decisão 009).
-- Colunas novas de grupos e participantes; ingest_wa_event reescrita (membros base no groups.upsert, telefone do @lid
-- pelo participantsData, promote e demote, open enfileira perfil e sincronização); RPCs do mw-wa-worker (B4.2c) e
-- request_wa_group_sync para o front. Os avisos de mensagem enviada ficam na B4.2e e as colunas do disparo
-- (group_send_*) também. Membro base não ganha contato: só o telefone (contato nasce pela entrada, como na B4.1).
-- Os jobs novos (wa_group_sync, wa_group_members, wa_profile_fetch, wa_instance_cleanup) só são pegos pelo mw-wa-worker:
-- o mw-job-worker pega só os kinds do mapa dele (mw-job-worker/handlers.ts:58-70).

-- a) guarda: a ingest_wa_event do banco tem de ser a da B4.1 (20261002140000_mw_b4_1_wa_accounts.sql:240-467; nenhuma
-- migration depois a recriou). Corpo pelo md5 do prosrc com CRLF convertido em LF, como na B4.1b (20261005170000:11-53)
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_webhook_event_id bigint'
         and pg_catalog.pg_get_function_result(p.oid) = 'jsonb'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c6bd10c139bdbf5ee7216561ddf995d5') then
    raise exception 'A ingest_wa_event do banco não é a da B4.1 (20261002140000); nada foi aplicado.';
  end if;
  if exists (
       select 1 from pg_catalog.pg_attribute a
       where a.attrelid = 'manywolf.wa_groups'::regclass and a.attname = 'synced_at' and not a.attisdropped)
     or exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf'
         and p.proname in ('wa_participant_phone', 'wa_participant_is_admin', 'enqueue_wa_job', 'apply_wa_group_sync',
           'apply_wa_group_members', 'set_wa_profile_name', 'mark_wa_instance_deleted', 'enqueue_wa_maintenance',
           'request_wa_group_sync')) then
    raise exception 'A B4.2b já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- b) colunas. wa_accounts tem grant de select por coluna (20261002140000:553-555): evolution_deleted_at fica oculta.
-- wa_groups e wa_group_participants têm grant de tabela inteira (:556): as colunas novas ficam visíveis
alter table manywolf.wa_accounts add column evolution_deleted_at timestamptz;

alter table manywolf.wa_groups
  add column picture_url text,
  add column size int,
  add column announce boolean,
  add column self_is_member boolean,
  add column self_is_admin boolean,
  add column synced_at timestamptz,
  add column members_synced_at timestamptz,
  add constraint wa_groups_size_check check (size is null or size >= 0);

-- is_base: visto na sincronização ou no groups.upsert, sem linha em wa_group_events; nunca conta como entrada.
-- admin_event_at: hora do promote, demote ou snapshot que definiu is_admin; o mais velho processado depois não muda
alter table manywolf.wa_group_participants
  add column is_admin boolean not null default false,
  add column admin_event_at timestamptz,
  add column is_base boolean not null default false;

-- c) participante como vem da Evolution: jid em texto (versões antigas) ou objeto {id, phoneNumber, admin} (Baileys 7);
-- /group/participants traz isAdmin e isSuperAdmin. Telefone pelos dígitos do jid ou, no @lid, pelo phoneNumber
create function manywolf.wa_participant_phone(p_item jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    substring(case jsonb_typeof(p_item) when 'string' then p_item #>> '{}' when 'object' then p_item->>'id' end
      from '^([0-9]{8,15})(?::[0-9]+)?(?:@s\.whatsapp\.net)?$'),
    case when jsonb_typeof(p_item) = 'object'
      then substring(p_item->>'phoneNumber' from '^([0-9]{8,15})(?::[0-9]+)?(?:@s\.whatsapp\.net)?$') end)
$$;

create function manywolf.wa_participant_is_admin(p_item jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select jsonb_typeof(p_item) = 'object'
    and (coalesce(p_item->>'admin' in ('admin', 'superadmin'), false)
      or p_item->'isAdmin' = 'true'::jsonb or p_item->'isSuperAdmin' = 'true'::jsonb)
$$;

-- d) job de uma conta: um por janela (dedupe_key com o início da janela em UTC) e nenhum se já há um aberto com o mesmo
-- payload. A chave é conferida antes (a manutenção chama a cada 30 s: com a chave do dia já gravada, não varre jobs). O
-- lock serializa duas chamadas na virada da janela. true quando enfileirou
create function manywolf.enqueue_wa_job(p_workspace_id uuid, p_kind text, p_ref uuid, p_payload jsonb,
  p_window interval)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text := p_kind || ':' || p_ref::text || ':'
    || to_char(date_bin(p_window, now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI');
begin
  if exists (select 1 from manywolf.jobs j where j.dedupe_key = v_key) then
    return false;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_job:' || p_kind || ':' || p_ref::text, 0));
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select p_workspace_id, p_kind, p_payload, v_key
  where not exists (
    select 1 from manywolf.jobs j
    where j.kind = p_kind and j.status in ('pending', 'running') and j.payload = p_payload
  )
  on conflict (dedupe_key) do nothing;
  return found;
end
$$;

-- e) evento da Evolution. Igual à B4.1 (20261002140000:240-467) mais:
-- - open aplicado: limpa evolution_deleted_at e enfileira wa_profile_fetch e wa_group_sync (janela de 5 min);
-- - groups.upsert com participants: quem não está na tabela entra como base (sem evento e sem contato); quem está volta a
--   presente se o snapshot for mais novo que o último evento aplicado; is_admin do snapshot se não houver evento de
--   admin mais novo; o número da conta na lista define self_is_member e self_is_admin;
-- - group-participants.update: telefone do @lid também por participantsData[].jid.phoneNumber (evento 4734); promote
--   e demote mudam só is_admin (participante desconhecido entra como base), sem evento de entrada ou saída, e só se
--   forem mais novos que o último evento de admin (admin_event_at); add e remove aplicados do número da conta mudam
--   self_is_member (e remove tira self_is_admin)
create or replace function manywolf.ingest_wa_event(p_webhook_event_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_phone constant text := '^([0-9]{8,15})(?::[0-9]+)?(?:@s\.whatsapp\.net)?$';
  v_status text;
  v_done_reason text;
  v_logout_instance text;
  v_in_use text;
  v_payload jsonb;
  v_received_at timestamptz;
  v_event text;
  v_data jsonb;
  v_account_id uuid;
  v_workspace_id uuid;
  v_account_status text;
  v_account_phone text;
  v_status_event_at timestamptz;
  v_state text;
  v_phone text;
  v_contact_id uuid;
  v_group_id uuid;
  v_group_jid text;
  v_action text;
  v_item jsonb;
  v_jid text;
  v_is_admin boolean;
  v_self boolean;
  v_n int;
  v_result text := 'processed';
  v_reason text;
begin
  select e.status, e.reason, e.payload, e.received_at into v_status, v_done_reason, v_payload, v_received_at
  from manywolf.webhook_events e
  where e.id = p_webhook_event_id and e.provider = 'evolution'
  for update;

  if not found then
    return jsonb_build_object('result', 'not_found', 'reason', null);
  end if;
  if v_status in ('processed', 'ignored') then
    -- logout que falhou: o retry do job recebe a instância de novo enquanto a conta segue desconectada por este evento
    -- (reconectar pelo start_wa_connection ou outro evento de conexão trocam o status_event_at)
    if v_done_reason = 'number_in_use' then
      select a.evolution_instance into v_logout_instance
      from manywolf.wa_accounts a
      where a.provider = 'evolution' and a.evolution_instance = v_payload->>'instance'
        and a.status = 'disconnected' and a.status_event_at = v_received_at;
    end if;
    return jsonb_build_object('result', 'already_done', 'reason', v_done_reason, 'logout_instance', v_logout_instance);
  end if;

  v_event := v_payload->>'event';
  v_data := v_payload->'data';

  select a.id, a.workspace_id, a.status, a.phone into v_account_id, v_workspace_id, v_account_status, v_account_phone
  from manywolf.wa_accounts a
  where a.provider = 'evolution' and a.evolution_instance = v_payload->>'instance';

  if v_account_id is null then
    v_result := 'ignored';
    v_reason := 'unknown_instance';

  elsif v_event = 'connection.update' then
    select a.status, a.status_event_at into v_account_status, v_status_event_at
    from manywolf.wa_accounts a
    where a.id = v_account_id
    for update;
    v_state := v_data->>'state';

    if v_received_at < v_status_event_at then
      v_result := 'ignored';
      v_reason := 'stale';
    elsif v_state = 'open' then
      v_phone := substring(v_data->>'wuid' from c_phone);
      if v_account_status = 'disconnected' then
        -- só o start_wa_connection tira de disconnected (o limite vale ali)
        v_result := 'ignored';
        v_reason := 'account_disconnected';
      elsif v_phone is null then
        v_result := 'ignored';
        v_reason := 'no_phone';
      else
        -- dois open do mesmo número ao mesmo tempo: o segundo espera e vê o primeiro connected (sem erro do unique)
        perform pg_advisory_xact_lock(hashtextextended('mw_wa_phone:' || v_phone, 0));
        select case when o.workspace_id <> v_workspace_id then 'número já conectado em outro workspace'
                    else 'número já conectado neste workspace' end
        into v_in_use
        from manywolf.wa_accounts o
        where o.phone = v_phone and o.status = 'connected' and o.id <> v_account_id
          and (o.workspace_id <> v_workspace_id or o.provider = 'evolution')
        order by o.workspace_id <> v_workspace_id desc
        limit 1;
        if v_in_use is not null then
          update manywolf.wa_accounts a
          set status = 'disconnected', status_reason = v_in_use, status_event_at = v_received_at, updated_at = now()
          where a.id = v_account_id and a.workspace_id = v_workspace_id;
          v_reason := 'number_in_use';
          v_logout_instance := v_payload->>'instance';
          perform manywolf.notify_workspace(v_workspace_id, 'wa_number_in_use',
            'O número lido no QR Code não foi conectado: ' || v_in_use || '.');
        else
          update manywolf.wa_accounts a
          set status = 'connected', phone = v_phone, profile_name = v_data->>'profileName', status_reason = null,
              status_event_at = v_received_at, connected_at = v_received_at, evolution_deleted_at = null,
              updated_at = now()
          where a.id = v_account_id and a.workspace_id = v_workspace_id;
          -- a 2.3.7 não manda profileName no open; o nome e os grupos vêm pelo mw-wa-worker
          perform manywolf.enqueue_wa_job(v_workspace_id, 'wa_profile_fetch', v_account_id,
            jsonb_build_object('wa_account_id', v_account_id), interval '5 minutes');
          perform manywolf.enqueue_wa_job(v_workspace_id, 'wa_group_sync', v_account_id,
            jsonb_build_object('wa_account_id', v_account_id), interval '5 minutes');
        end if;
      end if;
    elsif v_state in ('close', 'refused') then
      if v_account_status = 'disconnected' then
        v_result := 'ignored';
        v_reason := 'account_disconnected';
      else
        update manywolf.wa_accounts a
        set status = 'disconnected',
            status_reason = case when v_state = 'refused' then 'qr_limit' else v_data->>'statusReason' end,
            status_event_at = v_received_at, updated_at = now()
        where a.id = v_account_id and a.workspace_id = v_workspace_id;
        if v_account_status = 'connected' then
          perform manywolf.notify_workspace(v_workspace_id, 'wa_account_disconnected',
            'Um número de WhatsApp desconectou. Leia o QR Code de novo para reconectar.');
        end if;
      end if;
    else
      -- connecting: QR na tela ou reconexão de rede, sem mudar o status
      v_result := 'ignored';
      v_reason := coalesce(v_state, 'no_state');
    end if;

  elsif v_account_status = 'disconnected' then
    v_result := 'ignored';
    v_reason := 'account_disconnected';

  elsif v_event in ('messages.upsert', 'send.message') then
    v_phone := substring(v_data->'key'->>'remoteJid' from c_phone);
    if v_phone is null then
      v_result := 'ignored';
      v_reason := 'no_phone';
    else
      -- pushName de mensagem nossa é o nosso nome: não vai para o contato
      v_contact_id := manywolf.upsert_wa_contact(v_workspace_id, v_phone,
        case when v_data->'key'->>'fromMe' = 'true' then null else nullif(btrim(v_data->>'pushName'), '') end);
    end if;

  elsif v_event = 'messages.update' then
    -- status de entrega e leitura: o das mensagens enviadas a grupo entra na B4.2e
    v_result := 'ignored';
    v_reason := 'message_status';

  elsif v_event = 'groups.upsert' then
    for v_item in
      select g from jsonb_array_elements(case jsonb_typeof(v_data) when 'array' then v_data
        when 'object' then jsonb_build_array(v_data) else '[]'::jsonb end) g
    loop
      v_group_jid := v_item->>'id';
      continue when v_group_jid is null or v_group_jid !~ '@g\.us$';
      insert into manywolf.wa_groups as wg (workspace_id, wa_account_id, group_jid, subject)
      values (v_workspace_id, v_account_id, v_group_jid, nullif(btrim(v_item->>'subject'), ''))
      on conflict (wa_account_id, group_jid) do update
        set subject = excluded.subject, updated_at = now()
        where excluded.subject is not null and wg.subject is distinct from excluded.subject;
      continue when jsonb_typeof(v_item->'participants') is distinct from 'array';

      select g.id into v_group_id
      from manywolf.wa_groups g
      where g.wa_account_id = v_account_id and g.group_jid = v_group_jid;
      v_self := false;
      for v_jid, v_phone, v_is_admin in
        select distinct on (x.jid) x.jid, x.phone, x.is_admin
        from (
          select case jsonb_typeof(p) when 'string' then p #>> '{}' when 'object' then p->>'id' end as jid,
            manywolf.wa_participant_phone(p) as phone, manywolf.wa_participant_is_admin(p) as is_admin
          from jsonb_array_elements(v_item->'participants') p
        ) x
        where x.jid is not null and btrim(x.jid) <> ''
        order by x.jid
      loop
        v_self := v_self or coalesce(v_phone = v_account_phone, false);
        -- admin do snapshot só se não houver promote ou demote mais novo
        insert into manywolf.wa_group_participants as gp
          (workspace_id, group_id, participant_jid, phone, is_admin, admin_event_at, is_base, changed_at)
        values (v_workspace_id, v_group_id, v_jid, v_phone, v_is_admin, v_received_at, true, v_received_at)
        on conflict (group_id, participant_jid) do update
          set phone = coalesce(excluded.phone, gp.phone),
              is_admin = case when gp.admin_event_at is null or gp.admin_event_at <= excluded.admin_event_at
                then excluded.is_admin else gp.is_admin end,
              admin_event_at = greatest(gp.admin_event_at, excluded.admin_event_at),
              left_at = null,
              changed_at = excluded.changed_at
          where gp.changed_at <= excluded.changed_at;
      end loop;
      update manywolf.wa_groups g
      set self_is_member = v_self,
          self_is_admin = v_self and exists (select 1 from manywolf.wa_group_participants gp
            where gp.group_id = v_group_id and gp.phone = v_account_phone and gp.left_at is null and gp.is_admin),
          updated_at = now()
      where g.id = v_group_id and g.workspace_id = v_workspace_id;
    end loop;

  elsif v_event = 'group-participants.update' then
    v_group_jid := v_data->>'id';
    v_action := v_data->>'action';
    if v_group_jid is null or v_group_jid !~ '@g\.us$' then
      v_result := 'ignored';
      v_reason := 'no_group';
    elsif v_action is null or v_action not in ('add', 'remove', 'promote', 'demote') then
      -- modify não é entrada, saída nem admin
      v_result := 'ignored';
      v_reason := coalesce(v_action, 'no_action');
    else
      insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid)
      values (v_workspace_id, v_account_id, v_group_jid)
      on conflict (wa_account_id, group_jid) do nothing;
      select g.id into v_group_id
      from manywolf.wa_groups g
      where g.wa_account_id = v_account_id and g.group_jid = v_group_jid;
      v_self := false;

      -- Baileys 7 manda objeto {id, phoneNumber, ...}; versões antigas, o jid em texto. @lid sem phoneNumber no
      -- participants: o participantsData[].jid do mesmo id
      for v_item in
        select p from jsonb_array_elements(case when jsonb_typeof(v_data->'participants') = 'array'
          then v_data->'participants' else '[]'::jsonb end) p
      loop
        v_jid := case jsonb_typeof(v_item) when 'string' then v_item #>> '{}' when 'object' then v_item->>'id' end;
        continue when v_jid is null or btrim(v_jid) = '';
        v_phone := coalesce(manywolf.wa_participant_phone(v_item),
          (select manywolf.wa_participant_phone(d->'jid')
           from jsonb_array_elements(case when jsonb_typeof(v_data->'participantsData') = 'array'
             then v_data->'participantsData' else '[]'::jsonb end) d
           where d->'jid'->>'id' = v_jid
           limit 1));
        -- promote ou demote mais velho que o último evento de admin aplicado: sem efeito
        if v_action in ('promote', 'demote') then
          insert into manywolf.wa_group_participants as gp
            (workspace_id, group_id, participant_jid, phone, is_admin, admin_event_at, is_base, changed_at)
          values (v_workspace_id, v_group_id, v_jid, v_phone, v_action = 'promote', v_received_at, true, v_received_at)
          on conflict (group_id, participant_jid) do update
            set phone = coalesce(excluded.phone, gp.phone), is_admin = excluded.is_admin,
                admin_event_at = excluded.admin_event_at
            where gp.admin_event_at is null or gp.admin_event_at <= excluded.admin_event_at;
          get diagnostics v_n = row_count;
          v_self := v_self or (v_n > 0 and coalesce(v_phone = v_account_phone, false));
          continue;
        end if;

        v_contact_id := case when v_phone is null then null
          else manywolf.upsert_wa_contact(v_workspace_id, v_phone, null) end;

        insert into manywolf.wa_group_events
          (workspace_id, group_id, webhook_event_id, participant_jid, phone, contact_id, action, author_jid, occurred_at)
        values (v_workspace_id, v_group_id, p_webhook_event_id, v_jid, v_phone, v_contact_id, v_action,
          v_data->>'author', v_received_at)
        on conflict (webhook_event_id, participant_jid) do nothing;

        insert into manywolf.wa_group_participants as gp
          (workspace_id, group_id, participant_jid, phone, contact_id, joined_at, left_at, changed_at)
        values (v_workspace_id, v_group_id, v_jid, v_phone, v_contact_id,
          case when v_action = 'add' then v_received_at end, case when v_action = 'remove' then v_received_at end,
          v_received_at)
        on conflict (group_id, participant_jid) do update
          set phone = coalesce(excluded.phone, gp.phone),
              contact_id = coalesce(excluded.contact_id, gp.contact_id),
              joined_at = coalesce(excluded.joined_at, gp.joined_at),
              left_at = excluded.left_at,
              changed_at = excluded.changed_at
          where gp.changed_at <= excluded.changed_at;
        get diagnostics v_n = row_count;
        v_self := v_self or (v_n > 0 and coalesce(v_phone = v_account_phone, false));
      end loop;
      v_contact_id := null;

      if v_self then
        update manywolf.wa_groups g
        set self_is_member = case v_action when 'add' then true when 'remove' then false else g.self_is_member end,
            self_is_admin = case v_action when 'promote' then true when 'add' then g.self_is_admin else false end,
            updated_at = now()
        where g.id = v_group_id and g.workspace_id = v_workspace_id;
      end if;
    end if;

  else
    v_result := 'ignored';
    v_reason := 'unknown';
  end if;

  update manywolf.webhook_events
  set status = v_result, reason = v_reason, processed_at = now()
  where id = p_webhook_event_id;

  return jsonb_build_object('result', v_result, 'reason', v_reason,
    'workspace_id', v_workspace_id, 'wa_account_id', v_account_id, 'contact_id', v_contact_id,
    'logout_instance', v_logout_instance);
end
$$;

-- f) lista de grupos do fetchAllGroups sem participantes (B4.2c). Conta fora de connected ou lista sem grupo válido
-- (empty_ignored): nada é gravado. Grupo repetido na lista: vale o primeiro. Grava os 500 com mais membros (avisa quando passou); grupo que não veio na lista: o
-- número saiu (self_is_member false). Grupo novo ou com membros de mais de 24 h ganha um job wa_group_members
create function manywolf.apply_wa_group_sync(p_wa_account_id uuid, p_groups jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max constant int := 500;
  v_workspace_id uuid;
  v_status text;
  v_all text[];
  v_kept int;
  v_left int;
  v_jobs int;
begin
  if p_groups is null or jsonb_typeof(p_groups) <> 'array' then
    raise exception 'apply_wa_group_sync: lista de grupos obrigatória' using errcode = '22023';
  end if;
  select a.workspace_id, a.status into v_workspace_id, v_status
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.provider = 'evolution'
  for update;
  if not found then
    raise exception 'apply_wa_group_sync: conta não encontrada' using errcode = 'P0002';
  end if;
  if v_status <> 'connected' then
    return jsonb_build_object('result', 'account_disconnected');
  end if;

  select coalesce(array_agg(distinct g->>'id'), '{}') into v_all
  from jsonb_array_elements(p_groups) g
  where jsonb_typeof(g) = 'object' and g->>'id' ~ '@g\.us$';
  -- lista sem nenhum grupo válido pode ser falha da Evolution (reconexão): nada muda; o worker loga
  if cardinality(v_all) = 0 then
    return jsonb_build_object('result', 'empty_ignored');
  end if;

  insert into manywolf.wa_groups as wg
    (workspace_id, wa_account_id, group_jid, subject, size, announce, picture_url, self_is_member, synced_at)
  select v_workspace_id, p_wa_account_id, t.jid, t.subject, t.size, t.announce, t.picture_url, true, now()
  from (
    select distinct on (g->>'id') g->>'id' as jid, nullif(btrim(g->>'subject'), '') as subject,
      case when g->>'size' ~ '^[0-9]{1,9}$' then (g->>'size')::int end as size,
      case when jsonb_typeof(g->'announce') = 'boolean' then (g->>'announce')::boolean end as announce,
      case when g->>'pictureUrl' ~ '^https://' then g->>'pictureUrl' end as picture_url
    from jsonb_array_elements(p_groups) with ordinality e(g, n)
    where jsonb_typeof(g) = 'object' and g->>'id' ~ '@g\.us$'
    order by g->>'id', e.n
  ) t
  order by t.size desc nulls last, t.jid
  limit c_max
  on conflict (wa_account_id, group_jid) do update
    set subject = coalesce(excluded.subject, wg.subject), size = excluded.size, announce = excluded.announce,
        picture_url = excluded.picture_url, self_is_member = true, synced_at = excluded.synced_at, updated_at = now();
  get diagnostics v_kept = row_count;

  update manywolf.wa_groups g
  set self_is_member = false, self_is_admin = false, synced_at = now(), updated_at = now()
  where g.wa_account_id = p_wa_account_id and g.workspace_id = v_workspace_id and g.group_jid <> all (v_all)
    and (g.self_is_member is distinct from false or g.self_is_admin is distinct from false);
  get diagnostics v_left = row_count;

  if cardinality(v_all) > c_max then
    perform manywolf.notify_workspace(v_workspace_id, 'wa_groups_truncated',
      'O número participa de mais de 500 grupos. Só os 500 com mais membros foram sincronizados.');
  end if;

  -- num insert só (até 500 grupos): mesma chave do enqueue_wa_job, janela de 5 min; o lock da conta (for update acima)
  -- serializa duas sincronizações do mesmo número
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select v_workspace_id, 'wa_group_members', jsonb_build_object('wa_account_id', p_wa_account_id, 'group_id', g.id),
    'wa_group_members:' || g.id::text || ':'
      || to_char(date_bin('5 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI')
  from manywolf.wa_groups g
  where g.wa_account_id = p_wa_account_id and g.workspace_id = v_workspace_id and g.self_is_member
    and g.synced_at = now()
    and (g.members_synced_at is null or g.members_synced_at < now() - interval '24 hours')
    and not exists (
      select 1 from manywolf.jobs j
      where j.kind = 'wa_group_members' and j.status in ('pending', 'running') and j.payload->>'group_id' = g.id::text
    )
  on conflict (dedupe_key) do nothing;
  get diagnostics v_jobs = row_count;

  return jsonb_build_object('result', 'applied', 'groups', v_kept, 'total', cardinality(v_all), 'left', v_left,
    'member_jobs', v_jobs);
end
$$;

-- g) membros de um grupo pelo /group/participants (B4.2c), em lotes de até 500 com o mesmo p_sync_started_at (lido
-- antes da chamada à Evolution). Novo entra como base, sem evento e sem contato; quem estava fora volta a presente; a
-- linha com evento mais novo que a leitura não muda. No último lote: presente que não veio ganha left_at, sem evento (a
-- saída só conta pelo evento); members_synced_at e o número da conta (self_is_member, self_is_admin)
create function manywolf.apply_wa_group_members(p_group_id uuid, p_sync_started_at timestamptz, p_participants jsonb,
  p_last boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_account_phone text;
  v_upserted int;
  v_left int := 0;
begin
  if p_participants is null or jsonb_typeof(p_participants) <> 'array' or jsonb_array_length(p_participants) > 500
     or p_sync_started_at is null or p_sync_started_at > now() + interval '1 minute' or p_last is null then
    raise exception 'apply_wa_group_members: lote de até 500 participantes, início da leitura e último lote obrigatórios'
      using errcode = '22023';
  end if;
  select g.workspace_id, a.status, a.phone into v_workspace_id, v_status, v_account_phone
  from manywolf.wa_groups g
  join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
  where g.id = p_group_id
  for update of g;
  if not found then
    raise exception 'apply_wa_group_members: grupo não encontrado' using errcode = 'P0002';
  end if;
  if v_status <> 'connected' then
    return jsonb_build_object('result', 'account_disconnected');
  end if;

  insert into manywolf.wa_group_participants as gp
    (workspace_id, group_id, participant_jid, phone, is_admin, admin_event_at, is_base, changed_at)
  select v_workspace_id, p_group_id, x.jid, x.phone, x.is_admin, p_sync_started_at, true, p_sync_started_at
  from (
    select distinct on (y.jid) y.jid, y.phone, y.is_admin
    from (
      select case jsonb_typeof(p) when 'string' then p #>> '{}' when 'object' then p->>'id' end as jid,
        manywolf.wa_participant_phone(p) as phone, manywolf.wa_participant_is_admin(p) as is_admin
      from jsonb_array_elements(p_participants) p
    ) y
    where y.jid is not null and btrim(y.jid) <> ''
    order by y.jid
  ) x
  on conflict (group_id, participant_jid) do update
    set phone = coalesce(excluded.phone, gp.phone),
        is_admin = case when gp.admin_event_at is null or gp.admin_event_at <= excluded.admin_event_at
          then excluded.is_admin else gp.is_admin end,
        admin_event_at = greatest(gp.admin_event_at, excluded.admin_event_at),
        left_at = null, changed_at = excluded.changed_at
    where gp.changed_at <= excluded.changed_at;
  get diagnostics v_upserted = row_count;

  if p_last then
    update manywolf.wa_group_participants gp
    set left_at = p_sync_started_at, changed_at = p_sync_started_at
    where gp.group_id = p_group_id and gp.workspace_id = v_workspace_id and gp.left_at is null
      and gp.changed_at < p_sync_started_at;
    get diagnostics v_left = row_count;

    update manywolf.wa_groups g
    set members_synced_at = now(),
        self_is_member = exists (select 1 from manywolf.wa_group_participants gp
          where gp.group_id = p_group_id and gp.phone = v_account_phone and gp.left_at is null),
        self_is_admin = exists (select 1 from manywolf.wa_group_participants gp
          where gp.group_id = p_group_id and gp.phone = v_account_phone and gp.left_at is null and gp.is_admin),
        updated_at = now()
    where g.id = p_group_id and g.workspace_id = v_workspace_id;
  end if;

  return jsonb_build_object('result', 'applied', 'upserted', v_upserted, 'left', v_left);
end
$$;

-- h) nome do perfil do número (B4.2c, fetchInstances ou fetchProfile): só com a conta connected. true quando gravou
create function manywolf.set_wa_profile_name(p_wa_account_id uuid, p_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if nullif(btrim(p_name), '') is null then
    raise exception 'set_wa_profile_name: nome obrigatório' using errcode = '22023';
  end if;
  update manywolf.wa_accounts a
  set profile_name = left(btrim(p_name), 100), updated_at = now()
  where a.id = p_wa_account_id and a.provider = 'evolution' and a.status = 'connected';
  return found;
end
$$;

-- i) instância apagada na Evolution pela limpeza (B4.2c): só conta disconnected; o delete não se repete. O open seguinte
-- limpa a marca (ingest_wa_event); o mw-wa-connect recria a instância quando o connect dá 404
create function manywolf.mark_wa_instance_deleted(p_wa_account_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.wa_accounts a
  set evolution_deleted_at = now(), updated_at = now()
  where a.id = p_wa_account_id and a.provider = 'evolution' and a.status = 'disconnected'
    and a.evolution_deleted_at is null;
  return found;
end
$$;

-- j) manutenção diária, chamada no começo de cada invocação do mw-wa-worker: sincronização de grupos de toda conta
-- connected, perfil de quem está sem nome e limpeza da instância de pending_qr expirado (qr_expired, sem número, parado
-- há mais de 24 h, ainda não apagada). Um de cada por conta por dia (UTC). Devolve quantos enfileirou
create function manywolf.enqueue_wa_maintenance()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_n int := 0;
begin
  for r in
    select a.id, a.workspace_id, a.status, a.profile_name
    from manywolf.wa_accounts a
    where a.provider = 'evolution'
      and (a.status = 'connected'
        or (a.status = 'disconnected' and a.status_reason = 'qr_expired' and a.phone is null
          and a.status_event_at < now() - interval '24 hours' and a.evolution_deleted_at is null))
    order by a.id
  loop
    if r.status = 'connected' then
      v_n := v_n + manywolf.enqueue_wa_job(r.workspace_id, 'wa_group_sync', r.id,
        jsonb_build_object('wa_account_id', r.id), interval '1 day')::int;
      if r.profile_name is null then
        v_n := v_n + manywolf.enqueue_wa_job(r.workspace_id, 'wa_profile_fetch', r.id,
          jsonb_build_object('wa_account_id', r.id), interval '1 day')::int;
      end if;
    else
      v_n := v_n + manywolf.enqueue_wa_job(r.workspace_id, 'wa_instance_cleanup', r.id,
        jsonb_build_object('wa_account_id', r.id), interval '1 day')::int;
    end if;
  end loop;
  return v_n;
end
$$;

-- k) botão "sincronizar grupos" (front): admin e editor; no máximo 1 por número a cada 5 min. true quando enfileirou.
-- Erros na ordem P0002 (não existe ou não é membro) → 42501 (papel) → 22023 (não connected)
create function manywolf.request_wa_group_sync(p_wa_account_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_provider text;
begin
  select a.workspace_id, a.status, a.provider into v_workspace_id, v_status, v_provider
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem sincronizar os grupos.' using errcode = '42501';
  end if;
  if v_provider <> 'evolution' or v_status <> 'connected' then
    raise exception 'Conecte o número antes de sincronizar os grupos.' using errcode = '22023';
  end if;
  return manywolf.enqueue_wa_job(v_workspace_id, 'wa_group_sync', p_wa_account_id,
    jsonb_build_object('wa_account_id', p_wa_account_id), interval '5 minutes');
end
$$;

-- l) permissões: as do mw-wa-worker só service_role; enqueue_wa_job e as de participante só dentro das RPCs (o
-- service_role recebe execute por padrão no schema, como na B3.10); request_wa_group_sync pelo front (service_role não tem auth.uid() e cairia
-- no P0002). A ingest_wa_event mantém as da B4.1 (create or replace não muda)
revoke execute on function manywolf.wa_participant_phone(jsonb) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_participant_is_admin(jsonb) from public, anon, authenticated, service_role;
revoke execute on function manywolf.enqueue_wa_job(uuid, text, uuid, jsonb, interval)
  from public, anon, authenticated, service_role;
revoke execute on function manywolf.apply_wa_group_sync(uuid, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean)
  from public, anon, authenticated;
revoke execute on function manywolf.set_wa_profile_name(uuid, text) from public, anon, authenticated;
revoke execute on function manywolf.mark_wa_instance_deleted(uuid) from public, anon, authenticated;
revoke execute on function manywolf.enqueue_wa_maintenance() from public, anon, authenticated;
revoke execute on function manywolf.request_wa_group_sync(uuid) from public, anon;
grant execute on function manywolf.apply_wa_group_sync(uuid, jsonb) to service_role;
grant execute on function manywolf.apply_wa_group_members(uuid, timestamptz, jsonb, boolean) to service_role;
grant execute on function manywolf.set_wa_profile_name(uuid, text) to service_role;
grant execute on function manywolf.mark_wa_instance_deleted(uuid) to service_role;
grant execute on function manywolf.enqueue_wa_maintenance() to service_role;
grant execute on function manywolf.request_wa_group_sync(uuid) to authenticated;

commit;
