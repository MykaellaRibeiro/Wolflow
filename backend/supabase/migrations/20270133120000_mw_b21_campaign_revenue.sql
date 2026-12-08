begin;

-- B21: compras e receita por campanha (levantamento de 05/11 com as recomendações aceitas; decisões do tech lead de
-- 05/11). A venda é ligada a 1 campanha (ou a nenhuma) na 1ª entrega, sem divisão de receita, nesta ordem:
-- 1) link: o utm.id da venda no formato da B16b (^[edw]-[0-9a-f]{8}$) achado pela utm_id_resolve; código repetido no
--    workspace: ambiguo (sem campanha, sem fallback); não achado: segue para o fallback e, sem nada, nao_encontrado;
--    utm.id de outra ferramenta é aceito e guardado, mas não resolve;
-- 2) clique_email: o último clique em campanha de e-mail do mesmo contato nos 7 dias antes da venda (o clique no
--    descadastro não conta);
-- 3) utm_campaign: utm.source e utm.campaign iguais à UTM resolvida (utm_wa_for_broadcast) de exatamente 1 campanha
--    do WhatsApp ou disparo avulso com envio nos 7 dias antes da venda; 2 ou mais: nenhuma;
-- sem nada: sem. As vendas que já existem passam pela mesma regra no apply (só o fallback: nenhuma tinha utm.id).
-- Leituras (todo papel): email_campaign_revenue, wa_campaign_revenue e wa_broadcast_revenue (só disparo avulso), pelo
-- núcleo campaign_revenue_core: por moeda (compras = pagas, mesmo reembolsadas depois; reembolsos = pagas com status
-- refunded, chargeback ou canceled; líquida = compras menos reembolsos), pelo_link, estimadas, pendentes e
-- ultima_venda_em. sales_ingest aceita utm.id; sales_list ganha a campanha e o selo; a wa_results_link_open (B22)
-- preenche "vendas" com o mesmo objeto (só números).
-- Guarda: nada da B21; sales_ingest e sales_list da B20b, wa_results_link_open da B22, utm_id_resolve e
-- utm_wa_for_broadcast da B16b numa versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'sales'
             and column_name = 'attribution') then
    raise exception 'A B21 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('sales_ingest', 'ed06431dd067bd17626c8bdd3e7dc014'),
      ('sales_list', '1def7a475f166c687bc090eeb4b0a3bc'),
      ('wa_results_link_open', '7ded996f43c57cfc1149d59bee8ac6b9'),
      ('utm_id_resolve', '12ffe91c233f47f8b97683754cb15b89'),
      ('utm_wa_for_broadcast', 'e470f99cd4576ae5d1318d4c89ecdbf3') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) a campanha da venda (sem FK: a campanha apagada só some das leituras) e os índices das leituras e do fallback
alter table manywolf.sales
  add column attributed_kind text,
  add column attributed_id uuid,
  add column attribution text not null default 'sem';
alter table manywolf.sales
  add constraint sales_attribution_check check (attribution in ('link', 'clique_email', 'utm_campaign', 'ambiguo',
    'nao_encontrado', 'sem')),
  add constraint sales_attributed_check check (
    (attributed_kind is null or attributed_kind in ('email_campaign', 'wa_campaign', 'wa_broadcast'))
    and (attributed_kind is null) = (attributed_id is null)
    and (attributed_id is not null) = (attribution in ('link', 'clique_email', 'utm_campaign')));
create index sales_attributed_idx on manywolf.sales (workspace_id, attributed_kind, attributed_id)
  where attributed_id is not null;
create index email_campaign_recipients_contact_idx on manywolf.email_campaign_recipients (workspace_id, contact_id);

-- c) a regra (interna): link → clique_email → utm_campaign; p_at = a data da venda
create function manywolf.sales_attribute(p_workspace_id uuid, p_utm jsonb, p_contact_id uuid, p_at timestamptz)
returns table (attributed_kind text, attributed_id uuid, attribution text)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_code text := case when jsonb_typeof(p_utm) = 'object' then p_utm->>'id' end;
  v_miss text := 'sem';
  v_res jsonb;
  v_kind text;
  v_id uuid;
  v_n int;
