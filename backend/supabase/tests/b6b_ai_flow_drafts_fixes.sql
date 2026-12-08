-- Correção da B6 (B6b, 20261212120000). Antes dela: PENDENTE. Depois: ai_flow_drafts.ai_plan existe; a 5ª tentativa
-- interrompida (job running com 5 de 5 e lock de 11 min) vira dead pela recuperação da claim_jobs e a
-- fail_orphan_ai_flow_drafts põe o draft em failed com o texto fixo; draft sem job também; draft com job pending ou
-- running recente e draft já feito não mudam; a 2ª chamada não muda nada. Uma versão, SECURITY DEFINER com search_path
-- vazio, só service_role executa. Tudo como postgres (dono); o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_preso uuid; v_sem_job uuid; v_vivo uuid; v_feito uuid;
  v_n int;
  v_e jsonb;
  v_fixed text := 'Não foi possível gerar. Tente de novo ou monte manualmente.';
begin
  if not exists (select 1 from information_schema.columns c
                 where c.table_schema = 'manywolf' and c.table_name = 'ai_flow_drafts' and c.column_name = 'ai_plan') then
    raise exception 'PENDENTE: correção da B6 ainda não aplicada (antes da 20261212120000)';
  end if;

  -- 0) montagem: draft preso na 5ª tentativa, draft sem job, draft com job vivo e draft feito com job dead
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'preso', 'running') returning id into v_preso;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'sem job', 'pending') returning id into v_sem_job;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'vivo', 'running') returning id into v_vivo;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'feito', 'done') returning id into v_feito;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, locked_at,
    claim_token)
  values
    (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_preso), 'ai_flow_draft:' || v_preso, 'running', 5, 5,
     now() - interval '11 minutes', gen_random_uuid()),
    (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_vivo), 'ai_flow_draft:' || v_vivo, 'running', 2, 5,
     now() - interval '1 minute', gen_random_uuid()),
    (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_feito), 'ai_flow_draft:' || v_feito, 'dead', 5, 5,
     null, null);

  -- 1) a recuperação da fila (claim_jobs, com um kind que não existe para não pegar nada) vira o preso em dead
  perform manywolf.claim_jobs(array[v_tag], 1, 1);
  select count(*) into v_n from manywolf.jobs j where j.dedupe_key = 'ai_flow_draft:' || v_preso and j.status = 'dead';
  if v_n <> 1 then raise exception 'FALHOU 1: o job preso não virou dead (%)', v_n; end if;

  -- 2) a reconciliação: o preso e o sem job viram failed com o texto fixo; o vivo e o feito não mudam
  perform manywolf.fail_orphan_ai_flow_drafts();
  select jsonb_object_agg(r.caso, r.estado) into v_e
  from (
    select case d.id when v_preso then 'preso' when v_sem_job then 'sem_job' when v_vivo then 'vivo' else 'feito' end
             as caso,
           d.status || ':' || coalesce(d.error_message, '-') || ':' || (d.finished_at is not null)::text as estado
    from manywolf.ai_flow_drafts d where d.workspace_id = v_w
  ) r;
  if v_e is distinct from jsonb_build_object('preso', 'failed:' || v_fixed || ':true',
      'sem_job', 'failed:' || v_fixed || ':true', 'vivo', 'running:-:false', 'feito', 'done:-:false') then
    raise exception 'FALHOU 2: %', v_e;
  end if;

  -- 3) a 2ª chamada não muda nenhum draft deste workspace
  select count(*) into v_n from manywolf.ai_flow_drafts d where d.workspace_id = v_w and d.status in ('pending', 'running')
    and d.id <> v_vivo;
  if v_n <> 0 or manywolf.fail_orphan_ai_flow_drafts() < 0 then raise exception 'FALHOU 3: %', v_n; end if;
  select count(*) into v_n from manywolf.ai_flow_drafts d
  where d.workspace_id = v_w and d.status = 'failed' and d.error_message = v_fixed;
  if v_n <> 2 then raise exception 'FALHOU 3: % failed depois da 2ª chamada', v_n; end if;

  -- 4) uma versão, SECURITY DEFINER com search_path vazio, só service_role executa
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'fail_orphan_ai_flow_drafts' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'fail_orphan_ai_flow_drafts') <> 1
     or has_function_privilege('authenticated', 'manywolf.fail_orphan_ai_flow_drafts()', 'execute')
     or has_function_privilege('anon', 'manywolf.fail_orphan_ai_flow_drafts()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.fail_orphan_ai_flow_drafts()', 'execute') then
    raise exception 'FALHOU 4: versões ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B6b: ai_plan existe; a 5ª tentativa interrompida vira dead pela claim_jobs e o draft vira failed com o texto fixo; draft sem job também; job vivo e draft feito não mudam; a 2ª chamada não muda nada; uma versão, SECURITY DEFINER e só service_role passaram (rollback proposital)';
end
$$;
