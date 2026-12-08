-- B18b (BUG do Codex na B18, 20270126120000). Antes dela: PENDENTE. Depois:
-- 1) a Edge anterior à B18 com um rascunho wa_campaign (claim_ai_flow_draft, rascunho em running e a
--    create_ai_draft_flow com o job dono): 22023 "Este rascunho não gera fluxo do Instagram.", nenhum fluxo no
--    workspace, flow_id nulo, rascunho e job como estavam (a Edge marca failed depois);
-- 2) o caminho normal igual: o roteiro cria o fluxo, liga o flow_id e fecha o job;
-- 3) 1 versão, SECURITY DEFINER, search_path vazio, execute só para service_role.
-- Montagem como postgres; os pedidos como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w uuid; v_acc uuid; v_g uuid;
  v_dw uuid; v_dr uuid;
  v_job manywolf.jobs;
  v_err text;
  v_flow uuid;
  v_graph constant jsonb := jsonb_build_object('nodes', jsonb_build_array(), 'edges', jsonb_build_array());
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow' and p.prosrc like '%B18b%') then
    raise exception 'PENDENTE: create_ai_draft_flow só com post e roteiro ainda não aplicada (antes da 20270126120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  insert into manywolf.workspaces (name) values (v_tag) returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000021', now(), now()) returning id into v_acc;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '1@g.us', 'G1', true) returning id into v_g;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_dw := manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g], 'Curso de bolos', null, 3, current_date + 1, 3, 'direto');
  v_dr := manywolf.request_ai_flow_draft(v_w, 'roteiro', null, 'Roteiro de teste');
  reset role;
  perform set_config('request.jwt.claims', '', true);

  -- 1) a Edge anterior à B18: pega o job, põe o rascunho em running e chama a create_ai_draft_flow com o job dono
  select * into v_job from manywolf.claim_ai_flow_draft(v_dw);
  update manywolf.ai_flow_drafts d set status = 'running' where d.id = v_dw;
  begin
    perform manywolf.create_ai_draft_flow(v_dw, v_job.id, v_job.claim_token, 'Rascunho IA: campanha', v_graph, 10, 20);
    v_err := 'ok';
  exception when others then
    v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 Este rascunho não gera fluxo do Instagram.' then
    raise exception 'FALHOU 1a: a create_ai_draft_flow com o wa_campaign deu %', v_err;
  end if;
  if exists (select 1 from manywolf.flows f where f.workspace_id = v_w)
     or (select d.flow_id from manywolf.ai_flow_drafts d where d.id = v_dw) is not null
     or (select d.status from manywolf.ai_flow_drafts d where d.id = v_dw) <> 'running'
     or (select j.status from manywolf.jobs j where j.id = v_job.id) <> 'running' then
    raise exception 'FALHOU 1b: o wa_campaign deixou fluxo, flow_id ou mudou o rascunho ou o job';
  end if;

  -- 2) o roteiro como antes
  select * into v_job from manywolf.claim_ai_flow_draft(v_dr);
  update manywolf.ai_flow_drafts d set status = 'running' where d.id = v_dr;
  v_flow := manywolf.create_ai_draft_flow(v_dr, v_job.id, v_job.claim_token, 'Rascunho IA: roteiro', v_graph, 10, 20);
  if not exists (select 1 from manywolf.flows f where f.id = v_flow and f.workspace_id = v_w and f.created_by = v_u)
     or not exists (select 1 from manywolf.ai_flow_drafts d where d.id = v_dr and d.status = 'done' and d.flow_id = v_flow)
     or (select j.status from manywolf.jobs j where j.id = v_job.id) <> 'done'
     or (select count(*) from manywolf.flows f where f.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU 2: o roteiro não criou o fluxo como antes';
  end if;

  -- 3) versão, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'create_ai_draft_flow') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p
                    where p.oid = 'manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)'::regprocedure
                      and p.prosecdef and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role',
          'manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)', 'execute')
     or has_function_privilege('authenticated',
          'manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)', 'execute')
     or has_function_privilege('anon',
          'manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)', 'execute') then
    raise exception 'FALHOU 3: versões, atributos ou privilégios da create_ai_draft_flow';
  end if;

  raise exception 'OK: B18b: a create_ai_draft_flow recusa o wa_campaign com 22023 (nenhum fluxo, flow_id nulo, rascunho e job intactos), o roteiro cria o fluxo como antes; versão, atributos e privilégios (rollback proposital)';
end
$$;
