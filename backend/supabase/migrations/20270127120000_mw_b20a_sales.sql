begin;

-- B20a: vendas pela entrada genérica (itens 3 e 5 da dona; decisões do tech lead de 04/11). O envio ao Meta é a B20b.
-- 1) sales_sources: uma fonte por plataforma de checkout do workspace (por ora só "generic"); o segredo da assinatura
--    fica no Vault (mw_sales_source_<id>), nunca na tabela nem na lista; create e rotate o devolvem uma vez.
-- 2) sales: uma linha por venda (unique workspace, fonte, pedido); valor em centavos e moeda ISO; status que só avança
--    (pending → paid → refunded, canceled ou chargeback; nunca volta); e-mail e telefone normalizados pela Edge
--    mw-sales-webhook (as mesmas regras da importação de contatos); UTM e rastreio crus (o rastreio é da B20b).
-- 3) contato pela regra de chave da importação: e-mail; senão telefone pela phone_match_key só com exatamente 1
--    contato; telefone de 2 ou mais, ou de contato com outro e-mail: venda sem contato ("ambiguo"); sem nada achado:
--    contato novo, SEM aceite de e-mail marketing (não entra em campanha). Nenhum contato existente é alterado.
-- 4) sales_ingest (só service_role, chamada pela Edge): o workspace vem da fonte, nunca do payload; idempotente pela
--    entrega (webhook_events 'sales', "<fonte>:<event_id>", payload só com o status) e pela venda.
-- 5) RPCs do front: sales_source_create, sales_source_rotate, sales_source_disable e sales_sources_list (só admin);
--    sales_list (todo papel, o mesmo acesso dos contatos). Erros na ordem P0002 → 42501 → 22023.
-- 6) Retenção diária (cron mw-sales-retention): e-mail, telefone e rastreio da venda apagados depois de 2 anos (a venda
--    fica); a venda apagada depois de 5 anos; os webhook_events das vendas saem com 30 dias.
-- Guarda: nada da B20a; a phone_match_key, a email_is_valid, o índice único de e-mail dos contatos e o cursor da B17.

-- a) guarda
do $$
begin
  if exists (select 1 from information_schema.tables where table_schema = 'manywolf'
             and table_name in ('sales', 'sales_sources')) then
    raise exception 'A B20a já está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from cron.job c where c.jobname = 'mw-sales-retention') then
    raise exception 'O cron mw-sales-retention já existe; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('phone_match_key', 'email_is_valid', 'wa_results_cursor_decode')) <> 3
     or to_regclass('manywolf.contacts_workspace_email_key') is null then
    raise exception 'Faltam funções da importação de contatos ou da B17; nada foi aplicado.';
  end if;
end
$$;

-- b) fontes e vendas (só pelas RPCs: nenhum privilégio direto, nem do service_role)
create table manywolf.sales_sources (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces (id) on delete cascade,
  provider text not null default 'generic',
  name text not null,
  secret_vault_id uuid,
  enabled boolean not null default true,
  disabled_at timestamptz,
  last_event_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sales_sources_id_workspace_key unique (id, workspace_id),
  constraint sales_sources_provider_check check (provider in ('generic')),
  constraint sales_sources_name_check check (char_length(name) between 1 and 80)
);
create index sales_sources_workspace_idx on manywolf.sales_sources (workspace_id, created_at desc);

