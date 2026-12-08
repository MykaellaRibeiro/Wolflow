begin;

-- B3e: correções do Codex que reprovou a B3 + B3c (decisões da dona).
-- 1) [SECURITY] wolfgestao.com e qualquer subdomínio dele só para o workspace autorizado em email_domain_root_grants
--    (interna; só o banco escreve). A semente é o workspace que hoje tem a linha wolfgestao.com em email_domains (sem
--    linha, a tabela nasce vazia e ninguém reserva). Os outros recebem a mensagem genérica de nome indisponível, sem
--    linha e sem chamada ao Resend; resend.com, resend.dev, subdomínios deles e os sufixos reservados seguem bloqueados.
-- 2) [BUG] evento do Resend que chega antes de o sender gravar o resend_email_id fica pendente em email_events_pending
--    (svix-id, tipo, id do Resend, horário, tipo do bounce e link do clique; nunca o corpo nem o endereço) e a resposta
--    continua "ignored" (a Edge não muda de contrato); o replay segue duplicate. A email_campaign_batch_result, ao
--    gravar os ids, aplica os pendentes na mesma transação, uma vez só (o evento entra pelo svix-id único e o pendente
--    sai). A ingest e o resultado do lote se travam pelo id do Resend (o lote trava antes de gravar), para o pendente
--    nunca ficar para trás. A retenção diária que já existe apaga os pendentes de mais de 7 dias.
-- 3) [BUG] envio de teste de campanha e de modelo recusa (22023) o membro cujo e-mail está na lista de bloqueio do
--    workspace: "Este e-mail descadastrou e não recebe envios deste workspace.", depois do erro do endereço e antes do
--    domínio, sem reservar e sem chamar o Resend.
-- A verificação Svix sobre os bytes e o prazo da RPC ficam na Edge mw-email-webhook.

-- a) guarda: nada da B3e; as 6 funções que mudam numa versão, com o md5 (LF) de antes
do $$
begin
  if to_regclass('manywolf.email_domain_root_grants') is not null or to_regclass('manywolf.email_events_pending') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_event_apply', 'email_events_apply_pending')) then
    raise exception 'A B3e já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('email_domain_reserve', 'email_event_ingest', 'email_events_retention',
                          'email_campaign_batch_result', 'email_campaign_test_prepare', 'email_test_template_prepare')) <> 6
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and (p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) in (
             ('email_domain_reserve', 'a96b1ec5b91ae319a6f457abc77dc429'),
             ('email_event_ingest', '1fa3d85016b197e6b1fbb027832acd1c'),
             ('email_events_retention', 'b6ef97e302a37cf19059c003767beeb5'),
             ('email_campaign_batch_result', '5fbd66cdb79be5facac6a13d86497408'),
             ('email_campaign_test_prepare', '1f1be9d0fc3cced8d8a23767bfe3a260'),
             ('email_test_template_prepare', 'a996adf7e55e5191323ca3a153f12d62'))) <> 6 then
    raise exception 'Alguma das 6 funções da B3e não é a esperada; nada foi aplicado.';
  end if;
end
$$;

-- b) autorização das raízes protegidas (interna)
create table manywolf.email_domain_root_grants (
  workspace_id uuid not null references manywolf.workspaces (id) on delete cascade,
  root text not null,
  created_at timestamptz not null default now(),
  constraint email_domain_root_grants_pkey primary key (workspace_id, root),
  constraint email_domain_root_grants_root_check check (root in ('wolfgestao.com'))
);
alter table manywolf.email_domain_root_grants enable row level security;
revoke all on table manywolf.email_domain_root_grants from public, anon, authenticated, service_role;
insert into manywolf.email_domain_root_grants (workspace_id, root)
select d.workspace_id, 'wolfgestao.com' from manywolf.email_domains d where d.name = 'wolfgestao.com';

