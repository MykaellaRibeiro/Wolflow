begin;

-- B17: aba Resultados do WhatsApp (decisões da dona e do tech lead, 03/11; levantamento de 03/11).
-- 1) Quem votou: wa_group_poll_votes ganha voter_jid, voter_phone e voter_name (nulos nos votos de antes); o hash
--    continua sendo a identidade e a chave da contagem. O mw-wa-webhook manda os 3 no envelope poll.vote.
-- 2) Quem mandou mensagem num grupo: envelope novo group.message (grupo, quem mandou, telefone, nome, key.id; nunca o
--    texto nem o tipo de mídia), que soma 1 no agregado diário wa_group_activity, só em grupo ativo da conta. A
--    gravação nasce DESLIGADA: wa_group_capture.messages_enabled (só o dono e as funções do banco; o mw-wa-webhook lê
--    pela wa_group_messages_enabled, só service_role); desligada, o webhook descarta como antes e a ingest ignora.
--    O voto contado também soma 1 em wa_group_activity.votes.
-- 3) wa_group_participants.name: o último pushName visto (voto ou mensagem). Nenhum contato é criado por isso.
-- 4) RPCs da aba: wa_group_results_summary (qualquer papel), wa_group_movements e wa_group_interactions (admin e
--    editor). Erros: P0002 → 42501 "Só admin e editor veem nomes e números." → 22023. O LID nunca sai.
-- 5) wa_group_forget_person (só admin) e a retenção diária (cron mw-wa-group-retention): 12 meses em
--    wa_group_activity, wa_group_events e participantes que saíram; nos votos, zera as 3 colunas e mantém o hash; os
--    webhook_events da Evolution já processados ou ignorados saem com 30 dias (nada os lê depois: só a ingest, pelo
--    id do evento atual).
-- ingest_wa_event (corpo da B11e, 20270117120000) e apply_wa_poll_vote (corpo da B9v3, 20270111120000): create or
-- replace, mesmas assinaturas, respostas, atributos e grants; só os trechos marcados B17.

-- a) guarda: nada da B17; a ingest e a apply_wa_poll_vote numa versão cada, com o md5 (LF) de antes
do $$
begin
  if exists (select 1 from information_schema.tables
             where table_schema = 'manywolf' and table_name in ('wa_group_activity', 'wa_group_capture')) then
    raise exception 'A B17 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '84f29b3a9ec29b14dab1f8c03c6005e2')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'e59198b531a8e7b9c88c7edb766227f3') then
    raise exception 'ingest_wa_event ou apply_wa_poll_vote diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) colunas novas
alter table manywolf.wa_group_participants add column name text;
comment on column manywolf.wa_group_participants.name is
  'B17: o último pushName visto num voto ou numa mensagem do grupo; nulo sem nenhum.';
alter table manywolf.wa_group_poll_votes
  add column voter_jid text,
  add column voter_phone text,
  add column voter_name text;
comment on column manywolf.wa_group_poll_votes.voter_jid is
  'B17: o jid usado no voto (o número quando veio; senão o LID). Nunca sai nas RPCs. Zerado com 12 meses.';

-- c) interruptor da gravação de mensagens de grupo (uma linha; nasce desligado)
create table manywolf.wa_group_capture (
  id boolean primary key default true,
  messages_enabled boolean not null default false,
  updated_at timestamptz not null default now(),
  constraint wa_group_capture_one_row check (id)
);
insert into manywolf.wa_group_capture (id, messages_enabled) values (true, false);
alter table manywolf.wa_group_capture enable row level security;
revoke all on manywolf.wa_group_capture from public, anon, authenticated, service_role;

create function manywolf.wa_group_messages_enabled()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select c.messages_enabled from manywolf.wa_group_capture c where c.id), false)
$$;
revoke execute on function manywolf.wa_group_messages_enabled() from public, anon, authenticated;
grant execute on function manywolf.wa_group_messages_enabled() to service_role;

