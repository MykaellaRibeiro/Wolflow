-- IA de lançamento do grupo VIP, parte 2 (B18c-2, 20270140120000). Antes dela: PENDENTE. Depois:
-- a) ai_launch_manual (só service_role): o corpo e os parâmetros da versão; desconhecida P0002;
-- b) create_ai_wa_launch (só service_role): job de outro dono 42501; rascunho que não é wa_launch P0002; fora de
--    geração 22023; quem pediu sem o papel de hoje 42501; mídia fora das do pedido 22023 "Campanha fora do formato.";
--    etapa inválida dá o erro da tela e nada fica; válida cria a campanha em draft pela save_as com o número, os grupos
--    e o grupo automático do pedido (nunca do payload), as mídias nas etapas, created_by de quem pediu; rascunho done
--    com a campanha e os tokens; job done; repetir devolve a mesma campanha;
-- c) set_ai_flow_draft_status: descarta o wa_launch em geração (running); o wa_campaign em geração continua recusado;
--    descartar o wa_launch feito arquiva a campanha em draft;
-- d) versões, atributos e privilégios.
-- Montagem como postgres (o manual inserido direto, como o dono da tabela); as chamadas de membro como authenticated;
-- o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w uuid; v_acc uuid; v_g1 uuid; v_g2 uuid; v_rot uuid;
  v_img uuid := gen_random_uuid(); v_aud uuid := gen_random_uuid(); v_other uuid := gen_random_uuid();
  v_manual uuid;
  v_d uuid; v_d2 uuid; v_dc uuid;
  v_job manywolf.jobs; v_job2 manywolf.jobs;
  v_camp uuid; v_again uuid;
  v_e jsonb := '{}';
  v_got jsonb;
  v_today date;
  v_steps jsonb;
  c_params constant jsonb := '{"janela": {"inicio": "09:00", "fim": "21:00"}, "fases": {"aquecimento": {"mensagens": 3,
    "enquetes_min": 1}, "antes_da_live": {"mensagens": 2, "enquetes_min": 1}, "dia_da_live": {"mensagens": 4,
    "enquetes_min": 0}, "oferta": {"mensagens": 2, "enquetes_min": 0}}, "antes_da_live_dias": 1,
    "contagem_min": [180, 60, 15], "marcar_todos_max": 2}';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'create_ai_wa_launch') then
    raise exception 'PENDENTE: IA de lançamento (parte 2) ainda não aplicada (antes da 20270140120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem: w (Recife, o usuário admin) com conta, 2 grupos, grupo automático, imagem, áudio e outra imagem; o
  -- manual ativo (a ativa de antes, se houver, sai; o raise final desfaz)
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', 'America/Recife') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000031', now(), now()) returning id into v_acc;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '2@g.us', 'G2', true) returning id into v_g2;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_acc, 'MW teste Turma', manywolf.wa_rotation_code()) returning id into v_rot;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, v_w, x.kind, x.mime, 1000, md5(random()::text) || md5(random()::text), x.name,
    v_w::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext(x.kind, x.mime), v_u, now()
  from (values (v_img, 'image', 'image/png', 'bolo.png'), (v_aud, 'audio', 'audio/aac', 'audio.aac'),
               (v_other, 'image', 'image/png', 'outra.png')) as x(id, kind, mime, name);
  update manywolf.wa_launch_manuals set is_active = false where is_active;
  insert into manywolf.wa_launch_manuals (version, body, params, is_active)
  values ((select coalesce(max(m.version), 0) + 1 from manywolf.wa_launch_manuals m),
    'Manual neutro de teste. Mensagens curtas.', c_params, true)
  returning id into v_manual;
  v_today := (now() at time zone 'America/Recife')::date;

  -- a) o manual congelado
  v_got := manywolf.ai_launch_manual(v_manual);
  if v_got - 'version' is distinct from jsonb_build_object('body', 'Manual neutro de teste. Mensagens curtas.',
       'params', c_params) or jsonb_typeof(v_got->'version') <> 'number' then
    raise exception 'FALHOU a: manual %', v_got;
  end if;
  begin perform manywolf.ai_launch_manual(gen_random_uuid()); v_e := v_e || '{"manual": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('manual', sqlstate || ' ' || sqlerrm); end;

  -- b) 2 pedidos (com o grupo automático e as mídias) e um rascunho da B18 em geração
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_d := manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1, v_g2], 'Lançamento', v_today, (v_today + 5) + time '20:00',
    'https://youtube.com/live/abc', 'animado', p_rotation_id => v_rot,
    p_media => jsonb_build_array(jsonb_build_object('asset_id', v_img, 'description', 'Foto'),
      jsonb_build_object('asset_id', v_aud, 'description', 'Áudio')));
  v_d2 := manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1], 'Lançamento 2', v_today, (v_today + 5) + time '20:00',
    'https://youtube.com/live/abc', 'direto');
  reset role;
  select * into v_job from manywolf.claim_ai_flow_draft(v_d);
  select * into v_job2 from manywolf.claim_ai_flow_draft(v_d2);
  update manywolf.ai_flow_drafts set status = 'running', ai_plan = '{"etapa": "fases"}' where id in (v_d, v_d2);
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, status, created_by)
  values (v_w, 'wa_campaign', 'Campanha', '{}', 'running', v_u) returning id into v_dc;
  v_steps := jsonb_build_array(
    jsonb_build_object('send_at', now() + interval '1 day', 'kind', 'text', 'body', 'Bem-vindos', 'poll_question', null,
      'poll_options', null, 'poll_multi', false, 'mention_all', false, 'media_asset_id', null),
    jsonb_build_object('send_at', now() + interval '2 days', 'kind', 'image', 'body', 'Olha o bolo', 'poll_question', null,
      'poll_options', null, 'poll_multi', false, 'mention_all', true, 'media_asset_id', v_img),
    jsonb_build_object('send_at', now() + interval '3 days', 'kind', 'poll', 'body', null, 'poll_question', 'Ativou?',
      'poll_options', jsonb_build_array('Sim', 'Não'), 'poll_multi', false, 'mention_all', false, 'media_asset_id', null),
    jsonb_build_object('send_at', now() + interval '4 days', 'kind', 'audio', 'body', null, 'poll_question', null,
      'poll_options', null, 'poll_multi', false, 'mention_all', false, 'media_asset_id', v_aud));

  begin perform manywolf.create_ai_wa_launch(v_d, v_job.id, gen_random_uuid(), jsonb_build_object('name', 'x', 'steps', v_steps), 1, 1);
    v_e := v_e || '{"dono": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dono', sqlstate || ' ' || sqlerrm); end;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at, attempts)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_dc), 'ai_flow_draft:' || v_dc, 'running', v_job.claim_token, now(), 1);
  begin perform manywolf.create_ai_wa_launch(v_dc, (select j.id from manywolf.jobs j where j.dedupe_key = 'ai_flow_draft:' || v_dc),
      v_job.claim_token, jsonb_build_object('name', 'x', 'steps', v_steps), 1, 1);
    v_e := v_e || '{"origem": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('origem', sqlstate || ' ' || sqlerrm); end;
  update manywolf.ai_flow_drafts set status = 'pending' where id = v_d;
  begin perform manywolf.create_ai_wa_launch(v_d, v_job.id, v_job.claim_token, jsonb_build_object('name', 'x', 'steps', v_steps), 1, 1);
    v_e := v_e || '{"parado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('parado', sqlstate || ' ' || sqlerrm); end;
  update manywolf.ai_flow_drafts set status = 'running' where id = v_d;
  update manywolf.memberships set role = 'viewer' where workspace_id = v_w and user_id = v_u;
  begin perform manywolf.create_ai_wa_launch(v_d, v_job.id, v_job.claim_token, jsonb_build_object('name', 'x', 'steps', v_steps), 1, 1);
    v_e := v_e || '{"papel": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('papel', sqlstate || ' ' || sqlerrm); end;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w and user_id = v_u;
  begin perform manywolf.create_ai_wa_launch(v_d, v_job.id, v_job.claim_token, jsonb_build_object('name', 'x',
      'steps', v_steps || jsonb_build_array(jsonb_set(v_steps->1, '{media_asset_id}', to_jsonb(v_other)))), 1, 1);
    v_e := v_e || '{"midia_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('midia_fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_ai_wa_launch(v_d, v_job.id, v_job.claim_token, jsonb_build_object('name', 'x',
      'steps', jsonb_set(v_steps, '{2,poll_options}', '["Sim"]')), 1, 1);
    v_e := v_e || '{"tela": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('tela', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object(
       'manual', 'P0002 Versão do manual não encontrada.',
       'dono', '42501 O job não é o dono deste rascunho.',
       'origem', 'P0002 Rascunho não encontrado.',
       'parado', '22023 O rascunho não está em geração.',
       'papel', '42501 Quem pediu não pode mais criar campanhas neste workspace.',
       'midia_fora', '22023 Campanha fora do formato.',
       'tela', '22023 A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.')
     or exists (select 1 from manywolf.wa_group_campaigns c where c.workspace_id = v_w) then
    raise exception 'FALHOU b: recusas %', v_e;
  end if;
  v_e := '{}';

  -- b) válida: a campanha do pedido (número, grupos e grupo automático), as mídias, quem pediu; repetir devolve a mesma
  v_camp := manywolf.create_ai_wa_launch(v_d, v_job.id, v_job.claim_token, jsonb_build_object('name', 'Lançamento: Bolos',
    'steps', v_steps, 'wa_account_id', gen_random_uuid(), 'group_ids', jsonb_build_array(gen_random_uuid()),
    'rotation_id', null), 1200, 3400);
  -- o job fecha na própria gravação (a repetição abaixo também fecharia)
  if (select j.status from manywolf.jobs j where j.id = v_job.id) <> 'done' then
    raise exception 'FALHOU b: o job não fechou na gravação';
  end if;
  v_again := manywolf.create_ai_wa_launch(v_d, v_job.id, v_job.claim_token, jsonb_build_object('name', 'y', 'steps', '[]'), 1, 1);
  if v_again is distinct from v_camp
     or (select jsonb_build_array(c.status, c.wa_account_id, c.group_ids, c.rotation_id, c.name, c.created_by)
         from manywolf.wa_group_campaigns c where c.id = v_camp)
        is distinct from jsonb_build_array('draft', v_acc, array[v_g1, v_g2], v_rot, 'Lançamento: Bolos', v_u)
     or (select jsonb_agg(jsonb_build_array(s.kind, s.media_asset_id, s.mention_all) order by s.send_at)
         from manywolf.wa_group_campaign_steps s where s.campaign_id = v_camp)
        is distinct from jsonb_build_array(jsonb_build_array('text', null, false), jsonb_build_array('image', v_img, true),
          jsonb_build_array('poll', null, false), jsonb_build_array('audio', v_aud, false))
     or (select jsonb_build_array(d.status, d.wa_campaign_id, d.tokens_in, d.tokens_out, d.page_status)
         from manywolf.ai_flow_drafts d where d.id = v_d)
        is distinct from jsonb_build_array('done', v_camp, 1200, 3400, null)
     or (select j.status from manywolf.jobs j where j.id = v_job.id) <> 'done' then
    raise exception 'FALHOU b: válida %', v_camp;
  end if;

  -- c) descarte e aceite
  set local role authenticated;
  begin perform manywolf.set_ai_flow_draft_status(v_dc, 'discarded'); v_e := v_e || '{"b18_em_geracao": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('b18_em_geracao', sqlstate || ' ' || sqlerrm); end;
  if manywolf.set_ai_flow_draft_status(v_d2, 'discarded') is not true
     or manywolf.set_ai_flow_draft_status(v_d, 'discarded') is not true then
    raise exception 'FALHOU c: descartar';
  end if;
  reset role;
  if v_e is distinct from jsonb_build_object('b18_em_geracao', '22023 Este rascunho não pode mudar para esse estado.')
     or (select d.status from manywolf.ai_flow_drafts d where d.id = v_d2) <> 'discarded'
     or (select d.status from manywolf.ai_flow_drafts d where d.id = v_dc) <> 'running'
     or (select c.archived_at is null from manywolf.wa_group_campaigns c where c.id = v_camp) then
    raise exception 'FALHOU c: estados %', v_e;
  end if;

  -- d) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ai_launch_manual', 'create_ai_wa_launch', 'set_ai_flow_draft_status')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('ai_launch_manual', 'create_ai_wa_launch', 'set_ai_flow_draft_status')) <> 3
     or has_function_privilege('authenticated', 'manywolf.ai_launch_manual(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ai_launch_manual(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.create_ai_wa_launch(uuid, bigint, uuid, jsonb, integer, integer)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.create_ai_wa_launch(uuid, bigint, uuid, jsonb, integer, integer)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.set_ai_flow_draft_status(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.set_ai_flow_draft_status(uuid, text)', 'execute') then
    raise exception 'FALHOU d: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B18c-2: manual congelado, gravação (dono, origem, em geração, papel, mídia só do pedido, regra da tela, a campanha do pedido com o grupo automático e as mídias, repetição), descarte do lançamento em geração e do feito e privilégios passaram (rollback proposital)';
end
$$;
