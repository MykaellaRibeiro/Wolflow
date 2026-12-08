-- Rascunho da IA contra a claim_jobs que mata o job (B10f2, 20270108120000; BUG do Codex na B10f). Antes dela: PENDENTE.
-- Depois: a create_ai_draft_flow trava o job (for update) antes do draft, então a recuperação da claim_jobs (skip
-- locked) não o marca dead no meio; e o fechamento exige 1 linha: se o job morrer mesmo assim, erro e rollback de tudo
-- (nunca fluxo e draft done com o job dead). A morte do job no meio é simulada por um trigger no insert do fluxo (a
-- mesma sessão não espera a própria trava); no caminho sem morte, o mesmo trigger anota se o job já estava travado nessa
-- hora. Como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_graph jsonb := jsonb_build_object('schema_version', 1, 'nodes', '[]'::jsonb, 'edges', '[]'::jsonb);
  v_w uuid; v_da uuid; v_db uuid;
  v_ja bigint; v_jb bigint;
  v_ta uuid := gen_random_uuid(); v_tb uuid := gen_random_uuid();
  v_flow uuid;
  v_src text;
  v_e jsonb := '{}'::jsonb;
begin
  if exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow'
      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'f812a1079478bdb4234281b93b33de2e'
  ) then
    raise exception 'PENDENTE: job travado na create_ai_draft_flow ainda não aplicado (antes da 20270108120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'a', 'running') returning id into v_da;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, status)
  values (v_w, 'roteiro', 'b', 'running') returning id into v_db;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_da), 'ai_flow_draft:' || v_da, 'running', 1, 5, v_ta,
          now() - interval '11 minutes')
  returning id into v_ja;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, max_attempts, claim_token, locked_at)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_db), 'ai_flow_draft:' || v_db, 'running', 1, 5, v_tb, now())
  returning id into v_jb;

  -- 1) no insert do fluxo (posse já conferida), o job vencido vira dead como na recuperação da claim_jobs
  create temp table mwteste_b10f2_seen (locked boolean) on commit drop;
  create function manywolf.mwteste_b10f2_kill() returns trigger language plpgsql as $f$
  declare v_job bigint := current_setting('mwteste.b10f2_job')::bigint;
  begin
    -- xmax diferente de 0 numa linha que esta transação só inseriu: alguém (a própria create) já a travou
    insert into mwteste_b10f2_seen select j.xmax::text <> '0' from manywolf.jobs j where j.id = v_job;
    if current_setting('mwteste.b10f2_kill') = 'on' then
      update manywolf.jobs j
      set status = 'dead', last_error = 'worker não finalizou: o rascunho da IA não é gerado de novo', locked_at = null,
          claim_token = null, updated_at = now()
      where j.id = v_job;
    end if;
    return new;
  end $f$;
  perform set_config('mwteste.b10f2_job', v_ja::text, true);
  perform set_config('mwteste.b10f2_kill', 'on', true);
  execute format('create trigger mwteste_b10f2_kill before insert on manywolf.flows for each row when '
    || '(new.workspace_id = %L) execute function manywolf.mwteste_b10f2_kill()', v_w);
  begin
    v_flow := manywolf.create_ai_draft_flow(v_da, v_ja, v_ta, 'Rascunho IA: a', v_graph, 10, 20);
    v_e := v_e || jsonb_build_object('create_com_job_morto', 'aceita');
  exception when others then
    v_e := v_e || jsonb_build_object('create_com_job_morto', sqlstate);
  end;
  v_e := v_e || jsonb_build_object(
    'draft_a', (select d.status || ':' || (d.flow_id is null) from manywolf.ai_flow_drafts d where d.id = v_da),
    'fluxos', (select count(*) from manywolf.flows f where f.workspace_id = v_w),
    'job_a', (select j.status from manywolf.jobs j where j.id = v_ja));

  -- 2) sem ninguém mexer: o job já está travado no insert do fluxo; fecha tudo (fluxo, draft done e job done); a
  -- repetição devolve o mesmo fluxo sem erro
  perform set_config('mwteste.b10f2_job', v_jb::text, true);
  perform set_config('mwteste.b10f2_kill', 'off', true);
  v_flow := manywolf.create_ai_draft_flow(v_db, v_jb, v_tb, 'Rascunho IA: b', v_graph, 1, 2);
  drop trigger mwteste_b10f2_kill on manywolf.flows;
  drop function manywolf.mwteste_b10f2_kill();
  v_e := v_e || jsonb_build_object(
    'job_travado_antes_do_fluxo', (select bool_and(s.locked) from mwteste_b10f2_seen s),
    'draft_b', (select d.status || ':' || (d.flow_id = v_flow) from manywolf.ai_flow_drafts d where d.id = v_db),
    'job_b', (select j.status || ':' || coalesce(j.claim_token::text, '-') from manywolf.jobs j where j.id = v_jb),
    'repeticao', manywolf.create_ai_draft_flow(v_db, v_jb, v_tb, 'Rascunho IA: b', v_graph, 1, 2) = v_flow);

  if v_e is distinct from jsonb_build_object(
      'create_com_job_morto', '42501', 'job_travado_antes_do_fluxo', true, 'draft_a', 'running:true', 'fluxos', 0,
      'job_a', 'running', 'draft_b', 'done:true', 'job_b', 'done:-', 'repeticao', true) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 3) a trava do job vem antes da do draft; 1 versão, SECURITY DEFINER, search_path vazio, só service_role
  select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow';
  if strpos(v_src, 'for update of j;') = 0 or strpos(v_src, 'for update of j;') > strpos(v_src, 'for update;') then
    raise exception 'FALHOU 2: a create_ai_draft_flow não trava o job antes do draft';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow' and p.prosecdef and p.provolatile = 'v'
        and p.proconfig = array['search_path=""'] and has_function_privilege('service_role', p.oid, 'execute')
        and not has_function_privilege('authenticated', p.oid, 'execute')
        and not has_function_privilege('anon', p.oid, 'execute')) <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow') <> 1 then
    raise exception 'FALHOU 3: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B10f2: com o job morto no meio, a create_ai_draft_flow recusa tudo (42501: draft running, nenhum fluxo, job intacto); o job está travado antes do fluxo e a trava vem antes da do draft; sem ninguém mexer fecha tudo e a repetição devolve o mesmo fluxo; versão, atributos e privilégios passaram (rollback proposital)';
end
$$;
