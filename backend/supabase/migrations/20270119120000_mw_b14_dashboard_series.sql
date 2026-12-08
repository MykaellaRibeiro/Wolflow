begin;

-- B14 (30/10): painel completo, 4 consultas novas, só leitura (decisão de 29/10: "fazer tudo"). Qualquer papel do
-- workspace lê; P0002 (workspace, e a conta na série do WhatsApp) antes de 22023; período p_from e p_to (datas no fuso
-- do workspace) de 1 a 92 dias, como a wa_group_report; as séries devolvem todos os dias, inclusive os zerados. Nada de
-- nome, e-mail, telefone, JID, IP nem texto de contato na resposta. Os critérios são os da kpis_overview
-- (20270112120000), para os números baterem:
-- 1) wa_daily_report: por dia, partes enviadas (sent, pelo sent_at) e falhas (failed e unknown, pelo updated_at),
--    com p_account_id opcional (a conta do disparo);
-- 2) email_daily_report: por dia do envio (sent_at), enviados, entregues, aberturas (aproximadas), cliques,
--    devoluções (bounced) e descadastros, como a kpis_overview e a email_campaign_report;
-- 3) wa_link_ranking: até 20 destinos mais clicados no período (só os blocos de pessoa, aproximados), com o número de
--    disparos em que o destino apareceu até o fim do período e o último deles;
-- 4) email_campaign_ranking: até 20 campanhas pelos destinatários enviados no período, na ordem de p_order ('sent' ou
--    'clicks'; null = 'sent'); outra ordem: 22023.

-- guarda: nenhuma das 4 existe
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf'
               and p.proname in ('wa_daily_report', 'email_daily_report', 'wa_link_ranking', 'email_campaign_ranking')) then
    raise exception 'As consultas do painel da B14 já existem; nada foi aplicado.';
  end if;
end
$$;

-- 1) série diária do WhatsApp
create function manywolf.wa_daily_report(p_workspace_id uuid, p_from date, p_to date, p_account_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_out jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_account_id is not null and not exists (
      select 1 from manywolf.wa_accounts a where a.id = p_account_id and a.workspace_id = p_workspace_id) then
    raise exception 'Conta não encontrada.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  with d as (
    select g::date as dia from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g
  ),
  ok as (
    select (s.sent_at at time zone v_tz)::date as dia, count(*)::int as n
    from manywolf.wa_group_broadcast_sends s
    where s.workspace_id = p_workspace_id and s.status = 'sent' and s.sent_at >= v_start and s.sent_at < v_end
      and (p_account_id is null or exists (
        select 1 from manywolf.wa_group_broadcasts b
        where b.id = s.broadcast_id and b.workspace_id = s.workspace_id and b.wa_account_id = p_account_id))
    group by 1
  ),
  ko as (
    select (s.updated_at at time zone v_tz)::date as dia, count(*)::int as n
    from manywolf.wa_group_broadcast_sends s
    where s.workspace_id = p_workspace_id and s.status in ('failed', 'unknown')
      and s.updated_at >= v_start and s.updated_at < v_end
      and (p_account_id is null or exists (
        select 1 from manywolf.wa_group_broadcasts b
        where b.id = s.broadcast_id and b.workspace_id = s.workspace_id and b.wa_account_id = p_account_id))
    group by 1
  )
  select jsonb_build_object(
      'periodo', jsonb_build_object('de', p_from, 'ate', p_to, 'fuso', v_tz),
      'dias', jsonb_agg(jsonb_build_object('dia', d.dia, 'enviados', coalesce(ok.n, 0), 'falhas', coalesce(ko.n, 0))
                        order by d.dia),
      'totais', jsonb_build_object('enviados', coalesce(sum(ok.n), 0)::int, 'falhas', coalesce(sum(ko.n), 0)::int))
    into v_out
  from d
  left join ok on ok.dia = d.dia
  left join ko on ko.dia = d.dia;
  return v_out;
end
$$;