-- d) agregado diário de quem interagiu num grupo (mensagens e votos), por dia no fuso do workspace; sem texto
create table manywolf.wa_group_activity (
  workspace_id uuid not null,
  group_id uuid not null,
  day date not null,
  participant_jid text not null,
  phone text,
  name text,
  messages int not null default 0,
  votes int not null default 0,
  first_at timestamptz not null,
  last_at timestamptz not null,
  primary key (group_id, day, participant_jid),
  constraint wa_group_activity_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete cascade,
  constraint wa_group_activity_counts_check check (messages >= 0 and votes >= 0)
);
create index wa_group_activity_workspace_day_idx on manywolf.wa_group_activity (workspace_id, day);
alter table manywolf.wa_group_activity enable row level security;
revoke all on manywolf.wa_group_activity from public, anon, authenticated, service_role;

-- estadias (o add anterior de cada remove) e listas por grupo
create index wa_group_events_person_idx on manywolf.wa_group_events (group_id, participant_jid, occurred_at);

-- e) interna: soma 1 mensagem ou 1 voto de quem interagiu, num grupo ativo da conta. Devolve counted, disabled
-- (mensagem com a gravação desligada), group_inactive, self (o próprio número) ou bad (sem quem mandou)
create function manywolf.apply_wa_group_activity(p_workspace_id uuid, p_account_id uuid, p_group_jid text,
  p_jid text, p_phone text, p_name text, p_at timestamptz, p_kind text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_group uuid;
  v_tz text;
  v_phone text := substring(coalesce(p_phone, '') from '^([0-9]{8,15})$');
  v_name text := nullif(left(btrim(coalesce(p_name, '')), 100), '');
  v_jid text := nullif(btrim(coalesce(p_jid, '')), '');
  v_self text;
begin
  if v_jid is null or length(v_jid) > 128 or p_kind not in ('message', 'vote') or p_at is null then
    return 'bad';
  end if;
  if p_kind = 'message' and not manywolf.wa_group_messages_enabled() then
    return 'disabled';
  end if;
  select g.id into v_group
  from manywolf.wa_groups g
  where g.workspace_id = p_workspace_id and g.wa_account_id = p_account_id and g.group_jid = p_group_jid
    and g.self_is_member;
  if v_group is null then
    return 'group_inactive';
  end if;
  -- só o LID: o telefone que a sincronização já guardou para o mesmo jid no grupo
  if v_phone is null then
    select gp.phone into v_phone
    from manywolf.wa_group_participants gp
    where gp.group_id = v_group and gp.participant_jid = v_jid;
  end if;
  select a.phone into v_self from manywolf.wa_accounts a where a.id = p_account_id;
  if v_phone is not null and v_phone = v_self then
    return 'self';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;

  insert into manywolf.wa_group_activity as a
    (workspace_id, group_id, day, participant_jid, phone, name, messages, votes, first_at, last_at)
  values (p_workspace_id, v_group, (p_at at time zone v_tz)::date, v_jid, v_phone, v_name,
    case when p_kind = 'message' then 1 else 0 end, case when p_kind = 'vote' then 1 else 0 end, p_at, p_at)
  on conflict (group_id, day, participant_jid) do update
    set messages = a.messages + excluded.messages, votes = a.votes + excluded.votes,
        phone = coalesce(excluded.phone, a.phone), name = coalesce(excluded.name, a.name),
        first_at = least(a.first_at, excluded.first_at), last_at = greatest(a.last_at, excluded.last_at);

  if v_name is not null then
    update manywolf.wa_group_participants gp
    set name = v_name
    where gp.group_id = v_group and gp.workspace_id = p_workspace_id
      and (gp.participant_jid = v_jid or (v_phone is not null and gp.phone = v_phone))
      and gp.name is distinct from v_name;
  end if;
  return 'counted';
end
$$;
revoke execute on function manywolf.apply_wa_group_activity(uuid, uuid, text, text, text, text, timestamptz, text)
  from public, anon, authenticated, service_role;

-- f) apply_wa_poll_vote: a da B9v3 (20270111120000), com quem votou
create or replace function manywolf.apply_wa_poll_vote(p_workspace_id uuid, p_account_id uuid, p_data jsonb,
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
  -- B9v3: o id do webhook_events do voto (a ingest_wa_event o acrescenta; nunca vem do mw-wa-webhook)
  v_event bigint := case when jsonb_typeof(p_data->'webhook_event_id') = 'number'
                          then (p_data->>'webhook_event_id')::bigint end;
  v_at timestamptz;
  v_send record;
  v_opts text[];
  v_n int;
  -- B17: quem votou (o hash continua sendo a identidade e a chave da contagem); o jid nunca sai nas RPCs
  v_vjid text := nullif(left(btrim(coalesce(p_data->>'voter_jid', '')), 128), '');
  v_vphone text := substring(coalesce(p_data->>'voter_phone', '') from '^([0-9]{8,15})$');
  v_vname text := nullif(left(btrim(coalesce(p_data->>'voter_name', '')), 100), '');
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
    voted_at, received_at, webhook_event_id, voter_jid, voter_phone, voter_name)
  values (p_workspace_id, v_send.id, v_send.broadcast_id, v_send.group_id, v_hash, v_opts, v_at, p_received_at, v_event,
    v_vjid, v_vphone, v_vname)
  on conflict (send_id, voter_hash) do update
    set options = excluded.options, voted_at = excluded.voted_at, received_at = excluded.received_at,
        webhook_event_id = excluded.webhook_event_id, updated_at = now(),
        -- B17: quem votou, sem apagar o que já se sabia
        voter_jid = coalesce(excluded.voter_jid, pv.voter_jid), voter_phone = coalesce(excluded.voter_phone, pv.voter_phone),
        voter_name = coalesce(excluded.voter_name, pv.voter_name)
    -- B9v3: vale o mais novo pelo at e, em empate exato, o que chegou por último pela chegada gravada (received_at e o
    -- id do evento), não o que o banco processou por último; o voto gravado antes da B9v3 (sem os 2) perde no empate
    where (pv.voted_at, coalesce(pv.received_at, '-infinity'::timestamptz), coalesce(pv.webhook_event_id, 0))
      < (excluded.voted_at, coalesce(excluded.received_at, '-infinity'::timestamptz), coalesce(excluded.webhook_event_id, 0));
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return 'stale';
  end if;
  return case when cardinality(v_opts) = 0 then 'removed' else 'counted' end;
