begin;

-- Número de WhatsApp por workspace (B4.1), conectado pela Evolution 2.3.7 por QR Code, uma instância por número
-- (mw-<id da conta>). provider deixa o mesmo desenho aberto para a cloud_api (B4.x), que ganha as colunas dela lá.
-- Grupos, participantes e entradas e saídas vêm do webhook (mw-wa-webhook → store_wa_webhook_event, que grava o evento
-- e o job wa_process_event juntos → worker → ingest_wa_event).
-- Mensagem e status de entrega ficam só em webhook_events: conversa na caixa de entrada é o B4.4, que troca o
-- conversations_account_by_channel_check (b1_6b:10-12). Token e QR nunca em tabela. Aceite do risco do disparo no
-- privado por Evolution: só o registro (accept_wa_private_send_risk); o disparo é do B4.x (docs/decisions/005).

-- a) guarda: nada da B4.1 existe ainda (create function com assinatura nova faria overload) e o notify_workspace
-- é o da B2.5c
do $$
begin
  if exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname in ('upsert_wa_contact', 'start_wa_connection', 'ingest_wa_event',
         'store_wa_webhook_event', 'accept_wa_private_send_risk'))
     or exists (
       select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'manywolf'
         and c.relname in ('wa_accounts', 'wa_groups', 'wa_group_participants', 'wa_group_events'))
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'notify_workspace'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_kind text, p_body text') then
    raise exception 'B4.1 já aplicada em parte ou notify_workspace diferente da B2.5c; nada foi aplicado.';
  end if;
end
$$;

-- b) tabelas
create table manywolf.wa_accounts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  provider text not null,
  -- dígitos do jid do número, gravados no open (o número BR pode vir sem o 9; normalizar é do B4.1b)
  phone text,
  profile_name text,
  evolution_instance text,
  status text not null default 'pending_qr',
  -- statusReason da Evolution no close, qr_limit no refused, texto do número já conectado em outra conta no open
  status_reason text,
  -- received_at do último evento de conexão aplicado (ou do start_wa_connection): evento mais velho não volta status
  status_event_at timestamptz not null default now(),
  connected_at timestamptz,
  -- aceite do risco do disparo no privado por este número (accept_wa_private_send_risk), gravado uma vez
  private_send_risk_accepted_at timestamptz,
  private_send_risk_accepted_by uuid references auth.users(id) on delete set null,
  private_send_risk_terms_version text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_accounts_provider_check check (provider in ('evolution', 'cloud_api')),
  constraint wa_accounts_status_check check (status in ('pending_qr', 'connected', 'disconnected')),
  constraint wa_accounts_evolution_instance_check check ((provider = 'evolution') = (evolution_instance is not null)),
  constraint wa_accounts_phone_check check (phone is null or phone ~ '^[0-9]{8,15}$'),
  constraint wa_accounts_private_send_risk_check
    check ((private_send_risk_accepted_at is null) = (private_send_risk_terms_version is null)),
  constraint wa_accounts_evolution_instance_key unique (evolution_instance),
  constraint wa_accounts_id_workspace_key unique (id, workspace_id)
);
create index wa_accounts_workspace_id_idx on manywolf.wa_accounts (workspace_id);
-- número bloqueado só enquanto connected: um por provedor; outro workspace é recusado também com provedor diferente,
-- no open do ingest_wa_event. pending_qr e disconnected guardam o número da conexão anterior e não reservam
create unique index wa_accounts_provider_phone_key on manywolf.wa_accounts (provider, phone)
  where status = 'connected';

