-- "Marcar todos" como opção sim/não (B1, 20261220120000). Antes dela (a create sem p_mention_all): PENDENTE. Depois:
-- p_mention_all grava o mention_all (true e false, na create e na update) e o "@todos" no texto não liga nada; nulo é
-- 22023; com "Marcar todos" e o texto sem "@all", reserva 5 caracteres para o " @all" do envio (texto até 4091, legenda
-- de imagem, vídeo ou PDF até 1019), com "@all" já no texto vale o teto de sempre (4096); áudio sem texto com "Marcar
-- todos" ganha a parte text; viewer e agent 42501; uma versão de cada, sem "@todos" no corpo, security definer,
-- search_path vazio, execute para authenticated e não para anon. Chamada como authenticated (usuário que já existe em
-- auth.users, admin do workspace de teste). Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_g1 uuid; v_g2 uuid;
  v_png uuid := gen_random_uuid();
  v_m4a uuid := gen_random_uuid();
  v_b uuid; v_t uuid; v_f uuid; v_i uuid; v_s uuid; v_n int;
  v_err text;
  c_texto constant text := '22023 Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).';
  c_legenda constant text := '22023 Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema acrescenta " @all" no fim).';
  c_papel constant text := '42501 Só admin e editor podem gerenciar disparos.';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'create_wa_group_broadcast'
                   and position('p_mention_all boolean' in pg_catalog.pg_get_function_identity_arguments(p.oid)) > 0) then
    raise exception 'PENDENTE: "Marcar todos" ainda vem do "@todos" no texto (antes da 20261220120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, true, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true, true, false) returning id into v_g2;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, v_w, x.kind, x.mime, 1000, md5(random()::text) || md5(random()::text), x.name,
    v_w::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext(x.kind, x.mime), v_user, now()
  from (values (v_png, 'image', 'image/png', 'foto.png'), (v_m4a, 'audio', 'audio/mp4', 'audio.m4a')) x(id, kind, mime, name);

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- 1) p_mention_all grava (true e false); "@todos" no texto não liga nada
  v_t := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi', p_mention_all => true);
  v_f := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi @todos, reunião', p_mention_all => false);
  reset role;
  if (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_t and b.mention_all and b.text = 'Oi') <> 1
     or (select count(*) from manywolf.wa_group_broadcasts b
         where b.id = v_f and not b.mention_all and b.text = 'Oi @todos, reunião') <> 1 then
    raise exception 'FALHOU 1: p_mention_all não gravou ou o "@todos" ligou o mention_all';
  end if;

  -- 2) update troca o mention_all só pelo p_mention_all (o "@todos" continua sem efeito); nulo é 22023
  set local role authenticated;
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_t, p_expected_revision => 1, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '20 minutes', p_text => 'Oi @todos', p_mention_all => false);
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_f, p_expected_revision => 1, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '20 minutes', p_text => 'Sem nada', p_mention_all => true);
  reset role;
  if (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_t and not b.mention_all and b.revision = 2) <> 1
     or (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_f and b.mention_all and b.revision = 2) <> 1 then
    raise exception 'FALHOU 2: update não trocou o mention_all pelo p_mention_all';
  end if;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
      p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi', p_mention_all => null);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 Informe se é para marcar todos.' then raise exception 'FALHOU 2b: nulo na create %', v_err; end if;
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_t, p_expected_revision => 2, p_group_ids => array[v_g1],
      p_scheduled_at => now() + interval '20 minutes', p_text => 'Oi', p_mention_all => null);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 Informe se é para marcar todos.' then raise exception 'FALHOU 2c: nulo na update %', v_err; end if;

  -- 3) texto: com "Marcar todos" e sem "@all", 4092 recusa e 4091 aceita; com "@all" no texto, 4096 aceita; sem
  -- "Marcar todos", 4096 aceita; a update reserva igual
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
      p_scheduled_at => now() + interval '10 minutes', p_text => repeat('a', 4092), p_mention_all => true);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from c_texto then raise exception 'FALHOU 3a: 4092 com marcar todos %', v_err; end if;
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => repeat('a', 4091), p_mention_all => true);
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    -- auditoria 14/11: "@all" só conta como palavra solta (colado, como em "aaa@all", reserva os 5 caracteres)
    p_scheduled_at => now() + interval '10 minutes', p_text => repeat('a', 4091) || ' @all', p_mention_all => true);
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => repeat('a', 4096), p_mention_all => false);
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_b, p_expected_revision => 1, p_group_ids => array[v_g1],
      p_scheduled_at => now() + interval '20 minutes', p_text => repeat('a', 4092), p_mention_all => true);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from c_texto then raise exception 'FALHOU 3b: 4092 com marcar todos na update %', v_err; end if;

  -- 4) legenda de imagem: com "Marcar todos" e sem "@all", 1020 recusa e 1019 aceita; sem "Marcar todos", 1024 aceita;
  -- imagem sem legenda com "Marcar todos" aceita (o envio manda "@all" na legenda)
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
      p_scheduled_at => now() + interval '10 minutes', p_text => repeat('b', 1020), p_mention_all => true,
      p_media_asset_id => v_png);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from c_legenda then raise exception 'FALHOU 4a: legenda 1020 com marcar todos %', v_err; end if;
  v_i := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => repeat('b', 1019), p_mention_all => true,
    p_media_asset_id => v_png);
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => repeat('b', 1024), p_mention_all => false,
    p_media_asset_id => v_png);
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => null, p_mention_all => true, p_media_asset_id => v_png);
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_i, p_expected_revision => 1, p_group_ids => array[v_g1],
      p_scheduled_at => now() + interval '20 minutes', p_text => repeat('b', 1020), p_mention_all => true,
      p_media_asset_id => v_png);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from c_legenda then raise exception 'FALHOU 4b: legenda 1020 com marcar todos na update %', v_err; end if;
  reset role;
  if (select string_agg(s.part, ',' order by s.part) from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b)
     is distinct from 'media' then
    raise exception 'FALHOU 4c: imagem sem legenda com marcar todos ganhou outra parte';
  end if;

  -- 5) áudio sem texto: com "Marcar todos" ganha a parte text (o envio manda só "@all"), sem ele só media; a update
  -- refaz as partes pela mesma regra
  set local role authenticated;
  v_s := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2],
    p_scheduled_at => now() + interval '10 minutes', p_text => null, p_mention_all => true, p_media_asset_id => v_m4a);
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '10 minutes', p_text => null, p_mention_all => false, p_media_asset_id => v_m4a);
  reset role;
  if (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
      from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_s) is distinct from '1:media,1:text,2:media,2:text'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b) is distinct from '1:media'
     or (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_s and b.text is null and b.mention_all) <> 1 then
    raise exception 'FALHOU 5a: partes do áudio sem texto';
  end if;
  set local role authenticated;
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_b, p_expected_revision => 1, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '20 minutes', p_text => null, p_mention_all => true, p_media_asset_id => v_m4a);
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_s, p_expected_revision => 1, p_group_ids => array[v_g1],
    p_scheduled_at => now() + interval '20 minutes', p_text => null, p_mention_all => false, p_media_asset_id => v_m4a);
  reset role;
  if (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
      from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b) is distinct from '1:media,1:text'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_s) is distinct from '1:media' then
    raise exception 'FALHOU 5b: update não refez as partes do áudio sem texto';
  end if;

  -- 6) viewer e agent: 42501 na create e na update
  foreach v_err in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_err where m.workspace_id = v_w and m.user_id = v_user;
    set local role authenticated;
    v_tag := null;
    begin
      perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1],
        p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi', p_mention_all => true);
    exception when others then v_tag := sqlstate || ' ' || sqlerrm;
    end;
    if v_tag is distinct from c_papel then raise exception 'FALHOU 6a: % na create %', v_err, v_tag; end if;
    v_tag := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_t, p_expected_revision => 2, p_group_ids => array[v_g1],
        p_scheduled_at => now() + interval '20 minutes', p_text => 'Oi', p_mention_all => true);
    exception when others then v_tag := sqlstate || ' ' || sqlerrm;
    end;
    if v_tag is distinct from c_papel then raise exception 'FALHOU 6b: % na update %', v_err, v_tag; end if;
    reset role;
  end loop;

  -- 7) uma versão de cada, sem "@todos" no corpo, security definer, search_path vazio, authenticated sim e anon não
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('create_wa_group_broadcast', 'update_wa_group_broadcast')) <> 2
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('create_wa_group_broadcast', 'update_wa_group_broadcast')
                  and (position('@todos' in p.prosrc) > 0 or not p.prosecdef
                    or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('authenticated',
       'manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or has_function_privilege('anon',
       'manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or not has_function_privilege('authenticated',
       'manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or has_function_privilege('anon',
       'manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute') then
    raise exception 'FALHOU 7: versões, corpo, definer, search_path ou grants';
  end if;

  raise exception 'OK: B1: p_mention_all grava o mention_all na create e na update e o "@todos" no texto não liga nada; nulo 22023; com "Marcar todos" e sem "@all", texto até 4091 e legenda até 1019 (4092 e 1020 recusados, também na update), com "@all" no texto 4096; áudio sem texto com "Marcar todos" ganha a parte text, imagem sem legenda não; viewer e agent 42501; uma versão de cada, sem "@todos", security definer, search_path vazio, authenticated sim e anon não (rollback proposital)';
end
$$;
