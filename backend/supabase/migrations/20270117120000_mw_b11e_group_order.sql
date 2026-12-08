begin;

-- B11e: correções do Codex na B11d (aprovada com ressalvas; decisões do tech lead de 30/10).
-- 1) [BUG] o estado mantido pela sincronização não usava a ordem total da B11d: wa_group_participants ganha
--    changed_pos, a posição da última mudança (o webhook_event_id no webhook; na sincronização, a posição máxima, a
--    mesma c_sync_pos da B11d). A ingest_wa_event e a apply_wa_group_members comparam (changed_at, changed_pos) no
--    upsert e nas regras de entrada e saída, nas duas ordens de processamento. changed_pos nulo (linha de antes desta
--    migration) vale como a posição da sincronização.
-- 2) [IMPORTANT] o início da leitura da sincronização vinha do relógio da Edge: wa_sync_ticket (só service_role) devolve
--    o horário do banco, o mesmo relógio do webhook_events.received_at; o mw-wa-worker pede o ticket antes do
--    findGroupInfos e manda esse horário como p_sync_started_at. A apply continua aceitando o horário que vier (o
--    worker antigo segue funcionando durante a troca).
-- Assinaturas, respostas, atributos e grants da ingest e da apply iguais (create or replace).
-- Guarda: nada da B11e; ingest_wa_event e apply_wa_group_members numa versão cada, SECURITY DEFINER, com o md5 (LF)
-- da B11d e da B11b.

-- a) guarda
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'manywolf' and table_name = 'wa_group_participants' and column_name = 'changed_pos')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'wa_sync_ticket') then
    raise exception 'A B11e já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '72b57bb4fd2137ea1dae16a45ef12e7d') then
    raise exception 'ingest_wa_event diferente do esperado; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3481323cd6657336e31ee031a02347e6') then
    raise exception 'apply_wa_group_members diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) posição da última mudança
alter table manywolf.wa_group_participants add column changed_pos bigint;
comment on column manywolf.wa_group_participants.changed_pos is
  'B11e: posição da última mudança de entrada ou saída na ordem (changed_at, changed_pos): webhook_event_id do webhook; '
  'na sincronização, 9223372036854775807 (depois de todo webhook do mesmo instante). Nulo (linha de antes) vale como a '
  'da sincronização.';

