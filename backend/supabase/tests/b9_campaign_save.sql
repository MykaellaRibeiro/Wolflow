-- Campanha de grupo, salvar (B9, 20261228120000). Sem a migration: FALHOU. Depois: cria (workspace no payload) e
-- devolve {campaign_id, draft_revision}; P0002 (workspace, campanha, número, grupo e arquivo de fora) → 42501
-- (viewer) → PT409 (revisão velha) → 22023 (nome, grupos, até 80 etapas, texto e legenda com a reserva do " @all",
-- arquivo de outro tipo, enquete); em campanha agendada, etapa nova a menos de 2 min é "Horário já passou." e o número
-- não muda; etapa com disparo fica travada (tem de vir igual). Chamadas com o usuário que já existe em auth.users
-- (admin do workspace de teste) pelos claims. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid; v_a2 uuid;
  v_g uuid[] := '{}';
  v_gx uuid;
  v_png uuid := gen_random_uuid();
  v_png2 uuid := gen_random_uuid();
  v_id uuid;
  v_c uuid;
  v_res jsonb;
  v_err text;
  v_steps jsonb;
  v_at timestamptz := date_trunc('second', now()) + interval '10 minutes';
  v_locked uuid;
  i int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.save_err(p_id uuid, p_payload jsonb, p_rev int) returns text language plpgsql as $f$
  begin
    perform manywolf.wa_group_campaign_save(p_id, p_payload, p_rev);
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', null, now(), now()) returning id into v_a2;
  for i in 1..51 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
    values (v_w, v_a, v_tag || i || '@g.us', 'MW teste ' || i, true, true, false) returning id into v_id;
    v_g := v_g || v_id;
  end loop;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_a2, v_tag || 'x@g.us', 'MW teste X', true) returning id into v_gx;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, x.ws, 'image', 'image/png', 1000, md5(random()::text) || md5(random()::text), 'foto.png',
    x.ws::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext('image', 'image/png'), v_user, now()
  from (values (v_png, v_w), (v_png2, v_w2)) x(id, ws);
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) cria em rascunho e devolve {campaign_id, draft_revision}
  v_steps := jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'Oi'));
  v_res := manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a,
    'name', 'Lançamento', 'group_ids', to_jsonb(v_g[1:2]), 'steps', v_steps), null);
  v_c := (v_res->>'campaign_id')::uuid;
  if (v_res->>'draft_revision')::int <> 1
     or (select c.status || ':' || c.name || ':' || cardinality(c.group_ids) from manywolf.wa_group_campaigns c
         where c.id = v_c and c.workspace_id = v_w) <> 'draft:Lançamento:2'
     or (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c) <> 1 then
    raise exception 'FALHOU 1: criar %', v_res;
  end if;

  -- 2) P0002: workspace de fora, campanha inexistente, número, grupo e arquivo de fora
  v_err := pg_temp.save_err(null, jsonb_build_object('workspace_id', v_w2, 'wa_account_id', v_a2, 'name', 'X',
    'group_ids', to_jsonb(array[v_gx]), 'steps', '[]'::jsonb), null);
  if v_err is distinct from 'P0002 Workspace não encontrado.' then raise exception 'FALHOU 2a: %', v_err; end if;
  v_err := pg_temp.save_err(gen_random_uuid(), jsonb_build_object('wa_account_id', v_a, 'name', 'X',
    'group_ids', to_jsonb(v_g[1:1])), 1);
  if v_err is distinct from 'P0002 Campanha não encontrada.' then raise exception 'FALHOU 2b: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a2, 'name', 'X',
    'group_ids', to_jsonb(v_g[1:1])), 1);
  if v_err is distinct from 'P0002 Número de WhatsApp não encontrado.' then raise exception 'FALHOU 2c: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X',
    'group_ids', to_jsonb(array[v_g[1], v_gx])), 1);
  if v_err is distinct from 'P0002 Grupo não encontrado.' then raise exception 'FALHOU 2d: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'image', 'media_asset_id', v_png2))), 1);
  if v_err is distinct from 'P0002 Arquivo não encontrado.' then raise exception 'FALHOU 2e: %', v_err; end if;

  -- 3) 42501 do viewer
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_user;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1])), 1);
  if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then raise exception 'FALHOU 3: %', v_err; end if;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w and m.user_id = v_user;

  -- 4) PT409 com a revisão velha; a certa sobe a revisão
  v_res := manywolf.wa_group_campaign_save(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'Lançamento 2',
    'group_ids', to_jsonb(v_g[1:3]), 'steps', v_steps), 1);
  if (v_res->>'draft_revision')::int <> 2 then raise exception 'FALHOU 4a: revisão %', v_res; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', v_steps), 1);
  if v_err is distinct from 'PT409 A campanha foi alterada por outra pessoa. Recarregue.' then
    raise exception 'FALHOU 4b: %', v_err;
  end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', v_steps), 3);
  if v_err is distinct from 'PT409 A campanha foi alterada por outra pessoa. Recarregue.' then
    raise exception 'FALHOU 4c: revisão da frente %', v_err;
  end if;

  -- 5) 22023: nome, grupos, 80 etapas (B9b: eram 30)
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', repeat('n', 121),
    'group_ids', to_jsonb(v_g[1:1]), 'steps', v_steps), 2);
  if v_err is distinct from '22023 O nome precisa ter de 1 a 120 caracteres.' then raise exception 'FALHOU 5a: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', '[]'::jsonb,
    'steps', v_steps), 2);
  if v_err is distinct from '22023 Escolha de 1 a 50 grupos.' then raise exception 'FALHOU 5b: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g),
    'steps', v_steps), 2);
  if v_err is distinct from '22023 Escolha de 1 a 50 grupos.' then raise exception 'FALHOU 5c: 51 grupos %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X',
    'group_ids', to_jsonb(array[v_g[1], v_g[1]]), 'steps', v_steps), 2);
  if v_err is distinct from '22023 Grupo repetido na campanha.' then raise exception 'FALHOU 5d: %', v_err; end if;
  select jsonb_agg(jsonb_build_object('send_at', v_at + n * interval '1 minute', 'kind', 'text', 'body', 'M' || n))
  into v_steps from generate_series(1, 81) n;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:50]),
    'steps', v_steps), 2);
  if v_err is distinct from '22023 A campanha pode ter até 80 mensagens.' then raise exception 'FALHOU 5e: %', v_err; end if;
  v_res := manywolf.wa_group_campaign_save(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X',
    'group_ids', to_jsonb(v_g[1:50]), 'steps', v_steps - 80), 2);
  if (select count(*) from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c) <> 80 then
    raise exception 'FALHOU 5f: 80 etapas e 50 grupos';
  end if;

  -- 6) 22023: texto, reserva do " @all", legenda, tipo do arquivo, enquete
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', repeat('a', 4097)))), 3);
  if v_err is distinct from '22023 O texto precisa ter de 1 a 4096 caracteres.' then raise exception 'FALHOU 6a: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', repeat('a', 4092),
      'mention_all', true))), 3);
  if v_err is distinct from '22023 Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).' then
    raise exception 'FALHOU 6b: %', v_err;
  end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'image', 'media_asset_id', v_png,
      'body', repeat('b', 1020), 'mention_all', true))), 3);
  if v_err not like '22023 Com imagem, vídeo ou PDF e "Marcar todos"%' then raise exception 'FALHOU 6c: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'video', 'media_asset_id', v_png))), 3);
  if v_err is distinct from '22023 O arquivo não combina com o tipo da mensagem.' then raise exception 'FALHOU 6d: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:1]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'poll', 'poll_question', 'Qual?',
      'poll_options', jsonb_build_array('A')))), 3);
  if v_err is distinct from '22023 A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.' then
    raise exception 'FALHOU 6e: %', v_err;
  end if;

  -- 7) agendada: etapa nova a menos de 2 min recusada; número não muda; etapa com disparo travada
  v_res := manywolf.wa_group_campaign_save(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X',
    'group_ids', to_jsonb(v_g[1:2]), 'steps', jsonb_build_array(
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'Primeira'),
      jsonb_build_object('send_at', v_at + interval '1 hour', 'kind', 'text', 'body', 'Segunda'))), 3);
  update manywolf.wa_group_campaigns c set status = 'scheduled' where c.id = v_c;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:2]),
    'steps', jsonb_build_array(jsonb_build_object('send_at', now() + interval '1 minute', 'kind', 'text', 'body', 'Já'))), 4);
  if v_err is distinct from '22023 Horário já passou.' then raise exception 'FALHOU 7a: %', v_err; end if;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', null, now(), now()) returning id into v_id;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_id, 'name', 'X', 'group_ids', '[]'::jsonb), 4);
  if v_err is distinct from '22023 O número só pode ser trocado em rascunho.' then raise exception 'FALHOU 7b: %', v_err; end if;
  -- a 1ª etapa ganha disparo (como o cron faz)
  select st.id into v_locked from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'Primeira';
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, group_count)
  values (v_w, v_a, v_phone, v_at, 'Primeira', 2) returning id into v_id;
  update manywolf.wa_group_campaign_steps st set broadcast_id = v_id where st.id = v_locked;
  select jsonb_agg(jsonb_build_object('id', st.id, 'send_at', st.send_at, 'kind', st.kind, 'body', st.body) order by st.send_at)
  into v_steps from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:2]),
    'steps', jsonb_set(v_steps, '{0,body}', '"Mudou"')), 4);
  if v_err is distinct from '22023 Mensagem já enviada não pode ser editada.' then raise exception 'FALHOU 7c: %', v_err; end if;
  v_err := pg_temp.save_err(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X', 'group_ids', to_jsonb(v_g[1:2]),
    'steps', v_steps - 0), 4);
  if v_err is distinct from '22023 Mensagem já enviada não pode ser editada.' then raise exception 'FALHOU 7d: sem a travada %', v_err; end if;
  -- igual passa, e a etapa futura muda
  v_res := manywolf.wa_group_campaign_save(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'X',
    'group_ids', to_jsonb(v_g[1:2]), 'steps', jsonb_set(v_steps, '{1,body}', '"Segunda nova"')), 4);
  if (v_res->>'draft_revision')::int <> 5
     or (select string_agg(st.body || ':' || (st.broadcast_id is not null)::text, ',' order by st.send_at)
         from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c) <> 'Primeira:true,Segunda nova:false' then
    raise exception 'FALHOU 7e: etapa travada igual e futura editada %', v_res;
  end if;

  raise exception 'OK: B9: salvar cria e devolve {campaign_id, draft_revision}; P0002 de workspace, campanha, número, grupo e arquivo de fora; 42501 do viewer; PT409 com revisão velha ou da frente; 22023 de nome, grupos (0, 51, repetido), 81 etapas, texto, reserva do " @all", legenda, tipo do arquivo e enquete; 80 etapas e 50 grupos passam; agendada recusa etapa a menos de 2 min e troca de número; etapa com disparo travada (mudada ou fora da lista recusa; igual passa) (rollback proposital)';
end
$$;
