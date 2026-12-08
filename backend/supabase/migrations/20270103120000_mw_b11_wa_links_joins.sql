begin;

-- B11: links rastreados nos envios de grupo do WhatsApp (disparo e campanha) e entradas e saídas dos grupos pela
-- sincronização (plano de 23/10; decisões da dona de 23/10: links do Instagram fora da v1, a L.38 fica com a frente do
-- WhatsApp, prova no G1).
-- 1) wa_tracked_links (interna): 1 código aleatório de 10 letras e dígitos por link de cada envio (send_id, posição de 1
--    a 5), com o destino gravado (http ou https, até 2048). register_wa_links(p_send_id, p_attempt_token, p_urls), só
--    service_role: o mw-wa-worker chama no envio, com o envio em sending e o token da tentativa (senão 42501); repetir
--    devolve os mesmos códigos.
-- 2) wa_link_clicks (interna): 1 linha por abertura, de pessoa ou de robô (is_bot). Nenhum IP, user-agent, telefone ou
--    nome. open_wa_link(p_code, p_bot), só service_role: a Edge mw-link chama; grava o clique e devolve o destino
--    gravado, ou null (código inexistente ou fora do formato, sem gravar nada).
-- 3) wa_link_report(p_workspace_id, p_broadcast_id), membro: por link (posição e destino) e por grupo, só cliques de
--    pessoa. P0002 'Workspace não encontrado.' antes de P0002 'Disparo não encontrado.'.
-- 4) kpis_overview: links_rastreados = cliques de pessoa no período, só do workspace (era null até a B11). O resto igual.
-- 5) apply_wa_group_members: depois da 1ª sincronização completa do grupo (members_synced_at preenchido), quem entra
--    (linha nova, ou de volta depois de sair) fica fora da base e gera evento add, e quem some no último lote gera evento
--    remove, os 2 com webhook_event_id nulo e occurred_at = início da leitura. Na 1ª sincronização todos são base, sem
--    evento. Linha que a ingest já gravou (presente, ou saída com evento) não gera evento de novo. A resposta não muda.
--    wa_group_events.webhook_event_id passa a aceitar nulo (nulo = veio da sincronização).
-- Nenhuma outra função muda (ingest_wa_event, wa_group_report e as da B9 ficam como estão).

-- a) guarda: nada da B11; kpis_overview e apply_wa_group_members numa versão com o md5 (LF) de antes;
-- webhook_event_id obrigatório
do $$
begin
  if to_regclass('manywolf.wa_tracked_links') is not null or to_regclass('manywolf.wa_link_clicks') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('register_wa_links', 'open_wa_link', 'wa_link_report')) then
    raise exception 'A B11 já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('kpis_overview', 'apply_wa_group_members')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and ((p.proname = 'kpis_overview'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'cbd81234e0d0c26b2c704256dbc2e025')
             or (p.proname = 'apply_wa_group_members'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '0c4a7595fad348067ff932897d1dda1d'))) <> 2 then
    raise exception 'kpis_overview ou apply_wa_group_members diferentes do esperado; nada foi aplicado.';
  end if;
  if not (select a.attnotnull from pg_catalog.pg_attribute a
          where a.attrelid = 'manywolf.wa_group_events'::regclass and a.attname = 'webhook_event_id') then
    raise exception 'wa_group_events.webhook_event_id já aceita nulo; nada foi aplicado.';
  end if;
end
$$;

-- b) evento vindo da sincronização: sem webhook
alter table manywolf.wa_group_events alter column webhook_event_id drop not null;

-- c) links e cliques (internas: RLS ligada e 0 policies; só service_role)
create table manywolf.wa_tracked_links (
  code text primary key,
  workspace_id uuid not null,
  broadcast_id uuid not null,
  group_id uuid not null,
  send_id bigint not null references manywolf.wa_group_broadcast_sends (id) on delete cascade,
  position smallint not null,
  target_url text not null,
  created_at timestamptz not null default now(),
  constraint wa_tracked_links_code_check check (code ~ '^[A-Za-z0-9]{10}$'),
  constraint wa_tracked_links_position_check check (position between 1 and 5),
  constraint wa_tracked_links_url_check
    check (char_length(target_url) <= 2048 and target_url ~* '^https?://[^[:space:]/?#]+' and target_url !~ '[[:space:][:cntrl:]]'),
  constraint wa_tracked_links_send_position_key unique (send_id, position),
  constraint wa_tracked_links_broadcast_fkey foreign key (broadcast_id, workspace_id)
    references manywolf.wa_group_broadcasts (id, workspace_id) on delete cascade,
  constraint wa_tracked_links_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete cascade
);
create index wa_tracked_links_broadcast_idx on manywolf.wa_tracked_links (broadcast_id, position);

