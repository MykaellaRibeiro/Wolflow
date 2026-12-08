begin;

-- B11b: correções do Codex que REPROVOU a B11 (328170a; decisões da dona de 28/10).
-- 1) [SECURITY] cada abertura gravava 1 linha em wa_link_clicks. Agora a própria wa_link_clicks guarda somas: 1 linha
--    por link, hora (UTC, em clicked_at) e tipo (is_bot), com o contador clicks; até 1.000 por link, hora e tipo, e acima
--    disso a open_wa_link redireciona sem contar. As linhas antigas viram as somas equivalentes. wa_link_report e
--    kpis_overview somam o contador (mesma saída).
-- 2) [BUG] a ingest_wa_event gravava o evento add ou remove antes de saber se a alteração dela vencia: o webhook mais
--    velho que a sincronização contava a mesma entrada ou saída 2 vezes. Agora (decisão da dona de 28/10, regra B) o
--    evento entra quando a alteração vence pelo changed_at e é transição (entrada de quem não estava, saída de quem
--    estava; sem linha, como antes), ou quando perde e nenhuma sincronização registrou a mesma ação dessa pessoa a
--    partir do horário do webhook (o webhook fora de ordem da B4.1 continua no histórico).
-- 4) [BUG] a apply_wa_group_members não tirava da base quem voltava: na volta depois da 1ª sincronização completa,
--    is_base = false (quem é base e nunca saiu não muda).
-- O 3 (teto do texto) é no mw-wa-worker; o 5 (robô) fica como está, métrica aproximada. Assinaturas, respostas e
-- grants iguais (create or replace). Guarda: as 5 funções numa versão, com o md5 (LF) de hoje; nada da B11b.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.wa_link_clicks'::regclass and a.attname = 'clicks' and not a.attisdropped) then
    raise exception 'A B11b já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('open_wa_link', 'wa_link_report', 'kpis_overview', 'apply_wa_group_members', 'ingest_wa_event')) <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef
           and (p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) in (
             ('open_wa_link', 'b1a7fc5254525903fbda36e65ad81fac'),
             ('wa_link_report', '61dd576edce34b42aeb353e60a8afc2f'),
             ('kpis_overview', 'c3162bbcc4675ff8614ae517261fc157'),
             ('apply_wa_group_members', '4114da3fd180a442383c58edad46aa6a'),
             ('ingest_wa_event', '42a338f39b9f11ea42b3545a907457d6'))) <> 5 then
    raise exception 'Alguma das 5 funções da B11b não é a esperada; nada foi aplicado.';
  end if;
end
$$;

-- b) cliques somados: as linhas antigas viram 1 por link, hora (UTC) e tipo
alter table manywolf.wa_link_clicks add column clicks integer not null default 1;
with antigas as (
  delete from manywolf.wa_link_clicks k returning k.workspace_id, k.code, k.is_bot, k.clicked_at
)
insert into manywolf.wa_link_clicks (workspace_id, code, is_bot, clicked_at, clicks)
select a.workspace_id, a.code, a.is_bot, date_trunc('hour', a.clicked_at, 'UTC'), count(*)::int
from antigas a
group by a.workspace_id, a.code, a.is_bot, date_trunc('hour', a.clicked_at, 'UTC');
alter table manywolf.wa_link_clicks
  add constraint wa_link_clicks_code_hour_bot_key unique (code, clicked_at, is_bot),
  add constraint wa_link_clicks_clicks_check check (clicks >= 1);

