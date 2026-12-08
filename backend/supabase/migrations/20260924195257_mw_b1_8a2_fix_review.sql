begin;

alter table manywolf.jobs add column claim_token uuid;
create index jobs_running_locked_idx on manywolf.jobs (locked_at) where status = 'running';

create or replace function manywolf.claim_jobs(p_kinds text[], p_limit int default 20, p_per_workspace int default 5)
returns setof manywolf.jobs
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- recupera presos sem esperar linhas travadas; esgotados viram dead
  with presos as (
    select id
    from manywolf.jobs
    where status = 'running' and locked_at < now() - interval '10 minutes'
    for update skip locked
  )
  update manywolf.jobs j
  set status = case when j.attempts >= j.max_attempts then 'dead' else 'pending' end,
      last_error = case when j.attempts >= j.max_attempts
                        then 'tentativas esgotadas: worker não finalizou' else j.last_error end,
      locked_at = null,
      claim_token = null,
      updated_at = now()
  from presos p
  where j.id = p.id;

  return query
  with travados as (
    select j.id, j.workspace_id, j.next_run_at
    from manywolf.jobs j
    where j.status = 'pending'
      and j.next_run_at <= now()
      and j.attempts < j.max_attempts
      and j.kind = any (p_kinds)
    order by j.next_run_at, j.id
    limit p_limit * 5
    for update skip locked
  ),
  escolhidos as (
    select t.id
    from (
      select id, next_run_at,
             row_number() over (partition by workspace_id order by next_run_at, id) as rn
      from travados
    ) t
    where t.rn <= p_per_workspace
    order by t.next_run_at, t.id
    limit p_limit
  )
  update manywolf.jobs j
  set status = 'running', locked_at = now(), attempts = j.attempts + 1,
      claim_token = gen_random_uuid(), updated_at = now()
  from escolhidos e
  where j.id = e.id
  returning j.*;
end
$$;

drop function manywolf.finish_job(bigint, boolean, text, boolean);

create function manywolf.finish_job(
  p_id bigint,
  p_claim_token uuid,
  p_ok boolean,
  p_error text default null,
  p_retry boolean default true
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_attempts int;
  v_max int;
  v_backoff interval[] := array['30 seconds','2 minutes','10 minutes','30 minutes','2 hours']::interval[];
begin
  select attempts, max_attempts into v_attempts, v_max
  from manywolf.jobs
  where id = p_id and status = 'running' and claim_token = p_claim_token
  for update;

  if not found then
    return 'not_owner';
  end if;

  if p_ok then
    update manywolf.jobs
    set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
    where id = p_id;
    return 'done';
  end if;

  if not p_retry or v_attempts >= v_max then
    update manywolf.jobs
    set status = 'dead', locked_at = null, claim_token = null,
        last_error = left(p_error, 1000), updated_at = now()
    where id = p_id;
    return 'dead';
  end if;

  update manywolf.jobs
  set status = 'pending', locked_at = null, claim_token = null, last_error = left(p_error, 1000),
      next_run_at = now() + v_backoff[least(v_attempts, array_length(v_backoff, 1))],
      updated_at = now()
  where id = p_id;
  return 'pending';
end
$$;

revoke execute on function manywolf.claim_jobs(text[], int, int) from public, anon, authenticated;
revoke execute on function manywolf.finish_job(bigint, uuid, boolean, text, boolean) from public, anon, authenticated;
grant execute on function manywolf.claim_jobs(text[], int, int) to service_role;
grant execute on function manywolf.finish_job(bigint, uuid, boolean, text, boolean) to service_role;

commit;
