begin;

-- Domínio de envio de e-mail pelo Resend (B5.2), um por workspace. O admin cadastra pelo mw-email-domain (entrega 2),
-- que confere tenant e papel com o JWT do usuário (email_domain_access, email_domain_reserve) e grava o que vem do
-- Resend por service_role (attach, set_status, begin_verify, mark_verify, delete). O verificador mw-email-worker
-- (entrega 3, com o cron) consome email_domain_check, que enqueue_email_domain_checks gera: reconcile ('creating' há
-- mais de 1 h), expire (nunca verificado e criado há mais de 7 dias; o nome é único global e não pode ficar preso)
-- e check. Chave do Resend só em Edge Secret. Tabela só leitura para todos os papéis; escrita só pelas RPCs do dono.

-- a) guarda: nada da B5.2 existe ainda (create function com assinatura nova faria overload); notify_workspace é o da
-- B2.5c e claim_jobs o da B1.8a2
do $$
begin
  if exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname in ('email_domain_access', 'email_domain_reserve',
         'email_domain_attach', 'email_domain_set_status', 'email_domain_begin_verify', 'email_domain_mark_verify',
         'email_domain_delete', 'enqueue_email_domain_checks'))
     or exists (
       select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'manywolf' and c.relname = 'email_domains')
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'notify_workspace'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_kind text, p_body text')
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'claim_jobs'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_kinds text[], p_limit integer, p_per_workspace integer') then
    raise exception 'B5.2 já aplicada em parte, ou notify_workspace/claim_jobs diferentes; nada foi aplicado.';
  end if;
end
$$;

-- b) tabela. status: creating (reservado, antes do Resend) e os 7 do Resend. records: os registros DNS que o Resend
-- devolve. verified_at: primeira vez em verified ou partially_verified (decide o expire). check_until: fim das 72 h
-- de tentativa do Resend depois do verify
create table manywolf.email_domains (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text not null,
  resend_domain_id text,
  status text not null default 'creating',
  records jsonb not null default '[]'::jsonb,
  region text not null default 'sa-east-1',
  verify_requested_at timestamptz,
  check_until timestamptz,
  last_checked_at timestamptz,
  verified_at timestamptz,
  last_error text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint email_domains_status_check check (status in ('creating', 'not_started', 'pending', 'verified',
    'partially_verified', 'partially_failed', 'failed', 'temporary_failure')),
  constraint email_domains_name_check check (name = lower(name) and char_length(name) between 4 and 253
    and name ~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{1,59})$'),
  constraint email_domains_records_check check (jsonb_typeof(records) = 'array' and jsonb_array_length(records) <= 20
    and octet_length(records::text) <= 16384),
  constraint email_domains_resend_check check ((status = 'creating') = (resend_domain_id is null)),
  constraint email_domains_last_error_check check (last_error is null or char_length(last_error) <= 200),
  constraint email_domains_workspace_id_key unique (workspace_id),
  constraint email_domains_name_key unique (name),
  constraint email_domains_resend_domain_id_key unique (resend_domain_id)
);

-- c) admin do workspace, pela membership; devolve o workspace. Erros: não encontrado, papel, nesta ordem
create function manywolf.email_domain_access(p_workspace_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode gerenciar o domínio de envio.' using errcode = '42501';
  end if;
  return p_workspace_id;
end
$$;

-- d) reserva do nome antes do Resend, sob o lock do workspace. Nome normalizado (a Edge já converteu IDN em
-- punycode); recusa IP, localhost, rótulo único, sufixos reservados, resend.com/resend.dev e a raiz wolfgestao.com.
-- 'creating' com o mesmo nome no mesmo workspace volta igual (nova tentativa depois de timeout no Resend).
-- Nome em outro workspace: a mesma mensagem genérica, sem dizer de quem é
create function manywolf.email_domain_reserve(p_workspace_id uuid, p_name text)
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
     or v_name !~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{1,59})$' then
    raise exception 'Domínio inválido. Use um nome como news.suaempresa.com.br.' using errcode = '22023';
  end if;
  if v_name ~ '\.(local|localhost|test|example|invalid|internal|arpa)$'
     or v_name in ('wolfgestao.com', 'resend.com', 'resend.dev')
     or v_name ~ '\.resend\.(com|dev)$' then
    raise exception 'Este domínio não pode ser usado para envio.' using errcode = '22023';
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