-- c) eventos que chegam antes do id do envio (interna)
create table manywolf.email_events_pending (
  svix_id text primary key,
  type text not null,
  resend_email_id text not null,
  occurred_at timestamptz not null,
  bounce_type text,
  link_url text,
  received_at timestamptz not null default now(),
  constraint email_events_pending_svix_check check (svix_id ~ '^[A-Za-z0-9_-]{1,100}$'),
  constraint email_events_pending_type_check
    check (type in ('delivered', 'opened', 'clicked', 'bounced', 'complained', 'suppressed')),
  constraint email_events_pending_resend_check check (resend_email_id ~ '^[A-Za-z0-9-]{1,100}$'),
  constraint email_events_pending_bounce_check check (bounce_type is null or bounce_type ~ '^[A-Za-z]{1,30}$'),
  constraint email_events_pending_link_check check (link_url is null or char_length(link_url) <= 2048)
);
create index email_events_pending_resend_idx on manywolf.email_events_pending (resend_email_id);
create index email_events_pending_received_idx on manywolf.email_events_pending (received_at);
alter table manywolf.email_events_pending enable row level security;
revoke all on table manywolf.email_events_pending from public, anon, authenticated, service_role;

-- d) email_domain_reserve: igual à da B3c (20261216120000:34-97), mais a autorização da raiz protegida
create or replace function manywolf.email_domain_reserve(p_workspace_id uuid, p_name text)
returns table (id uuid, name text, status text, resend_domain_id text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := regexp_replace(lower(btrim(coalesce(p_name, ''))), '\.$', '');
  v_row manywolf.email_domains;
  v_id uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar o domínio de envio.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 4 and 253
     or v_name !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{0,58}[a-z0-9])$' then
    raise exception 'Domínio inválido. Use um nome como news.suaempresa.com.br.' using errcode = '22023';
  end if;
  if v_name ~ '\.(local|localhost|test|example|invalid|internal|arpa)$'
     or v_name in ('resend.com', 'resend.dev')
     or v_name ~ '\.resend\.(com|dev)$' then
    raise exception 'Este domínio não pode ser usado para envio.' using errcode = '22023';
  end if;
  -- B3e: a raiz protegida e os subdomínios dela só para o workspace autorizado; o outro vê o nome como indisponível
  if (v_name = 'wolfgestao.com' or v_name like '%.wolfgestao.com')
     and not exists (select 1 from manywolf.email_domain_root_grants g
                     where g.workspace_id = p_workspace_id and g.root = 'wolfgestao.com') then
    raise exception 'Este domínio não está disponível.' using errcode = '22023';
  end if;

  -- dois cadastros ao mesmo tempo no workspace não passam do limite de 1
  perform pg_advisory_xact_lock(hashtextextended('mw_email_domain:' || p_workspace_id::text, 0));

  select * into v_row from manywolf.email_domains d where d.workspace_id = p_workspace_id for update;
  if found then
    if v_row.name = v_name and v_row.status = 'creating' then
      return query select v_row.id, v_row.name, v_row.status, v_row.resend_domain_id;
      return;
    end if;
    raise exception 'Este workspace já tem um domínio de envio. Remova o atual para cadastrar outro.'
      using errcode = '22023';
  end if;

  -- unique(workspace_id) já conferido sob o lock: o conflito que sobra é o nome de outro workspace
  insert into manywolf.email_domains (workspace_id, name, created_by)
  values (p_workspace_id, v_name, auth.uid())
  on conflict do nothing
  returning id into v_id;
  if v_id is null then
    raise exception 'Este domínio não está disponível.' using errcode = '22023';
  end if;
  return query select v_id, v_name, 'creating'::text, null::text;
end
$$;

