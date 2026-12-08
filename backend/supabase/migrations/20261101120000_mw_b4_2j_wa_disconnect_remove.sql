begin;

-- B4.2j: desconectar e remover número de WhatsApp pelo produto (Edge mw-wa-connect, ações disconnect e remove, só admin;
-- a Edge confere o papel e chama as RPCs novas, só service_role).
-- - wa_accounts.removed_at: remoção lógica. A conta removida sai da leitura do front pela RLS (policy
--   wa_accounts_select_member com removed_at is null), do limite de 3 (já não contava: removida está disconnected) e do
--   reaproveitamento de vaga no start_wa_connection; reconectar cria conta nova. Grupos, membros e eventos ficam.
-- - wa_accounts.disconnect_requested_at: marca da desconexão em andamento (begin_wa_account_action), limpa no
--   finish_wa_account_action. O close do próprio logout pode chegar ao ingest_wa_event antes do finish: com a marca de até
--   2 min, ele grava disconnected com status_reason manual_disconnect e sem aviso no sino. Close que chega depois do
--   finish já era ignorado (conta disconnected) e não troca o motivo.
-- - accept_wa_private_send_risk e request_wa_group_sync: conta removida responde P0002 como número inexistente.
-- As duas colunas ficam fora do grant por coluna do authenticated (20261002140000:553-555). Mesmas assinaturas: create
-- or replace sem overload, permissões das funções trocadas mantidas.

-- a) guardas: cada função trocada tem de ser a última definição (md5 do prosrc com CRLF convertido em LF, calculado
-- do arquivo da migration dela); as funções e colunas novas não podem existir; a policy de leitura da conta, sim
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
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ce7f8371c5fff64896964c350f258c5d') then
    raise exception 'A ingest_wa_event do banco não é a da B4.2c5 (20261105120000) (md5 ce7f8371c5fff64896964c350f258c5d); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'start_wa_connection') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'start_wa_connection'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_wa_account_id uuid'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(wa_account_id uuid, evolution_instance text, result text)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'b7e3d80827aa8ede0c90755232b45330') then
    raise exception 'A start_wa_connection do banco não é a da B4.1b (20261005170000) (md5 b7e3d80827aa8ede0c90755232b45330); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'accept_wa_private_send_risk') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'accept_wa_private_send_risk'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_wa_account_id uuid, p_terms_version text'
         and pg_catalog.pg_get_function_result(p.oid) = 'boolean'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'dfdb9e0a7b85a979dc0df8dd08ce261a') then
    raise exception 'A accept_wa_private_send_risk do banco não é a da B4.1b (20261005170000) (md5 dfdb9e0a7b85a979dc0df8dd08ce261a); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'request_wa_group_sync') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'request_wa_group_sync'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_wa_account_id uuid'
         and pg_catalog.pg_get_function_result(p.oid) = 'boolean'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'e16cd7c79e8cdd5b6dba43c4e8c48e44') then
    raise exception 'A request_wa_group_sync do banco não é a da B4.2b (20261016120000) (md5 e16cd7c79e8cdd5b6dba43c4e8c48e44); nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('begin_wa_account_action', 'finish_wa_account_action'))
     or exists (select 1 from information_schema.columns c
                where c.table_schema = 'manywolf' and c.table_name = 'wa_accounts'
                  and c.column_name in ('removed_at', 'disconnect_requested_at')) then
    raise exception 'A B4.2j já foi aplicada em parte; nada foi aplicado.';
  end if;
  if not exists (select 1 from pg_catalog.pg_policies p
                 where p.schemaname = 'manywolf' and p.tablename = 'wa_accounts'
                   and p.policyname = 'wa_accounts_select_member' and p.cmd = 'SELECT') then
    raise exception 'A policy wa_accounts_select_member não existe como na B4.1; nada foi aplicado.';
  end if;
end
$$;

-- b) colunas e leitura do front: conta removida não aparece para nenhum papel
alter table manywolf.wa_accounts
  add column removed_at timestamptz,
  add column disconnect_requested_at timestamptz;

drop policy wa_accounts_select_member on manywolf.wa_accounts;
create policy wa_accounts_select_member on manywolf.wa_accounts for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()) and removed_at is null);

