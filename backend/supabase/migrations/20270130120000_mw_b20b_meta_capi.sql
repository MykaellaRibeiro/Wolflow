begin;

-- B20b: a venda paga vai ao Meta como Purchase pela API de Conversões (levantamento de 04/11, seções 1 e 4; decisões
-- da dona e do tech lead: o WolFlow é o único remetente do Purchase por workspace; nada no reembolso; envio desligado
-- até o aceite da base legal, registrado com quem e quando).
-- 1) meta_capi_settings: uma linha por workspace (pixel, token no Vault mw_meta_capi_<workspace>, ligado, código de
--    teste, o aceite, status ok ou token_invalido, último erro e último ok). Ligar exige token e aceite (check).
-- 2) meta_capi_sends: uma linha por venda paga (event_id = id da venda), pending, sent, failed ou skipped (desligado,
--    sem_aceite, sem_dado, mais_de_7_dias), com tentativas, o último código de erro (nunca texto do Meta) e o fbtrace_id.
-- 3) sales_ingest (create or replace, corpo da B20a): a venda que chega a paid grava o envio e o job meta_capi
--    (dedupe meta_capi:<venda>) na mesma transação; o reembolso não grava nada.
-- 4) Edge mw-meta-capi pelo cron (1 min): claim_jobs → meta_capi_prepare (decide pular, pausar ou mandar; devolve o
--    token só para o service_role) → POST graph.facebook.com → meta_capi_finish (sent, retry, failed ou paused).
--    Erro 190 pausa o workspace (token_invalido) e estaciona os jobs (next_run_at infinity, a tentativa não conta);
--    token novo na meta_capi_set religa e solta os jobs.
-- 5) RPCs do front: meta_capi_get (todo papel), meta_capi_set (só admin), meta_capi_resend (admin e editor, só
--    failed); sales_list (create or replace) ganha o estado do envio de cada venda. Erros na ordem P0002 → 42501 → 22023.
-- Guarda: nada da B20b; sales_ingest e sales_list numa versão com o md5 (LF) da B20a; claim_jobs e finish_job no lugar.

-- a) guarda
do $$
begin
  if exists (select 1 from information_schema.tables where table_schema = 'manywolf'
             and table_name in ('meta_capi_settings', 'meta_capi_sends')) then
    raise exception 'A B20b já está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from cron.job c where c.jobname = 'mw-meta-capi') then
    raise exception 'O cron mw-meta-capi já existe; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('sales_ingest', 'sales_list')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef
           and ((p.proname = 'sales_ingest' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '98e34769660500eecfc1cecee166405e')
             or (p.proname = 'sales_list' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '0825910f0cf6cb15fa1ecbb0930bc10f'))) <> 2
  then
    raise exception 'sales_ingest ou sales_list diferente do esperado; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('claim_jobs', 'finish_job')) <> 2 then
    raise exception 'Falta a fila de jobs; nada foi aplicado.';
  end if;
end
$$;

-- b) configuração e envios (só pelas RPCs: nenhum privilégio direto, nem do service_role)
create table manywolf.meta_capi_settings (
  workspace_id uuid primary key references manywolf.workspaces (id) on delete cascade,
  pixel_id text not null,
  token_vault_id uuid,
  enabled boolean not null default false,
  test_event_code text,
  legal_ack_by uuid,
  legal_ack_at timestamptz,
  status text not null default 'ok',
  last_error_code text,
  last_error_at timestamptz,
  last_ok_at timestamptz,
  updated_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint meta_capi_settings_pixel_check check (pixel_id ~ '^[0-9]{5,20}$'),
  constraint meta_capi_settings_test_code_check check (test_event_code is null or test_event_code ~ '^[A-Za-z0-9]{1,64}$'),
  constraint meta_capi_settings_status_check check (status in ('ok', 'token_invalido')),
  constraint meta_capi_settings_error_check check (last_error_code is null or last_error_code ~ '^[a-z0-9_:.-]{1,80}$'),
  constraint meta_capi_settings_enabled_check check (not enabled or (token_vault_id is not null and legal_ack_at is not null))
);