-- e) o efeito de um evento num destinatário (o mesmo da B3); false se o svix-id já tinha entrado. Interna
create function manywolf.email_event_apply(p_recipient_id uuid, p_svix_id text, p_type text, p_occurred_at timestamptz,
  p_bounce_type text, p_link_url text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec manywolf.email_campaign_recipients;
  v_event bigint;
begin
  select * into v_rec from manywolf.email_campaign_recipients r where r.id = p_recipient_id for update;
  if not found then
    return false;
  end if;
  insert into manywolf.email_events (workspace_id, campaign_id, recipient_id, type, occurred_at, svix_id, bounce_type,
    link_url)
  values (v_rec.workspace_id, v_rec.campaign_id, v_rec.id, p_type, p_occurred_at, p_svix_id,
          case when p_type = 'bounced' then p_bounce_type end, case when p_type = 'clicked' then p_link_url end)
  on conflict on constraint email_events_svix_key do nothing
  returning id into v_event;
  if v_event is null then
    return false;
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
  return true;
end
$$;

-- f) email_event_ingest: a mesma entrada e a mesma resposta da B3 (20261210120000:78-162); id do Resend ainda
-- desconhecido fica pendente (resposta "ignored", como antes) em vez de se perder
create or replace function manywolf.email_event_ingest(p_svix_id text, p_type text, p_resend_email_id text,
  p_occurred_at timestamptz, p_bounce_type text, p_link_url text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec_id uuid;
  v_webhook bigint;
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

  -- B3e: a mesma trava do resultado do lote para este id; depois dela, o id gravado pelo lote já é visível
  perform pg_advisory_xact_lock(hashtextextended('mw_email_event:' || p_resend_email_id, 0));

  -- o destinatário pelo id do Resend gravado no envio; o workspace vem dele, nunca do payload
  select r.id into v_rec_id from manywolf.email_campaign_recipients r where r.resend_email_id = p_resend_email_id;

  insert into manywolf.webhook_events (provider, event_id, payload, status, reason, processed_at)
  values ('resend', p_svix_id, jsonb_build_object('type', p_type),
          case when v_rec_id is not null then 'processed' else 'ignored' end,
          case when v_rec_id is not null then null else 'aguardando o id do envio' end, now())
  on conflict on constraint webhook_events_provider_event_key do nothing
  returning id into v_webhook;
  if v_webhook is null then
    return 'duplicate';
  end if;
  if v_rec_id is null then
    insert into manywolf.email_events_pending (svix_id, type, resend_email_id, occurred_at, bounce_type, link_url)
    values (p_svix_id, p_type, p_resend_email_id, p_occurred_at,
            case when p_type = 'bounced' then p_bounce_type end, case when p_type = 'clicked' then p_link_url end)
    on conflict (svix_id) do nothing;
    return 'ignored';
  end if;
  return case when manywolf.email_event_apply(v_rec_id, p_svix_id, p_type, p_occurred_at, p_bounce_type, p_link_url)
              then 'applied' else 'duplicate' end;
end
$$;

-- g) os pendentes dos destinatários de um lote, na ordem do horário; cada um entra uma vez e sai. Interna
create function manywolf.email_events_apply_pending(p_campaign_id uuid, p_batch_no int)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_p record;
  v_n int := 0;
begin
  for v_p in
    select p.svix_id, p.type, p.occurred_at, p.bounce_type, p.link_url, r.id as recipient_id
    from manywolf.email_events_pending p
    join manywolf.email_campaign_recipients r on r.resend_email_id = p.resend_email_id
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no
    order by p.occurred_at, p.svix_id
  loop
    perform manywolf.email_event_apply(v_p.recipient_id, v_p.svix_id, v_p.type, v_p.occurred_at, v_p.bounce_type,
      v_p.link_url);
    update manywolf.webhook_events w set status = 'processed', reason = null
    where w.provider = 'resend' and w.event_id = v_p.svix_id;
    delete from manywolf.email_events_pending p where p.svix_id = v_p.svix_id;
    v_n := v_n + 1;
  end loop;
  return v_n;
end
$$;