-- c) evento da Evolution. Igual à B4.2c5 (20261105120000) mais o close de desconexão pedida pelo admin: com a marca
-- disconnect_requested_at de até 2 min antes do evento, grava manual_disconnect e não avisa no sino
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
  v_disconnect_at timestamptz;
  v_state text;
  v_phone text;
  v_contact_id uuid;
  v_group_id uuid;
  v_group_jid text;
  v_action text;
  v_item jsonb;
  v_jid text;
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
    select a.status, a.status_event_at, a.disconnect_requested_at into v_account_status, v_status_event_at, v_disconnect_at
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
      elsif v_state = 'close' and v_disconnect_at is not null and v_received_at >= v_disconnect_at
            and v_received_at < v_disconnect_at + interval '2 minutes' then
        -- B4.2j: close do logout pedido pelo admin, antes do finish_wa_account_action: o motivo é o do admin, sem aviso
        update manywolf.wa_accounts a
        set status = 'disconnected', status_reason = 'manual_disconnect', status_event_at = v_received_at,
            updated_at = now()
        where a.id = v_account_id and a.workspace_id = v_workspace_id;
        v_reason := 'manual_disconnect';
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

      -- B4.2c5: os participants do envelope não são lidos (o nome do evento pode ser antigo); membros e self_is_member
      -- só pelo mw-wa-worker, depois do nome atual no findGroupInfos. Job de membros do grupo, sem duplicar
      select g.id into v_group_id
      from manywolf.wa_groups g
      where g.wa_account_id = v_account_id and g.group_jid = v_group_jid;
      perform manywolf.enqueue_wa_job(v_workspace_id, 'wa_group_members', v_group_id,
        jsonb_build_object('wa_account_id', v_account_id, 'group_id', v_group_id), interval '5 minutes');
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

-- d) conexão pedida pelo admin. Igual à B4.1b (20261005170000) menos a conta removida: pelo id é not_found e ela não
-- é reaproveitada como vaga (reconectar cria conta nova); a contagem do limite de 3 não muda (removida está
-- disconnected). Reconectar limpa a marca de desconexão
create or replace function manywolf.start_wa_connection(p_workspace_id uuid, p_wa_account_id uuid)
returns table (wa_account_id uuid, evolution_instance text, result text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_instance text;
  v_status text;
  v_active int;
begin
  if p_workspace_id is null then
    raise exception 'start_wa_connection: workspace obrigatório' using errcode = '22023';
  end if;

  -- duas conexões ao mesmo tempo no workspace não passam do limite
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_workspace:' || p_workspace_id::text, 0));

  update manywolf.wa_accounts a
  set status = 'disconnected', status_reason = 'qr_expired', status_event_at = now(), updated_at = now()
  where a.workspace_id = p_workspace_id and a.status = 'pending_qr'
    and a.status_event_at < now() - interval '15 minutes';

  if p_wa_account_id is not null then
    select a.id, a.evolution_instance, a.status into v_id, v_instance, v_status
    from manywolf.wa_accounts a
    where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
      and a.removed_at is null
    for update;
    if v_id is null then
      return query select null::uuid, null::text, 'not_found'::text;
      return;
    end if;
    if v_status = 'connected' then
      return query select v_id, v_instance, 'already_connected'::text;
      return;
    end if;
    if v_status = 'pending_qr' then
      return query select v_id, v_instance, 'pending'::text;
      return;
    end if;
  end if;

  select count(*) into v_active
  from manywolf.wa_accounts a
  where a.workspace_id = p_workspace_id and a.status <> 'disconnected';
  if v_active >= 3 then
    return query select null::uuid, null::text, 'limit_reached'::text;
    return;
  end if;

  if v_id is null then
    select a.id, a.evolution_instance into v_id, v_instance
    from manywolf.wa_accounts a
    where a.workspace_id = p_workspace_id and a.provider = 'evolution' and a.status = 'disconnected'
      and a.status_reason = 'qr_expired' and a.phone is null and a.removed_at is null
    order by a.created_at, a.id
    limit 1
    for update;
  end if;

  if v_id is not null then
    update manywolf.wa_accounts a
    set status = 'pending_qr', status_reason = null, status_event_at = now(), disconnect_requested_at = null,
        updated_at = now()
    where a.id = v_id and a.workspace_id = p_workspace_id;
    return query select v_id, v_instance, 'reconnecting'::text;
    return;
  end if;

  v_id := gen_random_uuid();
  v_instance := 'mw-' || v_id::text;
  insert into manywolf.wa_accounts (id, workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_id, p_workspace_id, 'evolution', v_instance, 'pending_qr', now());
  return query select v_id, v_instance, 'created'::text;
end
$$;

-- e) aceite do risco. Igual à B4.1b (20261005170000) menos a conta removida, que responde como número inexistente
create or replace function manywolf.accept_wa_private_send_risk(p_wa_account_id uuid, p_terms_version text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_provider text;
begin
  select a.workspace_id, a.provider into v_workspace_id, v_provider
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.removed_at is null;
  -- número de outro workspace ou de quem não é membro: a mesma resposta de número inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode aceitar o risco do disparo no privado.' using errcode = '42501';
  end if;
  if v_provider <> 'evolution' then
    raise exception 'O aceite de risco vale só para número conectado por QR Code.' using errcode = '22023';
  end if;
  if p_terms_version is null or btrim(p_terms_version) = '' or char_length(p_terms_version) > 20 then
    raise exception 'Versão dos termos inválida.' using errcode = '22023';
  end if;

  update manywolf.wa_accounts a
  set private_send_risk_accepted_at = now(), private_send_risk_accepted_by = auth.uid(),
      private_send_risk_accepted_email = (select u.email from auth.users u where u.id = auth.uid()),
      private_send_risk_terms_version = p_terms_version, updated_at = now()
  where a.id = p_wa_account_id and a.workspace_id = v_workspace_id and a.private_send_risk_accepted_at is null;
  return found;
end
$$;

-- f) botão "sincronizar grupos". Igual à B4.2b (20261016120000) menos a conta removida, que responde como número
-- inexistente
create or replace function manywolf.request_wa_group_sync(p_wa_account_id uuid)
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
  where a.id = p_wa_account_id and a.removed_at is null;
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

