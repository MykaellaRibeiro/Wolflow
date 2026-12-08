-- Links públicos com nome legível e UTM escondida (B39, 20270177120000). Antes dela: PENDENTE. Depois:
-- a) public_name: minúsculas, sem acento, hífen, até 40;
-- b) slug da empresa pelo nome, único entre as empresas (-2); workspace_slug_set só admin, repetido de outra 22023; o
--    slug antigo continua abrindo;
-- c) g: o nome do grupo automático (repetido: -2); abrir pelo nome conta o clique (pessoa e robô) e leva ao convite,
--    como a open_wa_entry_link; nome errado: not_found; renomear (admin e editor; viewer 42501) mantém o antigo abrindo;
-- d) l: um nome por link da mensagem, o mesmo nos 2 grupos do disparo; o último trecho do caminho, sem caminho o nome da
--    campanha; outro disparo com o mesmo destino: -2; o caminho não tem UTM e o destino aberto tem a UTM; destino com
--    UTM própria não muda; robô não conta como pessoa; o link da B11i (/l/<slug>/<código>) continua;
-- e) r: o token é o código de 12 base62 e o caminho r/<slug>/<nome>-<código>; abrir sem o código, o nome ou o slug
--    certos: null (o mesmo 404); com tudo certo, o resultado; o /resultados#<token> de antes (pelo hash) continua;
-- f) versões, atributos e privilégios.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_sep text := case when to_regclass('manywolf.public_name_changes') is not null then '#' else '-' end;
  v_u uuid;
  v_w uuid; v_w2 uuid; v_wv uuid; v_a uuid; v_g1 uuid; v_g2 uuid; v_c uuid;
  v_rot uuid; v_rot2 uuid; v_b uuid; v_b2 uuid; v_s1 bigint; v_s2 bigint; v_s3 bigint;
  v_t1 uuid := gen_random_uuid(); v_t2 uuid := gen_random_uuid(); v_t3 uuid := gen_random_uuid();
  v_slug text; v_r jsonb; v_r2 jsonb; v_e jsonb := '{}'; v_url text; v_hash text;
  v_urls text[] := array['https://loja.com.br/colecao-verao?x=1', 'https://loja.com.br/?utm_source=insta',
                         'https://loja.com.br'];
