begin;

-- B3 (docs/06-PLANO.md), decisões da dona de 16/10: eventos do Resend, relatório da campanha e retenção.
-- 1) email_events: um evento do Resend por linha (delivered, opened, clicked, bounced, complained, suppressed), com o
--    svix_id único (o mesmo evento entregue 2 vezes = 1 linha); sem IP nem aparelho; link_url sem query nem fragmento.
-- 2) email_campaign_recipients ganha opened_at e clicked_at (1º horário) e open_count e click_count.
-- 3) email_event_ingest (só service_role, chamada pela Edge mw-email-webhook depois da assinatura Svix): grava
--    webhook_events('resend', svix_id) e email_events, e aplica o efeito no destinatário achado pelo resend_email_id
--    gravado no envio (nunca pelo payload). Id desconhecido: 'ignored' (o webhook_events fica, como ignored).
--    delivered → delivered_at; opened e clicked → 1º horário e contador; bounced Permanent → status bounced e
--    email_suppressions('bounced') (Transient só registra); complained → status complained e email_suppressions
--    ('complaint'); suppressed → email_suppressions('bounced'). Devolve applied, duplicate ou ignored.
-- 4) email_campaign_report (qualquer membro do workspace): totais (enviados, entregues, aberturas, cliques, bounces,
--    descadastros) e a lista por contato paginada por cursor (id do destinatário), até 200 por página.
-- 5) email_events_retention e o cron diário mw-email-retention (só SQL, sem HTTP): email_events com mais de 90 dias e
--    webhook_events do Resend com mais de 30 dias.
-- Nenhuma função existente é trocada. Erros: P0002 "Campanha não encontrada.", 22023 nas entradas.

-- a) guarda: as bases da B5.4a e da B5.4c estão no banco; nada da B3 existe
do $$
begin
  if to_regclass('manywolf.email_campaign_recipients') is null or to_regclass('manywolf.webhook_events') is null
     or to_regclass('manywolf.email_suppressions') is null
     or not exists (select 1 from pg_catalog.pg_attribute a
                    where a.attrelid = 'manywolf.email_campaign_recipients'::regclass and a.attname = 'unsubscribed_at'
                      and not a.attisdropped) then
    raise exception 'email_campaign_recipients (com unsubscribed_at), webhook_events ou email_suppressions ausente; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.email_events') is not null
     or exists (select 1 from pg_catalog.pg_attribute a
                where a.attrelid = 'manywolf.email_campaign_recipients'::regclass
                  and a.attname in ('opened_at', 'clicked_at', 'open_count', 'click_count') and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('email_event_ingest', 'email_campaign_report', 'email_events_retention'))
     or exists (select 1 from cron.job c where c.jobname = 'mw-email-retention') then
    raise exception 'A B3 do e-mail já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) aberturas e cliques no destinatário
alter table manywolf.email_campaign_recipients
  add column opened_at timestamptz,
  add column clicked_at timestamptz,
  add column open_count int not null default 0,
  add column click_count int not null default 0,
  add constraint email_campaign_recipients_counts_check check (open_count >= 0 and click_count >= 0);

-- c) eventos do Resend
create table manywolf.email_events (
  id bigserial primary key,
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  campaign_id uuid not null,
  recipient_id uuid not null references manywolf.email_campaign_recipients(id) on delete cascade,
  type text not null,
  occurred_at timestamptz not null,
  svix_id text not null,
  bounce_type text,
  link_url text,
  created_at timestamptz not null default now(),
  constraint email_events_svix_key unique (svix_id),
  constraint email_events_type_check check (type in ('delivered', 'opened', 'clicked', 'bounced', 'complained',
    'suppressed')),
  constraint email_events_svix_check check (svix_id ~ '^[A-Za-z0-9_-]{1,100}$'),
  constraint email_events_bounce_check check (bounce_type is null or bounce_type ~ '^[A-Za-z]{1,30}$'),
  constraint email_events_link_check check (link_url is null
    or (char_length(link_url) <= 2048 and link_url ~ '^https?://' and link_url !~ '[?#[:space:]]'))
);
create index email_events_recipient_idx on manywolf.email_events (recipient_id, type);
create index email_events_created_idx on manywolf.email_events (created_at);
create index webhook_events_resend_received_idx on manywolf.webhook_events (received_at) where provider = 'resend';
alter table manywolf.email_events enable row level security;
revoke all on table manywolf.email_events from public, anon, authenticated, service_role;
revoke all on sequence manywolf.email_events_id_seq from public, anon, authenticated, service_role;