-- e) domínio criado no Resend: grava o id e os registros, só a partir de 'creating'. true = gravou
create function manywolf.email_domain_attach(p_id uuid, p_resend_domain_id text, p_status text, p_records jsonb)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_resend_domain_id is null or btrim(p_resend_domain_id) = '' or char_length(p_resend_domain_id) > 100
     or p_status is null or p_status = 'creating' or p_records is null then
    raise exception 'email_domain_attach: id do Resend, status e registros obrigatórios' using errcode = '22023';
  end if;

  update manywolf.email_domains d
  set resend_domain_id = p_resend_domain_id, status = p_status, records = p_records, last_error = null,
      last_checked_at = now(), updated_at = now(),
      verified_at = case when p_status in ('verified', 'partially_verified') then now() end
  where d.id = p_id and d.status = 'creating';
  return found;
end
$$;

-- f) status lido do Resend (verify ou verificador). records nulo mantém os atuais. verified_at só na primeira vez.
-- Linha em 'creating' ou inexistente: false
create function manywolf.email_domain_set_status(p_id uuid, p_status text, p_records jsonb, p_error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status is null or p_status = 'creating' then
    raise exception 'email_domain_set_status: status do Resend obrigatório' using errcode = '22023';
  end if;

  update manywolf.email_domains d
  set status = p_status, records = coalesce(p_records, d.records), last_error = p_error, last_checked_at = now(),
      updated_at = now(),
      verified_at = coalesce(d.verified_at,
        case when p_status in ('verified', 'partially_verified') then now() end)
  where d.id = p_id and d.status <> 'creating';
  return found;
end
$$;

-- g) no máximo 1 verify no Resend por domínio a cada 60 s, decidido com a linha travada. call_provider false:
-- devolve o status atual sem tocar a linha
create function manywolf.email_domain_begin_verify(p_id uuid)
returns table (call_provider boolean, status text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row manywolf.email_domains;
begin
  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found then
    raise exception 'Domínio de envio não encontrado.' using errcode = 'P0002';
  end if;
  if v_row.status = 'creating' then
    raise exception 'O domínio ainda está sendo cadastrado. Tente de novo em instantes.' using errcode = '22023';
  end if;
  if v_row.verify_requested_at is not null and v_row.verify_requested_at > now() - interval '60 seconds' then
    return query select false, v_row.status;
    return;
  end if;

  update manywolf.email_domains d set verify_requested_at = now(), updated_at = now() where d.id = p_id;
  return query select true, v_row.status;
end
$$;

-- h) verify aceito pelo Resend: pending e 72 h de verificação pelo job
create function manywolf.email_domain_mark_verify(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_domains d
  set status = 'pending', check_until = now() + interval '72 hours', last_error = null, updated_at = now()
  where d.id = p_id and d.status <> 'creating';
  return found;
end
$$;

-- i) remove a linha. removed: pedido do admin, depois do DELETE no Resend. released: reserva sem domínio no Resend
-- (só 'creating'). expired: confere de novo a regra do expire e avisa o workspace. true = removeu
create function manywolf.email_domain_delete(p_id uuid, p_reason text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_reason is null or p_reason not in ('removed', 'released', 'expired') then
    raise exception 'email_domain_delete: motivo inválido' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found then
    return false;
  end if;
  if p_reason = 'released' and v_row.status <> 'creating' then
    return false;
  end if;
  if p_reason = 'expired'
     and not (v_row.status <> 'creating' and v_row.verified_at is null
              and v_row.created_at < now() - interval '7 days') then
    return false;
  end if;

  delete from manywolf.email_domains d where d.id = p_id and d.workspace_id = v_row.workspace_id;
  if p_reason = 'expired' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_expired',
      'O domínio de envio ' || v_row.name || ' foi removido porque não foi verificado em 7 dias. '
      || 'Cadastre de novo quando os registros DNS estiverem publicados.');
  end if;
  return true;
