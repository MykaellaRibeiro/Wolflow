begin;

-- B4.2c4 (Codex da B4.2c3, achados 1 e 4): teto de 500 grupos ativos também pelo webhook e job de membros pelo evento
-- de participante enquanto o filtro de prova existir.
-- - ingest_wa_event: o groups.upsert gravava qualquer quantidade de grupos (20261016120000:288-336) e o
--   group-participants.update criava grupo e ligava self_is_member pelo add do próprio número (:349-351, :414-420), sem
--   o teto de 500 ativos da apply_wa_group_sync. Agora, com o lock da conta (o mesmo da apply_wa_group_sync), grupo que
--   não está ativo só entra com menos de 500 ativos; senão nada dele é gravado (reason groups_limit). Mesma assinatura e
--   mesma resposta: create or replace sem overload; o mw-job-worker não muda e as permissões da B4.1 ficam.
-- - apply_wa_group_members: job de membros enfileirado com o grupo ativo e rodado depois de ele sair dos 500 gravava os
--   membros e religava o self_is_member (20261016120000:589-597). Agora a mesma regra, com o lock da conta antes do
--   lock do grupo (mesma ordem da ingest); fora do teto responde groups_limit sem gravar. Resposta nova: o mw-wa-worker que
--   aceita groups_limit sobe antes desta migration.
-- - enqueue_wa_group_members_by_event: o mw-wa-webhook deixa de gravar participantes de group-participants.update
--   (o nome em cache não prova que o grupo ainda é de teste) e só enfileira o job de membros; o mw-wa-worker lê o nome
--   atual na Evolution (findGroupInfos) na mesma resposta dos membros.
-- - mark_wa_group_out_of_filter: o worker zera o nome em cache do grupo renomeado para fora do prefixo (o nome novo não
--   é gravado), e o webhook para de enfileirar.

-- a) guarda: a ingest_wa_event e a apply_wa_group_members do banco têm de ser as da B4.2b (20261016120000:130-433 e
-- :531-603; a B4.2b2 não as recriou), pelo md5 do prosrc com CRLF convertido em LF; as funções novas não podem existir
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_group_id uuid, p_sync_started_at timestamp with time zone, p_participants jsonb, p_last boolean'
         and pg_catalog.pg_get_function_result(p.oid) = 'jsonb'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '37e7e780bf5161a0c672436e38dd15bc') then
    raise exception 'A apply_wa_group_members do banco não é a da B4.2b (20261016120000); nada foi aplicado.';
  end if;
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
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'dc0f9dcb56a41c3f52646c81642ef898') then
    raise exception 'A ingest_wa_event do banco não é a da B4.2b (20261016120000); nada foi aplicado.';
  end if;
  if exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf'
         and p.proname in ('enqueue_wa_group_members_by_event', 'mark_wa_group_out_of_filter')) then
    raise exception 'A B4.2c4 já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- b) evento da Evolution. Igual à B4.2b (20261016120000:130-433) mais o teto de 500 ativos (self_is_member) no