-- d) ingestão: webhook_events pela chave do provedor, email_events pelo svix_id, efeito no destinatário travado
create function manywolf.email_event_ingest(p_svix_id text, p_type text, p_resend_email_id text, p_occurred_at timestamptz,
  p_bounce_type text, p_link_url text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec manywolf.email_campaign_recipients;
  v_found boolean;
  v_webhook bigint;
  v_event bigint;
begin
  if p_svix_id is null or p_svix_id !~ '^[A-Za-z0-9_-]{1,100}$'
     or p_type is null or p_type not in ('delivered', 'opened', 'clicked', 'bounced', 'complained', 'suppressed')
     or p_resend_email_id is null or p_resend_email_id !~ '^[A-Za-z0-9-]{1,100}$'
     or p_occurred_at is null
     or (p_bounce_type is not null and p_bounce_type !~ '^[A-Za-z]{1,30}$')
     or (p_link_url is not null and (char_length(p_link_url) > 2048 or p_link_url !~ '^https?://'
                                     or p_link_url ~ '[?#[:space:]]')) then
    raise exception 'email_event_ingest: entrada inválida' using errcode = '22023';
  end if;

  -- o destinatário pelo id do Resend gravado no envio; o workspace vem dele, nunca do payload
  select * into v_rec from manywolf.email_campaign_recipients r where r.resend_email_id = p_resend_email_id for update;
  v_found := found;

  insert into manywolf.webhook_events (provider, event_id, payload, status, reason, processed_at)
  values ('resend', p_svix_id, jsonb_build_object('type', p_type),
          case when v_found then 'processed' else 'ignored' end,
          case when v_found then null else 'destinatário desconhecido' end, now())
  on conflict on constraint webhook_events_provider_event_key do nothing
  returning id into v_webhook;
  if v_webhook is null then
    return 'duplicate';
  end if;
  if not v_found then
    return 'ignored';
  end if;

  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, bounce_type,
    link_url)
  values (v_rec.workspace_id, v_rec.campaign_id, v_rec.id, p_type, p_occurred_at, p_svix_id,
          case when p_type = 'bounced' then p_bounce_type end, case when p_type = 'clicked' then p_link_url end)
  on conflict on constraint email_events_svix_key do nothing
  returning id into v_event;
  if v_event is null then
    return 'duplicate';
  end if;

  if p_type = 'delivered' then
    update manywolf.email_campaign_recipients r
    set delivered_at = coalesce(r.delivered_at, p_occurred_at), updated_at = now()
    where r.id = v_rec.id;
  elsif p_type = 'opened' then
    update manywolf.email_campaign_recipients r
    set opened_at = coalesce(r.opened_at, p_occurred_at), open_count = r.open_count + 1, updated_at = now()
    where r.id = v_rec.id;
  elsif p_type = 'clicked' then
    update manywolf.email_campaign_recipients r
    set clicked_at = coalesce(r.clicked_at, p_occurred_at), click_count = r.click_count + 1, updated_at = now()
    where r.id = v_rec.id;
  elsif p_type = 'bounced' and lower(coalesce(p_bounce_type, '')) = 'permanent' then
    update manywolf.email_campaign_recipients r
    set status = 'bounced', updated_at = now()
    where r.id = v_rec.id and r.status in ('sent', 'unknown');
    insert into manywolf.email_suppressions (workspace_id, email, reason)
    values (v_rec.workspace_id, v_rec.email, 'bounced')
    on conflict on constraint email_suppressions_pkey do nothing;
  elsif p_type = 'complained' then
    update manywolf.email_campaign_recipients r
    set status = 'complained', updated_at = now()
    where r.id = v_rec.id and r.status in ('sent', 'unknown', 'bounced');
    insert into manywolf.email_suppressions (workspace_id, email, reason)
    values (v_rec.workspace_id, v_rec.email, 'complaint')
    on conflict on constraint email_suppressions_pkey do nothing;
  elsif p_type = 'suppressed' then
    insert into manywolf.email_suppressions (workspace_id, email, reason)
    values (v_rec.workspace_id, v_rec.email, 'bounced')
    on conflict on constraint email_suppressions_pkey do nothing;
  end if;
  return 'applied';
