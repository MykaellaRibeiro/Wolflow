begin;

-- B18b (BUG do Codex na B18): a mw-flow-ai anterior à B18 trata todo source_type que não é post como roteiro. Um
-- rascunho wa_campaign pego por ela (na janela entre o apply da B18 e o deploy, ou com a Edge revertida sem reverter o
-- banco) viraria fluxo do Instagram feito do briefing da campanha. A create_ai_draft_flow passa a recusar rascunho que
-- não seja post nem roteiro com 22023 "Este rascunho não gera fluxo do Instagram.": o job é o dono (não é 42501, que
-- hoje quer dizer job de outro dono); é o rascunho que não serve para esta função, como o 22023 "O rascunho não está em
-- geração.". A Edge (anterior e atual) trata 22023 como permanente: rascunho failed, job fechado, nenhum fluxo. O resto
-- da função fica igual à da B10f2 (mesma assinatura, atributos e grants: create or replace).
-- Guarda: a create_ai_draft_flow numa versão, com o md5 (LF) de hoje; a 2ª vez é recusada.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow' and p.prosrc like '%B18b%') then
    raise exception 'A B18b já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '22becd2cb96b8f5a594359ac4c8dd5c2') then
    raise exception 'create_ai_draft_flow diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) a create_ai_draft_flow da B10f2 com o source_type lido junto e a recusa logo depois de achar o rascunho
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
  v_source text;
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

  select d.workspace_id, d.status, d.flow_id, d.created_by, d.source_type
  into v_workspace_id, v_status, v_flow_id, v_created_by, v_source
  from manywolf.ai_flow_drafts d
  where d.id = p_draft_id
  for update;
  if not found then
    raise exception 'Rascunho não encontrado.' using errcode = 'P0002';
  end if;
  -- B18b: só post e roteiro viram fluxo do Instagram (um wa_campaign pego por uma Edge anterior à B18 não vira fluxo)
  if coalesce(v_source, '') not in ('post', 'roteiro') then
    raise exception 'Este rascunho não gera fluxo do Instagram.' using errcode = '22023';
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
