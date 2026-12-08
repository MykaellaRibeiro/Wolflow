begin;

-- B44 (W111, W112; decisão da dona, 25/11): o número de WhatsApp nasce liberado ao conectar. Até aqui toda conta entrava
-- filtrada (só os grupos "MW teste…", L.38) até alguém rodar scripts/wa-liberar.ts ligar, e reconectar com outro número
-- voltava a filtrar. Agora, no open do connection.update que deixa a conta connected (1ª conexão, open depois de novo QR
-- ou número trocado), sem liberação para esse número, a ingest_wa_event grava sync_released_at = now(),
-- sync_released_phone = o número e sync_released_by = o 1º admin do workspace (a wa_accounts não guarda quem criou a
-- conta). Sem admin no workspace, a conta fica filtrada como antes (o wa_accounts_sync_released_check pede quem).
-- A reconexão do mesmo número (a Evolution reconecta a cada ~50 min) não libera: o wa_account_sync_revoke continua
-- desligando na mão até a próxima conexão por QR ou com outro número. Conta removida não é tocada.
-- ingest_wa_event: create or replace do corpo da 20270143120000, mesma assinatura, resposta, atributos e grants; só o
-- trecho do open muda. Nenhuma Edge muda (o mw-wa-webhook e o mw-wa-worker já obedecem a wa_sync_released).

-- a) guarda: a ingest_wa_event numa versão, com o md5 (LF) de hoje; já com a B44 recusa
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event'
               and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd4d9126f509136b9db9a6b0848ac592d') then
    raise exception 'A B44 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '47707536d26d4143be84fa4220b155af') then
    raise exception 'ingest_wa_event diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) ingest_wa_event: a da 20270143120000, com a liberação no open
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
  v_reconnect boolean;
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
    select a.status, a.phone, a.status_event_at, a.disconnect_requested_at
    into v_account_status, v_account_phone, v_status_event_at, v_disconnect_at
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
          -- reconexão: conta já connected com o mesmo número (a Evolution reconecta a cada ~50 min): o nome fica e a
          -- sincronização e o perfil vão pela janela de 1 dia, a mesma chave da sincronização diária
          v_reconnect := v_account_status = 'connected' and v_account_phone = v_phone;
          update manywolf.wa_accounts a
          set status = 'connected', phone = v_phone,
              profile_name = case when v_reconnect then coalesce(v_data->>'profileName', a.profile_name)
                                  else v_data->>'profileName' end,
              status_reason = null,
              status_event_at = v_received_at, connected_at = v_received_at, evolution_deleted_at = null,
              updated_at = now()
          where a.id = v_account_id and a.workspace_id = v_workspace_id;
          -- B44 (W111, W112): conectou (não é a reconexão do mesmo número) sem liberação para este número: nasce
          -- liberada em nome do 1º admin do workspace; sem admin, fica filtrada (o check pede quem)
          if not v_reconnect then
            update manywolf.wa_accounts a
            set sync_released_at = now(), sync_released_by = adm.user_id, sync_released_phone = v_phone,
                updated_at = now()
            from (select m.user_id from manywolf.memberships m
                  where m.workspace_id = v_workspace_id and m.role = 'admin'
                  order by m.created_at, m.user_id
                  limit 1) adm
            where a.id = v_account_id and a.workspace_id = v_workspace_id and a.removed_at is null
              and a.provider = 'evolution'
              and (a.sync_released_at is null or a.sync_released_phone is distinct from v_phone);
          end if;
          -- a 2.3.7 não manda profileName no open; o nome e os grupos vêm pelo mw-wa-worker
          perform manywolf.enqueue_wa_job(v_workspace_id, 'wa_profile_fetch', v_account_id,
            jsonb_build_object('wa_account_id', v_account_id),
            case when v_reconnect then interval '1 day' else interval '5 minutes' end);
          perform manywolf.enqueue_wa_job(v_workspace_id, 'wa_group_sync', v_account_id,
            jsonb_build_object('wa_account_id', v_account_id),
            case when v_reconnect then interval '1 day' else interval '5 minutes' end);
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
    -- B17: o voto contado soma 1 em quem interagiu (o retirado não); sem voter_jid (webhook antigo), nada
    if v_reason = 'counted' then
      perform manywolf.apply_wa_group_activity(v_workspace_id, v_account_id, v_data->>'group_jid',
        v_data->>'voter_jid', v_data->>'voter_phone', v_data->>'voter_name', v_received_at, 'vote');
    end if;

  elsif v_event = 'group.message' then
    -- B17: quem mandou mensagem num grupo ativo da conta, sem o texto; com a gravação desligada, nada
    v_reason := manywolf.apply_wa_group_activity(v_workspace_id, v_account_id, v_data->>'group_jid',
      v_data->>'sender_jid', v_data->>'sender_phone', v_data->>'sender_name', v_received_at, 'message');
    if v_reason <> 'counted' then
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

commit;
