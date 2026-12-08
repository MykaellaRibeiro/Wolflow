-- IA de lançamento do grupo VIP, parte 1 (B18c-1, 20270138120000). Antes dela: PENDENTE. Depois:
-- a) manual de disparos (global da Wolf, sem workspace_id): launch_manual_params_problem recusa cada parâmetro fora do
--    formato; salvar, ativar e listar só para admin do workspace da Wolf (o id no Vault, mw_wolf_workspace_id): sem o
--    secret, com lixo, editor da Wolf ou admin de outro workspace 42501; corpo vazio ou acima de 30.000 e parâmetros
--    inválidos 22023; versões 1, 2 sem ativar; ativar devolve true, de novo false, desconhecida P0002; uma ativa só;
--    versão não muda nem é apagada; tabela sem privilégio para anon e authenticated;
-- b) request_ai_wa_launch: sem manual ativo 22023; de fora P0002; agent 42501; cada entrada e cada limite; válido
--    grava o rascunho wa_launch (input com a transcrição limpa, as mídias com o tipo, as datas no fuso, o fim da oferta
--    padrão no dia seguinte às 21:00 e o manual congelado) e o job ai_flow_draft; limpeza de .vtt e .srt; texto comum
--    fica igual;
-- c) teto da B18: o rascunho de lançamento conta como 1, somado aos outros;
-- d) ai_flow_draft_next_stage (só service_role): token errado 42501; rascunho sem etapas ou fora de geração 22023;
--    válido volta o job para a fila sem gastar tentativa (pending, attempts - 1, sem claim, já pegável);
-- e) versões, atributos e privilégios.
-- Fixture: o manual neutro só existe aqui (nunca no banco). Montagem como postgres; as chamadas de membro como
-- authenticated; o raise final desfaz tudo (inclusive o secret do Vault).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_wolf uuid; v_w uuid; v_w2 uuid;
  v_acc uuid; v_acc2 uuid; v_acc3 uuid; v_g1 uuid; v_g2 uuid; v_g3 uuid; v_rot uuid; v_rot2 uuid; v_rot3 uuid;
  v_pdf uuid := gen_random_uuid(); v_pdf_big uuid := gen_random_uuid(); v_pdf_wait uuid := gen_random_uuid();
  v_pdf_w2 uuid := gen_random_uuid(); v_img uuid := gen_random_uuid(); v_img_big uuid := gen_random_uuid();
  v_aud uuid := gen_random_uuid();
  v_sec uuid;
  v_m1 jsonb; v_m2 jsonb;
  v_base int;
  v_mine jsonb;
  v_d uuid; v_d2 uuid; v_dc uuid;
  v_job manywolf.jobs;
  v_e jsonb := '{}';
  v_got jsonb;
  v_today date;
  v_live timestamp;
  v_media jsonb;
  v_r text;
  c_params constant jsonb := '{"janela": {"inicio": "09:00", "fim": "21:00"}, "fases": {"aquecimento": {"mensagens": 20,
    "enquetes_min": 2}, "antes_da_live": {"mensagens": 15, "enquetes_min": 1}, "dia_da_live": {"mensagens": 15,
    "enquetes_min": 0}, "oferta": {"mensagens": 20, "enquetes_min": 0}}, "antes_da_live_dias": 1,
    "contagem_min": [180, 60, 15], "marcar_todos_max": 2}';
  c_body constant text := 'Manual neutro de teste. Mensagens curtas, uma ideia por mensagem, linguagem simples.';
  c_live_url constant text := 'https://youtube.com/live/abc';
  c_role constant text := '42501 Seu papel neste workspace não permite gerar rascunho por IA.';
  c_wolf constant text := '42501 Só os admins da Wolf podem editar o manual de disparos.';
  c_limit constant text := '22023 Limite de rascunhos por IA atingido. Tente de novo mais tarde.';
  c_vtt constant text := E'WEBVTT\r\n\r\n1\r\n00:00:01.000 --> 00:00:04.000\r\n<v Fala 1>Bom dia a todos</v>\r\n\r\n2\r\n'
    || E'00:00:05.000 --> 00:00:07.000\r\nO preço é 497 reais\r\n';
  c_srt constant text := E'1\n00:00:01,000 --> 00:00:04,000\nPrimeira fala\n\n2\n00:00:05,000 --> 00:00:07,000\nSegunda fala\n';
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'request_ai_wa_launch') then
    raise exception 'PENDENTE: IA de lançamento (parte 1) ainda não aplicada (antes da 20270138120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem: wolf (o usuário admin), w (fuso Recife, admin) com 2 contas, 2 grupos, 2 grupos automáticos e os
  -- arquivos; w2 sem ele, com conta, grupo, grupo automático e PDF
  insert into manywolf.workspaces (name) values (v_tag || '_wolf') returning id into v_wolf;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', 'America/Recife') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wolf, v_u, 'admin'), (v_w, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000021', now(), now()) returning id into v_acc;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000022', now(), now()) returning id into v_acc2;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000023', now(), now()) returning id into v_acc3;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '1@g.us', 'G1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_acc, v_tag || '2@g.us', 'G2', true) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_acc3, v_tag || '3@g.us', 'G3', true) returning id into v_g3;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_acc, 'MW teste Turma', manywolf.wa_rotation_code()) returning id into v_rot;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_acc2, 'MW teste Outro', manywolf.wa_rotation_code()) returning id into v_rot2;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w2, v_acc3, 'MW teste W2', manywolf.wa_rotation_code()) returning id into v_rot3;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, x.ws, x.kind, x.mime, x.size, md5(random()::text) || md5(random()::text), x.name,
    x.ws::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext(x.kind, x.mime), v_u, x.up
  from (values (v_pdf, v_w, 'file', 'application/pdf', 2000000, 'oferta.pdf', now()),
               (v_pdf_big, v_w, 'file', 'application/pdf', 10000001, 'grande.pdf', now()),
               (v_pdf_wait, v_w, 'file', 'application/pdf', 1000, 'enviando.pdf', null::timestamptz),
               (v_pdf_w2, v_w2, 'file', 'application/pdf', 1000, 'outro.pdf', now()),
               (v_img, v_w, 'image', 'image/png', 1000, 'bolo.png', now()),
               (v_img_big, v_w, 'image', 'image/png', 6000000, 'grande.png', now()),
               (v_aud, v_w, 'audio', 'audio/aac', 1000, 'audio.aac', now())) as x(id, ws, kind, mime, size, name, up);
  v_today := (now() at time zone 'America/Recife')::date;
  v_live := (v_today + 5) + time '20:00';
  -- o workspace da Wolf no Vault (o raise final desfaz)
  select s.id into v_sec from vault.secrets s where s.name = 'mw_wolf_workspace_id';
  if v_sec is null then
    v_sec := vault.create_secret(gen_random_uuid()::text, 'mw_wolf_workspace_id');
  else
    perform vault.update_secret(v_sec, gen_random_uuid()::text);
  end if;

  -- o banco pode já ter versões do manual (a de verdade, ativa): as versões do teste são relativas à maior que existe,
  -- a lista é conferida só pelas criadas aqui e nenhuma fica ativa durante o teste (o raise final desfaz)
  select coalesce(max(m.version), 0) into v_base from manywolf.wa_launch_manuals m;
  update manywolf.wa_launch_manuals set is_active = false where is_active;

  -- a) parâmetros do manual
  for v_got, v_r in select x.p, x.esperado from (values
      (c_params, null),
      ('[]'::jsonb, 'formato'),
      (c_params || '{"extra": 1}', 'chaves'),
      (c_params - 'marcar_todos_max', 'chaves'),
      (jsonb_set(c_params, '{janela,inicio}', '"21:00"'), 'janela'),
      (jsonb_set(c_params, '{janela,fim}', '"9:00"'), 'janela'),
      (jsonb_set(c_params, '{janela}', '{"inicio": "09:00", "fim": "21:00", "x": 1}'), 'janela'),
      (c_params #- '{fases,oferta}', 'fases'),
      (jsonb_set(c_params, '{fases,extra}', '{"mensagens": 1, "enquetes_min": 0}'), 'fases'),
      (jsonb_set(c_params, '{fases,oferta,mensagens}', '81'), 'fases.oferta'),
      (jsonb_set(c_params, '{fases,aquecimento,enquetes_min}', '21'), 'fases.aquecimento'),
      (jsonb_set(c_params, '{fases,aquecimento,mensagens}', '1.5'), 'fases.aquecimento'),
      (jsonb_set(c_params, '{fases,antes_da_live}', '{"mensagens": 1}'), 'fases.antes_da_live'),
      (jsonb_set(c_params, '{fases,aquecimento,mensagens}', '31'), 'total de mensagens'),
      (jsonb_set(jsonb_set(jsonb_set(jsonb_set(c_params, '{fases,aquecimento}', '{"mensagens": 0, "enquetes_min": 0}'),
        '{fases,antes_da_live}', '{"mensagens": 0, "enquetes_min": 0}'), '{fases,dia_da_live}',
        '{"mensagens": 0, "enquetes_min": 0}'), '{fases,oferta}', '{"mensagens": 0, "enquetes_min": 0}')
        || '{"contagem_min": []}', 'total de mensagens'),
      (jsonb_set(c_params, '{antes_da_live_dias}', '0'), 'antes_da_live_dias'),
      (jsonb_set(c_params, '{antes_da_live_dias}', '8'), 'antes_da_live_dias'),
      (jsonb_set(c_params, '{contagem_min}', '[60, 60]'), 'contagem_min'),
      (jsonb_set(c_params, '{contagem_min}', '[4]'), 'contagem_min'),
      (jsonb_set(c_params, '{contagem_min}', '[721]'), 'contagem_min'),
      (jsonb_set(c_params, '{contagem_min}', '"180"'), 'contagem_min'),
      (jsonb_set(c_params, '{contagem_min}', '[10, 20, 30, 40, 50, 60, 70]'), 'contagem_min'),
      (jsonb_set(jsonb_set(c_params, '{fases,dia_da_live,mensagens}', '2'), '{fases,oferta,mensagens}', '33'),
        'contagem_min'),
      (jsonb_set(c_params, '{marcar_todos_max}', '6'), 'marcar_todos_max'),
      (jsonb_set(c_params, '{marcar_todos_max}', 'true'), 'marcar_todos_max')) as x(p, esperado) loop
    if manywolf.launch_manual_params_problem(v_got) is distinct from v_r then
      raise exception 'FALHOU a: parâmetros % deram % (esperado %)', v_got, manywolf.launch_manual_params_problem(v_got), v_r;
    end if;
  end loop;

  -- a) quem edita: só admin do workspace da Wolf
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.wa_launch_manual_save(c_body, c_params); v_e := v_e || '{"outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outro_ws', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.wa_launch_manuals_list(); v_e := v_e || '{"lista_outro_ws": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_outro_ws', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform vault.update_secret(v_sec, 'lixo');
  set local role authenticated;
  begin perform manywolf.wa_launch_manual_save(c_body, c_params); v_e := v_e || '{"lixo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lixo', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform vault.update_secret(v_sec, v_wolf::text);
  update manywolf.memberships set role = 'editor' where workspace_id = v_wolf and user_id = v_u;
  set local role authenticated;
  begin perform manywolf.wa_launch_manual_save(c_body, c_params); v_e := v_e || '{"editor_wolf": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('editor_wolf', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.wa_launch_manual_activate(gen_random_uuid()); v_e := v_e || '{"ativar_editor": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ativar_editor', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'admin' where workspace_id = v_wolf and user_id = v_u;
  set local role authenticated;
  begin perform manywolf.wa_launch_manual_save('   ', c_params); v_e := v_e || '{"corpo_vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('corpo_vazio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.wa_launch_manual_save(repeat('a', 30001), c_params); v_e := v_e || '{"corpo_grande": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('corpo_grande', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.wa_launch_manual_save(c_body, jsonb_set(c_params, '{janela,fim}', '"08:00"'));
    v_e := v_e || '{"params": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('params', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.wa_launch_manual_activate(gen_random_uuid()); v_e := v_e || '{"ativar_desconhecida": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('ativar_desconhecida', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object(
       'outro_ws', c_wolf, 'lista_outro_ws', c_wolf, 'lixo', c_wolf, 'editor_wolf', c_wolf, 'ativar_editor', c_wolf,
       'corpo_vazio', '22023 O manual precisa ter de 1 a 30.000 caracteres.',
       'corpo_grande', '22023 O manual precisa ter de 1 a 30.000 caracteres.',
       'params', '22023 Parâmetros do manual inválidos: janela.',
       'ativar_desconhecida', 'P0002 Versão do manual não encontrada.') then
    raise exception 'FALHOU a: recusas do manual %', v_e;
  end if;
  v_e := '{}';
  v_m1 := manywolf.wa_launch_manual_save('  ' || c_body || '  ', c_params);
  v_m2 := manywolf.wa_launch_manual_save(c_body || ' Versão 2.', jsonb_set(c_params, '{marcar_todos_max}', '1'));
  v_got := manywolf.wa_launch_manuals_list();
  reset role;
  -- a lista inteira vem da mais nova; as 2 do teste são as 2 primeiras
  v_mine := (select jsonb_agg(x order by (x->>'version')::int desc) from jsonb_array_elements(v_got) x
             where x->>'id' in (v_m1->>'id', v_m2->>'id'));
  if (v_m1->>'version')::int <> v_base + 1 or (v_m2->>'version')::int <> v_base + 2
     or jsonb_typeof(v_m1->'id') <> 'string'
     or v_got->0->>'id' <> v_m2->>'id' or v_got->1->>'id' <> v_m1->>'id'
     or v_mine is distinct from jsonb_build_array(
       jsonb_build_object('id', v_m2->'id', 'version', v_base + 2, 'is_active', false, 'body', c_body || ' Versão 2.',
         'params', jsonb_set(c_params, '{marcar_todos_max}', '1'),
         'created_at', v_mine->0->'created_at', 'activated_at', null),
       jsonb_build_object('id', v_m1->'id', 'version', v_base + 1, 'is_active', false, 'body', c_body, 'params', c_params,
         'created_at', v_mine->1->'created_at', 'activated_at', null)) then
    raise exception 'FALHOU a: versões e lista % % %', v_m1, v_m2, v_got;
  end if;

  -- b) sem manual ativo: o pedido é recusado antes de tudo
  set local role authenticated;
  begin perform manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1], 'Lançamento', v_today, v_live, c_live_url, 'direto');
    v_e := v_e || '{"sem_manual": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_manual', sqlstate || ' ' || sqlerrm); end;
  -- a) ativar: true, de novo false, a outra desativa a 1ª
  if manywolf.wa_launch_manual_activate((v_m2->>'id')::uuid) is not true
     or manywolf.wa_launch_manual_activate((v_m1->>'id')::uuid) is not true
     or manywolf.wa_launch_manual_activate((v_m1->>'id')::uuid) is not false then
    raise exception 'FALHOU a: ativar não devolveu true, true, false';
  end if;
  v_got := manywolf.wa_launch_manuals_list();
  reset role;
  if (select jsonb_agg(jsonb_build_array(x->'version', x->'is_active', x->>'activated_at' is not null)
        order by (x->>'version')::int desc) from jsonb_array_elements(v_got) x
      where x->>'id' in (v_m1->>'id', v_m2->>'id'))
       is distinct from jsonb_build_array(jsonb_build_array(v_base + 2, false, true), jsonb_build_array(v_base + 1, true, true))
     or (select count(*) from manywolf.wa_launch_manuals m where m.is_active) <> 1 then
    raise exception 'FALHOU a: uma ativa só %', v_got;
  end if;
  begin update manywolf.wa_launch_manuals set body = 'outro' where id = (v_m1->>'id')::uuid; v_e := v_e || '{"muda": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('muda', sqlstate || ' ' || sqlerrm); end;
  begin update manywolf.wa_launch_manuals set params = c_params || '{"marcar_todos_max": 0}' where id = (v_m1->>'id')::uuid;
    v_e := v_e || '{"muda_params": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('muda_params', sqlstate || ' ' || sqlerrm); end;
  begin delete from manywolf.wa_launch_manuals where id = (v_m1->>'id')::uuid; v_e := v_e || '{"apaga": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object(
       'sem_manual', '22023 Cadastre o manual de disparos antes de gerar a campanha.',
       'muda', '22023 Uma versão do manual não muda; salve uma nova.',
       'muda_params', '22023 Uma versão do manual não muda; salve uma nova.',
       'apaga', '22023 Uma versão do manual não é apagada.') then
    raise exception 'FALHOU a/b: sem manual e versão imutável %', v_e;
  end if;
  v_e := '{}';

  -- b) pedido: recusas
  set local role authenticated;
  for v_r, v_got in select x.k, x.a from (values
      ('fora', jsonb_build_object('w', v_w2, 'acc', v_acc3, 'g', jsonb_build_array(v_g3))),
      ('numero', jsonb_build_object('acc', v_acc3)),
      ('grupo', jsonb_build_object('g', jsonb_build_array(v_g3))),
      ('rot_fora', jsonb_build_object('rot', v_rot3)),
      ('rot_numero', jsonb_build_object('rot', v_rot2)),
      ('sem_grupo', jsonb_build_object('g', '[]'::jsonb)),
      ('repetido', jsonb_build_object('g', jsonb_build_array(v_g1, v_g1))),
      ('briefing', jsonb_build_object('b', '   ')),
      ('briefing_grande', jsonb_build_object('b', repeat('a', 8001))),
      ('transcricao', jsonb_build_object('t', repeat('a', 60001))),
      ('pdf_fora', jsonb_build_object('pdf', v_pdf_w2)),
      ('pdf_tipo', jsonb_build_object('pdf', v_img)),
      ('pdf_grande', jsonb_build_object('pdf', v_pdf_big)),
      ('pdf_envio', jsonb_build_object('pdf', v_pdf_wait)),
      ('midias_formato', jsonb_build_object('m', '{"a": 1}'::jsonb)),
      ('midia_formato', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', 'x', 'description', 'a')))),
      ('midias_21', jsonb_build_object('m', (select jsonb_agg(jsonb_build_object('asset_id', v_img, 'description', 'a'))
                                             from generate_series(1, 21)))),
      ('midia_descricao', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_img, 'description', ' ')))),
      ('midia_descricao_grande', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_img,
        'description', repeat('a', 201))))),
      ('midia_fora', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_pdf_w2, 'description', 'a')))),
      ('midia_pdf', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_pdf, 'description', 'a')))),
      ('midia_grande', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_img_big, 'description', 'a')))),
      ('midia_envio', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_pdf_wait, 'description', 'a')))),
      ('midia_repetida', jsonb_build_object('m', jsonb_build_array(jsonb_build_object('asset_id', v_img, 'description', 'a'),
        jsonb_build_object('asset_id', v_img, 'description', 'b')))),
      ('live_hoje', jsonb_build_object('live', v_today + time '20:00')),
      ('live_61', jsonb_build_object('live', (v_today + 61) + time '20:00')),
      ('live_nula', jsonb_build_object('live_nula', true)),
      ('criacao_depois', jsonb_build_object('criado', v_today + 6)),
      ('criacao_nula', jsonb_build_object('criado_nulo', true)),
      ('oferta_antes', jsonb_build_object('fim', v_live - interval '1 hour')),
      ('periodo', jsonb_build_object('live', (v_today + 29) + time '20:00')),
      ('link_live', jsonb_build_object('live_url', 'http://youtube.com/live/abc')),
      ('link_live_nulo', jsonb_build_object('live_url_nulo', true)),
      ('link_live_espaco', jsonb_build_object('live_url', 'https://youtube.com/live/a b')),
      ('link_oferta', jsonb_build_object('oferta', 'ftp://loja.com.br')),
      ('link_oferta_grande', jsonb_build_object('oferta', 'https://loja.com.br/' || repeat('a', 2030))),
      ('tom', jsonb_build_object('tom', 'engracado'))) as x(k, a) loop
    begin
      perform manywolf.request_ai_wa_launch(coalesce((v_got->>'w')::uuid, v_w), coalesce((v_got->>'acc')::uuid, v_acc),
        case when v_got ? 'g' then array(select jsonb_array_elements_text(v_got->'g')::uuid) else array[v_g1] end,
        coalesce(v_got->>'b', 'Lançamento'), case when v_got ? 'criado_nulo' then null
          else coalesce((v_got->>'criado')::date, v_today) end,
        case when v_got ? 'live_nula' then null else coalesce((v_got->>'live')::timestamp, v_live) end,
        case when v_got ? 'live_url_nulo' then null else coalesce(v_got->>'live_url', c_live_url) end,
        coalesce(v_got->>'tom', 'direto'),
        p_rotation_id => (v_got->>'rot')::uuid, p_transcript => v_got->>'t', p_pdf_asset_id => (v_got->>'pdf')::uuid,
        p_media => v_got->'m', p_offer_url => v_got->>'oferta', p_offer_ends_at => (v_got->>'fim')::timestamp);
      v_e := v_e || jsonb_build_object(v_r, 'ok');
    exception when others then v_e := v_e || jsonb_build_object(v_r, sqlstate || ' ' || sqlerrm); end;
  end loop;
  reset role;
  update manywolf.memberships set role = 'agent' where workspace_id = v_w and user_id = v_u;
  set local role authenticated;
  begin perform manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1], 'Lançamento', v_today, v_live, c_live_url, 'direto');
    v_e := v_e || '{"agent": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships set role = 'editor' where workspace_id = v_w and user_id = v_u;
  if v_e is distinct from jsonb_build_object(
       'fora', 'P0002 Workspace não encontrado.',
       'numero', 'P0002 Número de WhatsApp não encontrado.',
       'grupo', 'P0002 Grupo não encontrado.',
       'rot_fora', 'P0002 Grupo automático não encontrado.',
       'rot_numero', '22023 O grupo automático precisa ser do mesmo número da campanha.',
       'sem_grupo', '22023 Escolha de 1 a 50 grupos.',
       'repetido', '22023 Grupo repetido na campanha.',
       'briefing', '22023 O briefing precisa ter de 1 a 8.000 caracteres.',
       'briefing_grande', '22023 O briefing precisa ter de 1 a 8.000 caracteres.',
       'transcricao', '22023 A transcrição pode ter até 60.000 caracteres.',
       'pdf_fora', 'P0002 Arquivo não encontrado.',
       'pdf_tipo', '22023 O material precisa ser um PDF.',
       'pdf_grande', '22023 O PDF pode ter até 10 MB.',
       'pdf_envio', '22023 O arquivo ainda não terminou de enviar.',
       'midias_formato', '22023 Mídias fora do formato.',
       'midia_formato', '22023 Mídias fora do formato.',
       'midias_21', '22023 Escolha até 20 mídias.',
       'midia_descricao', '22023 Cada mídia precisa de uma descrição de 1 a 200 caracteres.',
       'midia_descricao_grande', '22023 Cada mídia precisa de uma descrição de 1 a 200 caracteres.',
       'midia_fora', 'P0002 Arquivo não encontrado.',
       'midia_pdf', '22023 As mídias precisam ser imagem, vídeo ou áudio.',
       'midia_grande', '22023 A imagem pode ter até 5 MB; vídeo, áudio e PDF, até 16 MB.',
       'midia_envio', '22023 O arquivo ainda não terminou de enviar.',
       'midia_repetida', '22023 Mídia repetida.',
       'live_hoje', '22023 Escolha a live entre amanhã e daqui a 60 dias.',
       'live_61', '22023 Escolha a live entre amanhã e daqui a 60 dias.',
       'live_nula', '22023 Escolha a live entre amanhã e daqui a 60 dias.',
       'criacao_depois', '22023 O grupo precisa ser criado até o dia da live.',
       'criacao_nula', '22023 O grupo precisa ser criado até o dia da live.',
       'oferta_antes', '22023 O fim da oferta precisa ser depois do início da live.',
       'periodo', '22023 Do início da campanha ao fim da oferta, o período pode ter até 30 dias.',
       'link_live', '22023 O link da live precisa começar com https:// e ter até 2048 caracteres.',
       'link_live_nulo', '22023 O link da live precisa começar com https:// e ter até 2048 caracteres.',
       'link_live_espaco', '22023 O link da live precisa começar com https:// e ter até 2048 caracteres.',
       'link_oferta', '22023 O link da oferta precisa começar com https:// e ter até 2048 caracteres.',
       'link_oferta_grande', '22023 O link da oferta precisa começar com https:// e ter até 2048 caracteres.',
       'tom', '22023 Escolha o tom: direto, animado ou formal.',
       'agent', c_role) then
    raise exception 'FALHOU b: recusas %', v_e;
  end if;
  v_e := '{}';

  -- b) válido (editor): rascunho wa_launch com a transcrição limpa, as mídias com o tipo, as datas no fuso, o fim padrão
  -- da oferta e o manual congelado; o job ai_flow_draft
  v_media := jsonb_build_array(jsonb_build_object('asset_id', v_img, 'description', '  Foto do bolo  '),
    jsonb_build_object('asset_id', v_aud, 'description', 'Áudio da especialista'));
  set local role authenticated;
  v_d := manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1, v_g2], '  Lançamento do curso de bolos  ', v_today,
    v_live, c_live_url, 'animado', p_rotation_id => v_rot, p_transcript => c_vtt, p_pdf_asset_id => v_pdf,
    p_media => v_media, p_offer_url => 'https://loja.com.br/oferta');
  reset role;
  select to_jsonb(d) - 'id' - 'created_at' - 'created_by' into v_got from manywolf.ai_flow_drafts d where d.id = v_d;
  if v_got->>'source_type' <> 'wa_launch' or v_got->>'status' <> 'pending' or v_got->>'media_id' is not null
     or v_got->>'source_text' <> 'Lançamento do curso de bolos'
     or v_got->'input' is distinct from jsonb_build_object('wa_account_id', v_acc,
          'group_ids', jsonb_build_array(v_g1, v_g2), 'rotation_id', v_rot,
          'transcript', E'Bom dia a todos\nO preço é 497 reais', 'pdf_asset_id', v_pdf,
          'media', jsonb_build_array(jsonb_build_object('asset_id', v_img, 'kind', 'image', 'description', 'Foto do bolo'),
            jsonb_build_object('asset_id', v_aud, 'kind', 'audio', 'description', 'Áudio da especialista')),
          'group_created_on', to_char(v_today, 'YYYY-MM-DD'), 'live_at', to_char(v_live, 'YYYY-MM-DD"T"HH24:MI'),
          'live_url', c_live_url, 'offer_url', 'https://loja.com.br/oferta',
          'offer_ends_at', to_char(v_today + 6, 'YYYY-MM-DD') || 'T21:00', 'tone', 'animado',
          'timezone', 'America/Recife', 'manual_id', v_m1->'id', 'manual_version', v_base + 1)
     or (select count(*) from manywolf.jobs j where j.dedupe_key = 'ai_flow_draft:' || v_d and j.kind = 'ai_flow_draft'
           and j.status = 'pending' and j.workspace_id = v_w and j.payload = jsonb_build_object('draft_id', v_d)) <> 1 then
    raise exception 'FALHOU b: rascunho válido %', v_got;
  end if;
  -- b) limpeza da transcrição: .srt; texto comum (com números soltos) fica igual, só aparado
  if manywolf.launch_transcript_clean(c_srt) is distinct from E'Primeira fala\nSegunda fala'
     or manywolf.launch_transcript_clean(E'  Turma 2026\n2026\n\nfim  ') is distinct from E'Turma 2026\n2026\n\nfim'
     or manywolf.launch_transcript_clean(E'\n  \n') is not null or manywolf.launch_transcript_clean(null) is not null then
    raise exception 'FALHOU b: limpeza da transcrição % %', manywolf.launch_transcript_clean(c_srt),
      manywolf.launch_transcript_clean(E'  Turma 2026\n2026\n\nfim  ');
  end if;
  -- b) opcionais nulos e o fim da oferta dado; o manual de agora (a 2ª versão ativada depois) fica no rascunho
  set local role authenticated;
  perform manywolf.wa_launch_manual_activate((v_m2->>'id')::uuid);
  v_d2 := manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1], 'Lançamento 2', v_today - 3, v_live, c_live_url,
    'formal', p_transcript => '  ', p_media => '[]', p_offer_ends_at => v_live + interval '2 hours 30 minutes');
  reset role;
  select d.input into v_got from manywolf.ai_flow_drafts d where d.id = v_d2;
  if v_got is distinct from jsonb_build_object('wa_account_id', v_acc, 'group_ids', jsonb_build_array(v_g1),
       'rotation_id', null, 'transcript', null, 'pdf_asset_id', null, 'media', '[]'::jsonb,
       'group_created_on', to_char(v_today - 3, 'YYYY-MM-DD'), 'live_at', to_char(v_live, 'YYYY-MM-DD"T"HH24:MI'),
       'live_url', c_live_url, 'offer_url', null, 'offer_ends_at', to_char(v_live + interval '2 hours 30 minutes',
         'YYYY-MM-DD"T"HH24:MI'), 'tone', 'formal', 'timezone', 'America/Recife', 'manual_id', v_m2->'id',
       'manual_version', v_base + 2)
     or (select d.input->>'manual_id' from manywolf.ai_flow_drafts d where d.id = v_d) <> v_m1->>'id' then
    raise exception 'FALHOU b: opcionais e manual congelado %', v_got;
  end if;

  -- c) teto da B18: 2 de lançamento + 7 roteiros na última hora = 9; o 10º passa, o 11º não
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, created_by)
  select v_w, 'roteiro', 'Roteiro ' || g, v_u from generate_series(1, 7) g;
  set local role authenticated;
  perform manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1], 'Lançamento 10', v_today, v_live, c_live_url, 'direto');
  begin perform manywolf.request_ai_wa_launch(v_w, v_acc, array[v_g1], 'Lançamento 11', v_today, v_live, c_live_url, 'direto');
    v_e := v_e || '{"teto": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('teto', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('teto', c_limit)
     or (select count(*) from manywolf.ai_flow_drafts d where d.workspace_id = v_w and d.source_type = 'wa_launch') <> 3 then
    raise exception 'FALHOU c: teto %', v_e;
  end if;
  v_e := '{}';

  -- d) próxima etapa: o job do 1º rascunho pego (attempts 1) e o rascunho em geração
  select * into v_job from manywolf.claim_ai_flow_draft(v_d);
  update manywolf.ai_flow_drafts set status = 'running' where id = v_d;
  begin perform manywolf.ai_flow_draft_next_stage(v_d, v_job.id, gen_random_uuid()); v_e := v_e || '{"token": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('token', sqlstate || ' ' || sqlerrm); end;
  -- rascunho da B18 (sem etapas) com o job dele pego
  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, status, created_by)
  values (v_w, 'wa_campaign', 'Campanha', '{}', 'running', v_u) returning id into v_dc;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, claim_token, locked_at, attempts)
  values (v_w, 'ai_flow_draft', jsonb_build_object('draft_id', v_dc), 'ai_flow_draft:' || v_dc, 'running', v_job.claim_token,
    now(), 1);
  begin perform manywolf.ai_flow_draft_next_stage(v_dc, (select j.id from manywolf.jobs j where j.dedupe_key = 'ai_flow_draft:' || v_dc),
      v_job.claim_token);
    v_e := v_e || '{"sem_etapas": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('sem_etapas', sqlstate || ' ' || sqlerrm); end;
  update manywolf.ai_flow_drafts set status = 'pending' where id = v_d;
  begin perform manywolf.ai_flow_draft_next_stage(v_d, v_job.id, v_job.claim_token); v_e := v_e || '{"parado": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('parado', sqlstate || ' ' || sqlerrm); end;
  update manywolf.ai_flow_drafts set status = 'running' where id = v_d;
  -- 2 tentativas já gastas antes desta (attempts 3): volta para 2
  update manywolf.jobs set attempts = 3, last_error = 'falha: http_429' where id = v_job.id;
  v_r := manywolf.ai_flow_draft_next_stage(v_d, v_job.id, v_job.claim_token);
  if v_e is distinct from jsonb_build_object('token', '42501 O job não é o dono deste rascunho.',
       'sem_etapas', '22023 Este rascunho não tem etapas.', 'parado', '22023 O rascunho não está em geração.')
     or v_r is distinct from 'fila'
     or (select jsonb_build_array(j.status, j.attempts, j.claim_token, j.locked_at, j.last_error, j.next_run_at <= now())
         from manywolf.jobs j where j.id = v_job.id) is distinct from '["pending", 2, null, null, null, true]'::jsonb
     or (select d.status from manywolf.ai_flow_drafts d where d.id = v_d) <> 'running'
     or (select count(*) from manywolf.claim_ai_flow_draft(v_d)) <> 1 then
    raise exception 'FALHOU d: próxima etapa % %', v_e, v_r;
  end if;

  -- e) versões, atributos e privilégios
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('launch_manual_params_problem', 'launch_manual_editor',
               'wa_launch_manual_save', 'wa_launch_manual_activate', 'wa_launch_manuals_list', 'launch_transcript_clean',
               'request_ai_wa_launch', 'ai_flow_draft_next_stage')
             group by p.proname having count(*) <> 1)
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('launch_manual_editor', 'wa_launch_manual_save',
           'wa_launch_manual_activate', 'wa_launch_manuals_list', 'request_ai_wa_launch', 'ai_flow_draft_next_stage')
           and p.prosecdef and p.proconfig = array['search_path=""']) <> 6
     or has_function_privilege('authenticated', 'manywolf.ai_flow_draft_next_stage(uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ai_flow_draft_next_stage(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.launch_manual_editor()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.launch_manual_params_problem(jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.launch_transcript_clean(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_launch_manual_save(text, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_launch_manual_save(text, jsonb)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_launch_manual_activate(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.wa_launch_manuals_list()', 'execute')
     or has_function_privilege('anon', 'manywolf.request_ai_wa_launch(uuid, uuid, uuid[], text, date, timestamp, text, '
          'text, uuid, text, uuid, jsonb, text, timestamp)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.request_ai_wa_launch(uuid, uuid, uuid[], text, date, '
          'timestamp, text, text, uuid, text, uuid, jsonb, text, timestamp)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_launch_manuals', 'select')
     or has_table_privilege('authenticated', 'manywolf.wa_launch_manuals', 'insert')
     or has_table_privilege('anon', 'manywolf.wa_launch_manuals', 'select')
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.wa_launch_manuals'::regclass)
     or exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
                and c.table_name = 'wa_launch_manuals' and c.column_name = 'workspace_id') then
    raise exception 'FALHOU e: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B18c-1: manual (parâmetros, só admin da Wolf, versões imutáveis, uma ativa), pedido (sem manual, cada entrada e limite, papéis, transcrição limpa, mídias, datas no fuso, fim padrão, manual congelado), teto somado, próxima etapa sem gastar tentativa e privilégios passaram (rollback proposital)';
end
$$;