begin
  if to_regclass('manywolf.public_links') is null then
    raise exception 'PENDENTE: links públicos com nome legível ainda não aplicados (antes da 20270177120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- a) nome legível
  if jsonb_build_array(manywolf.public_name('Coleção Verão 2026!'), manywolf.public_name('  --Ação__Já  '),
       manywolf.public_name(repeat('abc ', 20)), manywolf.public_name('!!!'))
     is distinct from jsonb_build_array('colecao-verao-2026', 'acao-ja', 'abc-abc-abc-abc-abc-abc-abc-abc-abc-abc', null) then
    raise exception 'FALHOU a: public_name';
  end if;

  -- montagem: w e w2 com o mesmo nome; u admin de w e viewer de wv
  insert into manywolf.workspaces (name) values ('Rei da Cutelaria ' || v_tag) returning id into v_w;
  insert into manywolf.workspaces (name) values ('Rei da Cutelaria ' || v_tag) returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || ' V') returning id into v_wv;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin'), (v_wv, v_u, 'viewer');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581977770039', now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'Turma 1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '2@g.us', 'Turma 2', true) returning id into v_g2;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status, created_by)
  values (v_w, v_a, 'Lançamento Nov', array[v_g1, v_g2], 'done', v_u) returning id into v_c;

  -- b) slug pelo nome, único entre as empresas
  if manywolf.workspace_slug(v_w) is distinct from 'rei-da-cutelaria-' || v_tag
     or manywolf.workspace_slug(v_w2) is distinct from 'rei-da-cutelaria-' || v_tag || '-2'
     or manywolf.workspace_slug(v_w) is distinct from 'rei-da-cutelaria-' || v_tag then
    raise exception 'FALHOU b: slugs % e %', manywolf.workspace_slug(v_w), manywolf.workspace_slug(v_w2);
  end if;
  v_slug := manywolf.workspace_slug(v_w);

  -- c) g: o nome do grupo automático; abrir pelo nome
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_a, 'Turma VIP', manywolf.wa_rotation_code()) returning id into v_rot;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, name_base, entry_code)
  values (v_w, v_a, 'Turma VIP', manywolf.wa_rotation_code()) returning id into v_rot2;
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, group_id, state,
    invite_code, members)
  values (v_w, v_rot, v_a, 1, 'Turma VIP 1', v_g1, 'current', 'AbCdEfGhIjKlMnOpQr12', 10);
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.public_link_paths('g', v_rot);
  v_r2 := manywolf.public_link_paths('g', v_rot2);
  reset role;
  if v_r is distinct from jsonb_build_array(jsonb_build_object('id', v_rot, 'nome', 'turma-vip',
       'caminho', 'g/' || v_slug || '/turma-vip'))
     or v_r2 -> 0 ->> 'nome' is distinct from 'turma-vip-2' then
    raise exception 'FALHOU c: caminhos % %', v_r, v_r2;
  end if;
  v_r := manywolf.open_wa_entry_by_name(v_slug, 'turma-vip', false);
  v_r2 := manywolf.open_wa_entry_by_name(v_slug, 'turma-vip', true);
  if v_r is distinct from jsonb_build_object('result', 'redirect', 'url', 'https://chat.whatsapp.com/AbCdEfGhIjKlMnOpQr12')
     or v_r2 is distinct from v_r
     or (select jsonb_object_agg(k.is_bot::text, k.clicks) from manywolf.wa_entry_link_clicks k where k.rotation_id = v_rot)
        is distinct from '{"false": 1, "true": 1}'::jsonb
     or (select rg.human_clicks from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot) <> 1
     or manywolf.open_wa_entry_by_name(v_slug, 'turma-vipp', false) is distinct from '{"result": "not_found"}'::jsonb
     or manywolf.open_wa_entry_by_name(manywolf.workspace_slug(v_w2), 'turma-vip', false)
        is distinct from '{"result": "not_found"}'::jsonb then
    raise exception 'FALHOU c: abrir pelo nome deu % e %', v_r, v_r2;
  end if;
  -- renomear: o novo e o antigo abrem; viewer 42501
  set local role authenticated;
  v_r := manywolf.public_link_rename('g', v_rot, 'Entrada VIP!');
  reset role;
  if v_r is distinct from jsonb_build_object('nome', 'entrada-vip', 'caminho', 'g/' || v_slug || '/entrada-vip')
     or manywolf.open_wa_entry_by_name(v_slug, 'entrada-vip', true) ->> 'result' <> 'redirect'
     or manywolf.open_wa_entry_by_name(v_slug, 'turma-vip', true) ->> 'result' <> 'redirect' then
    raise exception 'FALHOU c: renomear deu %', v_r;
  end if;

  -- d) l: um nome por link da mensagem, o mesmo nos 2 grupos
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770039', 'sending', now(), 'Veja', 2) returning id into v_b;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_w, v_c, now(), 'text', 'Veja', v_b);
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_a, '5581977770039', 'sending', now(), 'De novo', 1) returning id into v_b2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at) values (v_w, v_b, v_g1, 'text', 1, 'sending', v_t1, now()) returning id into v_s1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at) values (v_w, v_b, v_g2, 'text', 1, 'sending', v_t2, now()) returning id into v_s2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at) values (v_w, v_b2, v_g1, 'text', 1, 'sending', v_t3, now()) returning id into v_s3;
  v_r := manywolf.register_wa_links_named(v_s1, v_t1, v_urls);
  v_r2 := manywolf.register_wa_links_named(v_s2, v_t2, v_urls);
  if (select jsonb_agg(x ->> 'caminho') from jsonb_array_elements(v_r) x)
       is distinct from jsonb_build_array(v_slug || '/colecao-verao', v_slug || '/lancamento-nov',
                                          v_slug || '/lancamento-nov-2')
     or (select jsonb_agg(x ->> 'caminho') from jsonb_array_elements(v_r2) x)
        is distinct from (select jsonb_agg(x ->> 'caminho') from jsonb_array_elements(v_r) x)
     or v_r -> 0 ->> 'code' = v_r2 -> 0 ->> 'code' or v_r::text ~* 'utm' then
    raise exception 'FALHOU d: nomes % e %', v_r, v_r2;
  end if;
  if manywolf.register_wa_links_named(v_s3, v_t3, array['https://loja.com.br/colecao-verao']) -> 0 ->> 'caminho'
     is distinct from v_slug || '/colecao-verao-2' then
    raise exception 'FALHOU d: o mesmo destino noutro disparo não virou -2';
  end if;
  -- abrir: a UTM no destino (não no link); a UTM própria fica; pessoa e robô
  v_url := manywolf.open_wa_link_by_name(v_slug, 'colecao-verao', false);
  perform manywolf.open_wa_link_by_name(v_slug, 'colecao-verao', true);
  if coalesce(v_url, '') !~ '^https://loja\.com\.br/colecao-verao\?x=1&utm_source=whatsapp&' or v_url !~ 'utm_campaign=lancamento-nov'
     or manywolf.open_wa_link_by_name(v_slug, 'lancamento-nov', false) is distinct from v_urls[2]
     or (select jsonb_object_agg(k.is_bot::text, k.clicks) from manywolf.wa_link_clicks k where k.code = v_r -> 0 ->> 'code')
        is distinct from '{"false": 1, "true": 1}'::jsonb
     or manywolf.open_wa_link_by_name(v_slug, 'nao-existe', false) is not null
     or manywolf.open_wa_link_by_name(manywolf.workspace_slug(v_w2), 'colecao-verao', false) is not null then
    raise exception 'FALHOU d: abrir deu %', v_url;
  end if;
  -- o link da B11i: qualquer slug com o código de 10
  if coalesce(manywolf.open_wa_link_by_name('loja', v_r2 -> 0 ->> 'code', false), '') !~ '^https://loja\.com\.br/colecao-verao\?x=1&utm_' then
    raise exception 'FALHOU d: link antigo da B11i';
  end if;
  -- renomear o link (o antigo continua) e listar pelo disparo
  set local role authenticated;
  v_r2 := manywolf.public_link_paths('l', v_b);
  v_r := manywolf.public_link_rename('l', (v_r2 -> 0 ->> 'id')::uuid, 'Verão 2026');
  v_r2 := manywolf.public_link_paths('l', v_b);
  reset role;
  if v_r ->> 'nome' is distinct from 'verao-2026' or v_r2 -> 0 ->> 'nome' is distinct from 'verao-2026'
     or v_r2 -> 0 ->> 'destino' is distinct from v_urls[1] or jsonb_array_length(v_r2) <> 3
     or manywolf.open_wa_link_by_name(v_slug, 'verao-2026', true) is null
     or manywolf.open_wa_link_by_name(v_slug, 'colecao-verao', true) is null then
    raise exception 'FALHOU d: renomear % e lista %', v_r, v_r2;
  end if;

  -- b) trocar o slug: só admin; o antigo continua abrindo; o de outra empresa 22023
  v_url := manywolf.workspace_slug(v_w2);
  set local role authenticated;
  begin perform manywolf.workspace_slug_set(v_wv, 'qualquer'); v_e := '{"viewer": "ok"}';
  exception when others then v_e := jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.workspace_slug_set(v_w, v_url); v_e := v_e || '{"outra": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('outra', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.public_link_rename('g', gen_random_uuid(), 'x');
    v_e := v_e || '{"rename_fora": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('rename_fora', sqlstate || ' ' || sqlerrm); end;
  v_r := manywolf.workspace_slug_set(v_w, 'Rei Cutelaria ' || v_tag);
  reset role;
  if v_e is distinct from jsonb_build_object('viewer', '42501 Só admin pode mudar o endereço da empresa.',
       'outra', '22023 Este endereço já é de outra empresa.', 'rename_fora', 'P0002 Link não encontrado.')
     or v_r ->> 'slug' is distinct from 'rei-cutelaria-' || v_tag
     or manywolf.workspace_slug(v_w) is distinct from 'rei-cutelaria-' || v_tag
     or manywolf.open_wa_link_by_name(v_slug, 'verao-2026', true) is null
     or manywolf.open_wa_link_by_name('rei-cutelaria-' || v_tag, 'verao-2026', true) is null then
    raise exception 'FALHOU b: trocar o slug % %', v_e, v_r;
  end if;
  v_slug := 'rei-cutelaria-' || v_tag;

  -- e) r: o código de 12 e o caminho; abrir só com tudo certo
  set local role authenticated;
  v_r := manywolf.wa_results_link_create(v_c, 7);
  v_r2 := manywolf.wa_client_report_create(v_w, array[v_g1], '{}'::uuid[], current_date, current_date, 7);
  reset role;
  v_hash := encode(sha256(convert_to(v_r ->> 'token', 'UTF8')), 'hex');
  if v_r ->> 'token' !~ '^[A-Za-z0-9]{12}$'
     -- B42 (20270179120000): o código depois do # (antes, depois de -)
     or v_r ->> 'caminho' is distinct from 'r/' || v_slug || '/lancamento-nov' || v_sep || (v_r ->> 'token')
     or v_r2 ->> 'caminho' is distinct from 'r/' || v_slug || '/turma-1' || v_sep || (v_r2 ->> 'token')
     or (select l.token_hash from manywolf.wa_results_links l where l.id = (v_r ->> 'id')::uuid) is distinct from v_hash
     or exists (select 1 from manywolf.public_links l where to_jsonb(l)::text like '%' || (v_r ->> 'token') || '%') then
    raise exception 'FALHOU e: criar deu % e %', v_r, v_r2;
  end if;
  if manywolf.wa_results_link_open_named(v_slug, 'lancamento-nov', v_hash) is null
     or manywolf.wa_results_link_open_named(v_slug, 'lancamento-nov', v_hash)
        is distinct from manywolf.wa_results_link_open(v_hash)
     or manywolf.wa_results_link_open_named(v_slug, 'lancamento-nov',
          encode(sha256(convert_to('AAAAAAAAAAAA', 'UTF8')), 'hex')) is not null
     or manywolf.wa_results_link_open_named(v_slug, 'turma-1', v_hash) is not null
     or manywolf.wa_results_link_open_named(manywolf.workspace_slug(v_w2), 'lancamento-nov', v_hash) is not null
     or manywolf.wa_results_link_open_named(v_slug, 'lancamento-nov', 'x') is not null
     or manywolf.wa_results_link_open(v_hash) is null then
    raise exception 'FALHOU e: abrir o relatório';
  end if;

  -- f) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('workspace_slug_get', 'workspace_slug_set', 'public_link_paths',
        'public_link_rename', 'register_wa_links_named', 'open_wa_entry_by_name', 'open_wa_link_by_name',
        'wa_results_link_open_named', 'wa_results_link_create', 'wa_client_report_create', 'email_campaign_link_create')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 11
     or has_function_privilege('anon', 'manywolf.open_wa_link_by_name(text, text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.open_wa_link_by_name(text, text, boolean)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.register_wa_links_named(bigint, uuid, text[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_results_link_open_named(text, text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.open_wa_entry_by_name(text, text, boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.public_link_rename(text, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.public_link_paths(text, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.workspace_slug(uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.public_links', 'select')
     or has_table_privilege('authenticated', 'manywolf.workspace_slugs', 'select') then
    raise exception 'FALHOU f: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B39: nome legível; slug pela empresa, único, troca só admin e o antigo abrindo; g pelo nome do grupo automático (-2), abrir conta pessoa e robô e leva ao convite, nome errado not_found, renomear com o antigo abrindo; l um nome por link nos 2 grupos, caminho, campanha e -2, UTM só no destino, UTM própria intacta, link da B11i; r com o código de 12, caminho e abrir só com slug, nome e código certos; privilégios (rollback proposital)';
end
$$;
