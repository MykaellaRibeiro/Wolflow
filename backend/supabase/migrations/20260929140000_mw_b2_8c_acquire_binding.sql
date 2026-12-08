begin;

-- acquire_run amarrado ao run (B2.8c): depois do lock do run, o job tem de estar em execução, ser run_flow do
-- workspace do run e ter o run no payload; senão false sem mudar o dono. O resto como na B2.8b.
-- Mesma assinatura: create or replace sem overload; as permissões da B2.8b seguem.
create or replace function manywolf.acquire_run(p_run_id uuid, p_job_id bigint, p_claim_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_owner_job_id bigint;
  v_owner_claim_token uuid;
begin
  if not exists (select 1 from manywolf.jobs j where j.id = p_job_id and j.claim_token = p_claim_token) then
    return false;
  end if;

  -- 1º lock: run
  select r.workspace_id, r.status, r.owner_job_id, r.owner_claim_token
    into v_workspace_id, v_status, v_owner_job_id, v_owner_claim_token
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;

  -- o job é deste run: em execução, run_flow, do workspace do run e com o run_id no payload
  if not exists (
    select 1 from manywolf.jobs j
    where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running' and j.kind = 'run_flow'
      and j.workspace_id = v_workspace_id and j.payload->>'run_id' = p_run_id::text
  ) then
    return false;
  end if;

  if v_status = 'running' and v_owner_job_id is not null and v_owner_job_id <> p_job_id and exists (
    select 1 from manywolf.jobs j where j.id = v_owner_job_id and j.claim_token = v_owner_claim_token
  ) then
    return false;
  end if;

  update manywolf.flow_runs r
  set owner_job_id = p_job_id, owner_claim_token = p_claim_token
  where r.id = p_run_id and r.workspace_id = v_workspace_id;
  return true;
end
$$;

commit;