end
$$;

-- g) ingest_wa_event: a da B11e (20270117120000), com o voto contado em quem interagiu e o group.message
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

-- h) cursor opaco das listas: "<microssegundos desde 1970>.<chave>" em base64; nulo ou fora do formato: 22023
create function manywolf.wa_results_cursor_decode(p_cursor text, p_key_pattern text)
returns text[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text;
begin
  begin
    v_text := convert_from(decode(p_cursor, 'base64'), 'UTF8');
  exception when others then
    raise exception 'Página inválida. Recarregue a lista.' using errcode = '22023';
  end;
  if v_text is null or v_text !~ ('^[0-9]{1,20}\.' || p_key_pattern || '$') then
    raise exception 'Página inválida. Recarregue a lista.' using errcode = '22023';
  end if;
  return string_to_array(v_text, '.');
end
$$;
revoke execute on function manywolf.wa_results_cursor_decode(text, text) from public, anon, authenticated, service_role;

-- i) resumo da aba (qualquer papel): só números. Período de 1 a 92 dias no fuso do workspace; grupo opcional.
-- Estadia: um add seguido, na ordem total (occurred_at, posição, id), do remove da mesma pessoa no mesmo grupo; o tempo
-- médio é o das estadias fechadas por um remove do período. A base (presente antes da 1ª sincronização, sem add) fica
-- fora da média e aparece em ja_estavam. O próprio número fica fora de tudo.
create function manywolf.wa_group_results_summary(p_workspace_id uuid, p_from date, p_to date,
  p_group_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c_sync_pos constant bigint := 9223372036854775807;
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_out jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_id is not null and not exists (
      select 1 from manywolf.wa_groups g where g.id = p_group_id and g.workspace_id = p_workspace_id) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  with grp as (
    select g.id, a.phone as self_phone
    from manywolf.wa_groups g
    join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
    where g.workspace_id = p_workspace_id and (p_group_id is null or g.id = p_group_id)
  ),
  ev as (
    select e.id, e.group_id, e.participant_jid, e.action, e.occurred_at,
      coalesce(e.webhook_event_id, c_sync_pos) as pos
    from manywolf.wa_group_events e
    join grp on grp.id = e.group_id
    where e.workspace_id = p_workspace_id and e.phone is distinct from grp.self_phone
  ),
  per as (
    select * from ev where ev.occurred_at >= v_start and ev.occurred_at < v_end
  ),
  stays as (
    select extract(epoch from r.occurred_at - prev.occurred_at) as secs
    from per r
    cross join lateral (
      select p.action, p.occurred_at
      from ev p
      where p.group_id = r.group_id and p.participant_jid = r.participant_jid
        and (p.occurred_at, p.pos, p.id) < (r.occurred_at, r.pos, r.id)
      order by p.occurred_at desc, p.pos desc, p.id desc
      limit 1
    ) prev
    where r.action = 'remove' and prev.action = 'add'
  ),
  now_in as (
    select gp.is_base
    from manywolf.wa_group_participants gp
    join grp on grp.id = gp.group_id
    where gp.workspace_id = p_workspace_id and gp.left_at is null and gp.phone is distinct from grp.self_phone
  ),
  act as (
    select x.participant_jid, x.phone, x.messages, x.votes
    from manywolf.wa_group_activity x
    join grp on grp.id = x.group_id
    where x.workspace_id = p_workspace_id and x.day between p_from and p_to
  )
  select jsonb_build_object(
    'entradas', (select count(*) from per where per.action = 'add'),
    'saidas', (select count(*) from per where per.action = 'remove'),
    'estadias_fechadas', (select count(*) from stays),
    'tempo_medio_segundos', (select round(avg(stays.secs))::bigint from stays),
    'ainda_no_grupo', (select count(*) from now_in where not now_in.is_base),
    'ja_estavam', (select count(*) from now_in where now_in.is_base),
    'pessoas_que_interagiram', (select count(distinct coalesce(act.phone, act.participant_jid)) from act
                                where act.messages + act.votes > 0),
    'mensagens', (select coalesce(sum(act.messages), 0) from act),
    'votos', (select coalesce(sum(act.votes), 0) from act))
  into v_out;
  return v_out;
end
$$;

-- j) entradas e saídas de um grupo (admin e editor), da mais nova para a mais velha, com o nome e o número; sem número
-- (só LID): phone nulo e so_lid true. stay_seconds na saída que fecha uma estadia
create function manywolf.wa_group_movements(p_workspace_id uuid, p_group_id uuid, p_from date, p_to date,
  p_action text default null, p_cursor text default null, p_limit int default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c_sync_pos constant bigint := 9223372036854775807;
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_self text;
  v_cur text[];
  v_cur_at timestamptz;
  v_cur_id bigint;
  v_items jsonb;
  v_next text;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select a.phone into v_self
  from manywolf.wa_groups g
  join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
  where g.id = p_group_id and g.workspace_id = p_workspace_id;
  if not found then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor veem nomes e números.' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise exception 'A página tem de 1 a 100 itens.' using errcode = '22023';
  end if;
  if p_action is not null and p_action not in ('add', 'remove') then
    raise exception 'Filtro de entrada ou saída inválido.' using errcode = '22023';
  end if;
  if p_cursor is not null then
    v_cur := manywolf.wa_results_cursor_decode(p_cursor, '[0-9]{1,20}');
    v_cur_at := 'epoch'::timestamptz + v_cur[1]::bigint * interval '1 microsecond';
    v_cur_id := v_cur[2]::bigint;
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  with page as (
    select e.id, e.occurred_at, e.action, e.participant_jid, coalesce(e.webhook_event_id, c_sync_pos) as pos,
      coalesce(e.phone, gp.phone) as phone, gp.name
    from manywolf.wa_group_events e
    left join manywolf.wa_group_participants gp on gp.group_id = e.group_id and gp.participant_jid = e.participant_jid
    where e.group_id = p_group_id and e.workspace_id = p_workspace_id
      and e.occurred_at >= v_start and e.occurred_at < v_end
      and (p_action is null or e.action = p_action)
      and coalesce(e.phone, gp.phone) is distinct from v_self
      and (p_cursor is null or (e.occurred_at, e.id) < (v_cur_at, v_cur_id))
    order by e.occurred_at desc, e.id desc
    limit p_limit + 1
  ),
  numbered as (
    select page.*, row_number() over (order by page.occurred_at desc, page.id desc) as rn from page
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'occurred_at', n.occurred_at, 'action', n.action, 'name', n.name, 'phone', n.phone, 'so_lid', n.phone is null,
      'stay_seconds', case when n.action = 'remove' then (
        select round(extract(epoch from n.occurred_at - p.occurred_at))::bigint
        from (
          select e2.action, e2.occurred_at
          from manywolf.wa_group_events e2
          where e2.group_id = p_group_id and e2.participant_jid = n.participant_jid
            and (e2.occurred_at, coalesce(e2.webhook_event_id, c_sync_pos), e2.id) < (n.occurred_at, n.pos, n.id)
          order by e2.occurred_at desc, coalesce(e2.webhook_event_id, c_sync_pos) desc, e2.id desc
          limit 1
        ) p
        where p.action = 'add') end)
      order by n.occurred_at desc, n.id desc) filter (where n.rn <= p_limit), '[]'::jsonb),
    case when count(*) > p_limit then
      (select encode(convert_to((extract(epoch from l.occurred_at) * 1000000)::bigint::text || '.' || l.id::text,
         'UTF8'), 'base64')
       from numbered l where l.rn = p_limit) end
  into v_items, v_next
  from numbered n;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- k) quem interagiu num grupo (admin e editor): mensagens e votos do período por pessoa, da última interação para