create table manywolf.sales (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces (id) on delete cascade,
  source_id uuid not null,
  order_id text not null,
  status text not null,
  amount_minor bigint not null,
  currency text not null,
  occurred_at timestamptz not null,
  paid_at timestamptz,
  refunded_at timestamptz,
  canceled_at timestamptz,
  email text,
  phone text,
  contact_id uuid,
  match_by text not null,
  utm jsonb,
  tracking jsonb,
  pii_cleared_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint sales_source_fkey foreign key (source_id, workspace_id)
    references manywolf.sales_sources (id, workspace_id) on delete cascade,
  constraint sales_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete set null (contact_id),
  constraint sales_order_key unique (workspace_id, source_id, order_id),
  constraint sales_order_check check (order_id ~ '^[!-~]{1,200}$'),
  constraint sales_status_check check (status in ('pending', 'paid', 'refunded', 'canceled', 'chargeback')),
  constraint sales_amount_check check (amount_minor between 0 and 100000000000000),
  constraint sales_currency_check check (currency ~ '^[A-Z]{3}$'),
  constraint sales_email_check check (email is null or manywolf.email_is_valid(email)),
  constraint sales_phone_check check (phone is null or phone ~ '^\+[1-9][0-9]{7,14}$'),
  constraint sales_match_check check (match_by in ('email', 'phone', 'novo', 'ambiguo', 'sem')),
  constraint sales_utm_check check (utm is null or jsonb_typeof(utm) = 'object'),
  constraint sales_tracking_check check (tracking is null or jsonb_typeof(tracking) = 'object')
);
create index sales_workspace_occurred_idx on manywolf.sales (workspace_id, occurred_at desc, id desc);
create index sales_contact_idx on manywolf.sales (contact_id) where contact_id is not null;
create index sales_retention_idx on manywolf.sales (occurred_at) where pii_cleared_at is null;

alter table manywolf.sales_sources enable row level security;
alter table manywolf.sales enable row level security;
revoke all on table manywolf.sales_sources, manywolf.sales from public, anon, authenticated, service_role;

-- c) ordem do status: pending 0, paid 1, refunded/canceled/chargeback 2 (o status só troca para um de ordem maior)
create function manywolf.sales_status_rank(p_status text)
returns int
language sql
immutable
set search_path = ''
as $$
  select case p_status when 'pending' then 0 when 'paid' then 1
    when 'refunded' then 2 when 'canceled' then 2 when 'chargeback' then 2 end
$$;

-- d) contato da venda pela regra de chave da importação (sem alterar contato existente). Interna
create function manywolf.sales_contact_link(p_workspace_id uuid, p_email text, p_phone text, p_name text)
returns table (contact_id uuid, match_by text)
language plpgsql
set search_path = ''
as $$
declare
  v_id uuid;
  v_n int;
  v_match uuid;
  v_match_has_email boolean;
begin
  if p_email is null and p_phone is null then
    return query select null::uuid, 'sem'::text;
    return;
  end if;
  if p_email is not null then
    select c.id into v_id from manywolf.contacts c where c.workspace_id = p_workspace_id and c.email = p_email;
    if v_id is not null then
      return query select v_id, 'email'::text;
      return;
    end if;
  end if;
  if p_phone is not null then
    -- 2 vendas do mesmo telefone ao mesmo tempo: a 2ª espera e acha o contato que a 1ª criou
    perform pg_advisory_xact_lock(hashtextextended('mw_sales_phone:' || p_workspace_id::text || ':'
      || manywolf.phone_match_key(p_phone), 0));
    select count(*)::int, (array_agg(m.id))[1], coalesce(bool_or(m.email is not null), false)
      into v_n, v_match, v_match_has_email
    from (select c.id, c.email from manywolf.contacts c
          where c.workspace_id = p_workspace_id and c.phone is not null
            and manywolf.phone_match_key(c.phone) = manywolf.phone_match_key(p_phone)
          limit 2) m;
    if v_n > 1 or (v_n = 1 and p_email is not null and v_match_has_email) then
      return query select null::uuid, 'ambiguo'::text;
      return;
    end if;
    if v_n = 1 then
      return query select v_match, 'phone'::text;
      return;
    end if;
  end if;
  insert into manywolf.contacts (workspace_id, name, email, phone)
  values (p_workspace_id, p_name, p_email, p_phone)
  on conflict (workspace_id, email) where email is not null do nothing
  returning id into v_id;
  if v_id is null then
    -- outra venda com o mesmo e-mail criou o contato agora
    select c.id into v_id from manywolf.contacts c where c.workspace_id = p_workspace_id and c.email = p_email;
    return query select v_id, 'email'::text;
    return;
  end if;
  return query select v_id, 'novo'::text;
end
$$;

