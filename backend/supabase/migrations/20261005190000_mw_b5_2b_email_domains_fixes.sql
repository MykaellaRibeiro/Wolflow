begin;

-- Correções da revisão do Codex na B5.2 entrega 1 (ae666ec), antes da entrega 2. Mesmas assinaturas e retornos:
-- create or replace sem overload, grants mantidos.
-- (1) enqueue_email_domain_checks: partially_failed dentro das 72 h vai para o bucket de 15 min, como pending,
--     partially_verified e temporary_failure.
-- (2) nome: o TLD punycode (xn--) termina em letra ou dígito, na check da tabela e no email_domain_reserve.
-- (5) índice parcial em jobs para o not exists do enqueue (só jobs abertos de email_domain_check). Sem índice em
--     email_domains: 1 domínio por workspace (docs/decisions/007-dominio-email-resend.md).

-- a) guarda: as 2 funções do banco têm de ser as da B5.2 (20261005120000_mw_b5_2_email_domains.sql:90-141 e 273-312).
-- Corpo comparado pelo md5 do prosrc com CRLF convertido em LF e recusado se sobrar \r; assinatura e atributos por
-- igualdade. A check do nome ainda tem o TLD antigo e o índice novo ainda não existe
do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('email_domain_reserve', 'p_workspace_id uuid, p_name text',
        'TABLE(id uuid, name text, status text, resend_domain_id text)', '17ea95d91798a6d5ff8eae8babcd1351'),
      ('enqueue_email_domain_checks', '', 'integer', 'a7fbf9f412e908dcdf1fb945006b0f49')
    ) v(fn, args, res, body_md5)
  loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = r.fn) <> 1
       or not exists (
         select 1
         from pg_catalog.pg_proc p
         join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         join pg_catalog.pg_language l on l.oid = p.prolang
         where n.nspname = 'manywolf' and p.proname = r.fn
           and pg_catalog.pg_get_function_identity_arguments(p.oid) = r.args
           and pg_catalog.pg_get_function_result(p.oid) = r.res
           and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
           and p.proconfig = array['search_path=""']
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = r.body_md5) then
      raise exception 'A % do banco não é a da B5.2 (20261005120000); nada foi aplicado.', r.fn;
    end if;
  end loop;
  if not exists (
       select 1 from pg_catalog.pg_constraint c
       where c.conrelid = 'manywolf.email_domains'::regclass and c.conname = 'email_domains_name_check'
         and c.contype = 'c'
         and position('xn--[a-z0-9-]{1,59})$' in pg_catalog.pg_get_constraintdef(c.oid)) > 0)
     or exists (
       select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'manywolf' and c.relname = 'jobs_email_domain_open_idx') then
    raise exception 'A B5.2b já foi aplicada em parte, ou a check do nome não é a da B5.2; nada foi aplicado.';
  end if;
end
$$;

-- b) (2) check do nome: troca num comando só, sem not valid (as linhas existentes são validadas; se alguma falhar,
-- nada é aplicado). O rótulo xn-- continua entre 5 e 63 caracteres
alter table manywolf.email_domains
  drop constraint email_domains_name_check,
  add constraint email_domains_name_check check (name = lower(name) and char_length(name) between 4 and 253
    and name ~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{0,58}[a-z0-9])$');

-- c) (2) reserva: a mesma regra da check; o resto igual à B5.2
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

-- d) (1) fila do verificador: partially_failed com check_until futuro vai para o bucket de 15 min; o resto igual à B5.2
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

-- e) (5) índice do not exists do enqueue: o predicado é o mesmo, só jobs abertos de email_domain_check (os índices de
-- jobs do Instagram e do WhatsApp não mudam). CREATE INDEX comum: jobs é pequena e CONCURRENTLY não roda em
-- transação; o lock_timeout aborta tudo em vez de segurar webhook e worker na fila do lock
set local lock_timeout = '5s';
create index jobs_email_domain_open_idx on manywolf.jobs ((payload->>'email_domain_id'))
  where kind = 'email_domain_check' and status in ('pending', 'running');

commit;