begin
  if p_workspace_id is null or p_at is null then
    return query select null::text, null::uuid, 'sem'::text;
    return;
  end if;
  -- 1) o código da campanha (B16b)
  if v_code ~ '^[edw]-[0-9a-f]{8}$' then
    v_res := manywolf.utm_id_resolve(p_workspace_id, v_code);
    if v_res->>'status' = 'achado' then
      return query select v_res->>'kind', (v_res->>'id')::uuid, 'link'::text;
      return;
    end if;
    if v_res->>'status' = 'ambiguo' then
      return query select null::text, null::uuid, 'ambiguo'::text;
      return;
    end if;
    v_miss := 'nao_encontrado';
  end if;
  -- 2) o último clique do contato em campanha de e-mail nos 7 dias antes (o descadastro não conta)
  if p_contact_id is not null then
    select r.campaign_id into v_id
    from manywolf.email_campaign_recipients r
    join manywolf.email_events e on e.recipient_id = r.id and e.workspace_id = r.workspace_id
    where r.workspace_id = p_workspace_id and r.contact_id = p_contact_id and e.type = 'clicked'
      and e.occurred_at > p_at - interval '7 days' and e.occurred_at <= p_at
      and coalesce(substring(e.link_url from '^[A-Za-z]+://[^/]+(/.*)$'), '/')
          !~ '^/(descadastro|functions/v1/mw-email-unsubscribe)/?$'
    order by e.occurred_at desc, e.id desc
    limit 1;
    if v_id is not null then
      return query select 'email_campaign'::text, v_id, 'clique_email'::text;
      return;
    end if;
  end if;
  -- 3) a UTM de exatamente 1 campanha do WhatsApp ou disparo avulso com envio nos 7 dias antes
  if p_utm->>'source' is not null and p_utm->>'campaign' is not null then
    select count(*)::int, min(x.k), (array_agg(x.i))[1] into v_n, v_kind, v_id
    from (
      select distinct case when st.campaign_id is null then 'wa_broadcast' else 'wa_campaign' end as k,
        coalesce(st.campaign_id, b.id) as i
      from (select distinct s.broadcast_id from manywolf.wa_group_broadcast_sends s
            where s.workspace_id = p_workspace_id and s.status = 'sent'
              and s.sent_at > p_at - interval '7 days' and s.sent_at <= p_at) sb
      join manywolf.wa_group_broadcasts b on b.id = sb.broadcast_id and b.workspace_id = p_workspace_id
      left join manywolf.wa_group_campaign_steps st on st.broadcast_id = b.id and st.workspace_id = b.workspace_id
      cross join lateral (select manywolf.utm_wa_for_broadcast(b.id) as u) w
      where w.u->>'source' = p_utm->>'source' and w.u->>'campaign' = p_utm->>'campaign') x;
    if v_n = 1 then
      return query select v_kind, v_id, 'utm_campaign'::text;
      return;
    end if;
  end if;
  return query select null::text, null::uuid, v_miss;
end
$$;