create table manywolf.meta_capi_sends (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces (id) on delete cascade,
  sale_id uuid not null references manywolf.sales (id) on delete cascade,
  event_id text not null,
  status text not null,
  skip_reason text,
  attempts int not null default 0,
  last_error_code text,
  fbtrace_id text,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint meta_capi_sends_sale_key unique (sale_id),
  constraint meta_capi_sends_event_key unique (event_id),
  constraint meta_capi_sends_status_check check (status in ('pending', 'sent', 'failed', 'skipped')),
  constraint meta_capi_sends_skip_check check ((status = 'skipped') = (skip_reason is not null)
    and (skip_reason is null or skip_reason in ('desligado', 'sem_aceite', 'sem_dado', 'mais_de_7_dias'))),
  constraint meta_capi_sends_error_check check (last_error_code is null or last_error_code ~ '^[a-z0-9_:.-]{1,80}$'),
  constraint meta_capi_sends_trace_check check (fbtrace_id is null or fbtrace_id ~ '^[A-Za-z0-9_-]{1,100}$')
);
create index meta_capi_sends_workspace_idx on manywolf.meta_capi_sends (workspace_id, created_at desc);

alter table manywolf.meta_capi_settings enable row level security;
alter table manywolf.meta_capi_sends enable row level security;
revoke all on table manywolf.meta_capi_settings, manywolf.meta_capi_sends from public, anon, authenticated, service_role;

-- c) por que uma venda paga não vai (null = vai). Interna. 7 dias do Meta com 10 min de folga; sem e-mail, telefone,
-- fbc nem fbp o Meta não tem com o que casar
create function manywolf.meta_capi_skip_reason(p_sale manywolf.sales, p_set manywolf.meta_capi_settings)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when p_set.workspace_id is null then 'desligado'
    when not p_set.enabled and p_set.legal_ack_at is null then 'sem_aceite'
    when not p_set.enabled then 'desligado'
    when coalesce(p_sale.paid_at, p_sale.occurred_at) < now() - interval '7 days' + interval '10 minutes'
      then 'mais_de_7_dias'
    when p_sale.email is null and p_sale.phone is null
      and not (coalesce(p_sale.tracking, '{}'::jsonb) ?| array['fbc', 'fbp']) then 'sem_dado'
  end
$$;

-- d) a venda que chegou a paid: o envio (pending ou skipped) e, se vai, o job. Interna; idempotente pela venda
create function manywolf.meta_capi_enqueue(p_sale_id uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare
  v_sale manywolf.sales;
  v_set manywolf.meta_capi_settings;
  v_reason text;
begin
  select * into v_sale from manywolf.sales s where s.id = p_sale_id;
  if v_sale.id is null or v_sale.status <> 'paid' then
    return null;
  end if;
  select * into v_set from manywolf.meta_capi_settings m where m.workspace_id = v_sale.workspace_id;
  v_reason := manywolf.meta_capi_skip_reason(v_sale, v_set);
  insert into manywolf.meta_capi_sends (workspace_id, sale_id, event_id, status, skip_reason)
  values (v_sale.workspace_id, v_sale.id, v_sale.id::text, case when v_reason is null then 'pending' else 'skipped' end,
    v_reason)
  on conflict on constraint meta_capi_sends_sale_key do nothing;
  if not found then
    return 'exists';
  end if;
  if v_reason is null then
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
    values (v_sale.workspace_id, 'meta_capi', jsonb_build_object('sale_id', v_sale.id), 'meta_capi:' || v_sale.id::text)
    on conflict on constraint jobs_dedupe_key_key do nothing;
  end if;
  return coalesce(v_reason, 'pending');
end
$$;

-- e) sales_ingest da B20a com o meta_capi_enqueue quando a venda chega a paid (nova ou atualizada); o resto igual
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