-- 2) série diária do e-mail (pelo dia do envio)
create function manywolf.email_daily_report(p_workspace_id uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_out jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  with d as (
    select g::date as dia from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g
  ),
  r as (
    select (r.sent_at at time zone v_tz)::date as dia,
      count(*)::int as enviados,
      (count(*) filter (where r.delivered_at is not null))::int as entregues,
      (count(*) filter (where r.opened_at is not null))::int as aberturas,
      (count(*) filter (where r.clicked_at is not null))::int as cliques,
      (count(*) filter (where r.status = 'bounced'))::int as bounces,
      (count(*) filter (where r.unsubscribed_at is not null))::int as descadastros
    from manywolf.email_campaign_recipients r
    where r.workspace_id = p_workspace_id and r.sent_at >= v_start and r.sent_at < v_end
    group by 1
  )
  select jsonb_build_object(
      'periodo', jsonb_build_object('de', p_from, 'ate', p_to, 'fuso', v_tz),
      'aberturas_aproximadas', true,
      'dias', jsonb_agg(jsonb_build_object('dia', d.dia, 'enviados', coalesce(r.enviados, 0),
                          'entregues', coalesce(r.entregues, 0), 'aberturas', coalesce(r.aberturas, 0),
                          'cliques', coalesce(r.cliques, 0), 'bounces', coalesce(r.bounces, 0),
                          'descadastros', coalesce(r.descadastros, 0))
                        order by d.dia),
      'totais', jsonb_build_object('enviados', coalesce(sum(r.enviados), 0)::int,
                  'entregues', coalesce(sum(r.entregues), 0)::int, 'aberturas', coalesce(sum(r.aberturas), 0)::int,
                  'cliques', coalesce(sum(r.cliques), 0)::int, 'bounces', coalesce(sum(r.bounces), 0)::int,
                  'descadastros', coalesce(sum(r.descadastros), 0)::int))
    into v_out
  from d
  left join r on r.dia = d.dia;
  return v_out;
end
$$;

-- 3) ranking dos destinos dos links rastreados dos grupos
create function manywolf.wa_link_ranking(p_workspace_id uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_links jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  -- cliques de pessoa no período por destino (os blocos da kpis_overview), os 20 maiores; empate pela URL
  with top as (
    select l.target_url as url, sum(k.clicks)::int as cliques
    from manywolf.wa_link_clicks k
    join manywolf.wa_tracked_links l on l.code = k.code and l.workspace_id = k.workspace_id
    where k.workspace_id = p_workspace_id and not k.is_bot and k.clicked_at >= v_start and k.clicked_at < v_end
    group by l.target_url
    order by 2 desc, 1
    limit 20
  )
  select coalesce(jsonb_agg(jsonb_build_object('url', top.url, 'cliques', top.cliques, 'disparos', x.disparos,
             'ultimo_disparo', x.ultimo) order by top.cliques desc, top.url), '[]'::jsonb)
    into v_links
  from top
  cross join lateral (
    select count(distinct l.broadcast_id)::int as disparos,
      (select jsonb_build_object('broadcast_id', u.broadcast_id, 'em', u.created_at)
       from manywolf.wa_tracked_links u
       where u.workspace_id = p_workspace_id and u.target_url = top.url and u.created_at < v_end
       order by u.created_at desc, u.broadcast_id desc
       limit 1) as ultimo
    from manywolf.wa_tracked_links l
    where l.workspace_id = p_workspace_id and l.target_url = top.url and l.created_at < v_end) x;

  return jsonb_build_object('periodo', jsonb_build_object('de', p_from, 'ate', p_to, 'fuso', v_tz),
    'cliques_aproximados', true, 'links', v_links);
end
$$;

-- 4) ranking das campanhas de e-mail (destinatários enviados no período)
create function manywolf.email_campaign_ranking(p_workspace_id uuid, p_from date, p_to date, p_order text default 'sent')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_order text := coalesce(p_order, 'sent');
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_list jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if v_order not in ('sent', 'clicks') then
    raise exception 'Ordem inválida. Use sent ou clicks.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  -- empate: a outra medida, depois a campanha mais nova, depois o id
  with r as (
    select r.campaign_id,
      count(*)::int as enviados,
      (count(*) filter (where r.delivered_at is not null))::int as entregues,
      (count(*) filter (where r.opened_at is not null))::int as aberturas,
      (count(*) filter (where r.clicked_at is not null))::int as cliques,
      (count(*) filter (where r.status = 'bounced'))::int as bounces,
      (count(*) filter (where r.unsubscribed_at is not null))::int as descadastros
    from manywolf.email_campaign_recipients r
    where r.workspace_id = p_workspace_id and r.sent_at >= v_start and r.sent_at < v_end
    group by r.campaign_id
  ),
  top as (
    select c.id, c.name, c.status, c.created_at, r.enviados, r.entregues, r.aberturas, r.cliques, r.bounces,
      r.descadastros,
      row_number() over (order by case when v_order = 'clicks' then r.cliques else r.enviados end desc,
                                  case when v_order = 'clicks' then r.enviados else r.cliques end desc,
                                  c.created_at desc, c.id desc) as pos
    from r
    join manywolf.email_campaigns c on c.id = r.campaign_id and c.workspace_id = p_workspace_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('campaign_id', top.id, 'nome', top.name, 'status', top.status,
             'enviados', top.enviados, 'entregues', top.entregues, 'aberturas', top.aberturas, 'cliques', top.cliques,
             'bounces', top.bounces, 'descadastros', top.descadastros) order by top.pos), '[]'::jsonb)
    into v_list
  from top
  where top.pos <= 20;

  return jsonb_build_object('periodo', jsonb_build_object('de', p_from, 'ate', p_to, 'fuso', v_tz),
    'ordem', v_order, 'aberturas_aproximadas', true, 'campanhas', v_list);
end
$$;

revoke execute on function manywolf.wa_daily_report(uuid, date, date, uuid) from public, anon, service_role;
revoke execute on function manywolf.email_daily_report(uuid, date, date) from public, anon, service_role;
revoke execute on function manywolf.wa_link_ranking(uuid, date, date) from public, anon, service_role;
revoke execute on function manywolf.email_campaign_ranking(uuid, date, date, text) from public, anon, service_role;
grant execute on function manywolf.wa_daily_report(uuid, date, date, uuid) to authenticated;
grant execute on function manywolf.email_daily_report(uuid, date, date) to authenticated;
grant execute on function manywolf.wa_link_ranking(uuid, date, date) to authenticated;
grant execute on function manywolf.email_campaign_ranking(uuid, date, date, text) to authenticated;

commit;
