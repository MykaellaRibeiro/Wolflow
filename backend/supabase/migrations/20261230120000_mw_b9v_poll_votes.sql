begin;

-- B9v: votos da enquete na v1 (decisão da dona de 23/10, que desfaz o corte nº 1 do 06-PLANO; fase 1 provada em
-- 23/10: a Evolution 2.3.7 entrega o voto decifrado no messages.upsert, inclusive com LID). Só o total por opção; do
-- votante, só o voter_hash (HMAC-SHA256 do key.participant com o MW_WA_VOTE_HASH_KEY, calculado no mw-wa-webhook): o
-- id dele nunca chega ao banco.
-- - wa_group_poll_votes: um voto por (parte poll, voter_hash); o voto mais recente (at, o senderTimestampMs) vence e
--   evento fora de ordem não volta atrás; opções vazias = voto retirado (fica a linha, não conta); sem leitura direta,
--   nem para o membro; some com o disparo (cascade).
-- - apply_wa_poll_vote (interna): o voto só entra na enquete nossa, a parte poll com esse provider_message_id, no grupo
--   e na conta da instância; o resto é ignorado (not_ours, bad_vote, unknown_option, stale).
-- - ingest_wa_event: o corpo da B4.2j com o ramo poll.vote; mesma assinatura e resposta (o mw-job-worker não muda).
-- - wa_group_campaign_report: o corpo da B9 com, na enquete, votos [{opcao, total}] na ordem das opções somados nos
--   grupos, votantes e leitura "ativa"; nas outras etapas, votos, votantes e leitura null.

-- a) guarda: as 2 funções alteradas numa versão só, com o corpo de antes (md5 de pg_get_functiondef com CRLF em LF);
-- nada da B9v existe
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'wa_group_campaign_report')) <> 2
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'wa_group_campaign_report')
                  and (p.proname, md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))) not in (
                    ('ingest_wa_event', 'c2d67a430b57c46571a8fd3be01d2387'),
                    ('wa_group_campaign_report', '35c703c6d2ffe395915dc0470d8a2455')))
     or exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
                where n.nspname = 'manywolf' and c.relname = 'wa_group_poll_votes')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote') then
    raise exception 'A B9v já foi aplicada, ou a ingest_wa_event e o relatório da campanha não estão como a B4.2j e a B9 deixaram; nada foi aplicado.';
  end if;
end
$$;

-- b) votos: só o voter_hash do votante
create table manywolf.wa_group_poll_votes (
  id bigserial primary key,
  workspace_id uuid not null,
  send_id bigint not null references manywolf.wa_group_broadcast_sends (id) on delete cascade,
  broadcast_id uuid not null,
  group_id uuid not null,
  voter_hash text not null,
  options text[] not null default '{}',
  voted_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_group_poll_votes_broadcast_fkey foreign key (broadcast_id, workspace_id)
    references manywolf.wa_group_broadcasts (id, workspace_id) on delete cascade,
  constraint wa_group_poll_votes_key unique (send_id, voter_hash),
  constraint wa_group_poll_votes_hash_check check (voter_hash ~ '^[0-9a-f]{64}$')
);
create index wa_group_poll_votes_broadcast_idx on manywolf.wa_group_poll_votes (broadcast_id);
alter table manywolf.wa_group_poll_votes enable row level security;
revoke all on manywolf.wa_group_poll_votes from public, anon, authenticated, service_role;
revoke all on sequence manywolf.wa_group_poll_votes_id_seq from public, anon, authenticated, service_role;