-- f) estado da configuração para o front (nunca o token). Interna
create function manywolf.meta_capi_view(p_workspace_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce((select jsonb_build_object('configurado', true, 'pixel_id', m.pixel_id,
      'token_definido', m.token_vault_id is not null, 'enabled', m.enabled, 'test_event_code', m.test_event_code,
      'legal_ack_at', m.legal_ack_at, 'legal_ack_by', m.legal_ack_by, 'status', m.status,
      'last_error_code', m.last_error_code, 'last_error_at', m.last_error_at, 'last_ok_at', m.last_ok_at)
    from manywolf.meta_capi_settings m where m.workspace_id = p_workspace_id),
    jsonb_build_object('configurado', false, 'pixel_id', null, 'token_definido', false, 'enabled', false,
      'test_event_code', null, 'legal_ack_at', null, 'legal_ack_by', null, 'status', 'ok', 'last_error_code', null,
      'last_error_at', null, 'last_ok_at', null))
$$;

-- g) RPCs do front
create function manywolf.meta_capi_get(p_workspace_id uuid)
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
  return manywolf.meta_capi_view(p_workspace_id);
end
$$;

-- p_token null mantém o atual; token novo volta o status a ok e solta os jobs estacionados pelo 190. p_legal_ack true
-- registra o aceite (quem e quando) se ainda não houver; o aceite não se desfaz por aqui (para parar, desligar)
create function manywolf.meta_capi_set(p_workspace_id uuid, p_pixel_id text, p_token text, p_enabled boolean,
  p_test_event_code text, p_legal_ack boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pixel text := btrim(p_pixel_id);
  v_token text := btrim(p_token);
  v_code text := nullif(btrim(p_test_event_code), '');
  v_old manywolf.meta_capi_settings;
  v_vault uuid;
  v_ack_at timestamptz;
  v_ack_by uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode configurar o Meta.' using errcode = '42501';
  end if;
  if v_pixel is null or v_pixel !~ '^[0-9]{5,20}$' then
    raise exception 'Informe o ID do conjunto de dados (só números).' using errcode = '22023';
  end if;
  if p_token is not null
     and (v_token is null or v_token !~ '^[!-~]+$' or char_length(v_token) not between 20 and 1000) then
    raise exception 'Token inválido. Gere o token no Gerenciador de Eventos e cole de novo.' using errcode = '22023';
  end if;
  if v_code is not null and v_code !~ '^[A-Za-z0-9]{1,64}$' then
    raise exception 'Código de teste inválido.' using errcode = '22023';
  end if;
  -- 2 admins ao mesmo tempo: a 2ª espera
  perform pg_advisory_xact_lock(hashtextextended('mw_meta_capi_set:' || p_workspace_id::text, 0));
  select * into v_old from manywolf.meta_capi_settings m where m.workspace_id = p_workspace_id for update;
  if coalesce(p_enabled, false) and p_token is null and v_old.token_vault_id is null then
    raise exception 'Para ligar, informe o token.' using errcode = '22023';
  end if;
  if coalesce(p_enabled, false) and not coalesce(p_legal_ack, false) and v_old.legal_ack_at is null then
    raise exception 'Para ligar, confirme a base legal.' using errcode = '22023';
  end if;

  -- o aceite fica o primeiro (quem e quando); o check da linha nova vale antes do on conflict, então já vai certo
  v_ack_at := coalesce(v_old.legal_ack_at, case when coalesce(p_legal_ack, false) then now() end);
  v_ack_by := case when v_old.legal_ack_at is not null then v_old.legal_ack_by
    when coalesce(p_legal_ack, false) then auth.uid() end;
  v_vault := v_old.token_vault_id;
  if p_token is not null then
    if v_vault is null then
      select v.id into v_vault from vault.secrets v where v.name = 'mw_meta_capi_' || p_workspace_id::text;
    end if;
    if v_vault is null then
      v_vault := vault.create_secret(v_token, 'mw_meta_capi_' || p_workspace_id::text,
        'Manywolf: token da API de Conversões do Meta');
    else
      perform vault.update_secret(v_vault, v_token);
    end if;
  end if;

  insert into manywolf.meta_capi_settings as m (workspace_id, pixel_id, token_vault_id, enabled, test_event_code,
    legal_ack_by, legal_ack_at, updated_by)
  values (p_workspace_id, v_pixel, v_vault, coalesce(p_enabled, false), v_code, v_ack_by, v_ack_at, auth.uid())
  on conflict (workspace_id) do update
  set pixel_id = excluded.pixel_id,
      token_vault_id = excluded.token_vault_id,
      enabled = excluded.enabled,
      test_event_code = excluded.test_event_code,
      legal_ack_by = excluded.legal_ack_by,
      legal_ack_at = excluded.legal_ack_at,
      status = case when p_token is not null then 'ok' else m.status end,
      last_error_code = case when p_token is not null then null else m.last_error_code end,
      last_error_at = case when p_token is not null then null else m.last_error_at end,
      updated_by = excluded.updated_by,
      updated_at = now();

  if p_token is not null then
    update manywolf.jobs j set next_run_at = now(), updated_at = now()
    where j.workspace_id = p_workspace_id and j.kind = 'meta_capi' and j.status = 'pending'
      and j.next_run_at = 'infinity'::timestamptz;
  end if;
  return manywolf.meta_capi_view(p_workspace_id);
end
$$;

-- só o envio failed volta para a fila (o mesmo job, tentativas do zero)
create function manywolf.meta_capi_resend(p_workspace_id uuid, p_sale_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_send manywolf.meta_capi_sends;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from manywolf.sales s where s.id = p_sale_id and s.workspace_id = p_workspace_id) then
    raise exception 'Venda não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem reenviar ao Meta.' using errcode = '42501';
  end if;
  select * into v_send from manywolf.meta_capi_sends m
  where m.sale_id = p_sale_id and m.workspace_id = p_workspace_id for update;
  if not found or v_send.status <> 'failed' then
    raise exception 'Este envio não pode ser repetido.' using errcode = '22023';
  end if;
  update manywolf.meta_capi_sends m set status = 'pending', attempts = 0, last_error_code = null, updated_at = now()
  where m.id = v_send.id;
  update manywolf.jobs j
  set status = 'pending', attempts = 0, next_run_at = now(), last_error = null, locked_at = null, claim_token = null,
      updated_at = now()
  where j.dedupe_key = 'meta_capi:' || p_sale_id::text and j.workspace_id = p_workspace_id and j.kind = 'meta_capi';
  if not found then
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
    values (p_workspace_id, 'meta_capi', jsonb_build_object('sale_id', p_sale_id), 'meta_capi:' || p_sale_id::text);
  end if;
  return jsonb_build_object('sale_id', p_sale_id, 'status', 'pending');
end
$$;

-- h) worker (só service_role, pela Edge mw-meta-capi com o job do claim_jobs)
-- a venda do job (payload gravado só pela meta_capi_enqueue e pela meta_capi_resend); fora do formato: null. Interna
create function manywolf.meta_capi_job_sale(p_payload jsonb)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case when p_payload ->> 'sale_id' ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    then (p_payload ->> 'sale_id')::uuid end
$$;