-- trás; sem número (só LID): phone nulo e so_lid true. O texto das mensagens não existe em lugar nenhum
create function manywolf.wa_group_interactions(p_workspace_id uuid, p_group_id uuid, p_from date, p_to date,
  p_cursor text default null, p_limit int default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_self text;
  v_cur text[];
  v_cur_at timestamptz;
  v_cur_key text;
  v_items jsonb;
  v_next text;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select a.phone into v_self
  from manywolf.wa_groups g
  join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
  where g.id = p_group_id and g.workspace_id = p_workspace_id;
  if not found then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor veem nomes e números.' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise exception 'A página tem de 1 a 100 itens.' using errcode = '22023';
  end if;
  if p_cursor is not null then
    v_cur := manywolf.wa_results_cursor_decode(p_cursor, '[0-9a-f]{32}');
    v_cur_at := 'epoch'::timestamptz + v_cur[1]::bigint * interval '1 microsecond';
    v_cur_key := v_cur[2];
  end if;

  with agg as (
    select x.participant_jid, md5(x.participant_jid) as k, sum(x.messages)::int as messages, sum(x.votes)::int as votes,
      max(x.last_at) as last_at, max(x.phone) as phone,
      (array_agg(x.name order by x.last_at desc) filter (where x.name is not null))[1] as name
    from manywolf.wa_group_activity x
    where x.group_id = p_group_id and x.workspace_id = p_workspace_id and x.day between p_from and p_to
    group by x.participant_jid
  ),
  page as (
    select agg.k, agg.last_at, agg.messages, agg.votes, coalesce(agg.phone, gp.phone) as phone,
      coalesce(agg.name, gp.name) as name
    from agg
    left join manywolf.wa_group_participants gp on gp.group_id = p_group_id and gp.participant_jid = agg.participant_jid
    where agg.messages + agg.votes > 0 and coalesce(agg.phone, gp.phone) is distinct from v_self
      and (p_cursor is null or (agg.last_at, agg.k) < (v_cur_at, v_cur_key))
    order by agg.last_at desc, agg.k desc
    limit p_limit + 1
  ),
  numbered as (
    select page.*, row_number() over (order by page.last_at desc, page.k desc) as rn from page
  )
  select
    coalesce(jsonb_agg(jsonb_build_object('name', n.name, 'phone', n.phone, 'so_lid', n.phone is null,
      'messages', n.messages, 'votes', n.votes, 'last_at', n.last_at)
      order by n.last_at desc, n.k desc) filter (where n.rn <= p_limit), '[]'::jsonb),
    case when count(*) > p_limit then
      (select encode(convert_to((extract(epoch from l.last_at) * 1000000)::bigint::text || '.' || l.k, 'UTF8'), 'base64')
       from numbered l where l.rn = p_limit) end
  into v_items, v_next
  from numbered n;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- l) esquecer uma pessoa no workspace (só admin): pelo número, e pelos jids em que ele apareceu; apaga participantes,
