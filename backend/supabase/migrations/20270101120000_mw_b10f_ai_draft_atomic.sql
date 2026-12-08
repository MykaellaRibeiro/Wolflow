begin;

-- B10f (itens 4 e 5 da IA, plano aprovado pela dona):
-- a) create_ai_draft_flow: o job fecha (done) na mesma transação do fluxo. Com a resposta perdida depois do commit, o
--    finish_job da Edge devolve not_owner e o job não fica dead com o rascunho pronto (alarme falso).
-- b) claim_jobs: na recuperação dos presos, um ai_flow_draft em running há mais de 10 min vira dead em qualquer
--    tentativa (antes voltava para pending e era pego na mesma chamada, e a IA seria chamada de novo). A
--    fail_orphan_ai_flow_drafts põe o draft em failed com o texto do 03-FLUXO. Os outros kinds não mudam.
-- Mesma assinatura e resposta das 2; a Edge não muda. O resto do corpo é o de hoje.

-- guarda: as 2 funções na versão de hoje (md5 com LF), numa versão cada e com os atributos de hoje
do $$
declare
  v_row record;
  v_bad text[] := '{}';
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'claim_jobs' and p.prosrc like '%ai_flow_draft%') then
    raise exception 'A B10f já foi aplicada (claim_jobs com a regra do ai_flow_draft); nada foi aplicado.';
  end if;
  for v_row in
    select e.fn,
      (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = e.fn) as versions,
      (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = e.fn
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = e.md5 and p.prosecdef and p.provolatile = 'v'
         and p.proconfig = array['search_path=""']) as matching
    from (values
      ('claim_jobs', '6475104a9728e73fd26ba1ddd86b4969'),
      ('create_ai_draft_flow', 'f22fd645b56be9385e9399256f235c7d')
    ) as e(fn, md5)
  loop
    if v_row.versions <> 1 or v_row.matching <> 1 then
      v_bad := v_bad || v_row.fn;
    end if;
  end loop;
  if cardinality(v_bad) > 0 then
    raise exception 'Funções fora da versão esperada (%); nada foi aplicado.', array_to_string(v_bad, ', ');
  end if;
end
$$;

-- a) B6 + o job fechado na mesma transação; resto igual (create or replace mantém os grants: só service_role)
create or replace function manywolf.create_ai_draft_flow(p_draft_id uuid, p_job_id bigint, p_claim_token uuid,
  p_name text, p_graph jsonb, p_tokens_in integer, p_tokens_out integer)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_flow_id uuid;
  v_created_by uuid;
  v_name text := btrim(coalesce(p_name, ''));
begin
  if not exists (
    select 1 from manywolf.jobs j
    where j.id = p_job_id and j.kind = 'ai_flow_draft' and j.dedupe_key = 'ai_flow_draft:' || p_draft_id::text
      and ((j.status = 'running' and j.claim_token = p_claim_token)
           -- B10f: o mesmo job já fechado por esta função, com o fluxo criado: a repetição só devolve o mesmo fluxo
           or (j.status = 'done' and exists (select 1 from manywolf.ai_flow_drafts d
                                              where d.id = p_draft_id and d.flow_id is not null)))
  ) then
    raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
  end if;

  select d.workspace_id, d.status, d.flow_id, d.created_by into v_workspace_id, v_status, v_flow_id, v_created_by
  from manywolf.ai_flow_drafts d
  where d.id = p_draft_id
  for update;
  if not found then
    raise exception 'Rascunho não encontrado.' using errcode = 'P0002';
  end if;
  if v_flow_id is not null then
    -- B10f: fluxo de uma tentativa anterior: o job fecha aqui também
    update manywolf.jobs j
    set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
    where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running';
    return v_flow_id;
  end if;
  if v_status <> 'running' then
    raise exception 'O rascunho não está em geração.' using errcode = '22023';
  end if;
  if char_length(v_name) not between 1 and 120 then
    raise exception 'O nome do fluxo precisa ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_graph) is distinct from 'object' then
    raise exception 'Grafo inválido.' using errcode = '22023';
  end if;
  if coalesce(p_tokens_in, 0) < 0 or coalesce(p_tokens_out, 0) < 0 then
    raise exception 'Consumo inválido.' using errcode = '22023';
  end if;

  insert into manywolf.flows (workspace_id, name, created_by, draft_graph)
  values (v_workspace_id, v_name, v_created_by, p_graph)
  returning id into v_flow_id;

  update manywolf.ai_flow_drafts d
  set flow_id = v_flow_id, status = 'done', error_message = null, tokens_in = p_tokens_in,
      tokens_out = p_tokens_out, finished_at = now()
  where d.id = p_draft_id;
  -- B10f: o job fecha na mesma transação do fluxo; o finish_job que a Edge chama depois (sucesso, ou falha com a resposta
  -- perdida) devolve not_owner e não muda nada
  update manywolf.jobs j
  set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
  where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running';
  return v_flow_id;
end
$$;

-- b) B1.8a2 + o rascunho da IA preso vira dead; resto igual (create or replace mantém os grants: só service_role)
create or replace function manywolf.claim_jobs(p_kinds text[], p_limit integer default 20, p_per_workspace integer default 5)
returns setof manywolf.jobs
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- recupera presos sem esperar linhas travadas; esgotados viram dead. B10f: rascunho da IA preso vira dead em qualquer
  -- tentativa (a IA pode ter sido chamada; voltar para a fila chamaria de novo); a fail_orphan_ai_flow_drafts fecha o
  -- draft
  with presos as (
    select id
    from manywolf.jobs
    where status = 'running' and locked_at < now() - interval '10 minutes'
    for update skip locked
  )
  update manywolf.jobs j
  set status = case when j.attempts >= j.max_attempts or j.kind = 'ai_flow_draft' then 'dead' else 'pending' end,
      last_error = case when j.attempts >= j.max_attempts then 'tentativas esgotadas: worker não finalizou'
                        when j.kind = 'ai_flow_draft' then 'worker não finalizou: o rascunho da IA não é gerado de novo'
                        else j.last_error end,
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

commit;