-- estaciona o job: volta a pending sem contar a tentativa, até um token novo (meta_capi_set). Interna
create function manywolf.meta_capi_park(p_job_id bigint)
returns void
language sql
set search_path = ''
as $$
  update manywolf.jobs j
  set status = 'pending', attempts = greatest(j.attempts - 1, 0), next_run_at = 'infinity'::timestamptz,
      locked_at = null, claim_token = null, last_error = 'pausado: token do Meta inválido', updated_at = now()
  where j.id = p_job_id
$$;

-- {action: not_owner | closed | skipped (reason) | paused | send (pixel_id, token, test_event_code, event)}.
-- closed, skipped e paused já fecham ou estacionam o job; send conta a tentativa no envio
create function manywolf.meta_capi_prepare(p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job manywolf.jobs;
  v_send manywolf.meta_capi_sends;
  v_sale manywolf.sales;
  v_set manywolf.meta_capi_settings;
  v_reason text;
  v_token text;
begin
  select * into v_job from manywolf.jobs j
  where j.id = p_job_id and j.kind = 'meta_capi' and j.status = 'running' and j.claim_token = p_claim_token for update;
  if not found then
    return jsonb_build_object('action', 'not_owner');
  end if;
  select * into v_send from manywolf.meta_capi_sends m
  where m.sale_id = manywolf.meta_capi_job_sale(v_job.payload) and m.workspace_id = v_job.workspace_id for update;
  if not found or v_send.status <> 'pending' then
    update manywolf.jobs j set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
    where j.id = p_job_id;
    return jsonb_build_object('action', 'closed');
  end if;
  select * into v_sale from manywolf.sales s where s.id = v_send.sale_id;
  select * into v_set from manywolf.meta_capi_settings m where m.workspace_id = v_send.workspace_id;
  v_reason := manywolf.meta_capi_skip_reason(v_sale, v_set);
  if v_reason is null and v_set.status = 'ok' then
    select v.decrypted_secret into v_token from vault.decrypted_secrets v where v.id = v_set.token_vault_id;
  end if;
  if v_reason is null and v_token is null then
    -- token_invalido, ou o segredo sumiu do Vault: pausa até um token novo
    update manywolf.meta_capi_settings m
    set status = 'token_invalido', last_error_code = coalesce(m.last_error_code, 'sem_token'),
        last_error_at = coalesce(m.last_error_at, now()), updated_at = now()
    where m.workspace_id = v_send.workspace_id and m.status <> 'token_invalido';
    perform manywolf.meta_capi_park(p_job_id);
    return jsonb_build_object('action', 'paused');
  end if;
  if v_reason is not null then
    update manywolf.meta_capi_sends m set status = 'skipped', skip_reason = v_reason, updated_at = now()
    where m.id = v_send.id;
    update manywolf.jobs j set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
    where j.id = p_job_id;
    return jsonb_build_object('action', 'skipped', 'reason', v_reason);
  end if;
  update manywolf.meta_capi_sends m set attempts = m.attempts + 1, updated_at = now() where m.id = v_send.id;
  return jsonb_build_object('action', 'send', 'pixel_id', v_set.pixel_id, 'token', v_token,
    'test_event_code', v_set.test_event_code,
    'event', jsonb_build_object('event_id', v_send.event_id, 'event_time', coalesce(v_sale.paid_at, v_sale.occurred_at),
      'email', v_sale.email, 'phone', v_sale.phone, 'contact_id', v_sale.contact_id,
      'fbc', v_sale.tracking ->> 'fbc', 'fbp', v_sale.tracking ->> 'fbp', 'ip', v_sale.tracking ->> 'ip',
      'user_agent', v_sale.tracking ->> 'user_agent', 'page_url', v_sale.tracking ->> 'page_url',
      'amount_minor', v_sale.amount_minor, 'currency', v_sale.currency, 'order_id', v_sale.order_id));
end
$$;

-- resultado do envio: sent | retry (passageiro: backoff da finish_job; esgotado vira failed) | failed (permanente) |
-- paused (190: o workspace vira token_invalido e o job estaciona). Devolve sent, pending, failed, paused, closed (o
-- envio já não estava pending: job fechado) ou not_owner. Com o workspace em token_invalido, o failed não troca o
-- last_error_code (fica o do 190, em qualquer ordem dos jobs da rodada).
-- p_error_code só código nosso (nunca texto do Meta); 22023 fora do formato
create function manywolf.meta_capi_finish(p_job_id bigint, p_claim_token uuid, p_result text,
  p_error_code text default null, p_fbtrace_id text default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job manywolf.jobs;
  v_send uuid;
  v_ret text;
begin
  if p_result is null or p_result not in ('sent', 'retry', 'failed', 'paused')
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_:.-]{1,80}$')
     or (p_fbtrace_id is not null and p_fbtrace_id !~ '^[A-Za-z0-9_-]{1,100}$')
     or ((p_result = 'sent') <> (p_error_code is null)) then
    raise exception 'Resultado inválido.' using errcode = '22023';
  end if;
  select * into v_job from manywolf.jobs j
  where j.id = p_job_id and j.kind = 'meta_capi' and j.status = 'running' and j.claim_token = p_claim_token for update;
  if not found then
    return 'not_owner';
  end if;
  select m.id into v_send from manywolf.meta_capi_sends m
  where m.sale_id = manywolf.meta_capi_job_sale(v_job.payload) and m.workspace_id = v_job.workspace_id
    and m.status = 'pending'
  for update;
  if v_send is null then
    update manywolf.jobs j set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
    where j.id = p_job_id;
    return 'closed';
  end if;

  if p_result = 'sent' then
    update manywolf.meta_capi_sends m
    set status = 'sent', sent_at = now(), fbtrace_id = p_fbtrace_id, last_error_code = null, updated_at = now()
    where m.id = v_send;
    update manywolf.meta_capi_settings m set last_ok_at = now(), updated_at = now()
    where m.workspace_id = v_job.workspace_id;
    perform manywolf.finish_job(p_job_id, p_claim_token, true);
    return 'sent';
  end if;

  if p_result = 'paused' then
    update manywolf.meta_capi_settings m
    set status = 'token_invalido', last_error_code = p_error_code, last_error_at = now(), updated_at = now()
    where m.workspace_id = v_job.workspace_id;
    update manywolf.meta_capi_sends m set last_error_code = p_error_code, attempts = greatest(m.attempts - 1, 0),
      updated_at = now()
    where m.id = v_send;
    perform manywolf.meta_capi_park(p_job_id);
    return 'paused';
  end if;

  v_ret := manywolf.finish_job(p_job_id, p_claim_token, false, 'meta_capi: ' || p_error_code, p_result = 'retry');
  update manywolf.meta_capi_sends m
  set status = case when v_ret = 'dead' then 'failed' else 'pending' end, last_error_code = p_error_code,
      updated_at = now()
  where m.id = v_send;
  if v_ret = 'dead' then
    -- o código do 190 fica: na mesma rodada, um failed que fecha depois do paused não o sobrescreve
    update manywolf.meta_capi_settings m set last_error_code = p_error_code, last_error_at = now(), updated_at = now()
    where m.workspace_id = v_job.workspace_id and m.status <> 'token_invalido';
    return 'failed';
  end if;
  return 'pending';
end
$$;

-- i) sales_list da B20a com o estado do envio ao Meta de cada venda ("meta": null se não foi paga); o resto igual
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
        'last_error_code', mc.last_error_code, 'sent_at', mc.sent_at) end)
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

