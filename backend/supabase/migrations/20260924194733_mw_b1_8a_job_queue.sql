begin;

-- pega jobs prontos sem disputa entre workers; limita por workspace; recupera presos
create function manywolf.claim_jobs(p_kinds text[], p_limit int default 20, p_per_workspace int default 5)
returns setof manywolf.jobs
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.jobs
  set status = 'pending', locked_at = null, updated_at = now()
  where status = 'running' and locked_at < now() - interval '10 minutes';

  return query
  with travados as (
    select j.id, j.workspace_id, j.next_run_at
    from manywolf.jobs j
    where j.status = 'pending' and j.next_run_at <= now() and j.kind = any (p_kinds)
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
  set status = 'running', locked_at = now(), attempts = j.attempts + 1, updated_at = now()
  from escolhidos e
  where j.id = e.id
  returning j.*;
end
$$;

-- conclui ou falha; backoff 30 s, 2 min, 10 min, 30 min; dead ao atingir max_attempts
-- ou quando o erro é definitivo (p_retry = false)
create function manywolf.finish_job(p_id bigint, p_ok boolean, p_error text default null, p_retry boolean default true)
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
  where id = p_id and status = 'running'
  for update;

  if not found then
    return 'not_running';
  end if;

  if p_ok then
    update manywolf.jobs
    set status = 'done', locked_at = null, last_error = null, updated_at = now()
    where id = p_id;
    return 'done';
  end if;

  if not p_retry or v_attempts >= v_max then
    update manywolf.jobs
    set status = 'dead', locked_at = null, last_error = left(p_error, 1000), updated_at = now()
    where id = p_id;
    return 'dead';
  end if;

  update manywolf.jobs
  set status = 'pending', locked_at = null, last_error = left(p_error, 1000),
      next_run_at = now() + v_backoff[least(v_attempts, array_length(v_backoff, 1))],
      updated_at = now()
  where id = p_id;
  return 'pending';
end
$$;

-- cria job para evento de webhook que ficou sem job (pendente do B1.7)
create function manywolf.sweep_orphan_webhook_events()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count int;
begin
  insert into manywolf.jobs (kind, payload, dedupe_key)
  select 'process_event', jsonb_build_object('webhook_event_id', e.id), 'process_event:' || e.id
  from manywolf.webhook_events e
  where e.status = 'pending'
    and e.received_at < now() - interval '1 minute'
    and not exists (select 1 from manywolf.jobs j where j.dedupe_key = 'process_event:' || e.id)
  on conflict (dedupe_key) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

revoke execute on function manywolf.claim_jobs(text[], int, int) from public, anon, authenticated;
revoke execute on function manywolf.finish_job(bigint, boolean, text, boolean) from public, anon, authenticated;
revoke execute on function manywolf.sweep_orphan_webhook_events() from public, anon, authenticated;
grant execute on function manywolf.claim_jobs(text[], int, int) to service_role;
grant execute on function manywolf.finish_job(bigint, boolean, text, boolean) to service_role;
grant execute on function manywolf.sweep_orphan_webhook_events() to service_role;

commit;
