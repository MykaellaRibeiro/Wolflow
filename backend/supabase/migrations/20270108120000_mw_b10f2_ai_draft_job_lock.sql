begin;

-- B10f2 (BUG do Codex na B10f): a create_ai_draft_flow só lia a posse do job, sem travar a linha. Uma claim_jobs
-- concorrente podia marcar o job vencido como dead depois dessa leitura, e o fluxo e o draft terminavam done com o job
-- dead (o UPDATE final afetava 0 linhas). Agora o job é travado (for update) e conferido antes do draft, e o fechamento
-- exige exatamente 1 linha (se não, erro e rollback). Com o job travado, a recuperação da claim_jobs (skip locked) não o
-- pega. Mesma assinatura, resposta, SECURITY DEFINER, search_path vazio e grants (só service_role); a Edge não muda.

-- guarda: a create_ai_draft_flow na versão de hoje (md5 com LF), numa versão só e com os atributos de hoje; o 2º apply
-- encontra o md5 novo e para
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'f812a1079478bdb4234281b93b33de2e' and p.prosecdef
         and p.provolatile = 'v' and p.proconfig = array['search_path=""']) then
    raise exception 'create_ai_draft_flow fora da versão esperada (já aplicada ou mudada); nada foi aplicado.';
  end if;
end
$$;

-- B10f + o job travado antes do draft e o fechamento com 1 linha; resto igual (create or replace mantém os grants)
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
  v_job_status text;
  v_rows integer;
begin
  -- B10f2: o job travado primeiro (a claim_jobs não o marca dead no meio), depois o draft
  select j.status into v_job_status
  from manywolf.jobs j
  where j.id = p_job_id and j.kind = 'ai_flow_draft' and j.dedupe_key = 'ai_flow_draft:' || p_draft_id::text
    and ((j.status = 'running' and j.claim_token = p_claim_token)
         -- B10f: o mesmo job já fechado por esta função, com o fluxo criado: a repetição só devolve o mesmo fluxo
         or (j.status = 'done' and exists (select 1 from manywolf.ai_flow_drafts d
                                            where d.id = p_draft_id and d.flow_id is not null)))
  for update of j;
  if not found then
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
    -- B10f: fluxo de uma tentativa anterior: o job fecha aqui também (B10f2: 1 linha, se ainda em running)
    if v_job_status = 'running' then
      update manywolf.jobs j
      set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
      where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running';
      get diagnostics v_rows = row_count;
      if v_rows <> 1 then
        raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
      end if;
    end if;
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
  -- perdida) devolve not_owner e não muda nada. B10f2: exatamente 1 linha; se não, erro e rollback de tudo
  update manywolf.jobs j
  set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
  where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running';
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
  end if;
  return v_flow_id;
end
$$;

commit;