-- h) email_campaign_batch_result: igual à da B5.4a (20261031120000:980-1056), mais a trava dos ids antes de gravar e
-- os pendentes aplicados depois
create or replace function manywolf.email_campaign_batch_result(p_campaign_id uuid, p_batch_no int, p_idempotency_key text,
  p_payload_sha256 text, p_outcome text, p_resend_ids jsonb, p_error_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch manywolf.email_campaign_batches;
  v_n int;
  v_state text;
begin
  if p_outcome is null or p_outcome not in ('sent', 'rate_limited', 'transient', 'failed')
     or p_payload_sha256 is null or p_payload_sha256 !~ '^[0-9a-f]{64}$'
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,40}$') then
    raise exception 'email_campaign_batch_result: entrada inválida' using errcode = '22023';
  end if;
  select * into v_batch from manywolf.email_campaign_batches b
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no for update;
  if not found or v_batch.idempotency_key is distinct from p_idempotency_key then
    raise exception 'email_campaign_batch_result: lote não encontrado' using errcode = 'P0002';
  end if;
  if v_batch.payload_sha256 is not null and v_batch.payload_sha256 <> p_payload_sha256 then
    raise exception 'email_campaign_batch_result: o lote não pode mudar entre as tentativas' using errcode = '22023';
  end if;
  if v_batch.state <> 'sending' then
    return jsonb_build_object('applied', false, 'state', v_batch.state);
  end if;

  if p_outcome = 'sent' then
    select count(*) into v_n from manywolf.email_campaign_recipients r
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no;
    if jsonb_typeof(p_resend_ids) is distinct from 'array' or jsonb_array_length(p_resend_ids) <> v_n
       or exists (select 1 from jsonb_array_elements(p_resend_ids) e(v)
                  where jsonb_typeof(e.v) <> 'string' or char_length(e.v #>> '{}') not between 1 and 100) then
      raise exception 'email_campaign_batch_result: ids do Resend fora do formato' using errcode = '22023';
    end if;
    -- B3e: a trava de cada id antes de gravar (a mesma da ingest), em ordem: o evento que chegou antes já está pendente
    perform pg_advisory_xact_lock(hashtextextended('mw_email_event:' || x.v, 0))
    from (select e.v #>> '{}' as v from jsonb_array_elements(p_resend_ids) e(v) order by 1) x;
    update manywolf.email_campaign_recipients r
    set status = 'sent', resend_email_id = p_resend_ids ->> r.position, sent_at = now(), updated_at = now()
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
    update manywolf.email_campaign_batches b
    set state = 'sent', payload_sha256 = p_payload_sha256, last_error_code = null, updated_at = now()
    where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
    -- B3e: os eventos que chegaram antes do id, na mesma transação
    perform manywolf.email_events_apply_pending(p_campaign_id, p_batch_no);
  elsif p_outcome = 'rate_limited' then
    update manywolf.email_campaign_batches b
    set state = 'retry', payload_sha256 = p_payload_sha256, next_attempt_at = now() + interval '30 seconds',
        last_error_code = coalesce(p_error_code, 'rate_limited'), updated_at = now()
    where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
  elsif p_outcome = 'transient' then
    if v_batch.attempts + 1 >= 5 or now() > v_batch.first_sent_at + interval '24 hours' then
      update manywolf.email_campaign_batches b
      set state = 'unknown', attempts = least(v_batch.attempts + 1, 5), payload_sha256 = p_payload_sha256,
          last_error_code = coalesce(p_error_code, 'transient'), updated_at = now()
      where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
      update manywolf.email_campaign_recipients r set status = 'unknown', updated_at = now()
      where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
    else
      update manywolf.email_campaign_batches b
      set state = 'retry', attempts = v_batch.attempts + 1, payload_sha256 = p_payload_sha256,
          next_attempt_at = now() + interval '1 minute' * power(2, v_batch.attempts),
          last_error_code = coalesce(p_error_code, 'transient'), updated_at = now()
      where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
    end if;
  else
    update manywolf.email_campaign_batches b
    set state = 'failed', payload_sha256 = p_payload_sha256, last_error_code = coalesce(p_error_code, 'failed'),
        updated_at = now()
    where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
    update manywolf.email_campaign_recipients r set status = 'failed', updated_at = now()
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
  end if;
  perform manywolf.email_campaign_refresh_counts(p_campaign_id);
  select b.state into v_state from manywolf.email_campaign_batches b
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
  return jsonb_build_object('applied', true, 'state', v_state);
end
$$;

-- i) retenção diária (o cron mw-email-retention que já existe): mais os pendentes de mais de 7 dias
create or replace function manywolf.email_events_retention()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_events int;
  v_webhooks int;
  v_pending int;
begin
  delete from manywolf.email_events e where e.created_at < now() - interval '90 days';
  get diagnostics v_events = row_count;
  delete from manywolf.webhook_events w where w.provider = 'resend' and w.received_at < now() - interval '30 days';
  get diagnostics v_webhooks = row_count;
  delete from manywolf.email_events_pending p where p.received_at < now() - interval '7 days';
  get diagnostics v_pending = row_count;
  return jsonb_build_object('eventos', v_events, 'webhooks', v_webhooks, 'pendentes', v_pending);
end
$$;

-- j) envio de teste de campanha: igual ao da B5.4h (20261122120000:211-354), mais a lista de bloqueio depois do endereço
create or replace function manywolf.email_campaign_test_prepare(p_user_id uuid, p_campaign_id uuid, p_member_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_role text;
  v_gate text;
  v_ws_name text;
  v_tpl manywolf.email_templates;
  v_snap manywolf.email_campaign_snapshots;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_html text;
  v_text text;
  v_subject text;
  v_preheader text;
  v_from_name text;
  v_from_local text;
  v_reply text;
  v_address text;
  v_reason text;
  v_name text;
  v_used int;
  v_id uuid;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id;
  if not found then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_row.workspace_id and m.user_id = p_user_id;
  if v_role is null then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;

  -- gate: chave única de "nada sai"
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_row.workspace_id;
  if v_gate is distinct from 'open' and not (v_gate = 'test' and v_ws_name like 'mw-prova-email-%') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- membros: de 1 a 5, distintos, todos do workspace e com e-mail de login
  if p_member_ids is null or cardinality(p_member_ids) not between 1 and 5
     or exists (select 1 from unnest(p_member_ids) x(id) where x.id is null)
     or (select count(distinct x.id) from unnest(p_member_ids) x(id)) <> cardinality(p_member_ids)
     or (select count(*) from manywolf.memberships m join auth.users u on u.id = m.user_id
         where m.workspace_id = v_row.workspace_id and m.user_id = any (p_member_ids)
           and u.email is not null and btrim(u.email) <> '') <> cardinality(p_member_ids) then
    raise exception 'Escolha de 1 a 5 membros do workspace.' using errcode = '22023';
  end if;
  if v_gate = 'test' and exists (select 1 from auth.users u
                                 where u.id = any (p_member_ids) and lower(btrim(u.email)) not like '%@resend.dev') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  if v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
    raise exception 'Esta campanha não aceita mais envio de teste.' using errcode = '22023';
  end if;
  if v_row.status = 'draft' then
    -- rascunho: o modelo e os campos atuais
    select * into v_tpl from manywolf.email_templates t
    where t.id = v_row.template_id and t.workspace_id = v_row.workspace_id and t.deleted_at is null;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    if v_row.subject is null then
      raise exception 'Dados da campanha inválidos.' using errcode = '22023';
    end if;
    select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_row.workspace_id;
    if not found then
      raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
    end if;
    v_html := v_tpl.html;
    v_text := v_tpl.text;
    v_subject := v_row.subject;
    v_preheader := v_row.preheader;
    v_from_name := v_sender.from_name;
    v_from_local := v_row.from_local;
    v_reply := v_row.reply_to;
    v_address := v_sender.company_address;
    v_reason := v_sender.footer_reason;
    v_name := v_ws_name;
    select * into v_domain from manywolf.email_domains d where d.workspace_id = v_row.workspace_id;
  else
    -- agendada, em andamento ou pausada: o congelado
    select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    v_html := v_snap.html;
    v_text := v_snap.text;
    v_subject := v_snap.subject;
    v_preheader := v_snap.preheader;
    v_from_name := v_snap.from_name;
    v_from_local := v_snap.from_local;
    v_reply := v_snap.reply_to;
    v_address := v_snap.company_address;
    v_reason := v_snap.footer_reason;
    v_name := coalesce(v_snap.workspace_name, v_ws_name);
    select * into v_domain from manywolf.email_domains d
    where d.id = v_snap.email_domain_id and d.workspace_id = v_row.workspace_id;
  end if;
  -- B3e: membro descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_row.workspace_id and u.id = any (p_member_ids)) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- teto por workspace, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_row.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_row.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + cardinality(p_member_ids) > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, campaign_id, requested_by, member_ids, recipients)
  values (v_row.workspace_id, v_row.id, p_user_id, p_member_ids, cardinality(p_member_ids))
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'campaign_id', v_row.id,
    'workspace_name', v_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'footer_reason', v_reason,
    'recipients', (select jsonb_agg(jsonb_build_object('user_id', x.id, 'email', lower(btrim(u.email)))
                                    order by x.ordinality)
                   from unnest(p_member_ids) with ordinality as x(id, ordinality)
                   join auth.users u on u.id = x.id));