-- eventos e atividade; nos votos, zera quem votou e mantém o hash (a contagem continua)
create function manywolf.wa_group_forget_person(p_workspace_id uuid, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jids text[];
  v_part int;
  v_ev int;
  v_act int;
  v_votes int;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só admin pode apagar os dados de uma pessoa.' using errcode = '42501';
  end if;
  if p_phone is null or p_phone !~ '^[0-9]{8,15}$' then
    raise exception 'Informe o número só com dígitos (de 8 a 15).' using errcode = '22023';
  end if;
  select coalesce(array_agg(distinct j), '{}') into v_jids
  from (
    select gp.participant_jid as j from manywolf.wa_group_participants gp
    where gp.workspace_id = p_workspace_id and gp.phone = p_phone
    union all
    select x.participant_jid from manywolf.wa_group_activity x
    where x.workspace_id = p_workspace_id and x.phone = p_phone
    union all
    select v.voter_jid from manywolf.wa_group_poll_votes v
    where v.workspace_id = p_workspace_id and v.voter_phone = p_phone and v.voter_jid is not null
  ) s;

  delete from manywolf.wa_group_events e
  where e.workspace_id = p_workspace_id and (e.phone = p_phone or e.participant_jid = any (v_jids));
  get diagnostics v_ev = row_count;
  delete from manywolf.wa_group_participants gp
  where gp.workspace_id = p_workspace_id and (gp.phone = p_phone or gp.participant_jid = any (v_jids));
  get diagnostics v_part = row_count;
  delete from manywolf.wa_group_activity x
  where x.workspace_id = p_workspace_id and (x.phone = p_phone or x.participant_jid = any (v_jids));
  get diagnostics v_act = row_count;
  update manywolf.wa_group_poll_votes v
  set voter_jid = null, voter_phone = null, voter_name = null, updated_at = now()
  where v.workspace_id = p_workspace_id and (v.voter_phone = p_phone or v.voter_jid = any (v_jids));
  get diagnostics v_votes = row_count;
  return jsonb_build_object('participantes', v_part, 'eventos', v_ev, 'atividade', v_act, 'votos', v_votes);
end
$$;

-- m) retenção diária (cron mw-wa-group-retention, como dono): 12 meses nos dados de pessoas dos grupos; 30 dias nos
-- webhook_events da Evolution já processados ou ignorados
create function manywolf.wa_group_retention()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_act int;
  v_ev int;
  v_part int;
  v_votes int;
  v_hooks int;