create table manywolf.wa_groups (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  wa_account_id uuid not null,
  group_jid text not null,
  subject text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_groups_account_fkey foreign key (wa_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete cascade,
  constraint wa_groups_account_jid_key unique (wa_account_id, group_jid),
  constraint wa_groups_id_workspace_key unique (id, workspace_id)
);
create index wa_groups_workspace_id_idx on manywolf.wa_groups (workspace_id);

-- estado atual de quem está ou esteve no grupo; participante só com @lid fica sem phone e sem contato
create table manywolf.wa_group_participants (
  workspace_id uuid not null,
  group_id uuid not null,
  participant_jid text not null,
  phone text,
  contact_id uuid,
  joined_at timestamptz,
  left_at timestamptz,
  -- received_at do último evento aplicado: evento mais velho processado depois não muda o estado
  changed_at timestamptz not null,
  primary key (group_id, participant_jid),
  constraint wa_group_participants_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete cascade,
  constraint wa_group_participants_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete set null (contact_id)
);
create index wa_group_participants_workspace_id_idx on manywolf.wa_group_participants (workspace_id);
create index wa_group_participants_contact_idx on manywolf.wa_group_participants (contact_id)
  where contact_id is not null;

-- entradas e saídas; uma linha por participante de cada evento do webhook (sem FK: retenção de webhook_events não apaga)
create table manywolf.wa_group_events (
  id bigserial primary key,
  workspace_id uuid not null,
  group_id uuid not null,
  webhook_event_id bigint not null,
  participant_jid text not null,
  phone text,
  contact_id uuid,
  action text not null,
  author_jid text,
  occurred_at timestamptz not null,
  created_at timestamptz not null default now(),
  constraint wa_group_events_action_check check (action in ('add', 'remove')),
  constraint wa_group_events_event_participant_key unique (webhook_event_id, participant_jid),
  constraint wa_group_events_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete cascade,
  constraint wa_group_events_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete set null (contact_id)
);
create index wa_group_events_group_idx on manywolf.wa_group_events (group_id, occurred_at desc);
create index wa_group_events_workspace_idx on manywolf.wa_group_events (workspace_id, occurred_at desc);

-- c) contato do WhatsApp por (workspace, dígitos do jid), no molde do upsert_ig_contact (b1_9:4-33). O nome do
-- WhatsApp só preenche o vazio: o nome dado pela equipe fica
create function manywolf.upsert_wa_contact(p_workspace_id uuid, p_phone text, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_contact_id uuid;
begin
  if p_workspace_id is null or p_phone is null or p_phone !~ '^[0-9]{8,15}$' then
    raise exception 'upsert_wa_contact: workspace e telefone em dígitos obrigatórios' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || ':whatsapp:' || p_phone, 0));

  select cc.contact_id into v_contact_id
  from manywolf.contact_channels cc
  where cc.workspace_id = p_workspace_id and cc.channel = 'whatsapp' and cc.external_id = p_phone;

  if v_contact_id is null then
    insert into manywolf.contacts (workspace_id, name, phone)
    values (p_workspace_id, p_name, '+' || p_phone)
    returning id into v_contact_id;
    insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
    values (p_workspace_id, v_contact_id, 'whatsapp', p_phone);
  elsif p_name is not null then
    update manywolf.contacts c
    set name = p_name, updated_at = now()
    where c.id = v_contact_id and c.workspace_id = p_workspace_id and c.name is null;
  end if;

  return v_contact_id;
end
$$;

-- d) conexão pedida pelo admin (mw-wa-connect, que confere o papel): grava pending_qr antes da chamada à Evolution.
-- Limite de 3 números fora de disconnected por workspace, sob o lock do workspace (mesma regra da B3.8). Conta nova:
-- created; disconnected voltando: reconnecting (conta no limite); pending_qr: pending (QR novo, sem mudar nada);
-- connected: already_connected; conta de outro workspace ou inexistente: not_found
create function manywolf.start_wa_connection(p_workspace_id uuid, p_wa_account_id uuid)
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

  if p_wa_account_id is not null then
    select a.id, a.evolution_instance, a.status into v_id, v_instance, v_status
    from manywolf.wa_accounts a
    where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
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

  if v_id is not null then
    update manywolf.wa_accounts a
    set status = 'pending_qr', status_reason = null, status_event_at = now(), updated_at = now()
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

-- e) evento da Evolution gravado pelo mw-wa-webhook, numa transação. Conta pela instância; o workspace vem da conta,
-- nunca do payload. Telefone só de jid @s.whatsapp.net (ou phoneNumber do participante); @lid fica sem telefone.
-- connection.update: open conecta; número connected em outra conta (outro workspace em qualquer provedor, este na
-- Evolution): disconnected com o motivo em texto, 1 aviso e logout_instance para o worker fazer o logout na Evolution
-- (reason number_in_use). close (a Evolution só manda na queda definitiva, a de rede reconecta calada) e refused
-- (limite de QR) desconectam, e connected → disconnected avisa o workspace; em conta já disconnected (o close do
-- próprio logout) não mudam o motivo. messages.upsert e send.message: contato por telefone. messages.update: ignored
-- até o B4.4. groups.upsert: nome do grupo. group-participants.update: add e remove em wa_group_events e no estado do
-- participante. Conta desconectada não processa evento que não seja de conexão
create function manywolf.ingest_wa_event(p_webhook_event_id bigint)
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
  v_status_event_at timestamptz;
  v_state text;
  v_phone text;
  v_contact_id uuid;
  v_group_id uuid;
  v_group_jid text;
  v_action text;
  v_item jsonb;
  v_jid text;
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

  select a.id, a.workspace_id, a.status into v_account_id, v_workspace_id, v_account_status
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
              status_event_at = v_received_at, connected_at = v_received_at, updated_at = now()
          where a.id = v_account_id and a.workspace_id = v_workspace_id;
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
    -- status de entrega e leitura: a mensagem só vira linha de messages no B4.4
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
    end loop;

  elsif v_event = 'group-participants.update' then
    v_group_jid := v_data->>'id';
    v_action := v_data->>'action';
    if v_group_jid is null or v_group_jid !~ '@g\.us$' then
      v_result := 'ignored';
      v_reason := 'no_group';
    elsif v_action is null or v_action not in ('add', 'remove') then
      -- promote, demote e modify não são entrada nem saída
      v_result := 'ignored';
      v_reason := coalesce(v_action, 'no_action');
    else
      insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid)
      values (v_workspace_id, v_account_id, v_group_jid)
      on conflict (wa_account_id, group_jid) do nothing;
      select g.id into v_group_id
      from manywolf.wa_groups g
      where g.wa_account_id = v_account_id and g.group_jid = v_group_jid;

      -- Baileys 7 manda objeto {id, phoneNumber, ...}; versões antigas, o jid em texto
      for v_item in
        select p from jsonb_array_elements(case when jsonb_typeof(v_data->'participants') = 'array'
          then v_data->'participants' else '[]'::jsonb end) p
      loop
        v_jid := case jsonb_typeof(v_item) when 'string' then v_item #>> '{}' when 'object' then v_item->>'id' end;
        continue when v_jid is null or btrim(v_jid) = '';
        v_phone := coalesce(substring(v_jid from c_phone),
          case when jsonb_typeof(v_item) = 'object' then substring(v_item->>'phoneNumber' from c_phone) end);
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
      end loop;
      v_contact_id := null;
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

