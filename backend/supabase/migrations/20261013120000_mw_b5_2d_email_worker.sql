begin;

-- B5.2 entrega 3 (B5.2d): o verificador mw-email-worker (decisão 007:5-6) consome email_domain_check. O que muda no
-- banco:
-- a) email_domain_apply_check: grava o status lido no GET do Resend só se ninguém pediu verify depois da leitura
--    (verify_requested_at igual ao lido antes do GET; senão 'stale' e nada muda) e avisa o workspace na transição;
--    o set_status da B5.2 fica sem uso;
-- b) email_domain_mark_missing: o Resend devolveu 404 no domínio da linha; last_error e 1 aviso;
-- c) enqueue_email_domain_checks: ação nova 'verify' para not_started (o Resend só começa a verificar depois do
--    verify; o worker chama pelo begin_verify, com a mesma janela de 60 s do clique);
-- d) job_failure_text: texto do email_domain_check.

-- guarda: enqueue_email_domain_checks da B5.2b (20261005190000:117-157) e job_failure_text da B1.11b
-- (20260930150000:265-286), pelo md5 do prosrc com CRLF convertido em LF e recusado se sobrar \r, assinatura e
-- atributos por igualdade; nada da B5.2d existe ainda
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'enqueue_email_domain_checks') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'enqueue_email_domain_checks'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = ''
         and p.prorettype = 'integer'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '55161083227aa47eaf8a23097fc2ca72') then
    raise exception 'A enqueue_email_domain_checks do banco não é a da B5.2b (20261005190000); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'job_failure_text') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'job_failure_text'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_kind text, p_last_error text'
         and p.prorettype = 'text'::regtype and l.lanname = 'sql' and p.provolatile = 'i' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'e94696f6a02dc7de6aa0cb530b6b5bb4') then
    raise exception 'A job_failure_text do banco não é a da B1.11b (20260930150000); nada foi aplicado.';
  end if;
  if exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname in ('email_domain_apply_check', 'email_domain_mark_missing')) then
    raise exception 'A B5.2d já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- a) status lido do Resend pelo worker, com a linha travada. p_seen: verify_requested_at lido antes do GET; diferente
-- do atual = um verify (clique ou worker) começou depois da leitura e o status lido pode ser velho: 'stale', nada
-- muda. 'gone': linha inexistente ou em 'creating'. Avisos só na transição (notify_workspace não repete o mesmo kind
-- não lido em 24 h): verified de outro status; verified para outro status; failed de outro status
create function manywolf.email_domain_apply_check(p_id uuid, p_seen timestamptz, p_status text, p_records jsonb)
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
  if not found or v_row.status = 'creating' then
    return 'gone';
  end if;
  if v_row.verify_requested_at is distinct from p_seen then
    return 'stale';
  end if;

  update manywolf.email_domains d
  set status = p_status, records = p_records, last_error = null, last_checked_at = now(), updated_at = now(),
      verified_at = coalesce(d.verified_at, case when p_status in ('verified', 'partially_verified') then now() end)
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

-- b) 404 do Resend no domínio da linha: status fica, last_error e 1 aviso na primeira vez. Mesmo 'gone' e 'stale'
create function manywolf.email_domain_mark_missing(p_id uuid, p_seen timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
  v_error constant text := 'O domínio não existe mais no provedor.';
begin
  if p_id is null then
    raise exception 'email_domain_mark_missing: id obrigatório' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found or v_row.status = 'creating' then
    return 'gone';
  end if;
  if v_row.verify_requested_at is distinct from p_seen then
    return 'stale';
  end if;

  update manywolf.email_domains d
  set last_error = v_error, last_checked_at = now(), updated_at = now()
  where d.id = p_id and d.workspace_id = v_row.workspace_id;

  if v_row.last_error is distinct from v_error then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_missing',
      'O domínio de envio ' || v_row.name || ' não existe mais no provedor. Remova e cadastre de novo.');
  end if;
  return 'applied';
end
$$;

-- c) fila do verificador: igual à B5.2b mais a ação 'verify' para not_started (depois do expire: not_started com mais
-- de 7 dias expira), no bucket de 15 min
create or replace function manywolf.enqueue_email_domain_checks()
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
        when d.status = 'not_started' then 'verify'
        when d.status in ('pending', 'partially_verified', 'partially_failed', 'temporary_failure')
          and d.check_until > now() then 'check'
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

-- d) motivo legível do job com falha: igual à B1.11b mais o email_domain_check, que não envia à Meta
create or replace function manywolf.job_failure_text(p_kind text, p_last_error text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_kind in ('send_manual_message', 'run_flow')
      then 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.'
    when p_kind = 'email_domain_check'
      then 'A conferência automática do domínio de envio falhou. Abra a tela do domínio e clique em Verificar.'
    when p_last_error = 'tentativas esgotadas: worker não finalizou'
      then 'O processamento travou e as tentativas acabaram.'
    when p_last_error like 'a Meta recusou%código 190)'
      then 'O acesso ao Instagram expirou. Reconecte a conta.'
    when p_last_error like 'a Meta recusou%'
      then 'O Instagram recusou o pedido.'
    when p_last_error like 'falha de rede:%'
      then 'Não conseguimos falar com o Instagram.'
    when p_kind = 'ig_token_refresh' then 'Não foi possível renovar o acesso ao Instagram.'
    when p_kind = 'ig_media_sync' then 'Não foi possível atualizar os posts do Instagram.'
    else 'A tarefa falhou.'
  end
$$;

revoke execute on function manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb)
  from public, anon, authenticated;
revoke execute on function manywolf.email_domain_mark_missing(uuid, timestamptz) from public, anon, authenticated;
grant execute on function manywolf.email_domain_apply_check(uuid, timestamptz, text, jsonb) to service_role;
grant execute on function manywolf.email_domain_mark_missing(uuid, timestamptz) to service_role;

commit;
