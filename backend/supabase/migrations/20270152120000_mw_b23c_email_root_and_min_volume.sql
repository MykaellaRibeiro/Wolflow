begin;

-- B23c (decisões da dona e do tech lead, 12/11):
-- 1) a raiz wolfaceleradora.com (news.wolfaceleradora.com é o domínio de envio da Wolf desde 12/11) passa a ser
--    protegida como a wolfgestao.com: ela e qualquer subdomínio dela só para o workspace autorizado em
--    email_domain_root_grants; os outros recebem o mesmo 22023 "Este domínio não está disponível.", sem linha e sem
--    chamada ao Resend. O check da tabela aceita as 2 raízes; a email_domain_reserve (create or replace, corpo da B3e)
--    confere cada raiz protegida; a autorização do Wolf Gestão (aee72acf-eaca-466b-b3b1-3d05c90800cf) entra só se o
--    workspace está neste banco (molde da B23b). O que já está cadastrado não muda.
-- 2) reputação com volume mínimo: a email_reputation_trip (create or replace, corpo da B23) só pausa por devolução
--    acima de 4% ou reclamação acima de 0,1% quando o workspace tem 50 ou mais enviados no dia; abaixo disso, não pausa.
-- Guarda: nada da B23c; o check de hoje (só wolfgestao.com); email_domain_reserve e email_reputation_trip numa versão
-- cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from manywolf.email_domain_root_grants g where g.root = 'wolfaceleradora.com')
     or (select pg_get_constraintdef(c.oid) from pg_catalog.pg_constraint c
         where c.conrelid = 'manywolf.email_domain_root_grants'::regclass
           and c.conname = 'email_domain_root_grants_root_check') like '%wolfaceleradora.com%' then
    raise exception 'A B23c já está no banco; nada foi aplicado.';
  end if;
  if (select pg_get_constraintdef(c.oid) from pg_catalog.pg_constraint c
      where c.conrelid = 'manywolf.email_domain_root_grants'::regclass
        and c.conname = 'email_domain_root_grants_root_check') is distinct from 'CHECK ((root = ''wolfgestao.com''::text))' then
    raise exception 'email_domain_root_grants_root_check diferente do esperado; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('email_domain_reserve', 'dba85a37c861d8bf8b903027faf1719a'),
      ('email_reputation_trip', '31424d8b205b00b0e495f8d39c504a00') loop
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

-- b) as 2 raízes protegidas
alter table manywolf.email_domain_root_grants drop constraint email_domain_root_grants_root_check;
alter table manywolf.email_domain_root_grants add constraint email_domain_root_grants_root_check
  check (root in ('wolfgestao.com', 'wolfaceleradora.com'));

-- c) email_domain_reserve: igual à da B3e (20270107120000:84-137), com a proteção valendo para cada raiz protegida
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
  -- B3e e B23c: cada raiz protegida e os subdomínios dela só para o workspace autorizado naquela raiz; o outro vê o
  -- nome como indisponível
  if exists (select 1 from unnest(array['wolfgestao.com', 'wolfaceleradora.com']) r(root)
             where (v_name = r.root or v_name like '%.' || r.root)
               and not exists (select 1 from manywolf.email_domain_root_grants g
                               where g.workspace_id = p_workspace_id and g.root = r.root)) then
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

-- d) a autorização do Wolf Gestão na raiz nova (só se o workspace está neste banco)
insert into manywolf.email_domain_root_grants (workspace_id, root)
select w.id, 'wolfaceleradora.com' from manywolf.workspaces w where w.id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf';

-- e) email_reputation_trip: igual à da B23 (20270136120000:143-177), com o volume mínimo de 50 enviados no dia
create or replace function manywolf.email_reputation_trip(p_workspace_id uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare
  c_min_sent constant int := 50;
  v_tz text;
  v_start timestamptz;
  v_sent int;
  v_bounced int;
  v_complained int;
  v_reason text;
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := (now() at time zone v_tz)::date::timestamp at time zone v_tz;
  select count(*) filter (where r.status in ('sent', 'bounced', 'complained')),
         count(*) filter (where r.status = 'bounced'),
         count(*) filter (where r.status = 'complained')
    into v_sent, v_bounced, v_complained
  from manywolf.email_campaign_recipients r
  where r.workspace_id = p_workspace_id and r.claimed_at >= v_start;
  -- B23c: abaixo de 50 enviados no dia, 1 devolução ou reclamação não pausa o workspace
  if v_sent < c_min_sent then
    return null;
  end if;
  v_reason := case when v_bounced * 100 > 4 * v_sent then 'bounce'
                   when v_complained * 1000 > v_sent then 'complaint' end;
  if v_reason is not null then
    update manywolf.email_send_releases r
    set reputation_paused_at = now(), reputation_reason = v_reason, updated_at = now()
    where r.workspace_id = p_workspace_id and r.reputation_paused_at is null;
  end if;
  return v_reason;
end
$$;

commit;