-- j) cron: a mw-meta-capi a cada minuto, com o segredo do Vault no header
select cron.schedule('mw-meta-capi', '* * * * *', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-meta-capi',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000)
$$);

-- k) privilégios: as do front só authenticated (o papel é conferido dentro); as do worker só service_role; as internas
-- sem ninguém. sales_ingest e sales_list mantêm os grants da B20a (create or replace)
revoke execute on function manywolf.meta_capi_skip_reason(manywolf.sales, manywolf.meta_capi_settings),
  manywolf.meta_capi_enqueue(uuid), manywolf.meta_capi_view(uuid), manywolf.meta_capi_park(bigint),
  manywolf.meta_capi_job_sale(jsonb)
  from public, anon, authenticated, service_role;
revoke execute on function manywolf.meta_capi_prepare(bigint, uuid),
  manywolf.meta_capi_finish(bigint, uuid, text, text, text) from public, anon, authenticated;
grant execute on function manywolf.meta_capi_prepare(bigint, uuid),
  manywolf.meta_capi_finish(bigint, uuid, text, text, text) to service_role;
revoke execute on function manywolf.meta_capi_get(uuid),
  manywolf.meta_capi_set(uuid, text, text, boolean, text, boolean), manywolf.meta_capi_resend(uuid, uuid)
  from public, anon, service_role;
grant execute on function manywolf.meta_capi_get(uuid),
  manywolf.meta_capi_set(uuid, text, text, boolean, text, boolean), manywolf.meta_capi_resend(uuid, uuid)
  to authenticated;

commit;