-- groups.upsert e no group-participants.update: o lock da conta serializa com a apply_wa_group_sync e com outro evento
-- da mesma conta; grupo já ativo segue igual
create or replace function manywolf.ingest_wa_event(p_webhook_event_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_phone constant text := '^([0-9]{8,15})(?::[0-9]+)?(?:@s\.whatsapp\.net)?$';
  c_max_groups constant int := 500;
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
    perform 1 from manywolf.wa_accounts a where a.id = v_account_id for update;
    for v_item in
      select g from jsonb_array_elements(case jsonb_typeof(v_data) when 'array' then v_data
        when 'object' then jsonb_build_array(v_data) else '[]'::jsonb end) g
    loop
      v_group_jid := v_item->>'id';
      continue when v_group_jid is null or v_group_jid !~ '@g\.us$';
      -- grupo fora dos ativos com 500 ativos: nada dele (nem linha, nem membros)
      if not exists (select 1 from manywolf.wa_groups g
                     where g.wa_account_id = v_account_id and g.group_jid = v_group_jid and g.self_is_member)
         and (select count(*) from manywolf.wa_groups g
              where g.wa_account_id = v_account_id and g.self_is_member) >= c_max_groups then
        v_reason := 'groups_limit';
        continue;
      end if;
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
    perform 1 from manywolf.wa_accounts a where a.id = v_account_id for update;
    if v_group_jid is null or v_group_jid !~ '@g\.us$' then
      v_result := 'ignored';
      v_reason := 'no_group';
    elsif v_action is null or v_action not in ('add', 'remove', 'promote', 'demote') then
      -- modify não é entrada, saída nem admin
      v_result := 'ignored';
      v_reason := coalesce(v_action, 'no_action');
    elsif not exists (select 1 from manywolf.wa_groups g
                      where g.wa_account_id = v_account_id and g.group_jid = v_group_jid and g.self_is_member)
          and (select count(*) from manywolf.wa_groups g
               where g.wa_account_id = v_account_id and g.self_is_member) >= c_max_groups then
      -- grupo desconhecido ou fora dos ativos com 500 ativos: nada gravado (o add do próprio número ligaria o 501º)
      v_result := 'ignored';
      v_reason := 'groups_limit';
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

-- c) membros de um grupo (mw-wa-worker). Igual à B4.2b (20261016120000:527-603) mais o teto: lock da conta antes do
-- lock do grupo (mesma ordem da ingest_wa_event e da apply_wa_group_sync); grupo que não está ativo com 500 ativos
-- responde groups_limit sem gravar nada, em qualquer lote
create or replace function manywolf.apply_wa_group_members(p_group_id uuid, p_sync_started_at timestamptz,
  p_participants jsonb, p_last boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_groups constant int := 500;
  v_account_id uuid;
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
  select g.wa_account_id into v_account_id from manywolf.wa_groups g where g.id = p_group_id;
  perform 1 from manywolf.wa_accounts a where a.id = v_account_id for update;
  select g.workspace_id, a.status, a.phone into v_workspace_id, v_status, v_account_phone
  from manywolf.wa_groups g
  join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
  where g.id = p_group_id and g.wa_account_id = v_account_id
  for update of g;
  if not found then
    raise exception 'apply_wa_group_members: grupo não encontrado' using errcode = 'P0002';
  end if;
  if v_status <> 'connected' then
    return jsonb_build_object('result', 'account_disconnected');
  end if;
  if not exists (select 1 from manywolf.wa_groups g where g.id = p_group_id and g.self_is_member)
     and (select count(*) from manywolf.wa_groups g
          where g.wa_account_id = v_account_id and g.self_is_member) >= c_max_groups then
    return jsonb_build_object('result', 'groups_limit');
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

-- d) job de membros pelo evento de participante, chamado pelo mw-wa-webhook só enquanto o filtro de prova existir
-- (MW_WA_SYNC_ONLY_PREFIX; a L.38 tira): conta pela instância (connected), grupo da conta ativo (dentro dos 500) com o
-- nome em cache começando no prefixo (comparação literal: % e _ do prefixo não são curinga). Mesmo payload e mesma
-- janela de 5 min da apply_wa_group_sync (20261023120000:106-118): job aberto ou já criado na janela deduplica. O worker
-- confere o nome atual na Evolution antes de gravar membros
create function manywolf.enqueue_wa_group_members_by_event(p_instance text, p_group_jid text, p_prefix text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account_id uuid;
  v_workspace_id uuid;
  v_group_id uuid;
begin
  if nullif(p_prefix, '') is null then
    raise exception 'enqueue_wa_group_members_by_event: prefixo obrigatório' using errcode = '22023';
  end if;
  select a.id, a.workspace_id into v_account_id, v_workspace_id
  from manywolf.wa_accounts a
  where a.provider = 'evolution' and a.evolution_instance = p_instance and a.status = 'connected';
  if v_account_id is null then
    return 'unknown_instance';
  end if;
  select g.id into v_group_id
  from manywolf.wa_groups g
  where g.wa_account_id = v_account_id and g.workspace_id = v_workspace_id and g.group_jid = p_group_jid
    and g.self_is_member and left(g.subject, length(p_prefix)) = p_prefix;
  if v_group_id is null then
    return 'out_of_filter';
  end if;
  return case when manywolf.enqueue_wa_job(v_workspace_id, 'wa_group_members', v_group_id,
      jsonb_build_object('wa_account_id', v_account_id, 'group_id', v_group_id), interval '5 minutes')
    then 'queued' else 'deduped' end;
end
$$;

-- e) grupo renomeado para fora do prefixo (mw-wa-worker, pelo nome atual do findGroupInfos): zera o nome em cache sem
-- gravar o novo; o webhook para de enfileirar e o worker termina sem chamar a Evolution. Membros já gravados ficam.
-- true quando mudou
create function manywolf.mark_wa_group_out_of_filter(p_group_id uuid, p_workspace_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.wa_groups g
  set subject = null, updated_at = now()
  where g.id = p_group_id and g.workspace_id = p_workspace_id and g.subject is not null;
  return found;
end
$$;

-- f) permissões: as duas novas só service_role (mw-wa-webhook e mw-wa-worker); a ingest_wa_event e a
-- apply_wa_group_members mantêm as delas (create or replace não muda)
revoke execute on function manywolf.enqueue_wa_group_members_by_event(text, text, text)
  from public, anon, authenticated;
revoke execute on function manywolf.mark_wa_group_out_of_filter(uuid, uuid) from public, anon, authenticated;
grant execute on function manywolf.enqueue_wa_group_members_by_event(text, text, text) to service_role;
grant execute on function manywolf.mark_wa_group_out_of_filter(uuid, uuid) to service_role;

commit;