end
$$;

-- e) relatório da campanha para qualquer membro: totais e lista por contato (cursor: id do destinatário)
create function manywolf.email_campaign_report(p_workspace_id uuid, p_campaign_id uuid, p_limit int default 100,
  p_after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_totals jsonb;
  v_list jsonb;
  v_n int;
  v_next uuid;
begin
  if p_workspace_id is null or p_campaign_id is null
     or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer'])
     or not exists (select 1 from manywolf.email_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if p_limit is null or p_limit not between 1 and 200 then
    raise exception 'Use um limite de 1 a 200.' using errcode = '22023';
  end if;

  select jsonb_build_object(
      'enviados', count(*) filter (where r.sent_at is not null),
      'entregues', count(*) filter (where r.delivered_at is not null),
      'aberturas', count(*) filter (where r.opened_at is not null),
      'cliques', count(*) filter (where r.clicked_at is not null),
      'bounces', count(*) filter (where r.status = 'bounced'),
      'descadastros', count(*) filter (where r.unsubscribed_at is not null))
    into v_totals
  from manywolf.email_campaign_recipients r
  where r.campaign_id = p_campaign_id and r.workspace_id = p_workspace_id;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'contact_id', x.contact_id, 'nome', x.name, 'email', x.email, 'status', x.status,
      'sent_at', x.sent_at, 'delivered_at', x.delivered_at, 'opened_at', x.opened_at, 'clicked_at', x.clicked_at,
      'open_count', x.open_count, 'click_count', x.click_count, 'unsubscribed_at', x.unsubscribed_at) order by x.id),
      '[]'::jsonb),
    count(*)
    into v_list, v_n
  from (select r.id, r.contact_id, c.name, r.email, r.status, r.sent_at, r.delivered_at, r.opened_at, r.clicked_at,
               r.open_count, r.click_count, r.unsubscribed_at
        from manywolf.email_campaign_recipients r
        left join manywolf.contacts c on c.id = r.contact_id and c.workspace_id = r.workspace_id
        where r.campaign_id = p_campaign_id and r.workspace_id = p_workspace_id
          and (p_after is null or r.id > p_after)
        order by r.id
        limit p_limit) x;
  if v_n = p_limit then
    v_next := (v_list -> (v_n - 1) ->> 'id')::uuid;
    if not exists (select 1 from manywolf.email_campaign_recipients r
                   where r.campaign_id = p_campaign_id and r.workspace_id = p_workspace_id and r.id > v_next) then
      v_next := null;
    end if;
  end if;
  return jsonb_build_object('totais', v_totals, 'contatos', v_list, 'proximo', v_next);
end
$$;

-- f) retenção: email_events com mais de 90 dias e webhook_events do Resend com mais de 30 dias
create function manywolf.email_events_retention()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_events int;
  v_webhooks int;
begin
  delete from manywolf.email_events e where e.created_at < now() - interval '90 days';
  get diagnostics v_events = row_count;
  delete from manywolf.webhook_events w where w.provider = 'resend' and w.received_at < now() - interval '30 days';
  get diagnostics v_webhooks = row_count;
  return jsonb_build_object('eventos', v_events, 'webhooks', v_webhooks);
end
$$;

-- g) permissões: ingestão e retenção só service_role; relatório para authenticated (o membro é conferido dentro)
revoke execute on function manywolf.email_event_ingest(text, text, text, timestamptz, text, text),
  manywolf.email_events_retention(), manywolf.email_campaign_report(uuid, uuid, int, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.email_event_ingest(text, text, text, timestamptz, text, text),
  manywolf.email_events_retention() to service_role;
grant execute on function manywolf.email_campaign_report(uuid, uuid, int, uuid) to authenticated;

-- h) cron diário, só SQL
select cron.schedule('mw-email-retention', '47 4 * * *', $$select manywolf.email_events_retention()$$);

commit;