-- c) abertura: soma na linha da hora, até 1.000
create or replace function manywolf.open_wa_link(p_code text, p_bot boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link record;
begin
  if p_code is null or p_bot is null or p_code !~ '^[A-Za-z0-9]{10}$' then
    return null;
  end if;
  select l.workspace_id, l.target_url into v_link from manywolf.wa_tracked_links l where l.code = p_code;
  if not found then
    return null;
  end if;
  -- B11b: 1 linha por link, hora (UTC) e tipo, com contador; acima de 1.000 na hora redireciona sem contar
  insert into manywolf.wa_link_clicks as k (workspace_id, code, is_bot, clicked_at, clicks)
  values (v_link.workspace_id, p_code, p_bot, date_trunc('hour', now(), 'UTC'), 1)
  on conflict on constraint wa_link_clicks_code_hour_bot_key do update set clicks = k.clicks + 1
    where k.clicks < 1000;
  return v_link.target_url;
end
$$;

-- d) relatório: soma dos cliques de pessoa
create or replace function manywolf.wa_link_report(p_workspace_id uuid, p_broadcast_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_broadcast_id is null or not exists (select 1 from manywolf.wa_group_broadcasts b
                                           where b.id = p_broadcast_id and b.workspace_id = p_workspace_id) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  return jsonb_build_object('links', coalesce((
    select jsonb_agg(jsonb_build_object('position', x.position, 'url', x.url, 'clicks', x.clicks, 'groups', x.groups)
                     order by x.position, x.url)
    from (
      select l.position, l.target_url as url, sum(c.n)::int as clicks,
        jsonb_agg(jsonb_build_object('group_id', l.group_id, 'subject', g.subject, 'clicks', c.n)
                  order by g.subject, l.group_id) as groups
      from manywolf.wa_tracked_links l
      join manywolf.wa_groups g on g.id = l.group_id and g.workspace_id = l.workspace_id
      cross join lateral (select coalesce(sum(k.clicks), 0)::int as n from manywolf.wa_link_clicks k
                          where k.code = l.code and not k.is_bot) c
      where l.workspace_id = p_workspace_id and l.broadcast_id = p_broadcast_id
      group by l.position, l.target_url
    ) x), '[]'::jsonb));
end
$$;

-- e) kpis_overview: igual à da B11, com a soma
create or replace function manywolf.kpis_overview(p_workspace_id uuid, p_days int)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_to timestamptz := now();
  v_from timestamptz;
  v_ig jsonb;
  v_wa jsonb;
  v_email jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_days is null or p_days not in (7, 30, 90) then
    raise exception 'Escolha 7, 30 ou 90 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_from := ((v_to at time zone v_tz)::date - (p_days - 1))::timestamp at time zone v_tz;

  -- Instagram: as regras do dashboard_kpis, chamado com o mesmo usuário (auth.uid) e o mesmo período
  v_ig := manywolf.dashboard_kpis(p_workspace_id, v_from, v_to, null, v_tz);

  with acc as (
    select a.id, a.phone, a.status
    from manywolf.wa_accounts a
    where a.workspace_id = p_workspace_id and a.removed_at is null
  ),
  grp as (
    select g.id, acc.phone as self_phone
    from manywolf.wa_groups g
    join acc on acc.id = g.wa_account_id
    where g.workspace_id = p_workspace_id and g.self_is_member is true
  )
  select jsonb_build_object(
    'conectado', exists (select 1 from acc where acc.status = 'connected'),
    'grupos', (select count(*) from grp)::int,
    'participantes', (select count(*) from manywolf.wa_group_participants p join grp on grp.id = p.group_id
                      where p.workspace_id = p_workspace_id and p.left_at is null
                        and (grp.self_phone is null or p.phone is distinct from grp.self_phone))::int,
    'enviados', (select count(*) from manywolf.wa_group_broadcast_sends s
                 where s.workspace_id = p_workspace_id and s.status = 'sent'
                   and s.sent_at >= v_from and s.sent_at < v_to)::int,
    'falhas', (select count(*) from manywolf.wa_group_broadcast_sends s
               where s.workspace_id = p_workspace_id and s.status in ('failed', 'unknown')
                 and s.updated_at >= v_from and s.updated_at < v_to)::int,
    'entradas', (select count(*) from manywolf.wa_group_events e join grp on grp.id = e.group_id
                 where e.workspace_id = p_workspace_id and e.action = 'add'
                   and e.occurred_at >= v_from and e.occurred_at < v_to
                   and (grp.self_phone is null or e.phone is distinct from grp.self_phone))::int,
    'saidas', (select count(*) from manywolf.wa_group_events e join grp on grp.id = e.group_id
               where e.workspace_id = p_workspace_id and e.action = 'remove'
                 and e.occurred_at >= v_from and e.occurred_at < v_to
                 and (grp.self_phone is null or e.phone is distinct from grp.self_phone))::int,
    -- B11: cliques de pessoa nos links rastreados dos envios de grupo, no período (B11b: somas por hora)
    'links_rastreados', (select coalesce(sum(k.clicks), 0) from manywolf.wa_link_clicks k
                         where k.workspace_id = p_workspace_id and not k.is_bot
                           and k.clicked_at >= v_from and k.clicked_at < v_to)::int)
  into v_wa;

  select jsonb_build_object(
    'conectado', exists (select 1 from manywolf.email_domains d
                         where d.workspace_id = p_workspace_id and d.status = 'verified'
                           and (d.removing_at is null or d.removing_at <= now() - interval '10 minutes')),
    'enviados', count(*)::int,
    'entregues', (count(*) filter (where r.delivered_at is not null))::int,
    'aberturas', (count(*) filter (where r.opened_at is not null))::int,
    'aberturas_aproximadas', true,
    'cliques', (count(*) filter (where r.clicked_at is not null))::int,
    'bounces', (count(*) filter (where r.status = 'bounced'))::int,
    'descadastros', (count(*) filter (where r.unsubscribed_at is not null))::int)
  into v_email
  from manywolf.email_campaign_recipients r
  where r.workspace_id = p_workspace_id and r.sent_at >= v_from and r.sent_at < v_to;

  return jsonb_build_object(
    'periodo', jsonb_build_object('dias', p_days, 'de', v_from, 'ate', v_to, 'fuso', v_tz),
    'instagram', jsonb_build_object(
      'conectado', exists (select 1 from manywolf.ig_accounts a
                           where a.workspace_id = p_workspace_id and a.status <> 'disconnected'),
      'gatilhos', (v_ig ->> 'flows_started')::int,
      'dms', (v_ig ->> 'automation_dms_sent')::int,
      'cliques', (v_ig ->> 'button_clicks')::int,
      'conversas', (v_ig ->> 'leads_engaged')::int),
    'whatsapp', v_wa,
    'email', v_email);