-- e) entrada de uma venda (só service_role, pela Edge mw-sales-webhook depois da assinatura). Devolve
-- {status: created|updated|unchanged|duplicate, sale_id}. P0002 fonte inexistente ou desligada; 22023 campo inválido
create function manywolf.sales_ingest(p_source_id uuid, p_event_id text, p_order_id text, p_status text,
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
       select 1 from jsonb_each(p_utm) e where e.key <> all (array['source', 'medium', 'campaign', 'content', 'term'])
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
    insert into manywolf.sales (workspace_id, source_id, order_id, status, amount_minor, currency, occurred_at, paid_at,
      refunded_at, canceled_at, email, phone, contact_id, match_by, utm, tracking)
    values (v_ws, p_source_id, p_order_id, p_status, p_amount_minor, p_currency, p_occurred_at,
      case when p_status = 'paid' then p_occurred_at end,
      case when p_status in ('refunded', 'chargeback') then p_occurred_at end,
      case when p_status = 'canceled' then p_occurred_at end,
      p_email, p_phone, v_contact, v_match, p_utm, p_tracking)
    on conflict on constraint sales_order_key do nothing
    returning * into v_sale;
    if v_sale.id is not null then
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
    return jsonb_build_object('status', 'updated', 'sale_id', v_sale.id);
  end if;
  return jsonb_build_object('status', 'unchanged', 'sale_id', v_sale.id);
end
$$;

-- f) segredo da fonte para a Edge conferir a assinatura (só service_role); fonte desligada ou inexistente: nenhuma linha
create function manywolf.sales_source_secret(p_source_id uuid)
returns table (workspace_id uuid, secret text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.workspace_id, v.decrypted_secret
  from manywolf.sales_sources s
  join vault.decrypted_secrets v on v.id = s.secret_vault_id
  where s.id = p_source_id and s.enabled
$$;

-- g) fontes (só admin). O segredo: 64 hex de 2 gen_random_uuid (244 bits aleatórios), devolvido só aqui e no rotate
create function manywolf.sales_source_create(p_workspace_id uuid, p_provider text, p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_url constant text := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-sales-webhook/';
  v_name text := btrim(p_name);
  v_id uuid;
  v_secret text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar as fontes de vendas.' using errcode = '42501';
  end if;
  if p_provider is distinct from 'generic' then
    raise exception 'Plataforma não suportada.' using errcode = '22023';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 80 then
    raise exception 'Informe um nome de até 80 caracteres.' using errcode = '22023';
  end if;
  insert into manywolf.sales_sources (workspace_id, provider, name, created_by)
  values (p_workspace_id, p_provider, v_name, auth.uid())
  returning id into v_id;
  update manywolf.sales_sources s
  set secret_vault_id = vault.create_secret(v_secret, 'mw_sales_source_' || v_id::text,
    'Manywolf: segredo da fonte de vendas')
  where s.id = v_id;
  return jsonb_build_object('id', v_id, 'provider', p_provider, 'name', v_name, 'url', c_url || v_id::text,
    'secret', v_secret);
end
$$;

create function manywolf.sales_source_rotate(p_workspace_id uuid, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_url constant text := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-sales-webhook/';
  v_src manywolf.sales_sources;
  v_secret text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select * into v_src from manywolf.sales_sources s where s.id = p_id and s.workspace_id = p_workspace_id for update;
  if not found then
    raise exception 'Fonte de vendas não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar as fontes de vendas.' using errcode = '42501';
  end if;
  if not v_src.enabled then
    raise exception 'Fonte de vendas desativada.' using errcode = '22023';
  end if;
  perform vault.update_secret(v_src.secret_vault_id, v_secret);
  update manywolf.sales_sources s set updated_at = now() where s.id = p_id;
  return jsonb_build_object('id', p_id, 'url', c_url || p_id::text, 'secret', v_secret);
end
$$;

-- desligar (idempotente): a Edge passa a recusar com 401; as vendas ficam
create function manywolf.sales_source_disable(p_workspace_id uuid, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from manywolf.sales_sources s where s.id = p_id and s.workspace_id = p_workspace_id) then
    raise exception 'Fonte de vendas não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar as fontes de vendas.' using errcode = '42501';
  end if;
  update manywolf.sales_sources s
  set enabled = false, disabled_at = coalesce(s.disabled_at, now()), updated_at = now()
  where s.id = p_id and s.enabled;
  return jsonb_build_object('id', p_id, 'enabled', false);
end
$$;

-- a lista das fontes (só admin), sem o segredo
create function manywolf.sales_sources_list(p_workspace_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c_url constant text := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-sales-webhook/';
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar as fontes de vendas.' using errcode = '42501';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'provider', s.provider, 'name', s.name,
      'url', c_url || s.id::text, 'enabled', s.enabled, 'disabled_at', s.disabled_at, 'last_event_at', s.last_event_at,
      'created_at', s.created_at) order by s.created_at desc, s.id)
    from manywolf.sales_sources s where s.workspace_id = p_workspace_id), '[]'::jsonb);
