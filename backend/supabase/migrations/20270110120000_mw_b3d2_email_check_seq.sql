begin;

-- B3d2: achado do Codex na B3d ([BUG] mw-email-domain/handler.ts:318-325). O verify_requested_at não torna exclusiva
-- uma leitura do Resend: o Verificar e o check do mw-email-worker que leem depois do mesmo begin_verify usam o mesmo
-- p_seen, e a leitura mais antiga que terminava por último sobrescrevia a mais nova (status, registros, aviso falso
-- unverified → verified) e o rastreio. Agora cada leitura leva um número pedido ANTES do GET, e vale a que começou
-- por último:
-- 1) email_domains.check_seq (último número entregue) e applied_seq (número da última leitura aplicada; nulo =
--    nenhuma numerada ainda). Fora da leitura de authenticated (o grant da tabela é por coluna);
-- 2) email_domain_check_ticket(p_id) (só service_role): o próximo número; nulo se a linha não existe; não mexe em
--    status nem horas;
-- 3) email_domain_apply_check ganha p_seq bigint default null: com número, só aplica se ele passar do último aplicado
--    (senão stale, sem gravar nem avisar) e grava applied_seq; sem número (as Edges de antes do deploy; decisão da
--    dona de 27/10): stale se já houve leitura numerada aplicada, senão como antes;
-- 4) email_domain_set_tracking ganha p_seq bigint default null: só grava se p_seq for o da última leitura aplicada
--    (nulo com nulo antes de qualquer numerada, como antes); senão stale, sem gravar.
-- O resto das 2 funções igual. Drop e create (sem overload), grants iguais: só service_role. Guarda: nada da B3d2;
-- apply_check (20261207120000) e set_tracking (20270102120000) numa versão, com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_domains'::regclass
               and a.attname in ('check_seq', 'applied_seq') and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_domain_check_ticket') then
    raise exception 'A B3d2 já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('email_domain_apply_check', 'email_domain_set_tracking')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef
           and ((p.proname = 'email_domain_apply_check'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd047318c1e2961d8928e570c89c1a5fa')
             or (p.proname = 'email_domain_set_tracking'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = '15f13faa03350ce3f7b5f979d7e2f033'))) <> 2 then
    raise exception 'apply_check ou set_tracking diferentes do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) as 2 colunas
alter table manywolf.email_domains
  add column check_seq bigint not null default 0,
  add column applied_seq bigint;

-- c) o número da leitura, pedido antes do GET
create function manywolf.email_domain_check_ticket(p_id uuid)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_seq bigint;
begin
  update manywolf.email_domains d set check_seq = d.check_seq + 1 where d.id = p_id returning d.check_seq into v_seq;
  return v_seq;
end
$$;

-- d) apply_check da B5.4g3 com o número da leitura
drop function manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb);
create function manywolf.email_domain_apply_check(p_id uuid, p_seen timestamptz, p_status text, p_records jsonb,
  p_seq bigint default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_id is null or p_records is null or p_status is null or p_status not in ('not_started', 'pending', 'verified',
      'partially_verified', 'partially_failed', 'failed', 'temporary_failure') then
    raise exception 'email_domain_apply_check: id, status do Resend e registros obrigatórios' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found or v_row.status in ('creating', 'removing') then
    return 'gone';
  end if;
  if v_row.verify_requested_at is distinct from p_seen then
    return 'stale';
  end if;
  -- B3d2: leitura que começou antes da última aplicada, ou sem número depois de uma numerada
  if (p_seq is null and v_row.applied_seq is not null) or p_seq <= v_row.applied_seq then
    return 'stale';
  end if;

  update manywolf.email_domains d
  set status = p_status, records = p_records, last_error = null, last_checked_at = now(), updated_at = now(),
      verified_at = coalesce(d.verified_at, case when p_status in ('verified', 'partially_verified') then now() end),
      applied_seq = coalesce(p_seq, d.applied_seq)
  where d.id = p_id and d.workspace_id = v_row.workspace_id;

  if p_status = 'verified' and v_row.status <> 'verified' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_verified',
      'O domínio de envio ' || v_row.name || ' foi verificado. As campanhas de e-mail já podem usar este domínio.');
  elsif v_row.status = 'verified' and p_status <> 'verified' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_unverified',
      'O domínio de envio ' || v_row.name || ' deixou de estar verificado no provedor. '
      || 'Confira os registros DNS e clique em Verificar.');
  elsif p_status = 'failed' and v_row.status <> 'failed' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_failed',
      'Não conseguimos verificar o domínio de envio ' || v_row.name || '. '
      || 'Confira os registros DNS e clique em Verificar.');
  end if;
  return 'applied';
end
$$;

-- e) set_tracking da B3d com o número da leitura
drop function manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean);
create function manywolf.email_domain_set_tracking(p_id uuid, p_workspace_id uuid, p_subdomain text, p_open boolean,
  p_click boolean, p_seq bigint default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_id is null or p_workspace_id is null
     or (p_subdomain is not null and p_subdomain !~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$') then
    raise exception 'email_domain_set_tracking: entrada inválida' using errcode = '22023';
  end if;
  -- B3d2: só a última leitura aplicada grava o rastreio
  update manywolf.email_domains d
  set tracking_subdomain = p_subdomain, open_tracking = p_open, click_tracking = p_click
  where d.id = p_id and d.workspace_id = p_workspace_id and d.applied_seq is not distinct from p_seq;
  if found then
    return 'applied';
  end if;
  if exists (select 1 from manywolf.email_domains d where d.id = p_id and d.workspace_id = p_workspace_id) then
    return 'stale';
  end if;
  return 'gone';
end
$$;

-- f) permissões: só service_role
revoke execute on function manywolf.email_domain_check_ticket(uuid),
  manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb, bigint),
  manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean, bigint)
  from public, anon, authenticated;
grant execute on function manywolf.email_domain_check_ticket(uuid),
  manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb, bigint),
  manywolf.email_domain_set_tracking(uuid, uuid, text, boolean, boolean, bigint)
  to service_role;

commit;