end
$$;

-- k) envio de teste de modelo: igual ao da B3t (20261225120000:56-135), mais a lista de bloqueio depois do endereço
create or replace function manywolf.email_test_template_prepare(p_user_id uuid, p_template_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tpl manywolf.email_templates;
  v_role text;
  v_gate text;
  v_ws_name text;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_email text;
  v_used int;
  v_id uuid;
begin
  select * into v_tpl from manywolf.email_templates t where t.id = p_template_id and t.deleted_at is null;
  if not found then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_tpl.workspace_id and m.user_id = p_user_id;
  if v_role is null then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;

  -- gate: chave única de "nada sai"; no test, só o workspace de prova (o destino é o próprio login)
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_tpl.workspace_id;
  if v_gate is distinct from 'open' and not (v_gate = 'test' and v_ws_name like 'mw-prova-email-%') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_tpl.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
  end if;
  -- B3e: quem clicou e está descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_tpl.workspace_id and u.id = p_user_id) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  select * into v_domain from manywolf.email_domains d where d.workspace_id = v_tpl.workspace_id;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- o destino: só o e-mail de login de quem clicou
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if v_email is null or v_email = '' then
    raise exception 'email_test_template_prepare: usuário sem e-mail de login' using errcode = '22023';
  end if;

  -- teto por workspace, o mesmo do teste de campanha, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_tpl.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_tpl.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + 1 > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, template_id, requested_by, member_ids, recipients)
  values (v_tpl.workspace_id, v_tpl.id, p_user_id, array[p_user_id], 1)
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'template_id', v_tpl.id,
    'workspace_name', v_ws_name,
    'from', jsonb_build_object('name', v_sender.from_name, 'local', 'contato', 'domain', v_domain.name),
    'reply_to', null,
    'subject', '[Teste] ' || v_tpl.name,
    'preheader', null,
    'html', v_tpl.html,
    'text', v_tpl.text,
    'company_address', v_sender.company_address,
    'footer_reason', v_sender.footer_reason,
    'recipients', jsonb_build_array(jsonb_build_object('user_id', p_user_id, 'email', v_email)));
end
$$;

-- l) as duas internas: nem a Edge chama
revoke execute on function manywolf.email_event_apply(uuid, text, text, timestamptz, text, text),
  manywolf.email_events_apply_pending(uuid, int) from public, anon, authenticated, service_role;

commit;