end
$$;

-- h) vendas (todo papel, o mesmo acesso dos contatos): período p_from a p_to (datas no fuso do workspace, 1 a 92
-- dias) pela data da venda; status opcional; página pelo cursor opaco da B17 ("<microssegundos>.<id>")
create function manywolf.sales_list(p_workspace_id uuid, p_from date, p_to date, p_status text default null,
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
      'contact', case when c.id is not null then jsonb_build_object('id', c.id, 'name', c.name) end)
      order by p.occurred_at desc, p.id desc) filter (where p.rn <= p_limit), '[]'::jsonb),
    case when count(*) > p_limit then
      (select encode(convert_to((extract(epoch from l.occurred_at) * 1000000)::bigint::text || '.' || l.id::text,
         'UTF8'), 'base64') from page l where l.rn = p_limit) end
  into v_items, v_next
  from page p
  join manywolf.sales_sources src on src.id = p.source_id
  left join manywolf.contacts c on c.id = p.contact_id;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- i) retenção diária (cron mw-sales-retention, como dono): venda com mais de 5 anos sai; com mais de 2 anos perde o
-- e-mail, o telefone e o rastreio; webhook_events das vendas com mais de 30 dias saem (a idempotência das entregas
-- só importa nas repetições da plataforma, em horas)
create function manywolf.sales_retention()
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_deleted int;
  v_cleared int;
  v_events int;
begin
  delete from manywolf.sales s where s.occurred_at < now() - interval '5 years';
  get diagnostics v_deleted = row_count;
  update manywolf.sales s set email = null, phone = null, tracking = null, pii_cleared_at = now(), updated_at = now()
  where s.occurred_at < now() - interval '2 years' and s.pii_cleared_at is null;
  get diagnostics v_cleared = row_count;
  delete from manywolf.webhook_events w where w.provider = 'sales' and w.received_at < now() - interval '30 days';
  get diagnostics v_events = row_count;
  return jsonb_build_object('apagadas', v_deleted, 'anonimizadas', v_cleared, 'eventos', v_events);
end
$$;

select cron.schedule('mw-sales-retention', '23 5 * * *', $$select manywolf.sales_retention()$$);

-- j) privilégios: as do front só authenticated (o papel é conferido dentro); ingestão e segredo só service_role; as
-- internas sem ninguém
revoke execute on function manywolf.sales_status_rank(text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.sales_contact_link(uuid, text, text, text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.sales_retention() from public, anon, authenticated, service_role;
revoke execute on function manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz, text, text, text,
  jsonb, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.sales_source_secret(uuid) from public, anon, authenticated;
grant execute on function manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz, text, text, text,
  jsonb, jsonb) to service_role;
grant execute on function manywolf.sales_source_secret(uuid) to service_role;
revoke execute on function manywolf.sales_source_create(uuid, text, text), manywolf.sales_source_rotate(uuid, uuid),
  manywolf.sales_source_disable(uuid, uuid), manywolf.sales_sources_list(uuid),
  manywolf.sales_list(uuid, date, date, text, text, int) from public, anon, service_role;
grant execute on function manywolf.sales_source_create(uuid, text, text), manywolf.sales_source_rotate(uuid, uuid),
  manywolf.sales_source_disable(uuid, uuid), manywolf.sales_sources_list(uuid),
  manywolf.sales_list(uuid, date, date, text, text, int) to authenticated;

commit;
