-- Rascunho da IA sem 2ª chamada e sem alarme falso (B10f, 20270101120000; itens 4 e 5 da IA). Antes dela: PENDENTE.
-- Depois: a create_ai_draft_flow fecha o job (done) na mesma transação do fluxo, então o finish_job que a Edge chama
-- depois, de sucesso ou de falha (resposta perdida), devolve not_owner e o job segue done; e na recuperação da
-- claim_jobs um ai_flow_draft preso em running vira dead em qualquer tentativa (não volta para a fila: a IA não é chamada
-- de novo), com a fail_orphan_ai_flow_drafts fechando o draft com o texto do 03-FLUXO; os outros kinds presos seguem
-- voltando para pending. 1 versão de cada, atributos e grants de antes. Como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_generic text := 'Não foi possível gerar. Tente de novo ou monte manualmente.';
  v_w uuid; v_da uuid; v_db uuid; v_dc uuid;
  v_ja bigint; v_jb bigint; v_jc bigint; v_jd bigint;
  v_ta uuid := gen_random_uuid(); v_tc uuid := gen_random_uuid();
  v_flow uuid;
  v_claimed bigint[];
  v_e jsonb := '{}'::jsonb;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'claim_jobs' and p.prosrc like '%ai_flow_draft%'
  ) then
    raise exception 'PENDENTE: rascunho da IA atômico ainda não aplicado (antes da 20270101120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'a', 'running') returning id into v_da;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'b', 'running') returning id into v_db;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'c', 'running') returning id into v_dc;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_da), 'ai_flow_draft:' || v_da, 'running', 1, 5, v_ta, now())
  returning id into v_ja;
  -- presos há 11 min na 1ª tentativa: o da IA (b) e um de outro kind (d); e o da IA (c) que já tem fluxo, preso
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_db), 'ai_flow_draft:' || v_db, 'running', 1, 5,
          gen_random_uuid(), now() - interval '11 minutes')
  returning id into v_jb;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_dc), 'ai_flow_draft:' || v_dc, 'running', 1, 5, v_tc, now())
  returning id into v_jc;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'ig_token_refresh', '{}'::jsonb, v_tag || '_jd', 'running', 1, 5, gen_random_uuid(),
          now() - interval '11 minutes')
  returning id into v_jd;

  -- 1) a create fecha o job na mesma transação; o finish_job de depois (sucesso ou falha) não muda nada
  v_flow := manywolf.create_ai_draft_flow(v_da, v_ja, v_ta, 'Rascunho IA: a',
    jsonb_build_object('schema_version', 1, 'nodes', '[]'::jsonb, 'edges', '[]'::jsonb), 10, 20);
  v_e := v_e || jsonb_build_object('job_depois_da_create',
    (select j.status || ':' || coalesce(j.claim_token::text, '-') from manywolf.jobs j where j.id = v_ja));
  v_e := v_e || jsonb_build_object('finish_falha', manywolf.finish_job(v_ja, v_ta, false, 'falha: AbortError', false),
    'finish_sucesso', manywolf.finish_job(v_ja, v_ta, true, null, false));
  v_e := v_e || jsonb_build_object('job_final', (select j.status from manywolf.jobs j where j.id = v_ja),
    'draft_a', (select d.status || ':' || (d.flow_id = v_flow) from manywolf.ai_flow_drafts d where d.id = v_da));

  -- 2) fluxo já criado numa tentativa anterior (a create devolve o mesmo id): o job também fecha
  update manywolf.ai_flow_drafts set flow_id = v_flow, status = 'done' where id = v_dc;
  perform manywolf.create_ai_draft_flow(v_dc, v_jc, v_tc, 'Rascunho IA: c',
    jsonb_build_object('schema_version', 1, 'nodes', '[]'::jsonb, 'edges', '[]'::jsonb), 0, 0);
  v_e := v_e || jsonb_build_object('job_fluxo_existente', (select j.status from manywolf.jobs j where j.id = v_jc));

  -- 3) recuperação: o da IA preso vira dead na 1ª tentativa e não é pego; o de outro kind volta para pending
  select coalesce(array_agg(c.id), '{}') into v_claimed from manywolf.claim_jobs(array['ai_flow_draft'], 50, 50) c;
  v_e := v_e || jsonb_build_object('ia_preso', (select j.status || ':' || j.attempts from manywolf.jobs j where j.id = v_jb),
    'ia_preso_pego', v_jb = any (v_claimed),
    'outro_preso', (select j.status from manywolf.jobs j where j.id = v_jd));
  perform manywolf.fail_orphan_ai_flow_drafts();
  v_e := v_e || jsonb_build_object('draft_b',
    (select d.status || ':' || d.error_message from manywolf.ai_flow_drafts d where d.id = v_db));

  if v_e is distinct from jsonb_build_object(
      'job_depois_da_create', 'done:-', 'finish_falha', 'not_owner', 'finish_sucesso', 'not_owner',
      'job_final', 'done', 'draft_a', 'done:true', 'job_fluxo_existente', 'done',
      'ia_preso', 'dead:1', 'ia_preso_pego', false, 'outro_preso', 'pending',
      'draft_b', 'failed:' || v_generic) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 4) 1 versão de cada, SECURITY DEFINER com search_path vazio, só service_role
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('claim_jobs', 'create_ai_draft_flow')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('claim_jobs', 'create_ai_draft_flow') and p.prosecdef
           and p.provolatile = 'v' and p.proconfig = array['search_path=""']
           and has_function_privilege('service_role', p.oid, 'execute')
           and not has_function_privilege('authenticated', p.oid, 'execute')
           and not has_function_privilege('anon', p.oid, 'execute')) <> 2 then
    raise exception 'FALHOU 2: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B10f: a create_ai_draft_flow fecha o job na mesma transação (o finish_job de depois dá not_owner, também com o fluxo já criado); ai_flow_draft preso vira dead na 1ª tentativa e não é pego, o draft fecha com o texto do 03-FLUXO; outro kind preso volta para pending; versões e privilégios passaram (rollback proposital)';
end
$$;