-- c) interna: grava um voto. Devolve counted, removed (opções vazias), stale (mais velho que o gravado), not_ours
-- (não é parte poll nossa nesse grupo e nessa conta), bad_vote (envelope fora do formato) ou unknown_option (só opções
-- que a enquete não tem)
create function manywolf.apply_wa_poll_vote(p_workspace_id uuid, p_account_id uuid, p_data jsonb,
  p_received_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_poll text := p_data->>'poll_id';
  v_group text := p_data->>'group_jid';
  v_hash text := p_data->>'voter_hash';
  v_at timestamptz;
  v_send record;
  v_opts text[];
  v_n int;
begin
  if v_poll is null or v_poll = '' or v_group is null or v_group !~ '@g\.us$' or v_hash is null
     or v_hash !~ '^[0-9a-f]{64}$' or jsonb_typeof(p_data->'options') is distinct from 'array' then
    return 'bad_vote';
  end if;
  v_at := case when jsonb_typeof(p_data->'at') = 'number' and (p_data->>'at')::numeric > 0
               then to_timestamp((p_data->>'at')::numeric / 1000) else p_received_at end;
  select s.id, s.broadcast_id, s.group_id, b.poll_options into v_send
  from manywolf.wa_group_broadcast_sends s
  join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id and b.workspace_id = s.workspace_id
  join manywolf.wa_groups g on g.id = s.group_id and g.workspace_id = s.workspace_id
  where s.workspace_id = p_workspace_id and b.wa_account_id = p_account_id and s.part = 'poll'
    and s.provider_message_id = v_poll and g.group_jid = v_group
  limit 1;
  if not found then
    return 'not_ours';
  end if;
  v_opts := array(select distinct o from jsonb_array_elements_text(p_data->'options') o
                  where o = any (v_send.poll_options) order by o);
  if jsonb_array_length(p_data->'options') > 0 and cardinality(v_opts) = 0 then
    return 'unknown_option';
  end if;
  insert into manywolf.wa_group_poll_votes as pv (workspace_id, send_id, broadcast_id, group_id, voter_hash, options,
    voted_at)
  values (p_workspace_id, v_send.id, v_send.broadcast_id, v_send.group_id, v_hash, v_opts, v_at)
  on conflict (send_id, voter_hash) do update
    set options = excluded.options, voted_at = excluded.voted_at, updated_at = now()
    where pv.voted_at < excluded.voted_at;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return 'stale';
  end if;
  return case when cardinality(v_opts) = 0 then 'removed' else 'counted' end;
end
$$;

-- d) evento da Evolution: o corpo da B4.2j com o ramo poll.vote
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

  elsif v_event = 'poll.vote' then
    -- B9v: voto numa enquete nossa (o envelope do mw-wa-webhook só traz o voter_hash, nunca o votante)
    v_reason := manywolf.apply_wa_poll_vote(v_workspace_id, v_account_id, v_data, v_received_at);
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

-- e) relatório da campanha: o corpo da B9 com os votos da enquete
create or replace function manywolf.wa_group_campaign_report(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c manywolf.wa_group_campaigns;
  v_steps jsonb;
begin
  select * into v_c from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if not found or not manywolf.has_role(v_c.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'send_at', st.send_at, 'kind', st.kind, 'body', st.body,
      'media_asset_id', st.media_asset_id, 'poll_question', st.poll_question, 'poll_options', st.poll_options,
      'poll_multi', st.poll_multi, 'mention_all', st.mention_all, 'status', st.status, 'broadcast_id', st.broadcast_id,
      'broadcast', case when b.id is null then null else jsonb_build_object('status', b.status,
        'pause_reason', b.pause_reason, 'failed_reason', b.failed_reason, 'started_at', b.started_at,
        'finished_at', b.finished_at) end,
      'groups', coalesce((select jsonb_agg(jsonb_build_object('group_id', x.group_id, 'subject', g.subject,
          'status', x.st, 'parts', x.parts) order by x.pos)
        from (select s.group_id, min(s.position) as pos, manywolf.wa_group_send_rollup(array_agg(s.status)) as st,
                jsonb_agg(jsonb_build_object('part', s.part, 'status', s.status, 'error_code', s.error_code,
                  'sent_at', s.sent_at) order by s.part = 'text') as parts
              from manywolf.wa_group_broadcast_sends s
              where s.broadcast_id = st.broadcast_id and s.workspace_id = v_c.workspace_id
              group by s.group_id) x
        join manywolf.wa_groups g on g.id = x.group_id and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
      'votos', case when st.kind = 'poll' then (
        select coalesce(jsonb_agg(jsonb_build_object('opcao', o.opt, 'total', (
            select count(*) from manywolf.wa_group_poll_votes v
            where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and o.opt = any (v.options))::int)
          order by o.ord), '[]'::jsonb)
        from unnest(st.poll_options) with ordinality o(opt, ord)) end,
      'votantes', case when st.kind = 'poll' then (
        select count(*) from manywolf.wa_group_poll_votes v
        where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and cardinality(v.options) > 0)::int end,
      'leitura', case when st.kind = 'poll' then 'ativa' end)
      order by st.send_at, st.id), '[]'::jsonb)
  into v_steps
  from manywolf.wa_group_campaign_steps st
  left join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id and b.workspace_id = v_c.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id;
  return jsonb_build_object('id', v_c.id, 'workspace_id', v_c.workspace_id, 'wa_account_id', v_c.wa_account_id,
    'name', v_c.name, 'group_ids', v_c.group_ids, 'status', v_c.status, 'draft_revision', v_c.draft_revision,
    'created_by', v_c.created_by, 'created_at', v_c.created_at, 'updated_at', v_c.updated_at, 'steps', v_steps);
end
$$;

-- f) permissões: a interna para ninguém (create or replace mantém as das 2 alteradas)
revoke execute on function manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz) from public, anon, authenticated,
  service_role;

commit;