begin
  delete from manywolf.wa_group_activity x where x.last_at < now() - interval '12 months';
  get diagnostics v_act = row_count;
  delete from manywolf.wa_group_events e where e.occurred_at < now() - interval '12 months';
  get diagnostics v_ev = row_count;
  delete from manywolf.wa_group_participants gp
  where gp.left_at is not null and gp.left_at < now() - interval '12 months';
  get diagnostics v_part = row_count;
  update manywolf.wa_group_poll_votes v
  set voter_jid = null, voter_phone = null, voter_name = null
  where v.voted_at < now() - interval '12 months'
    and (v.voter_jid is not null or v.voter_phone is not null or v.voter_name is not null);
  get diagnostics v_votes = row_count;
  delete from manywolf.webhook_events w
  where w.provider = 'evolution' and w.status in ('processed', 'ignored') and w.received_at < now() - interval '30 days';
  get diagnostics v_hooks = row_count;
  return jsonb_build_object('atividade', v_act, 'eventos', v_ev, 'participantes', v_part, 'votos', v_votes,
    'webhooks', v_hooks);
end
$$;
revoke execute on function manywolf.wa_group_retention() from public, anon, authenticated, service_role;
select cron.schedule('mw-wa-group-retention', '53 4 * * *', $$select manywolf.wa_group_retention()$$);

-- n) permissões das RPCs da aba: só authenticated (o papel é conferido dentro)
revoke execute on function manywolf.wa_group_results_summary(uuid, date, date, uuid) from public, anon, service_role;
revoke execute on function manywolf.wa_group_movements(uuid, uuid, date, date, text, text, int)
  from public, anon, service_role;
revoke execute on function manywolf.wa_group_interactions(uuid, uuid, date, date, text, int)
  from public, anon, service_role;
revoke execute on function manywolf.wa_group_forget_person(uuid, text) from public, anon, service_role;
grant execute on function manywolf.wa_group_results_summary(uuid, date, date, uuid) to authenticated;
grant execute on function manywolf.wa_group_movements(uuid, uuid, date, date, text, text, int) to authenticated;
grant execute on function manywolf.wa_group_interactions(uuid, uuid, date, date, text, int) to authenticated;
grant execute on function manywolf.wa_group_forget_person(uuid, text) to authenticated;

commit;