-- d) sales_ingest da B20b: aceita utm.id e grava a campanha na 1ª entrega; o resto igual
create or replace function manywolf.sales_ingest(p_source_id uuid, p_event_id text, p_order_id text, p_status text,
  p_amount_minor bigint, p_currency text, p_occurred_at timestamptz, p_email text, p_phone text, p_name text,
  p_utm jsonb, p_tracking jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_enabled boolean;
  v_hook bigint;
  v_sale manywolf.sales;
  v_contact uuid;
  v_match text;
  v_attr record;
begin
  select s.workspace_id, s.enabled into v_ws, v_enabled from manywolf.sales_sources s where s.id = p_source_id for share;
  if v_ws is null or not v_enabled then
    raise exception 'Fonte de vendas não encontrada.' using errcode = 'P0002';
  end if;
  if p_event_id is null or p_event_id !~ '^[!-~]{1,200}$' or p_order_id is null or p_order_id !~ '^[!-~]{1,200}$'
     or manywolf.sales_status_rank(p_status) is null or p_amount_minor is null
     or p_amount_minor not between 0 and 100000000000000 or p_currency is null or p_currency !~ '^[A-Z]{3}$'
     or p_occurred_at is null or (p_email is not null and not manywolf.email_is_valid(p_email))
     or (p_phone is not null and p_phone !~ '^\+[1-9][0-9]{7,14}$')
     or (p_name is not null and char_length(p_name) not between 1 and 200)
     or (p_utm is not null and (jsonb_typeof(p_utm) <> 'object' or exists (
       select 1 from jsonb_each(p_utm) e where e.key <> all (array['source', 'medium', 'campaign', 'content', 'term', 'id'])
         or jsonb_typeof(e.value) <> 'string' or char_length(e.value #>> '{}') not between 1 and 200)))
     or (p_tracking is not null and (jsonb_typeof(p_tracking) <> 'object' or exists (
       select 1 from jsonb_each(p_tracking) e where e.key <> all (array['fbc', 'fbp', 'ip', 'user_agent', 'page_url'])
         or jsonb_typeof(e.value) <> 'string' or char_length(e.value #>> '{}') not between 1 and 2048))) then
    raise exception 'Venda inválida.' using errcode = '22023';
  end if;

  -- a mesma entrega 2 vezes: duplicate (o payload guardado é só o status, nunca dado da pessoa)
  insert into manywolf.webhook_events (provider, event_id, payload, status, processed_at)
  values ('sales', p_source_id::text || ':' || p_event_id, jsonb_build_object('status', p_status), 'processed', now())
  on conflict on constraint webhook_events_provider_event_key do nothing
  returning id into v_hook;
  if v_hook is null then
    return jsonb_build_object('status', 'duplicate', 'sale_id', (select s.id from manywolf.sales s
      where s.workspace_id = v_ws and s.source_id = p_source_id and s.order_id = p_order_id));
  end if;
  update manywolf.sales_sources s set last_event_at = now() where s.id = p_source_id;

  select * into v_sale from manywolf.sales s
  where s.workspace_id = v_ws and s.source_id = p_source_id and s.order_id = p_order_id for update;
  if not found then
    select l.contact_id, l.match_by into v_contact, v_match
    from manywolf.sales_contact_link(v_ws, p_email, p_phone, p_name) l;
    -- B21: a campanha da venda, decidida na 1ª entrega
    select a.attributed_kind, a.attributed_id, a.attribution into v_attr
    from manywolf.sales_attribute(v_ws, p_utm, v_contact, p_occurred_at) a;
    insert into manywolf.sales (workspace_id, source_id, order_id, status, amount_minor, currency, occurred_at, paid_at,
      refunded_at, canceled_at, email, phone, contact_id, match_by, utm, tracking, attributed_kind, attributed_id,
      attribution)
    values (v_ws, p_source_id, p_order_id, p_status, p_amount_minor, p_currency, p_occurred_at,
      case when p_status = 'paid' then p_occurred_at end,
      case when p_status in ('refunded', 'chargeback') then p_occurred_at end,
      case when p_status = 'canceled' then p_occurred_at end,
      p_email, p_phone, v_contact, v_match, p_utm, p_tracking, v_attr.attributed_kind, v_attr.attributed_id,
      v_attr.attribution)
    on conflict on constraint sales_order_key do nothing
    returning * into v_sale;
    if v_sale.id is not null then
      -- B20b: venda nova já paga vai ao Meta
      if p_status = 'paid' then
        perform manywolf.meta_capi_enqueue(v_sale.id);
      end if;
      return jsonb_build_object('status', 'created', 'sale_id', v_sale.id);
    end if;
    -- outra entrega da mesma venda gravou agora: segue como venda existente
    select * into v_sale from manywolf.sales s
    where s.workspace_id = v_ws and s.source_id = p_source_id and s.order_id = p_order_id for update;
  end if;

  if manywolf.sales_status_rank(p_status) > manywolf.sales_status_rank(v_sale.status) then
    update manywolf.sales s
    set status = p_status,
        paid_at = case when p_status = 'paid' then p_occurred_at else s.paid_at end,
        refunded_at = case when p_status in ('refunded', 'chargeback') then p_occurred_at else s.refunded_at end,
        canceled_at = case when p_status = 'canceled' then p_occurred_at else s.canceled_at end,
        updated_at = now()
    where s.id = v_sale.id;
    -- B20b: pending que virou paid vai ao Meta; reembolso, cancelamento e chargeback não mandam nada
    if p_status = 'paid' then
      perform manywolf.meta_capi_enqueue(v_sale.id);
    end if;
    return jsonb_build_object('status', 'updated', 'sale_id', v_sale.id);
  end if;
  return jsonb_build_object('status', 'unchanged', 'sale_id', v_sale.id);
end
$$;

-- e) sales_list da B20b com a campanha de cada venda; o resto igual
create or replace function manywolf.sales_list(p_workspace_id uuid, p_from date, p_to date, p_status text default null,
  p_cursor text default null, p_limit int default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_cur text[];
  v_cur_at timestamptz;
  v_cur_id uuid;
  v_items jsonb;
  v_next text;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if p_status is not null and manywolf.sales_status_rank(p_status) is null then
    raise exception 'Filtro de status inválido.' using errcode = '22023';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Escolha de 1 a 100 vendas por página.' using errcode = '22023';
  end if;
  if p_cursor is not null then
    v_cur := manywolf.wa_results_cursor_decode(p_cursor, '[0-9a-f-]{36}');
    v_cur_at := 'epoch'::timestamptz + v_cur[1]::bigint * interval '1 microsecond';
    v_cur_id := v_cur[2]::uuid;
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;

  with page as (
    select s.*, row_number() over (order by s.occurred_at desc, s.id desc) as rn
    from manywolf.sales s
    where s.workspace_id = p_workspace_id
      and s.occurred_at >= p_from::timestamp at time zone v_tz and s.occurred_at < (p_to + 1)::timestamp at time zone v_tz
      and (p_status is null or s.status = p_status)
      and (p_cursor is null or (s.occurred_at, s.id) < (v_cur_at, v_cur_id))
    order by s.occurred_at desc, s.id desc
    limit p_limit + 1
  )
  select
    coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'order_id', p.order_id, 'status', p.status,
      'amount_minor', p.amount_minor, 'currency', p.currency, 'occurred_at', p.occurred_at, 'paid_at', p.paid_at,
      'refunded_at', p.refunded_at, 'canceled_at', p.canceled_at, 'email', p.email, 'phone', p.phone,
      'match_by', p.match_by, 'utm', p.utm,
      'source', jsonb_build_object('id', src.id, 'name', src.name),
      'contact', case when c.id is not null then jsonb_build_object('id', c.id, 'name', c.name) end,
      'meta', case when mc.id is not null then jsonb_build_object('status', mc.status, 'skip_reason', mc.skip_reason,
        'last_error_code', mc.last_error_code, 'sent_at', mc.sent_at) end,
      -- B21: a campanha (nome ou "Não identificada") e o selo
      'campanha', jsonb_build_object('tipo', p.attributed_kind, 'id', p.attributed_id,
        'nome', coalesce(case p.attributed_kind
          when 'email_campaign' then (select ec.name from manywolf.email_campaigns ec
                                      where ec.id = p.attributed_id and ec.workspace_id = p.workspace_id)
          when 'wa_campaign' then (select wc.name from manywolf.wa_group_campaigns wc
                                   where wc.id = p.attributed_id and wc.workspace_id = p.workspace_id)
          when 'wa_broadcast' then (select 'Disparo de ' || to_char(b.scheduled_at at time zone v_tz, 'DD/MM/YYYY HH24:MI')
                                    from manywolf.wa_group_broadcasts b
                                    where b.id = p.attributed_id and b.workspace_id = p.workspace_id) end,
          'Não identificada'),
        'selo', case when p.attribution = 'link' then 'pelo_link'
          when p.attribution in ('clique_email', 'utm_campaign') then 'estimada' end,
        'atribuicao', p.attribution))
      order by p.occurred_at desc, p.id desc) filter (where p.rn <= p_limit), '[]'::jsonb),
    case when count(*) > p_limit then
      (select encode(convert_to((extract(epoch from l.occurred_at) * 1000000)::bigint::text || '.' || l.id::text,
         'UTF8'), 'base64') from page l where l.rn = p_limit) end
  into v_items, v_next
  from page p
  join manywolf.sales_sources src on src.id = p.source_id
  left join manywolf.contacts c on c.id = p.contact_id
  left join manywolf.meta_capi_sends mc on mc.sale_id = p.id and mc.workspace_id = p.workspace_id;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- f) o núcleo das leituras (interno): as vendas ligadas a 1 campanha
create function manywolf.campaign_revenue_core(p_workspace_id uuid, p_kind text, p_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with v as (
    select s.currency, s.amount_minor, s.status, s.paid_at, s.attribution
    from manywolf.sales s
    where s.workspace_id = p_workspace_id and s.attributed_kind = p_kind and s.attributed_id = p_id)
  select jsonb_build_object(
    'por_moeda', coalesce((
      select jsonb_agg(jsonb_build_object('moeda', m.currency, 'compras', m.compras, 'receita_minor', m.receita,
          'reembolsos', m.reembolsos, 'reembolso_minor', m.reembolso, 'liquida_minor', m.receita - m.reembolso)
        order by m.currency)
      from (select v.currency, count(*)::int as compras, sum(v.amount_minor)::bigint as receita,
              (count(*) filter (where v.status in ('refunded', 'chargeback', 'canceled')))::int as reembolsos,
              coalesce(sum(v.amount_minor) filter (where v.status in ('refunded', 'chargeback', 'canceled')), 0)::bigint
                as reembolso
            from v where v.paid_at is not null
            group by v.currency) m), '[]'::jsonb),
    'pelo_link', jsonb_build_object('compras',
      (select count(*) from v where v.paid_at is not null and v.attribution = 'link')::int),
    'estimadas', jsonb_build_object('compras',
      (select count(*) from v where v.paid_at is not null and v.attribution in ('clique_email', 'utm_campaign'))::int),
    'pendentes', (select count(*) from v where v.status = 'pending')::int,
    'ultima_venda_em', (select max(v.paid_at) from v))
$$;

-- g) leituras do front (todo papel, como os relatórios). Erros na ordem P0002 → 22023
create function manywolf.email_campaign_revenue(p_workspace_id uuid, p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or p_campaign_id is null
     or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer'])
     or not exists (select 1 from manywolf.email_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  return manywolf.campaign_revenue_core(p_workspace_id, 'email_campaign', p_campaign_id);
end
$$;

create function manywolf.wa_campaign_revenue(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  select c.workspace_id into v_ws from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  return manywolf.campaign_revenue_core(v_ws, 'wa_campaign', p_campaign_id);
end
$$;

-- só o disparo avulso: o de campanha conta na campanha
create function manywolf.wa_broadcast_revenue(p_broadcast_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  select b.workspace_id into v_ws from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from manywolf.wa_group_campaign_steps s where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws) then
    raise exception 'Este disparo faz parte de uma campanha; as vendas aparecem na campanha.' using errcode = '22023';
  end if;
  return manywolf.campaign_revenue_core(v_ws, 'wa_broadcast', p_broadcast_id);
end
$$;

-- h) wa_results_link_open da B22 com "vendas" preenchido; o resto igual
create or replace function manywolf.wa_results_link_open(p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_limit constant int := 60;
  v_l manywolf.wa_results_links;
  v_c manywolf.wa_group_campaigns;
  v_tz text;
  v_hits int;
  v_first timestamptz;
  v_last timestamptz;
  v_end timestamptz;
  v_mov jsonb;
  v_vendas jsonb;
  c_fmt constant text := 'YYYY-MM-DD"T"HH24:MI';
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return null;
  end if;
  select * into v_l from manywolf.wa_results_links l where l.token_hash = p_token_hash;
  if not found or v_l.revoked_at is not null or v_l.expires_at <= now() then
    return null;
  end if;
  select * into v_c from manywolf.wa_group_campaigns c where c.id = v_l.campaign_id and c.workspace_id = v_l.workspace_id;
  if not found or v_c.archived_at is not null then
    return null;
  end if;
  insert into manywolf.wa_results_link_hits as h (link_id, minute, hits)
  values (v_l.id, date_trunc('minute', now()), 1)
  on conflict (link_id, minute) do update set hits = h.hits + 1
  returning h.hits into v_hits;
  delete from manywolf.wa_results_link_hits h where h.link_id = v_l.id and h.minute < date_trunc('minute', now()) - interval '5 minutes';
  if v_hits > c_limit then
    return '{"status": "limite"}'::jsonb;
  end if;

  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_c.workspace_id;
  -- o período: do 1º envio da campanha até agora, ou até o último envio + 7 dias, o que vier antes
  select min(s.sent_at), max(s.sent_at) into v_first, v_last
  from manywolf.wa_group_campaign_steps st
  join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.workspace_id = st.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and s.status = 'sent' and s.sent_at is not null;
  v_end := least(now(), v_last + interval '7 days');
  if v_first is not null and v_end > v_first then
    v_mov := manywolf.wa_group_results_core(v_c.workspace_id, v_c.group_ids, v_first, v_end);
  end if;
  -- B21: as vendas da campanha, só números (a última venda no fuso, como as outras datas)
  v_vendas := manywolf.campaign_revenue_core(v_c.workspace_id, 'wa_campaign', v_c.id);
  v_vendas := v_vendas || jsonb_build_object('ultima_venda_em',
    to_char((v_vendas->>'ultima_venda_em')::timestamptz at time zone v_tz, c_fmt));

  return jsonb_build_object('status', 'ok', 'resultado', jsonb_build_object(
    'campanha', jsonb_build_object('nome', v_c.name, 'fuso', v_tz),
    'periodo', case when v_first is null then null else jsonb_build_object(
      'de', to_char(v_first at time zone v_tz, c_fmt), 'ate', to_char(v_end at time zone v_tz, c_fmt)) end,
    'vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt),
    'grupos', coalesce((select jsonb_agg(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome') order by g.subject)
                        from manywolf.wa_groups g
                        where g.id = any (v_c.group_ids) and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
    'etapas', coalesce((
      select jsonb_agg(jsonb_build_object(
          'quando', to_char(st.send_at at time zone v_tz, c_fmt),
          'tipo', case st.kind when 'text' then 'texto' when 'image' then 'imagem' when 'video' then 'vídeo'
                    when 'audio' then 'áudio' when 'poll' then 'enquete' else 'documento' end,
          'texto', case when st.kind = 'poll' then null else st.body end,
          'enquete', case when st.kind = 'poll' then jsonb_build_object(
            'pergunta', st.poll_question,
            'opcoes', (select coalesce(jsonb_agg(jsonb_build_object('opcao', o.opt, 'votos', (
                  select count(*) from manywolf.wa_group_poll_votes v
                  where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and o.opt = any (v.options))::int)
                order by o.ord), '[]'::jsonb)
              from unnest(st.poll_options) with ordinality o(opt, ord)),
            'votantes', (select count(*) from manywolf.wa_group_poll_votes v
              where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id
                and cardinality(v.options) > 0)::int) end)
        order by st.send_at, st.id)
      from manywolf.wa_group_campaign_steps st
      where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and st.status in ('sent', 'partial')),
      '[]'::jsonb),
    'cliques', coalesce((
      select jsonb_agg(jsonb_build_object('link', x.link, 'cliques', x.n) order by x.n desc, x.link)
      from (
        select manywolf.wa_results_link_display(l.target_url) as link,
          coalesce(sum(k.clicks) filter (where not k.is_bot), 0)::int as n
        from manywolf.wa_group_campaign_steps st
        join manywolf.wa_tracked_links l on l.broadcast_id = st.broadcast_id and l.workspace_id = st.workspace_id
        left join manywolf.wa_link_clicks k on k.code = l.code and k.workspace_id = l.workspace_id
        where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id
        group by 1) x
      where x.link is not null), '[]'::jsonb),
    'grupos_movimento', case when v_mov is null then null else jsonb_build_object(
      'entradas', v_mov->'entradas', 'saidas', v_mov->'saidas', 'tempo_medio_segundos', v_mov->'tempo_medio_segundos') end,
    'vendas', v_vendas));
end
$$;

-- i) as vendas que já existem, pela mesma regra
update manywolf.sales s
set (attributed_kind, attributed_id, attribution) = (
  select a.attributed_kind, a.attributed_id, a.attribution
  from manywolf.sales_attribute(s.workspace_id, s.utm, s.contact_id, s.occurred_at) a);

-- j) privilégios: as internas sem ninguém; as leituras só authenticated (o papel é conferido dentro). sales_ingest,
-- sales_list e wa_results_link_open mantêm os grants (create or replace)
revoke execute on function manywolf.sales_attribute(uuid, jsonb, uuid, timestamptz),
  manywolf.campaign_revenue_core(uuid, text, uuid) from public, anon, authenticated, service_role;
revoke execute on function manywolf.email_campaign_revenue(uuid, uuid), manywolf.wa_campaign_revenue(uuid),
  manywolf.wa_broadcast_revenue(uuid) from public, anon, service_role;
grant execute on function manywolf.email_campaign_revenue(uuid, uuid), manywolf.wa_campaign_revenue(uuid),
  manywolf.wa_broadcast_revenue(uuid) to authenticated;

commit;
