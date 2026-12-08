-- IA nos disparos do WhatsApp (B18, 20270124120000). Antes dela: PENDENTE. Depois:
-- a) request_ai_wa_campaign: de fora P0002, agent 42501, cada formato inválido 22023, número ou grupo de outro lugar
--    P0002; válido grava o rascunho wa_campaign (input com o fuso) e o job ai_flow_draft, sem dado de contato;
-- b) teto por workspace somando Instagram e WhatsApp: 10 na última hora e 30 nas últimas 24 h, nos 2 pedidos; o outro
--    workspace não conta;
-- c) create_ai_wa_campaign (só service_role): job de outro dono 42501; quem pediu sem o papel de hoje 42501; etapa
--    inválida dá o mesmo erro da tela e nada fica; válida cria a campanha em draft pela wa_group_campaign_save_as com o
--    número e os grupos do pedido (nunca os do payload), created_by de quem pediu, rascunho done com a campanha e o
--    page_status, job done; repetir devolve a mesma campanha;
-- d) wa_group_campaign_save_as: os mesmos erros da tela pelo ator explícito;
-- e) set_ai_flow_draft_status: aceitar com a campanha; descartar arquiva a campanha em draft e não mexe na agendada;
-- f) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w uuid; v_w2 uuid; v_acc uuid; v_acc2 uuid; v_g1 uuid; v_g2 uuid; v_g3 uuid;
  v_d uuid; v_d2 uuid; v_d3 uuid;
  v_job bigint; v_tok uuid;
  v_camp uuid; v_again uuid;
  v_e jsonb := '{}';
  v_got jsonb;
  v_steps jsonb;
  c_role constant text := '42501 Seu papel neste workspace não permite gerar rascunho por IA.';
  c_limit constant text := '22023 Limite de rascunhos por IA atingido. Tente de novo mais tarde.';
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'request_ai_wa_campaign') then
    raise exception 'PENDENTE: IA nos disparos do WhatsApp ainda não aplicada (antes da 20270124120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem: w (fuso Recife) com o usuário admin, conta e 2 grupos; w2 sem ele, com conta e grupo
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', 'America/Recife') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000011', now(), now()) returning id into v_acc;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000012', now(), now()) returning id into v_acc2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '2@g.us', 'G2', true) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_acc2, v_tag || '3@g.us', 'G3', true) returning id into v_g3;

  -- a) pedido: recusas e o pedido válido
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.request_ai_wa_campaign(v_w2, v_acc2, array[v_g3], 'Lançamento', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc2, array[v_g1], 'Lançamento', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"numero": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('numero', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g3], 'Lançamento', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"grupo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('grupo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], '  ', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"briefing": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('briefing', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', 'http://loja.com.br', 3, current_date, 3, 'direto');
    v_e := v_e || '{"pagina": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('pagina', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', null, 31, current_date, 3, 'direto');
    v_e := v_e || '{"etapas": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('etapas', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', null, 3,
      (now() at time zone 'America/Recife')::date - 1, 3, 'direto');
    v_e := v_e || '{"inicio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('inicio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', null, 3, current_date, 0, 'direto');
    v_e := v_e || '{"dias": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dias', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', null, 3, current_date, 3, 'engracado');
    v_e := v_e || '{"tom": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tom', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1, v_g1], 'Lançamento', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"repetido": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('repetido', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, '{}', 'Lançamento', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"sem_grupo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_grupo', sqlstate || ' ' || sqlerrm); end;
  v_d := manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1, v_g2], 'Lançamento do curso de bolos',
    'https://loja.com.br/curso', 4, (now() at time zone 'America/Recife')::date, 3, 'animado');
  reset role;
  update manywolf.memberships set role = 'agent' where workspace_id = v_w and user_id = v_u;
  set local role authenticated;
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', null, 3, current_date, 3, 'direto');
    v_e := v_e || '{"agent": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w and user_id = v_u;
  if v_e is distinct from jsonb_build_object(
       'fora', 'P0002 Workspace não encontrado.',
       'numero', 'P0002 Número de WhatsApp não encontrado.',
       'grupo', 'P0002 Grupo não encontrado.',
       'briefing', '22023 O briefing precisa ter de 1 a 8.000 caracteres.',
       'pagina', '22023 O link da página precisa começar com https:// e ter até 2048 caracteres.',
       'etapas', '22023 Escolha de 1 a 30 mensagens.',
       'inicio', '22023 Escolha o início entre hoje e daqui a 30 dias.',
       'dias', '22023 O período precisa ter de 1 a 30 dias.',
       'tom', '22023 Escolha o tom: direto, animado ou formal.',
       'repetido', '22023 Grupo repetido na campanha.',
       'sem_grupo', '22023 Escolha de 1 a 50 grupos.',
       'agent', c_role) then
    raise exception 'FALHOU a: recusas %', v_e;
  end if;
  select to_jsonb(d) - 'id' - 'created_at' - 'created_by' into v_got from manywolf.ai_flow_drafts d where d.id = v_d;
  if v_got->>'source_type' <> 'wa_campaign' or v_got->>'status' <> 'pending'
     or v_got->>'source_text' <> 'Lançamento do curso de bolos'
     or v_got->'input' is distinct from jsonb_build_object('wa_account_id', v_acc, 'group_ids', jsonb_build_array(v_g1, v_g2),
          'page_url', 'https://loja.com.br/curso', 'steps', 4,
          'start_date', to_char((now() at time zone 'America/Recife')::date, 'YYYY-MM-DD'), 'days', 3,
          'tone', 'animado', 'timezone', 'America/Recife')
     or (select count(*) from manywolf.jobs j where j.dedupe_key = 'ai_flow_draft:' || v_d and j.kind = 'ai_flow_draft'
           and j.status = 'pending') <> 1
     or (select count(*) from manywolf.ai_flow_drafts d where d.workspace_id = v_w) <> 1 then
    raise exception 'FALHOU a2: rascunho ou job %', v_got;
  end if;

  -- b) teto: com 9 rascunhos na última hora (1 do pedido + 8 do Instagram e do WhatsApp gravados aqui), o 10º passa e
  -- o 11º recusa, nos 2 pedidos; o w2 não conta; 30 em 24 h também recusa
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, created_by)
  select v_w, 'roteiro', 'roteiro ' || g, v_u from generate_series(1, 8) g;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, created_by)
  select v_w2, 'roteiro', 'roteiro ' || g, v_u from generate_series(1, 20) g;
  v_e := '{}';
  set local role authenticated;
  v_d2 := manywolf.request_ai_flow_draft(v_w, 'roteiro', null, 'Roteiro do 10º');
  begin perform manywolf.request_ai_wa_campaign(v_w, v_acc, array[v_g1], 'Lançamento', null, 3, current_date + 1, 3, 'direto');
    v_e := v_e || '{"wa_11": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('wa_11', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.request_ai_flow_draft(v_w, 'roteiro', null, 'Roteiro do 11º');
    v_e := v_e || '{"ig_11": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ig_11', sqlstate || ' ' || sqlerrm); end;
  reset role;
  -- os 10 da hora passam para 2 h atrás: a hora fica livre; com mais 20 no dia (30 em 24 h), o próximo recusa
  update manywolf.ai_flow_drafts d set created_at = now() - interval '2 hours' where d.workspace_id = v_w;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, created_by, created_at)
  select v_w, 'roteiro', 'roteiro dia ' || g, v_u, now() - interval '3 hours' from generate_series(1, 20) g;
  set local role authenticated;
  begin perform manywolf.request_ai_flow_draft(v_w, 'roteiro', null, 'Roteiro do 31º');
    v_e := v_e || '{"dia_31": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dia_31', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('wa_11', c_limit, 'ig_11', c_limit, 'dia_31', c_limit)
     or v_d2 is null then
    raise exception 'FALHOU b: teto %', v_e;
  end if;
  delete from manywolf.ai_flow_drafts d where d.workspace_id = v_w and d.id not in (v_d, v_d2);

  -- c) gravação: job em running com o claim; recusas; válida; repetição. Sem sessão de usuário (como a Edge, pelo
  -- service_role): só o ator explícito decide
  perform set_config('request.jwt.claims', '', true);
  update manywolf.jobs j set status = 'running', claim_token = gen_random_uuid(), locked_at = now(), attempts = 1
  where j.dedupe_key = 'ai_flow_draft:' || v_d returning j.id, j.claim_token into v_job, v_tok;
  update manywolf.ai_flow_drafts d set status = 'running' where d.id = v_d;
  v_steps := jsonb_build_array(
    jsonb_build_object('send_at', now() + interval '1 day', 'kind', 'text', 'body', 'Começa amanhã: https://loja.com.br/curso',
      'mention_all', true),
    jsonb_build_object('send_at', now() + interval '2 days', 'kind', 'poll', 'poll_question', 'Qual sabor?',
      'poll_options', jsonb_build_array('Chocolate', 'Morango'), 'poll_multi', false, 'mention_all', false));
  v_e := '{}';
  begin perform manywolf.create_ai_wa_campaign(v_d, v_job, gen_random_uuid(), jsonb_build_object('name', 'X', 'steps', v_steps),
      'lida', 10, 20); v_e := v_e || '{"dono": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dono', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_ai_wa_campaign(v_d, v_job, v_tok, jsonb_build_object('name', 'X',
      'steps', v_steps || jsonb_build_array(jsonb_build_object('send_at', now() + interval '3 days', 'kind', 'poll',
        'poll_question', 'Só uma?', 'poll_options', jsonb_build_array('Sim')))), 'lida', 10, 20);
    v_e := v_e || '{"enquete": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('enquete', sqlstate || ' ' || sqlerrm); end;
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w and user_id = v_u;
  begin perform manywolf.create_ai_wa_campaign(v_d, v_job, v_tok, jsonb_build_object('name', 'X', 'steps', v_steps), 'lida', 10, 20);
    v_e := v_e || '{"papel": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('papel', sqlstate || ' ' || sqlerrm); end;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w and user_id = v_u;
  if v_e is distinct from jsonb_build_object('dono', '42501 O job não é o dono deste rascunho.',
       'enquete', '22023 A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.',
       'papel', '42501 Quem pediu não pode mais criar campanhas neste workspace.')
     or exists (select 1 from manywolf.wa_group_campaigns c where c.workspace_id = v_w)
     or (select d.status from manywolf.ai_flow_drafts d where d.id = v_d) <> 'running' then
    raise exception 'FALHOU c: recusas %', v_e;
  end if;
  -- o payload tenta outro número e outro grupo: valem os do pedido
  v_camp := manywolf.create_ai_wa_campaign(v_d, v_job, v_tok, jsonb_build_object('name', 'Curso de bolos', 'steps', v_steps,
    'wa_account_id', v_acc2, 'group_ids', jsonb_build_array(v_g3), 'workspace_id', v_w2), 'nao_lida', 10, 20);
  v_again := manywolf.create_ai_wa_campaign(v_d, v_job, v_tok, jsonb_build_object('name', 'Outra', 'steps', v_steps), 'lida', 1, 1);
  if v_again is distinct from v_camp
     or (select jsonb_build_object('ws', c.workspace_id = v_w, 'acc', c.wa_account_id = v_acc, 'groups', c.group_ids = array[v_g1, v_g2],
           'name', c.name, 'status', c.status, 'by', c.created_by = v_u)
         from manywolf.wa_group_campaigns c where c.id = v_camp)
        is distinct from '{"ws": true, "acc": true, "groups": true, "name": "Curso de bolos", "status": "draft", "by": true}'::jsonb
     or (select count(*) from manywolf.wa_group_campaign_steps s where s.campaign_id = v_camp) <> 2
     or (select count(*) from manywolf.wa_group_campaigns c where c.workspace_id in (v_w, v_w2)) <> 1
     or (select jsonb_build_object('status', d.status, 'camp', d.wa_campaign_id = v_camp, 'page', d.page_status,
           'tin', d.tokens_in, 'tout', d.tokens_out)
         from manywolf.ai_flow_drafts d where d.id = v_d)
        is distinct from '{"status": "done", "camp": true, "page": "nao_lida", "tin": 10, "tout": 20}'::jsonb
     or (select j.status from manywolf.jobs j where j.id = v_job) <> 'done' then
    raise exception 'FALHOU c2: campanha, rascunho ou job';
  end if;

  -- d) a função interna pelo ator explícito: os mesmos erros da tela
  v_e := '{}';
  begin perform manywolf.wa_group_campaign_save_as(gen_random_uuid(), null, jsonb_build_object('workspace_id', v_w), null);
    v_e := v_e || '{"de_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('de_fora', sqlstate || ' ' || sqlerrm); end;
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w and user_id = v_u;
  begin perform manywolf.wa_group_campaign_save_as(v_u, v_camp, jsonb_build_object('name', 'Y'), 1);
    v_e := v_e || '{"viewer": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w and user_id = v_u;
  begin perform manywolf.wa_group_campaign_save_as(null, v_camp, jsonb_build_object('name', 'Y'), 1);
    v_e := v_e || '{"sem_ator": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_ator', sqlstate || ' ' || sqlerrm); end;
  -- o ator admin, sem sessão nenhuma, grava (renomeia a campanha; as etapas iguais)
  v_got := manywolf.wa_group_campaign_save_as(v_u, v_camp, jsonb_build_object('wa_account_id', v_acc,
    'group_ids', jsonb_build_array(v_g1, v_g2), 'name', 'Curso de bolos 2',
    'steps', (select jsonb_agg(jsonb_build_object('id', s.id, 'send_at', s.send_at, 'kind', s.kind, 'body', s.body,
      'poll_question', s.poll_question, 'poll_options', to_jsonb(s.poll_options), 'poll_multi', s.poll_multi,
      'mention_all', s.mention_all)) from manywolf.wa_group_campaign_steps s where s.campaign_id = v_camp)),
    (select c.draft_revision from manywolf.wa_group_campaigns c where c.id = v_camp));
  if v_e is distinct from jsonb_build_object('de_fora', 'P0002 Workspace não encontrado.',
       'viewer', '42501 Só admin e editor podem gerenciar disparos.', 'sem_ator', 'P0002 Campanha não encontrada.')
     or (select c.name from manywolf.wa_group_campaigns c where c.id = v_camp) is distinct from 'Curso de bolos 2'
     or auth.uid() is not null then
    raise exception 'FALHOU d: ator explícito % %', v_e, v_got;
  end if;

  -- e) aceitar e descartar: v_d (done com campanha) aceito; um 2º rascunho done com campanha em draft, descartado,
  -- arquiva a campanha; um 3º com a campanha agendada, descartado, não arquiva (de volta à sessão de quem pediu)
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_got := jsonb_build_object('aceito', manywolf.set_ai_flow_draft_status(v_d, 'accepted'));
  reset role;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, created_by)
  values (v_w, v_acc, 'C2', array[v_g1], v_u) returning id into v_again;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, status, wa_campaign_id, created_by)
  values (v_w, 'wa_campaign', 'b', '{}', 'done', v_again, v_u) returning id into v_d2;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, created_by, status)
  values (v_w, v_acc, 'C3', array[v_g1], v_u, 'scheduled') returning id into v_camp;
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, status, wa_campaign_id, created_by)
  values (v_w, 'wa_campaign', 'b', '{}', 'done', v_camp, v_u) returning id into v_d3;
  set local role authenticated;
  v_got := v_got || jsonb_build_object('descarte_draft', manywolf.set_ai_flow_draft_status(v_d2, 'discarded'),
    'descarte_agendada', manywolf.set_ai_flow_draft_status(v_d3, 'discarded'));
  reset role;
  if v_got is distinct from '{"aceito": true, "descarte_draft": true, "descarte_agendada": true}'::jsonb
     or (select d.status from manywolf.ai_flow_drafts d where d.id = v_d) <> 'accepted'
     or (select c.archived_at from manywolf.wa_group_campaigns c where c.id = v_again) is null
     or (select c.archived_at from manywolf.wa_group_campaigns c where c.id = v_camp) is not null then
    raise exception 'FALHOU e: aceitar ou descartar %', v_got;
  end if;

  -- f) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_save_as',
        'request_ai_wa_campaign', 'create_ai_wa_campaign', 'set_ai_flow_draft_status', 'request_ai_flow_draft')) <> 6
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_save_as',
                  'request_ai_wa_campaign', 'create_ai_wa_campaign', 'set_ai_flow_draft_status', 'request_ai_flow_draft')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('authenticated', 'manywolf.wa_group_campaign_save(uuid, jsonb, integer)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, integer)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, integer)', 'execute')
     or has_function_privilege('authenticated',
       'manywolf.create_ai_wa_campaign(uuid, bigint, uuid, jsonb, text, integer, integer)', 'execute')
     or not has_function_privilege('service_role',
       'manywolf.create_ai_wa_campaign(uuid, bigint, uuid, jsonb, text, integer, integer)', 'execute')
     or not has_function_privilege('authenticated',
       'manywolf.request_ai_wa_campaign(uuid, uuid, uuid[], text, text, integer, date, integer, text)', 'execute')
     or has_function_privilege('anon',
       'manywolf.request_ai_wa_campaign(uuid, uuid, uuid[], text, text, integer, date, integer, text)', 'execute') then
    raise exception 'FALHOU f: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B18: pedido com papéis, formato e isolamento; teto de 10 por hora e 30 por dia somando Instagram e WhatsApp nos 2 pedidos; gravação só pelo dono do job, com o papel de hoje de quem pediu, os erros da tela e o número e os grupos do pedido; repetição devolve a mesma campanha; ator explícito; aceitar e descartar arquivando só o rascunho; versões e privilégios (rollback proposital)';
end
$$;