end
$$;

-- f) apply_wa_group_members: igual à da B11, com is_base = false na volta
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
    where gp.participant_jid is null or (gp.left_at is not null and gp.changed_at <= p_sync_started_at);
  end if;

  insert into manywolf.wa_group_participants as gp
    (workspace_id, group_id, participant_jid, phone, is_admin, admin_event_at, is_base, changed_at)
  select v_workspace_id, p_group_id, x.jid, x.phone, x.is_admin, p_sync_started_at, not v_synced, p_sync_started_at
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
        left_at = null, changed_at = excluded.changed_at
    where gp.changed_at <= excluded.changed_at;
  get diagnostics v_upserted = row_count;

  if p_last then
    -- B11: quem some depois da 1ª sincronização completa gera evento remove (quem já saiu pela ingest não entra aqui)
    if v_synced then
      insert into manywolf.wa_group_events
        (workspace_id, group_id, webhook_event_id, participant_jid, phone, contact_id, action, occurred_at)
      select v_workspace_id, p_group_id, null, gp.participant_jid, gp.phone, gp.contact_id, 'remove', p_sync_started_at
      from manywolf.wa_group_participants gp
      where gp.group_id = p_group_id and gp.workspace_id = v_workspace_id and gp.left_at is null
        and gp.changed_at < p_sync_started_at;
    end if;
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

-- g) ingest_wa_event: igual à da B9v3 (20270111120000), com o evento de entrada e saída só quando vence e é transição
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

        -- B11b: estado de antes (nulo = sem linha). O evento entra se a alteração vencer e for transição, ou se perder e
        -- nenhuma sincronização já tiver registrado a mesma ação dessa pessoa a partir deste horário (webhook fora de
        -- ordem continua no histórico; o que a sincronização já contou não conta de novo)
        select gp.left_at is null into v_was_in
        from manywolf.wa_group_participants gp
        where gp.group_id = v_group_id and gp.participant_jid = v_jid;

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
        if (v_n > 0 and (v_was_in is null or v_was_in <> (v_action = 'add')))
           or (v_n = 0 and not exists (select 1 from manywolf.wa_group_events e
                                       where e.group_id = v_group_id and e.participant_jid = v_jid
                                         and e.action = v_action and e.webhook_event_id is null
                                         and e.occurred_at >= v_received_at)) then
          insert into manywolf.wa_group_events
            (workspace_id, group_id, webhook_event_id, participant_jid, phone, contact_id, action, author_jid, occurred_at)
          values (v_workspace_id, v_group_id, p_webhook_event_id, v_jid, v_phone, v_contact_id, v_action,
            v_data->>'author', v_received_at)
          on conflict (webhook_event_id, participant_jid) do nothing;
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