-- g) começo de uma ação do admin (mw-wa-connect, depois de conferir o papel), antes da Evolution. Conta pelo id E pelo
-- workspace, da Evolution e não removida, senão not_found. disconnect: conta disconnected é already_disconnected; senão
-- grava a marca disconnect_requested_at e devolve a instância para o logout. remove: só conta disconnected (senão
-- not_disconnected); devolve a instância para o delete. Resposta {result, evolution_instance}
create function manywolf.begin_wa_account_action(p_workspace_id uuid, p_wa_account_id uuid, p_action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_instance text;
begin
  if p_workspace_id is null or p_wa_account_id is null or p_action is null
     or p_action not in ('disconnect', 'remove') then
    raise exception 'begin_wa_account_action: workspace, número e ação (disconnect ou remove) obrigatórios'
      using errcode = '22023';
  end if;
  select a.status, a.evolution_instance into v_status, v_instance
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null
  for update;
  if not found then
    return jsonb_build_object('result', 'not_found', 'evolution_instance', null);
  end if;
  if p_action = 'disconnect' then
    if v_status = 'disconnected' then
      return jsonb_build_object('result', 'already_disconnected', 'evolution_instance', null);
    end if;
    update manywolf.wa_accounts a
    set disconnect_requested_at = now(), updated_at = now()
    where a.id = p_wa_account_id and a.workspace_id = p_workspace_id;
  elsif v_status <> 'disconnected' then
    return jsonb_build_object('result', 'not_disconnected', 'evolution_instance', null);
  end if;
  return jsonb_build_object('result', 'ok', 'evolution_instance', v_instance);
end
$$;

-- h) fim da ação, depois da Evolution. disconnect com p_ok: disconnected com status_reason manual_disconnect, sem aviso
-- (o admin pediu), e limpa a marca; sem p_ok (Evolution falhou): só limpa a marca, o status fica. remove com p_ok: só
-- de conta disconnected (not_disconnected se alguém reconectou no meio), grava removed_at e evolution_deleted_at (a
-- instância já foi apagada; a limpeza do mw-wa-worker não tenta de novo). Conta sumida ou removida: not_found
create function manywolf.finish_wa_account_action(p_workspace_id uuid, p_wa_account_id uuid, p_action text,
  p_ok boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  if p_workspace_id is null or p_wa_account_id is null or p_ok is null or p_action is null
     or p_action not in ('disconnect', 'remove') then
    raise exception 'finish_wa_account_action: workspace, número, ação (disconnect ou remove) e resultado obrigatórios'
      using errcode = '22023';
  end if;
  select a.status into v_status
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null
  for update;
  if not found then
    return 'not_found';
  end if;
  if p_action = 'disconnect' then
    if not p_ok then
      update manywolf.wa_accounts a
      set disconnect_requested_at = null, updated_at = now()
      where a.id = p_wa_account_id and a.workspace_id = p_workspace_id;
      return 'cleared';
    end if;
    update manywolf.wa_accounts a
    set status = 'disconnected', status_reason = 'manual_disconnect', status_event_at = now(),
        disconnect_requested_at = null, updated_at = now()
    where a.id = p_wa_account_id and a.workspace_id = p_workspace_id;
    return 'disconnected';
  end if;
  if not p_ok then
    return 'kept';
  end if;
  if v_status <> 'disconnected' then
    return 'not_disconnected';
  end if;
  update manywolf.wa_accounts a
  set removed_at = now(), evolution_deleted_at = coalesce(a.evolution_deleted_at, now()), updated_at = now()
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id;
  return 'removed';
end
$$;

-- i) permissões: as duas novas só service_role (a Edge confere o papel antes); as trocadas mantêm as delas
revoke execute on function manywolf.begin_wa_account_action(uuid, uuid, text) from public, anon, authenticated;
revoke execute on function manywolf.finish_wa_account_action(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function manywolf.begin_wa_account_action(uuid, uuid, text) to service_role;
grant execute on function manywolf.finish_wa_account_action(uuid, uuid, text, boolean) to service_role;

commit;