create table manywolf.wa_link_clicks (
  id bigserial primary key,
  workspace_id uuid not null,
  code text not null references manywolf.wa_tracked_links (code) on delete cascade,
  is_bot boolean not null,
  clicked_at timestamptz not null default now()
);
create index wa_link_clicks_code_idx on manywolf.wa_link_clicks (code);
create index wa_link_clicks_workspace_idx on manywolf.wa_link_clicks (workspace_id, clicked_at) where not is_bot;

alter table manywolf.wa_tracked_links enable row level security;
alter table manywolf.wa_link_clicks enable row level security;
revoke all on table manywolf.wa_tracked_links, manywolf.wa_link_clicks from public, anon, authenticated;
grant all on table manywolf.wa_tracked_links, manywolf.wa_link_clicks to service_role;
grant usage, select on sequence manywolf.wa_link_clicks_id_seq to service_role;

-- d) códigos dos links de um envio, na ordem; só a tentativa dona do envio (sending com o token)
create function manywolf.register_wa_links(p_send_id bigint, p_attempt_token uuid, p_urls text[])
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_alpha constant text := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  v_send record;
  v_codes text[] := '{}';
  v_code text;
  v_bytes bytea;
  i int;
begin
  if p_send_id is null or p_attempt_token is null or p_urls is null or cardinality(p_urls) not between 1 and 5 then
    raise exception 'register_wa_links: envio, token e de 1 a 5 links obrigatórios' using errcode = '22023';
  end if;
  for i in 1 .. cardinality(p_urls) loop
    if p_urls[i] is null or char_length(p_urls[i]) > 2048 or p_urls[i] !~* '^https?://[^[:space:]/?#]+'
       or p_urls[i] ~ '[[:space:][:cntrl:]]' then
      raise exception 'register_wa_links: link fora do formato' using errcode = '22023';
    end if;
  end loop;
  select s.id, s.workspace_id, s.broadcast_id, s.group_id into v_send
  from manywolf.wa_group_broadcast_sends s
  where s.id = p_send_id and s.status = 'sending' and s.attempt_token = p_attempt_token and s.part in ('text', 'media')
  for update;
  if not found then
    raise exception 'O envio não é desta tentativa.' using errcode = '42501';
  end if;

  for i in 1 .. cardinality(p_urls) loop
    select l.code into v_code from manywolf.wa_tracked_links l where l.send_id = p_send_id and l.position = i;
    if v_code is null then
      loop
        -- 10 de 14 bytes aleatórios do uuid (sem os 2 de versão e variante)
        v_bytes := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
        select string_agg(substr(c_alpha, 1 + (pg_catalog.get_byte(v_bytes, k) % 62), 1), '' order by k) into v_code
        from unnest(array[0, 1, 2, 3, 4, 5, 7, 9, 10, 11]) k;
        begin
          insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
          values (v_code, v_send.workspace_id, v_send.broadcast_id, v_send.group_id, p_send_id, i, p_urls[i]);
          exit;
        exception when unique_violation then
          -- código repetido (raríssimo): sorteia outro
          null;
        end;
      end loop;
    end if;
    v_codes := v_codes || v_code;
    v_code := null;
  end loop;
  return v_codes;
end
$$;

-- e) abertura de um link: grava o clique e devolve o destino gravado; nada fora do formato é gravado
create function manywolf.open_wa_link(p_code text, p_bot boolean)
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
  insert into manywolf.wa_link_clicks (workspace_id, code, is_bot) values (v_link.workspace_id, p_code, p_bot);
  return v_link.target_url;
end
$$;

-- f) relatório dos links de um disparo (ou etapa de campanha), por link e por grupo, só cliques de pessoa
create function manywolf.wa_link_report(p_workspace_id uuid, p_broadcast_id uuid)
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
      cross join lateral (select count(*)::int as n from manywolf.wa_link_clicks k
                          where k.code = l.code and not k.is_bot) c
      where l.workspace_id = p_workspace_id and l.broadcast_id = p_broadcast_id
      group by l.position, l.target_url
    ) x), '[]'::jsonb));
end
$$;

revoke execute on function manywolf.register_wa_links(bigint, uuid, text[]) from public, anon, authenticated;
grant execute on function manywolf.register_wa_links(bigint, uuid, text[]) to service_role;
revoke execute on function manywolf.open_wa_link(text, boolean) from public, anon, authenticated;
grant execute on function manywolf.open_wa_link(text, boolean) to service_role;
revoke execute on function manywolf.wa_link_report(uuid, uuid) from public, anon, service_role;
grant execute on function manywolf.wa_link_report(uuid, uuid) to authenticated;

-- g) kpis_overview: igual à da B7 (20261222120000:55-143), só links_rastreados muda (mesma assinatura e grants)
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
    -- B11: cliques de pessoa nos links rastreados dos envios de grupo, no período
    'links_rastreados', (select count(*) from manywolf.wa_link_clicks k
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

-- h) apply_wa_group_members: igual à da B4.2c4 (20261025120000:395-476), mais a base só na 1ª sincronização completa e
-- os eventos de entrada e saída depois dela (mesma assinatura, resposta e grants)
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

commit;
