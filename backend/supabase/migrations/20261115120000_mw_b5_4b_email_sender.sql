begin;

-- B5.4b: o que o mw-email-sender precisa no banco (desenho docs/design/B5.3-B5.7-email-marketing.md §3.3; decisões de
-- 14/10). O service_role não lê email_campaigns (revoke da B5.4a), então o sender só anda por RPC:
-- 1) uma execução por vez: email_sender_lease(p_owner, p_seconds) pega ou renova o lease de uma linha só (livre,
--    vencido ou já do mesmo dono) e devolve true; ocupado por outro dono, false. email_sender_release(p_owner) solta
--    só o do mesmo dono. O sender pega 60 s e renova a cada rodada do orçamento de 45 s;
-- 2) email_sender_next(p_limit): as campanhas com trabalho, uma por workspace (rodízio: a do último lote mais antigo
--    vai primeiro; sem lote, antes de todas), com a ação start (agendada e vencida) ou claim (sending, ou paused por
--    quota de um dia anterior no fuso do workspace, que o claim retoma) e o nome do workspace (rodapé). Não muda nada.
-- Nenhuma função existente é trocada. Só service_role executa; a tabela do lease não tem grant.

-- a) guarda: a B5.4a está no banco; nada da B5.4b existe
do $$
begin
  if to_regclass('manywolf.email_campaigns') is null or to_regclass('manywolf.email_campaign_batches') is null
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_campaign_claim_batch') then
    raise exception 'A B5.4a não está no banco; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.email_sender_lease') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('email_sender_lease', 'email_sender_release', 'email_sender_next')) then
    raise exception 'A B5.4b já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) lease de uma linha só
create table manywolf.email_sender_lease (
  id boolean primary key default true,
  owner uuid,
  lease_until timestamptz,
  constraint email_sender_lease_one_row check (id),
  constraint email_sender_lease_pair check ((owner is null) = (lease_until is null))
);
insert into manywolf.email_sender_lease (id) values (true);
alter table manywolf.email_sender_lease enable row level security;
revoke all on table manywolf.email_sender_lease from public, anon, authenticated, service_role;

-- c) pegar ou renovar (2 chamadas juntas: o update trava a linha e a 2ª relê a condição depois da 1ª)
create function manywolf.email_sender_lease(p_owner uuid, p_seconds int)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_owner is null or p_seconds is null or p_seconds not between 1 and 120 then
    raise exception 'email_sender_lease: entrada inválida' using errcode = '22023';
  end if;
  update manywolf.email_sender_lease l
  set owner = p_owner, lease_until = now() + make_interval(secs => p_seconds)
  where l.id and (l.owner is null or l.owner = p_owner or l.lease_until <= now());
  return found;
end
$$;

-- d) soltar (só o dono)
create function manywolf.email_sender_release(p_owner uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_owner is null then
    raise exception 'email_sender_release: entrada inválida' using errcode = '22023';
  end if;
  update manywolf.email_sender_lease l set owner = null, lease_until = null where l.id and l.owner = p_owner;
  return found;
end
$$;

-- e) campanhas com trabalho, uma por workspace, na ordem do rodízio; [] sem nenhuma
create function manywolf.email_sender_next(p_limit int)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'email_sender_next: entrada inválida' using errcode = '22023';
  end if;
  with live as (
    select c.id, c.workspace_id, c.status, c.scheduled_at, w.name as workspace_name,
      (select max(b.claimed_at) from manywolf.email_campaign_batches b where b.campaign_id = c.id) as last_batch
    from manywolf.email_campaigns c
    join manywolf.workspaces w on w.id = c.workspace_id
    where (c.status = 'scheduled' and c.scheduled_at <= now())
       or c.status = 'sending'
       or (c.status = 'paused' and c.pause_reason = 'quota'
           and (c.paused_at at time zone w.timezone)::date < (now() at time zone w.timezone)::date)
  ), ranked as (
    select l.*, row_number() over (partition by l.workspace_id
      order by l.last_batch asc nulls first, l.scheduled_at, l.id) as rn
    from live l
  ), picked as (
    select r.* from ranked r where r.rn = 1
    order by r.last_batch asc nulls first, r.scheduled_at, r.id
    limit p_limit
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'campaign_id', p.id,
      'action', case when p.status = 'scheduled' then 'start' else 'claim' end,
      'workspace_name', p.workspace_name)
    order by p.last_batch asc nulls first, p.scheduled_at, p.id), '[]'::jsonb)
  into v_out
  from picked p;
  return v_out;
end
$$;

revoke execute on function manywolf.email_sender_lease(uuid, int), manywolf.email_sender_release(uuid),
  manywolf.email_sender_next(int) from public, anon, authenticated;
grant execute on function manywolf.email_sender_lease(uuid, int), manywolf.email_sender_release(uuid),
  manywolf.email_sender_next(int) to service_role;

commit;