-- f) mw-wa-webhook grava o evento e o job wa_process_event numa transação: falha em qualquer parte não deixa nada e a
-- Edge responde erro para a Evolution reenviar. Evento repetido devolve null sem job novo. dedupe_key própria: a
-- varredura de órfãos do Instagram (b1_8a:89-107) só procura process_event:<id> e fica como está
create function manywolf.store_wa_webhook_event(p_event_id text, p_payload jsonb)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id bigint;
begin
  if p_event_id is null or btrim(p_event_id) = '' or p_payload is null then
    raise exception 'store_wa_webhook_event: event_id e payload obrigatórios' using errcode = '22023';
  end if;

  insert into manywolf.webhook_events (provider, event_id, payload)
  values ('evolution', p_event_id, p_payload)
  on conflict (provider, event_id) do nothing
  returning id into v_id;
  if v_id is null then
    return null;
  end if;

  -- sem on conflict: job que não entra desfaz o evento
  insert into manywolf.jobs (kind, payload, dedupe_key)
  values ('wa_process_event', jsonb_build_object('webhook_event_id', v_id), 'wa_process_event:' || v_id);
  return v_id;
end
$$;

-- g) admin aceita o risco do disparo no privado por um número só da Evolution (docs/decisions/005). Grava os 3 campos
-- uma vez: true = gravou; repetir devolve false sem UPDATE. Erros: não encontrado, papel, validação, nesta ordem
create function manywolf.accept_wa_private_send_risk(p_wa_account_id uuid, p_terms_version text)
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
  where a.id = p_wa_account_id;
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
      private_send_risk_terms_version = p_terms_version, updated_at = now()
  where a.id = p_wa_account_id and a.workspace_id = v_workspace_id and a.private_send_risk_accepted_at is null;
  return found;
end
$$;

-- h) RLS: qualquer papel do workspace vê; escrita só por service_role e pelas RPCs
alter table manywolf.wa_accounts enable row level security;
alter table manywolf.wa_groups enable row level security;
alter table manywolf.wa_group_participants enable row level security;
alter table manywolf.wa_group_events enable row level security;

create policy wa_accounts_select_member on manywolf.wa_accounts for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy wa_groups_select_member on manywolf.wa_groups for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy wa_group_participants_select_member on manywolf.wa_group_participants for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy wa_group_events_select_member on manywolf.wa_group_events for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

-- evolution_instance e status_event_at ficam de fora
grant select (id, workspace_id, provider, phone, profile_name, status, status_reason, connected_at,
  private_send_risk_accepted_at, private_send_risk_accepted_by, private_send_risk_terms_version, created_at,
  updated_at) on manywolf.wa_accounts to authenticated;
grant select on manywolf.wa_groups, manywolf.wa_group_participants, manywolf.wa_group_events to authenticated;
grant all on manywolf.wa_accounts, manywolf.wa_groups, manywolf.wa_group_participants, manywolf.wa_group_events
  to service_role;
grant usage, select on sequence manywolf.wa_group_events_id_seq to service_role;

revoke execute on function manywolf.upsert_wa_contact(uuid, text, text) from public, anon, authenticated;
revoke execute on function manywolf.start_wa_connection(uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.ingest_wa_event(bigint) from public, anon, authenticated;
revoke execute on function manywolf.store_wa_webhook_event(text, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.accept_wa_private_send_risk(uuid, text) from public, anon;
grant execute on function manywolf.upsert_wa_contact(uuid, text, text) to service_role;
grant execute on function manywolf.start_wa_connection(uuid, uuid) to service_role;
grant execute on function manywolf.ingest_wa_event(bigint) to service_role;
grant execute on function manywolf.store_wa_webhook_event(text, jsonb) to service_role;
-- o admin chama pelo front; service_role não tem auth.uid() e cairia no P0002
grant execute on function manywolf.accept_wa_private_send_risk(uuid, text) to authenticated;

commit;