-- c) ingest_wa_event: a da B11d (20270114120000), com a posição no upsert de entrada e saída
create or replace function manywolf.ingest_wa_event(p_webhook_event_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_phone constant text := '^([0-9]{8,15})(?::[0-9]+)?(?:@s\.whatsapp\.net)?$';
  c_max_groups constant int := 500;
  -- B11d: posição da sincronização na ordem das transições (depois de todo webhook do mesmo instante)
  c_sync_pos constant bigint := 9223372036854775807;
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
  v_was_in boolean;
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

  elsif v_event = 'poll.vote' then
    -- B9v: voto numa enquete nossa (o envelope do mw-wa-webhook só traz o voter_hash, nunca o votante)
    -- B9v3: com o id do evento, o desempate final da ordem de chegada
    v_reason := manywolf.apply_wa_poll_vote(v_workspace_id, v_account_id,
      v_data || jsonb_build_object('webhook_event_id', p_webhook_event_id), v_received_at);
    if v_reason not in ('counted', 'removed') then
      v_result := 'ignored';
    end if;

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
          -- B11e: linha nova pelo promote ou demote leva a posição deste webhook
          insert into manywolf.wa_group_participants as gp
            (workspace_id, group_id, participant_jid, phone, is_admin, admin_event_at, is_base, changed_at, changed_pos)
          values (v_workspace_id, v_group_id, v_jid, v_phone, v_action = 'promote', v_received_at, true, v_received_at,
            p_webhook_event_id)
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

        -- B11b: estado de antes (nulo = sem linha). O evento entra se a alteração vencer e for transição, ou se perder e
        -- nenhuma sincronização já tiver registrado a mesma ação dessa pessoa a partir deste horário (webhook fora de
        -- ordem continua no histórico; o que a sincronização já contou não conta de novo)
        select gp.left_at is null into v_was_in
        from manywolf.wa_group_participants gp
        where gp.group_id = v_group_id and gp.participant_jid = v_jid;

        insert into manywolf.wa_group_participants as gp
          (workspace_id, group_id, participant_jid, phone, contact_id, joined_at, left_at, changed_at, changed_pos)
        values (v_workspace_id, v_group_id, v_jid, v_phone, v_contact_id,
          case when v_action = 'add' then v_received_at end, case when v_action = 'remove' then v_received_at end,
          v_received_at, p_webhook_event_id)
        on conflict (group_id, participant_jid) do update
          set phone = coalesce(excluded.phone, gp.phone),
              contact_id = coalesce(excluded.contact_id, gp.contact_id),
              joined_at = coalesce(excluded.joined_at, gp.joined_at),
              -- B11c: quem volta pelo webhook sai da base (como na sincronização)
              is_base = case when v_action = 'add' and gp.left_at is not null then false else gp.is_base end,
              left_at = excluded.left_at,
              changed_at = excluded.changed_at,
              changed_pos = excluded.changed_pos
          -- B11e: vence na ordem total (changed_at, posição); a sincronização (ou a posição nula) fica depois de todo
          -- webhook do mesmo instante
          where (gp.changed_at, coalesce(gp.changed_pos, c_sync_pos)) <= (excluded.changed_at, excluded.changed_pos);
        get diagnostics v_n = row_count;
        if (v_n > 0 and (v_was_in is null or v_was_in <> (v_action = 'add')))
           or (v_n = 0 and not exists (select 1 from manywolf.wa_group_events e
                                       where e.group_id = v_group_id and e.participant_jid = v_jid
                                         and e.action = v_action and e.webhook_event_id is null
                                         -- B11d: ordem total (occurred_at, posição); webhooks pelo id, a sincronização
                                         -- depois de todos os webhooks do mesmo instante
                                         and (e.occurred_at, c_sync_pos) > (v_received_at, p_webhook_event_id)
                                         -- B11c: só é a mesma transição sem a oposta da pessoa no meio
                                         and not exists (select 1 from manywolf.wa_group_events o
                                                         where o.group_id = v_group_id and o.participant_jid = v_jid
                                                           and o.action <> v_action
                                                           and (o.occurred_at, coalesce(o.webhook_event_id, c_sync_pos))
                                                               > (v_received_at, p_webhook_event_id)
                                                           and (o.occurred_at, coalesce(o.webhook_event_id, c_sync_pos))
                                                               < (e.occurred_at, c_sync_pos)))) then
          insert into manywolf.wa_group_events
            (workspace_id, group_id, webhook_event_id, participant_jid, phone, contact_id, action, author_jid, occurred_at)
          values (v_workspace_id, v_group_id, p_webhook_event_id, v_jid, v_phone, v_contact_id, v_action,
            v_data->>'author', v_received_at)
          on conflict (webhook_event_id, participant_jid) do nothing;
          -- B11d: entrada gravada por quem perdeu pelo changed_at: a pessoa sai da base, sem mudar o estado atual
          if v_n = 0 and v_action = 'add' then
            update manywolf.wa_group_participants gp
            set is_base = false
            where gp.group_id = v_group_id and gp.participant_jid = v_jid and gp.workspace_id = v_workspace_id
              and gp.is_base;
          end if;
        end if;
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

-- d) apply_wa_group_members: a da B11b (20270112120000), com a posição na entrada, no upsert e na saída
create or replace function manywolf.apply_wa_group_members(p_group_id uuid, p_sync_started_at timestamptz,
  p_participants jsonb, p_last boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_groups constant int := 500;
  -- B11e: posição da sincronização na ordem (changed_at, changed_pos), a mesma da ingest (depois de todo webhook do
  -- mesmo instante); changed_pos nulo vale como ela
  c_sync_pos constant bigint := 9223372036854775807;
  v_account_id uuid;
  v_workspace_id uuid;
  v_status text;
  v_account_phone text;
  v_upserted int;
  v_left int := 0;
  v_synced boolean;
begin
  if p_participants is null or jsonb_typeof(p_participants) <> 'array' or jsonb_array_length(p_participants) > 500
     or p_sync_started_at is null or p_sync_started_at > now() + interval '1 minute' or p_last is null then
    raise exception 'apply_wa_group_members: lote de até 500 participantes, início da leitura e último lote obrigatórios'
      using errcode = '22023';
  end if;
  select g.wa_account_id into v_account_id from manywolf.wa_groups g where g.id = p_group_id;
  perform 1 from manywolf.wa_accounts a where a.id = v_account_id for update;
  select g.workspace_id, a.status, a.phone, g.members_synced_at is not null
    into v_workspace_id, v_status, v_account_phone, v_synced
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

  -- B11: depois da 1ª sincronização completa, quem entra (linha nova, ou de volta depois de sair, que o upsert abaixo
  -- reativa) gera evento add; linha presente (inclusive a gravada pela ingest) não gera nada
  if v_synced then
    insert into manywolf.wa_group_events
      (workspace_id, group_id, webhook_event_id, participant_jid, phone, contact_id, action, occurred_at)
    select v_workspace_id, p_group_id, null, x.jid, coalesce(x.phone, gp.phone), gp.contact_id, 'add', p_sync_started_at
    from (
      select distinct on (y.jid) y.jid, y.phone
      from (
        select case jsonb_typeof(p) when 'string' then p #>> '{}' when 'object' then p->>'id' end as jid,
          manywolf.wa_participant_phone(p) as phone
        from jsonb_array_elements(p_participants) p
      ) y
      where y.jid is not null and btrim(y.jid) <> ''
      order by y.jid
    ) x
    left join manywolf.wa_group_participants gp on gp.group_id = p_group_id and gp.participant_jid = x.jid
    where gp.participant_jid is null
       or (gp.left_at is not null
           and (gp.changed_at, coalesce(gp.changed_pos, c_sync_pos)) <= (p_sync_started_at, c_sync_pos));
  end if;

  insert into manywolf.wa_group_participants as gp
    (workspace_id, group_id, participant_jid, phone, is_admin, admin_event_at, is_base, changed_at, changed_pos)
  select v_workspace_id, p_group_id, x.jid, x.phone, x.is_admin, p_sync_started_at, not v_synced, p_sync_started_at,
    c_sync_pos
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
        -- B11b: quem volta depois da 1ª sincronização completa sai da base
        is_base = case when v_synced and gp.left_at is not null then false else gp.is_base end,
        left_at = null, changed_at = excluded.changed_at, changed_pos = excluded.changed_pos
    where (gp.changed_at, coalesce(gp.changed_pos, c_sync_pos)) <= (excluded.changed_at, excluded.changed_pos);
  get diagnostics v_upserted = row_count;

  if p_last then
    -- B11: quem some depois da 1ª sincronização completa gera evento remove (quem já saiu pela ingest não entra aqui).
    -- B11e: a mudança de um webhook do mesmo instante fica antes da sincronização e também sai
    if v_synced then
      insert into manywolf.wa_group_events
        (workspace_id, group_id, webhook_event_id, participant_jid, phone, contact_id, action, occurred_at)
      select v_workspace_id, p_group_id, null, gp.participant_jid, gp.phone, gp.contact_id, 'remove', p_sync_started_at
      from manywolf.wa_group_participants gp
      where gp.group_id = p_group_id and gp.workspace_id = v_workspace_id and gp.left_at is null
        and (gp.changed_at, coalesce(gp.changed_pos, c_sync_pos)) < (p_sync_started_at, c_sync_pos);
    end if;
    update manywolf.wa_group_participants gp
    set left_at = p_sync_started_at, changed_at = p_sync_started_at, changed_pos = c_sync_pos
    where gp.group_id = p_group_id and gp.workspace_id = v_workspace_id and gp.left_at is null
      and (gp.changed_at, coalesce(gp.changed_pos, c_sync_pos)) < (p_sync_started_at, c_sync_pos);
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

-- e) ticket da sincronização: o horário do banco, o mesmo relógio do webhook_events.received_at
create function manywolf.wa_sync_ticket()
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select now()
$$;
revoke execute on function manywolf.wa_sync_ticket() from public, anon, authenticated;
grant execute on function manywolf.wa_sync_ticket() to service_role;

commit;