end
$$;

-- j) fila do verificador: um job email_domain_check por domínio, com a ação decidida aqui. Bucket de 15 min para
-- reconcile, expire e check dentro das 72 h; bucket diário para o resto (pending vencido, verified, partially_* e
-- temporary_failure). Sem duplicar: dedupe_key do bucket, not exists de job aberto do mesmo domínio e on conflict
create function manywolf.enqueue_email_domain_checks()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select a.workspace_id, 'email_domain_check',
    jsonb_build_object('email_domain_id', a.id, 'action', case when a.step = 'daily' then 'check' else a.step end),
    'email_domain_check:' || a.id::text || ':'
      || case when a.step = 'daily'
           then to_char(date_bin('1 day', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD')
           else to_char(date_bin('15 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI')
         end
  from (
    select d.id, d.workspace_id,
      case
        when d.status = 'creating' and d.created_at < now() - interval '1 hour' then 'reconcile'
        when d.status <> 'creating' and d.verified_at is null and d.created_at < now() - interval '7 days'
          then 'expire'
        when d.status in ('pending', 'partially_verified', 'temporary_failure') and d.check_until > now() then 'check'
        when d.status in ('pending', 'verified', 'partially_verified', 'partially_failed', 'temporary_failure')
          then 'daily'
      end as step
    from manywolf.email_domains d
  ) a
  where a.step is not null
    and not exists (
      select 1 from manywolf.jobs j
      where j.kind = 'email_domain_check' and j.status in ('pending', 'running')
        and j.payload->>'email_domain_id' = a.id::text
    )
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- k) RLS: qualquer papel do workspace lê; ninguém escreve na tabela (nem service_role), só as RPCs do dono
alter table manywolf.email_domains enable row level security;

create policy email_domains_select_member on manywolf.email_domains for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

revoke all on table manywolf.email_domains from public, anon, authenticated, service_role;
-- resend_domain_id e created_by ficam de fora
grant select (id, workspace_id, name, status, records, region, verify_requested_at, check_until, last_checked_at,
  verified_at, last_error, created_at, updated_at) on manywolf.email_domains to authenticated;
grant select on manywolf.email_domains to service_role;

revoke execute on function manywolf.email_domain_access(uuid) from public, anon;
revoke execute on function manywolf.email_domain_reserve(uuid, text) from public, anon;
revoke execute on function manywolf.email_domain_attach(uuid, text, text, jsonb) from public, anon, authenticated;
revoke execute on function manywolf.email_domain_set_status(uuid, text, jsonb, text) from public, anon, authenticated;
revoke execute on function manywolf.email_domain_begin_verify(uuid) from public, anon, authenticated;
revoke execute on function manywolf.email_domain_mark_verify(uuid) from public, anon, authenticated;
revoke execute on function manywolf.email_domain_delete(uuid, text) from public, anon, authenticated;
revoke execute on function manywolf.enqueue_email_domain_checks() from public, anon, authenticated;
-- a Edge chama com o JWT do usuário; service_role não tem auth.uid() e cairia no P0002
grant execute on function manywolf.email_domain_access(uuid) to authenticated;
grant execute on function manywolf.email_domain_reserve(uuid, text) to authenticated;
grant execute on function manywolf.email_domain_attach(uuid, text, text, jsonb) to service_role;
grant execute on function manywolf.email_domain_set_status(uuid, text, jsonb, text) to service_role;
grant execute on function manywolf.email_domain_begin_verify(uuid) to service_role;
grant execute on function manywolf.email_domain_mark_verify(uuid) to service_role;
grant execute on function manywolf.email_domain_delete(uuid, text) to service_role;
grant execute on function manywolf.enqueue_email_domain_checks() to service_role;

commit;
