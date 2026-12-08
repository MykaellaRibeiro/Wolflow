-- Anexos do fluxo (B3.20a): flow_asset_reserve (admin e editor new com path <workspace_id>/<id>.<ext> e o nome
-- original; viewer e agent 42501; dedupe por sha256 e kind no workspace com o nome antigo; o mesmo mp4 como vídeo e
-- como áudio em 2 linhas; mesmo sha256 em outro workspace vira linha nova; os 11 pares de kind e mime com a extensão
-- certa; imagem de 8000000 aceita e 8000001 recusada; PDF de 25000000 aceito e 25000001 recusado; mime fora da
-- lista, par incoerente, sha256, tamanho e nome 22023; ordem P0002 → 42501 → 22023; cota com os enviados e as
-- reservas não enviadas de até 3 h: a de 1 h conta, a de 4 h não, reserva velha reaproveitada volta a contar ou é
-- quota sem mudar nada, teto exato aceito e 1 byte acima quota sem gravar), flow_asset_mark_uploaded (com p_actor; P0002, 42501 e cruzado
-- false, duas vezes true sem mudar uploaded_at), flow_asset_paths (só enviados e do workspace), flow_asset_get
-- (membro lê sem path; vizinho, nulo e inexistente P0002), RLS e colunas (path fora), sem escrita direta nem para o
-- service_role, checks do dono, bucket mw-flow-assets privado sem policy em storage.objects, permissões e versões.
-- Chamada e leitura sempre em comandos separados (a leitura no mesmo comando vê o estado de antes). O usuário é um
-- que já existe em auth.users: admin de w1 e w4, e o papel de cada seção em w1; w2 é de outro workspace.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_w4 uuid;
  v_a1 uuid; v_a1_path text; v_a2 uuid; v_aw2 uuid; v_vid uuid; v_aud uuid;
  v_r4h uuid; v_r1h uuid; v_r4s uuid; v_r259 uuid;
  v_st text; v_id uuid; v_kind text; v_mime text; v_path text; v_oname text; v_up boolean;
  v_got jsonb;
  v_role text;
  v_name text;
  v_n int;
  v_ok boolean;
  v_err text;
  v_q bigint; v_s0 bigint; v_fill bigint; v_at timestamptz;
  v_i int;
  v_kinds text[] := array['image', 'image', 'file', 'video', 'video', 'video', 'video', 'video', 'audio', 'audio',
    'audio'];
  v_mimes text[] := array['image/png', 'image/jpeg', 'application/pdf', 'video/mp4', 'video/ogg', 'video/x-msvideo',
    'video/quicktime', 'video/webm', 'audio/aac', 'audio/mp4', 'audio/wav'];
  v_exts text[] := array['png', 'jpg', 'pdf', 'mp4', 'ogg', 'avi', 'mov', 'webm', 'aac', 'm4a', 'wav'];
  v_sha text := repeat('ab', 32);
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.workspaces (name) values (v_tag || '_w4') returning id into v_w4;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin'), (v_w4, v_user, 'admin');
  -- arquivo enviado do vizinho w2 (o usuário não é membro), com o mesmo sha256 que w1 vai usar
  v_aw2 := gen_random_uuid();
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  values (v_aw2, v_w2, 'image', 'image/png', 100, v_sha, 'vizinho.png', v_w2::text || '/' || v_aw2::text || '.png',
    v_user, now());
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) reserva: admin new (imagem, mesmo sha256 do vizinho); editor new (PDF de 25000000); viewer e agent 42501
  set local role service_role;
  select s.status, s.id, s.kind, s.mime, s.path, s.original_name, s.uploaded
    into v_st, v_a1, v_kind, v_mime, v_a1_path, v_oname, v_up
  from manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 1000, v_sha, 'foto.png') s;
  reset role;
  if v_st is distinct from 'new' or v_up is distinct from false or v_kind is distinct from 'image'
     or v_mime is distinct from 'image/png' or v_oname is distinct from 'foto.png' or v_a1 = v_aw2
     or v_a1_path is distinct from v_w1::text || '/' || v_a1::text || '.png' then
    raise exception 'FALHOU 1: admin new esperado com path <w1>/<id>.png, obtido % e %', v_st, v_a1_path;
  end if;
  if (select a.created_by from manywolf.flow_assets a where a.id = v_a1) is distinct from v_user
     or (select a.original_name from manywolf.flow_assets a where a.id = v_a1) is distinct from 'foto.png'
     or (select a.uploaded_at from manywolf.flow_assets a where a.id = v_a1) is not null then
    raise exception 'FALHOU 1: linha do admin sem created_by, sem nome ou já marcada';
  end if;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role service_role;
  select s.status, s.id, s.path into v_st, v_a2, v_path
  from manywolf.flow_asset_reserve(v_w1, v_user, 'file', 'application/pdf', 25000000, repeat('cd', 32),
    'contrato.pdf') s;
  reset role;
  if v_st is distinct from 'new' or v_path is distinct from v_w1::text || '/' || v_a2::text || '.pdf' then
    raise exception 'FALHOU 1: editor com PDF de 25000000 esperado new, obtido % e %', v_st, v_path;
  end if;
  foreach v_role in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role service_role;
    begin
      perform manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 100, repeat('01', 32), 'x.png');
      raise exception 'FALHOU 1: % reservou', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  if exists (select 1 from manywolf.flow_assets a where a.sha256 = repeat('01', 32)) then
    raise exception 'FALHOU 1: reserva recusada gravou linha';
  end if;

  -- 2) dedupe: mesmo sha256 e kind em w1 = existing com o mesmo id, path e o nome antigo; em w4 = linha nova; o mesmo
  -- mp4 como vídeo e como áudio = 2 linhas com paths diferentes
  set local role service_role;
  select s.status, s.id, s.kind, s.mime, s.path, s.original_name, s.uploaded
    into v_st, v_id, v_kind, v_mime, v_path, v_oname, v_up
  from manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 1000, v_sha, 'outro-nome.png') s;
  reset role;
  if v_st is distinct from 'existing' or v_id is distinct from v_a1 or v_kind is distinct from 'image'
     or v_mime is distinct from 'image/png' or v_path is distinct from v_a1_path or v_oname is distinct from 'foto.png'
     or v_up is distinct from false then
    raise exception 'FALHOU 2: dedupe esperado existing com o mesmo id e o nome antigo, obtido %, % e %', v_st, v_id,
      v_oname;
  end if;
  if (select count(*) from manywolf.flow_assets a where a.workspace_id = v_w1 and a.sha256 = v_sha) <> 1
     or (select a.original_name from manywolf.flow_assets a where a.id = v_a1) is distinct from 'foto.png' then
    raise exception 'FALHOU 2: dedupe gravou outra linha ou trocou o nome em w1';
  end if;
  set local role service_role;
  select s.status, s.id, s.path into v_st, v_id, v_path
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 1000, v_sha, 'foto.png') s;
  reset role;
  if v_st is distinct from 'new' or v_id in (v_a1, v_aw2)
     or v_path is distinct from v_w4::text || '/' || v_id::text || '.png'
     or (select count(*) from manywolf.flow_assets a where a.sha256 = v_sha
         and a.workspace_id in (v_w1, v_w2, v_w4)) <> 3 then
    raise exception 'FALHOU 2: mesmo sha256 em outro workspace esperado new, obtido % e %', v_st, v_path;
  end if;
  set local role service_role;
  select s.status, s.id into v_st, v_vid
  from manywolf.flow_asset_reserve(v_w1, v_user, 'video', 'video/mp4', 5000, repeat('06', 32), 'aula.mp4') s;
  select s.status, s.id into v_name, v_aud
  from manywolf.flow_asset_reserve(v_w1, v_user, 'audio', 'audio/mp4', 5000, repeat('06', 32), 'aula.mp4') s;
  reset role;
  if v_st is distinct from 'new' or v_name is distinct from 'new' or v_vid = v_aud
     or (select a.path from manywolf.flow_assets a where a.id = v_vid)
        is distinct from v_w1::text || '/' || v_vid::text || '.mp4'
     or (select a.path from manywolf.flow_assets a where a.id = v_aud)
        is distinct from v_w1::text || '/' || v_aud::text || '.m4a' then
    raise exception 'FALHOU 2: mp4 como vídeo e como áudio esperado 2 linhas new, obtido % e %', v_st, v_name;
  end if;
  set local role service_role;
  select s.status, s.id into v_st, v_id
  from manywolf.flow_asset_reserve(v_w1, v_user, 'audio', 'audio/mp4', 5000, repeat('06', 32), 'aula.mp4') s;
  reset role;
  if v_st is distinct from 'existing' or v_id is distinct from v_aud
     or (select count(*) from manywolf.flow_assets a where a.workspace_id = v_w1 and a.sha256 = repeat('06', 32)) <> 2 then
    raise exception 'FALHOU 2: áudio de novo esperado existing do áudio, obtido %', v_st;
  end if;
  -- reserva não enviada de 2 h 59 min reservada de novo: existing com created_at = now() (conta por mais 3 h), nome antigo
  v_r259 := gen_random_uuid();
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    created_at)
  values (v_r259, v_w1, 'image', 'image/png', 100, repeat('a7', 32), 'r259.png',
    v_w1::text || '/' || v_r259::text || '.png', v_user, now() - interval '2 hours 59 minutes');
  set local role service_role;
  select s.status, s.id, s.original_name, s.uploaded into v_st, v_id, v_oname, v_up
  from manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 100, repeat('a7', 32), 'outro.png') s;
  reset role;
  if v_st is distinct from 'existing' or v_id is distinct from v_r259 or v_oname is distinct from 'r259.png'
     or v_up is distinct from false
     or (select a.created_at from manywolf.flow_assets a where a.id = v_r259) is distinct from now()
     or (select a.original_name from manywolf.flow_assets a where a.id = v_r259) is distinct from 'r259.png' then
    raise exception 'FALHOU 2: reserva de 2 h 59 min esperado existing renovado, obtido % e %', v_st, v_id;
  end if;

  -- 3) os 11 pares aceitos com a extensão certa (em w4); tetos de 8000000 e 25000000; nome de 200 aceito; tipos,
  -- sha256, tamanho e nome fora 22023; ordem dos erros
  for v_i in 1 .. 11 loop
    set local role service_role;
    select s.status, s.id, s.path into v_st, v_id, v_path
    from manywolf.flow_asset_reserve(v_w4, v_user, v_kinds[v_i], v_mimes[v_i], 100, md5('c' || v_i) || md5('d' || v_i),
      'arquivo.' || v_exts[v_i]) s;
    reset role;
    if v_st is distinct from 'new' or v_path is distinct from v_w4::text || '/' || v_id::text || '.' || v_exts[v_i] then
      raise exception 'FALHOU 3: % % esperado new com .%, obtido % e %', v_kinds[v_i], v_mimes[v_i], v_exts[v_i], v_st,
        v_path;
    end if;
  end loop;
  set local role service_role;
  select s.status into v_st
  from manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/jpeg', 8000000, repeat('02', 32),
    repeat('n', 196) || '.jpg') s;
  reset role;
  if v_st is distinct from 'new' then raise exception 'FALHOU 3: imagem de 8000000 com nome de 200 deu %', v_st; end if;
  set local role service_role;
  begin
    perform manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 8000001, repeat('03', 32), 'x.png');
    raise exception 'FALHOU 3: imagem de 8000001 aceita';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.flow_asset_reserve(v_w1, v_user, 'file', 'application/pdf', 25000001, repeat('03', 32), 'x.pdf');
    raise exception 'FALHOU 3: PDF de 25000001 aceito';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.flow_asset_reserve(v_w1, v_user, 'file', 'application/pdf', 0, repeat('03', 32), 'x.pdf');
    raise exception 'FALHOU 3: arquivo de 0 byte aceito';
  exception when invalid_parameter_value then null;
  end;
  foreach v_name in array array['image:image/gif', 'image:image/webp', 'image:application/pdf', 'file:text/html',
      'file:application/zip', 'video:audio/mp4', 'audio:video/mp4', 'audio:audio/mpeg', 'sticker:image/png'] loop
    begin
      perform manywolf.flow_asset_reserve(v_w1, v_user, split_part(v_name, ':', 1), split_part(v_name, ':', 2), 100,
        repeat('03', 32), 'x.bin');
      raise exception 'FALHOU 3: % aceito', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  foreach v_name in array array['ABAB', upper(repeat('ab', 32))] loop
    begin
      perform manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 100, v_name, 'x.png');
      raise exception 'FALHOU 3: sha256 % aceito', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  foreach v_name in array array['', repeat('n', 197) || '.png', 'pasta/x.png', E'x\ny.png', E'x\ry.png',
      E'pasta\\x.png'] loop
    begin
      perform manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 100, repeat('03', 32), v_name);
      raise exception 'FALHOU 3: nome % aceito', v_name;
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 100, repeat('03', 32), null);
    raise exception 'FALHOU 3: nome nulo aceito';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform manywolf.flow_asset_reserve(gen_random_uuid(), null, 'x', null, null, null, null);
    raise exception 'FALHOU 3: workspace inexistente aceito';
  exception when no_data_found then null;
  end;
  begin
    perform manywolf.flow_asset_reserve(v_w1, gen_random_uuid(), 'x', null, null, null, null);
    raise exception 'FALHOU 3: actor de fora aceito';
  exception when insufficient_privilege then null;
  end;
  reset role;
  if exists (select 1 from manywolf.flow_assets a where a.sha256 = repeat('03', 32)) then
    raise exception 'FALHOU 3: reserva recusada gravou linha';
  end if;

  -- 4) cota em w4. Tudo o que existe em w4 é reserva de agora (conta). Entram: r1h (não enviada, 1 h, 5000000, conta),
  -- r4h (não enviada, 4 h, 25000000, não conta) e r4s (não enviada, 4 h, 1000, não conta); enche com enviados até a
  -- cota menos 2000 contados. 2001 é quota sem gravar; r4s reaproveitada cabe e volta a contar; 1001 é quota; 1000 é
  -- new (exatamente a cota, então r4h não conta e r1h conta); r4h reaproveitada é quota sem mudar nada; o sha256
  -- contado continua existing; 1 byte é quota. Teto literal: 1000000000 contados aceito, 1000000001 quota
  v_q := 1000000000;
  select coalesce(sum(a.size_bytes), 0) into v_s0 from manywolf.flow_assets a where a.workspace_id = v_w4;
  v_r1h := gen_random_uuid(); v_r4h := gen_random_uuid(); v_r4s := gen_random_uuid();
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    created_at)
  values
    (v_r1h, v_w4, 'file', 'application/pdf', 5000000, repeat('a1', 32), 'r1h.pdf',
      v_w4::text || '/' || v_r1h::text || '.pdf', v_user, now() - interval '1 hour'),
    (v_r4h, v_w4, 'file', 'application/pdf', 25000000, repeat('a4', 32), 'r4h.pdf',
      v_w4::text || '/' || v_r4h::text || '.pdf', v_user, now() - interval '4 hours'),
    (v_r4s, v_w4, 'image', 'image/png', 1000, repeat('a5', 32), 'r4s.png',
      v_w4::text || '/' || v_r4s::text || '.png', v_user, now() - interval '4 hours');
  v_fill := v_q - v_s0 - 5000000 - 2000;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select g.id, v_w4, 'file', 'application/pdf', 25000000, md5(g.i || 'a') || md5(g.i || 'b'), 'lote.pdf',
    v_w4::text || '/' || g.id::text || '.pdf', v_user, now()
  from (select gen_random_uuid() as id, i from generate_series(1, (v_fill / 25000000)::int) as i) g;
  if v_fill % 25000000 > 0 then
    v_id := gen_random_uuid();
    insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path,
      created_by, uploaded_at)
    values (v_id, v_w4, 'file', 'application/pdf', (v_fill % 25000000)::int, md5('resto a') || md5('resto b'),
      'resto.pdf', v_w4::text || '/' || v_id::text || '.pdf', v_user, now());
  end if;
  if (select sum(a.size_bytes) from manywolf.flow_assets a where a.workspace_id = v_w4)
     <> v_q - 2000 + 25000000 + 1000 then
    raise exception 'FALHOU 4: preparo da cota';
  end if;
  select count(*) into v_n from manywolf.flow_assets a where a.workspace_id = v_w4;
  set local role service_role;
  select s.status, s.id, s.path into v_st, v_id, v_path
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 2001, repeat('ef', 32), 'grande.png') s;
  reset role;
  if v_st is distinct from 'quota' or v_id is not null or v_path is not null
     or (select count(*) from manywolf.flow_assets a where a.workspace_id = v_w4) <> v_n
     or exists (select 1 from manywolf.flow_assets a where a.sha256 = repeat('ef', 32)) then
    raise exception 'FALHOU 4: 1 byte acima da cota esperado quota sem gravar, obtido %', v_st;
  end if;
  set local role service_role;
  select s.status, s.id, s.path, s.original_name, s.uploaded into v_st, v_id, v_path, v_oname, v_up
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 1000, repeat('a5', 32), 'novo-nome.png') s;
  reset role;
  if v_st is distinct from 'existing' or v_id is distinct from v_r4s or v_oname is distinct from 'r4s.png'
     or v_up is distinct from false or v_path is distinct from v_w4::text || '/' || v_r4s::text || '.png'
     or (select a.created_at from manywolf.flow_assets a where a.id = v_r4s) is distinct from now() then
    raise exception 'FALHOU 4: reserva velha que cabe esperado existing renovado, obtido %', v_st;
  end if;
  set local role service_role;
  select s.status into v_st
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 1001, repeat('ef', 32), 'grande.png') s;
  reset role;
  if v_st is distinct from 'quota' or exists (select 1 from manywolf.flow_assets a where a.sha256 = repeat('ef', 32)) then
    raise exception 'FALHOU 4: depois da renovação, 1 byte acima esperado quota sem gravar, obtido %', v_st;
  end if;
  set local role service_role;
  select s.status into v_st
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 1000, repeat('ef', 32), 'exato.png') s;
  reset role;
  if v_st is distinct from 'new'
     or (select sum(a.size_bytes) from manywolf.flow_assets a where a.workspace_id = v_w4
         and (a.uploaded_at is not null or a.created_at > now() - interval '3 hours')) is distinct from 1000000000 then
    raise exception 'FALHOU 4: exatamente a cota (1000000000 contados) esperado new, obtido %', v_st;
  end if;
  set local role service_role;
  select s.status, s.id into v_st, v_id
  from manywolf.flow_asset_reserve(v_w4, v_user, 'file', 'application/pdf', 25000000, repeat('a4', 32), 'r4h.pdf') s;
  select s.status into v_name
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 1000, v_sha, 'foto.png') s;
  select s.status into v_kind
  from manywolf.flow_asset_reserve(v_w4, v_user, 'image', 'image/png', 1, repeat('fe', 32), 'um.png') s;
  reset role;
  if v_st is distinct from 'quota' or v_id is not null or v_name is distinct from 'existing'
     or v_kind is distinct from 'quota'
     or (select a.created_at from manywolf.flow_assets a where a.id = v_r4h) > now() - interval '3 hours'
     or exists (select 1 from manywolf.flow_assets a where a.sha256 = repeat('fe', 32)) then
    raise exception 'FALHOU 4: cota cheia esperado quota (r4h sem renovar) e existing do contado, obtido %, % e %',
      v_st, v_name, v_kind;
  end if;

  -- 5) mark_uploaded (B3.20a2, com p_actor): workspace inexistente P0002 antes de tudo; viewer, agent, membership
  -- removida e workspace de que não é membro 42501; workspace cruzado (admin de w4 com o arquivo de w1) e arquivo
  -- inexistente false; nada marcado até aqui; editor true; admin true de novo sem mudar uploaded_at
  set local role service_role;
  begin
    perform manywolf.flow_asset_mark_uploaded(gen_random_uuid(), null, v_a1);
    raise exception 'FALHOU 5: mark_uploaded em workspace inexistente aceito';
  exception when no_data_found then null;
  end;
  begin
    perform manywolf.flow_asset_mark_uploaded(v_w2, v_user, v_a1);
    raise exception 'FALHOU 5: mark_uploaded em workspace de que não é membro aceito';
  exception when insufficient_privilege then null;
  end;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w4, v_user, v_a1);
  if v_ok is distinct from false then raise exception 'FALHOU 5: mark_uploaded cruzado (w4 com o de w1) %', v_ok; end if;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w1, v_user, gen_random_uuid());
  if v_ok is distinct from false then raise exception 'FALHOU 5: mark_uploaded de inexistente %', v_ok; end if;
  reset role;
  foreach v_role in array array['viewer', 'agent', 'removida'] loop
    if v_role = 'removida' then
      delete from manywolf.memberships m where m.workspace_id = v_w1 and m.user_id = v_user;
    else
      update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    end if;
    set local role service_role;
    begin
      perform manywolf.flow_asset_mark_uploaded(v_w1, v_user, v_a1);
      raise exception 'FALHOU 5: mark_uploaded com membership % aceito', v_role;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  if (select a.uploaded_at from manywolf.flow_assets a where a.id = v_a1) is not null then
    raise exception 'FALHOU 5: mark_uploaded recusado marcou o arquivo';
  end if;
  set local role service_role;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w1, v_user, v_a1);
  reset role;
  if v_ok is distinct from true or (select a.uploaded_at from manywolf.flow_assets a where a.id = v_a1) is null then
    raise exception 'FALHOU 5: 1º mark_uploaded (editor) esperado true e marcado, obtido %', v_ok;
  end if;
  -- a marca de antes fica: o 2º (admin) não troca uploaded_at
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  v_at := '2020-01-01 00:00:00+00'::timestamptz;
  update manywolf.flow_assets a set uploaded_at = v_at where a.id = v_a1;
  set local role service_role;
  v_ok := manywolf.flow_asset_mark_uploaded(v_w1, v_user, v_a1);
  reset role;
  if v_ok is distinct from true
     or (select a.uploaded_at from manywolf.flow_assets a where a.id = v_a1) is distinct from v_at then
    raise exception 'FALHOU 5: 2º mark_uploaded esperado true sem mudar uploaded_at, obtido %', v_ok;
  end if;
  -- asset enviado reservado de novo: existing sem tocar em nada (created_at e uploaded_at ficam)
  update manywolf.flow_assets a set created_at = '2020-01-02 00:00:00+00'::timestamptz where a.id = v_a1;
  set local role service_role;
  select s.status, s.uploaded into v_st, v_up
  from manywolf.flow_asset_reserve(v_w1, v_user, 'image', 'image/png', 1000, v_sha, 'foto.png') s;
  reset role;
  if v_st is distinct from 'existing' or v_up is distinct from true
     or (select a.created_at from manywolf.flow_assets a where a.id = v_a1)
        is distinct from '2020-01-02 00:00:00+00'::timestamptz
     or (select a.uploaded_at from manywolf.flow_assets a where a.id = v_a1) is distinct from v_at then
    raise exception 'FALHOU 5: existing enviado esperado sem mudar nada, obtido % e %', v_st, v_up;
  end if;

  -- 6) paths: só o enviado de w1 (v_a2 não subiu, v_aw2 é do vizinho); w2 não vê o de w1; nulo não vê nada
  set local role service_role;
  select jsonb_agg(jsonb_build_object('id', p.id, 'kind', p.kind, 'mime', p.mime, 'path', p.path)) into v_got
  from manywolf.flow_asset_paths(v_w1, array[v_a1, v_a2, v_aw2, gen_random_uuid()]) p;
  reset role;
  if v_got is distinct from jsonb_build_array(jsonb_build_object('id', v_a1, 'kind', 'image', 'mime', 'image/png',
       'path', v_a1_path)) then
    raise exception 'FALHOU 6: paths de w1 %', v_got;
  end if;
  set local role service_role;
  select count(*) into v_n from manywolf.flow_asset_paths(v_w2, array[v_a1, v_a2]) p;
  select count(*) + v_n into v_n from manywolf.flow_asset_paths(null, array[v_a1, v_aw2]) p;
  reset role;
  if v_n <> 0 then raise exception 'FALHOU 6: paths de outro workspace ou nulo devolveu % linhas', v_n; end if;

  -- 7) get: viewer e agent leem com o nome e sem o path; vizinho, arquivo de outro workspace, nulos e inexistente P0002
  foreach v_role in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    v_got := manywolf.flow_asset_get(v_w1, v_a1);
    reset role;
    if v_got->>'id' is distinct from v_a1::text or v_got->>'kind' is distinct from 'image'
       or v_got->>'mime' is distinct from 'image/png' or v_got->>'size_bytes' is distinct from '1000'
       or v_got->>'sha256' is distinct from v_sha or v_got->>'workspace_id' is distinct from v_w1::text
       or v_got->>'original_name' is distinct from 'foto.png'
       or v_got->'uploaded_at' = 'null'::jsonb or v_got ? 'path' or v_got ? 'created_by' then
      raise exception 'FALHOU 7: get do % %', v_role, v_got;
    end if;
  end loop;
  set local role authenticated;
  foreach v_name in array array['w1:aw2', 'w2:aw2', 'nulo:a1', 'w1:nulo', 'w1:novo', 'novo:a1'] loop
    begin
      perform manywolf.flow_asset_get(
        case split_part(v_name, ':', 1) when 'w1' then v_w1 when 'w2' then v_w2 when 'novo' then gen_random_uuid() end,
        case split_part(v_name, ':', 2) when 'a1' then v_a1 when 'aw2' then v_aw2 when 'novo' then gen_random_uuid() end);
      raise exception 'FALHOU 7: get % aceito', v_name;
    exception when no_data_found then null;
    end;
  end loop;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;

  -- 8) RLS e colunas: membro lê os seus, não os do vizinho; path e created_by fora; sem escrita direta para
  -- authenticated e service_role; checks valem também para o dono
  select count(*) into v_n from manywolf.flow_assets a where a.workspace_id = v_w1;
  set local role authenticated;
  if (select count(*) from manywolf.flow_assets a where a.workspace_id in (v_w1, v_w2)) <> v_n
     or exists (select 1 from manywolf.flow_assets a where a.workspace_id = v_w2) then
    reset role;
    raise exception 'FALHOU 8: RLS de flow_assets';
  end if;
  perform a.id, a.workspace_id, a.kind, a.mime, a.size_bytes, a.sha256, a.original_name, a.created_at, a.uploaded_at
    from manywolf.flow_assets a limit 1;
  v_err := '';
  begin perform a.path from manywolf.flow_assets a limit 1; v_err := v_err || 'sel_path ';
  exception when insufficient_privilege then null; end;
  begin perform a.created_by from manywolf.flow_assets a limit 1; v_err := v_err || 'sel_created_by ';
  exception when insufficient_privilege then null; end;
  begin insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path,
      created_by)
    values (gen_random_uuid(), v_w1, 'image', 'image/png', 1, repeat('04', 32), 'x.png', 'x', v_user);
    v_err := v_err || 'ins ';
  exception when insufficient_privilege then null; end;
  begin update manywolf.flow_assets a set size_bytes = 1 where a.id = v_a1; v_err := v_err || 'upd ';
  exception when insufficient_privilege then null; end;
  begin delete from manywolf.flow_assets a where a.id = v_a1; v_err := v_err || 'del ';
  exception when insufficient_privilege then null; end;
  begin truncate manywolf.flow_assets; v_err := v_err || 'trunc ';
  exception when insufficient_privilege then null; end;
  reset role;
  set local role service_role;
  begin insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path,
      created_by)
    values (gen_random_uuid(), v_w1, 'image', 'image/png', 1, repeat('04', 32), 'x.png', 'x', v_user);
    v_err := v_err || 'svc_ins ';
  exception when insufficient_privilege then null; end;
  begin update manywolf.flow_assets a set size_bytes = 1 where a.id = v_a1; v_err := v_err || 'svc_upd ';
  exception when insufficient_privilege then null; end;
  begin delete from manywolf.flow_assets a where a.id = v_a1; v_err := v_err || 'svc_del ';
  exception when insufficient_privilege then null; end;
  begin truncate manywolf.flow_assets; v_err := v_err || 'svc_trunc ';
  exception when insufficient_privilege then null; end;
  reset role;
  if v_err <> '' or (select a.size_bytes from manywolf.flow_assets a where a.id = v_a1) is distinct from 1000 then
    raise exception 'FALHOU 8: leitura de coluna fechada ou escrita direta aceita: %', v_err;
  end if;
  foreach v_name in array array['path', 'mime', 'size', 'sha256', 'name'] loop
    begin
      v_id := gen_random_uuid();
      insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path,
        created_by)
      values (v_id, v_w1,
        case v_name when 'mime' then 'video' else 'image' end,
        case v_name when 'mime' then 'audio/mp4' else 'image/png' end,
        case v_name when 'size' then 8000001 else 1 end,
        case v_name when 'sha256' then upper(repeat('ab', 32)) else repeat('05', 32) end,
        case v_name when 'name' then 'pasta/x.png' else 'x.png' end,
        case v_name when 'path' then v_id::text || '.png' else v_w1::text || '/' || v_id::text || '.png' end,
        v_user);
      raise exception 'FALHOU 8: check de % não barrou', v_name;
    exception when check_violation then null;
    end;
  end loop;

  -- 9) bucket privado, 25000000, os 11 mimes; nenhuma policy de storage.objects cita o bucket; authenticated e anon
  -- não gravam
  if not exists (select 1 from storage.buckets b where b.id = 'mw-flow-assets' and not b.public
                 and b.file_size_limit = 25000000 and b.allowed_mime_types = v_mimes)
     or exists (select 1 from pg_policies p where p.schemaname = 'storage'
                and (coalesce(p.qual, '') || coalesce(p.with_check, '')) like '%mw-flow-assets%') then
    raise exception 'FALHOU 9: bucket';
  end if;
  v_err := '';
  set local role authenticated;
  begin insert into storage.objects (bucket_id, name) values ('mw-flow-assets', v_w1::text || '/intruso.png');
    v_err := v_err || 'auth ';
  exception when others then null; end;
  reset role;
  set local role anon;
  begin insert into storage.objects (bucket_id, name) values ('mw-flow-assets', v_w1::text || '/intruso-anon.png');
    v_err := v_err || 'anon ';
  exception when others then null; end;
  reset role;
  if v_err <> '' then raise exception 'FALHOU 9: gravou no bucket: %', v_err; end if;

  -- 10) permissões e versões
  if not has_function_privilege('authenticated', 'manywolf.flow_asset_get(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.flow_asset_get(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.flow_asset_get(uuid, uuid)', 'execute') then
    raise exception 'FALHOU 10: permissão de flow_asset_get';
  end if;
  foreach v_name in array array['manywolf.flow_asset_reserve(uuid, uuid, text, text, int, text, text)',
      'manywolf.flow_asset_mark_uploaded(uuid, uuid, uuid)', 'manywolf.flow_asset_paths(uuid, uuid[])'] loop
    if not has_function_privilege('service_role', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute')
       or has_function_privilege('authenticated', v_name, 'execute') then
      raise exception 'FALHOU 10: permissão de %', v_name;
    end if;
  end loop;
  foreach v_name in array array['manywolf.flow_asset_ext(text, text)', 'manywolf.flow_asset_quota_bytes()',
      'manywolf.flow_asset_pending_window()'] loop
    if has_function_privilege('service_role', v_name, 'execute') or has_function_privilege('anon', v_name, 'execute')
       or has_function_privilege('authenticated', v_name, 'execute') then
      raise exception 'FALHOU 10: permissão de %', v_name;
    end if;
  end loop;
  if (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('flow_asset_reserve', 'flow_asset_mark_uploaded',
        'flow_asset_paths', 'flow_asset_get')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 4
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname like 'flow\_asset%') <> 7
     or (select count(distinct p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname like 'flow\_asset%') <> 7
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('flow_asset_ext', 'flow_asset_quota_bytes', 'flow_asset_pending_window')
           and p.provolatile = 'i' and not p.prosecdef and p.proconfig = array['search_path=""']) <> 3
     or manywolf.flow_asset_pending_window() <> interval '3 hours'
     or manywolf.flow_asset_quota_bytes() <> 1000000000
     or manywolf.flow_asset_ext('video', 'video/ogg') is distinct from 'ogg'
     or (select count(*) from pg_constraint c where c.conrelid = 'manywolf.flow_assets'::regclass
         and c.conname in ('flow_assets_mime_check', 'flow_assets_path_check') and c.convalidated) <> 2
     or not (select c.relrowsecurity from pg_class c where c.oid = 'manywolf.flow_assets'::regclass)
     or exists (select 1 from pg_indexes i where i.schemaname = 'manywolf' and i.tablename = 'flow_assets'
                and i.indexname = 'flow_assets_workspace_idx')
     or has_table_privilege('authenticated', 'manywolf.flow_assets', 'select')
     or not has_column_privilege('authenticated', 'manywolf.flow_assets', 'kind', 'select')
     or not has_column_privilege('authenticated', 'manywolf.flow_assets', 'original_name', 'select')
     or has_column_privilege('authenticated', 'manywolf.flow_assets', 'path', 'select')
     or has_table_privilege('authenticated', 'manywolf.flow_assets', 'insert')
     or has_table_privilege('authenticated', 'manywolf.flow_assets', 'update')
     or has_table_privilege('authenticated', 'manywolf.flow_assets', 'delete')
     or has_table_privilege('authenticated', 'manywolf.flow_assets', 'truncate')
     or not has_table_privilege('service_role', 'manywolf.flow_assets', 'select')
     or has_table_privilege('service_role', 'manywolf.flow_assets', 'insert')
     or has_table_privilege('service_role', 'manywolf.flow_assets', 'update')
     or has_table_privilege('service_role', 'manywolf.flow_assets', 'delete')
     or has_table_privilege('service_role', 'manywolf.flow_assets', 'truncate')
     or has_table_privilege('anon', 'manywolf.flow_assets', 'select')
     or has_column_privilege('anon', 'manywolf.flow_assets', 'kind', 'select') then
    raise exception 'FALHOU 10: versões ou privilégios de tabela';
  end if;

  raise exception 'OK: B3.20a e B3.20a2: reserva por admin e editor com path <workspace_id>/<id>.<ext> e nome original, viewer e agent 42501 sem gravar; dedupe por sha256 e kind no workspace com o nome antigo, mp4 como vídeo e como áudio em 2 linhas, linha nova em outro workspace; os 11 pares de kind e mime com a extensão certa; imagem de 8000000 aceita e 8000001 recusada, PDF de 25000000 aceito e 25000001 recusado, nome de 200 aceito, 0 byte, mime fora da lista, par incoerente, sha256 e nome vazio, longo, com /, \ ou quebra de linha 22023; ordem P0002 → 42501 → 22023; cota com reserva de 1 h contando e de 4 h fora, reserva não enviada de 2 h 59 min renovada e reserva velha reaproveitada renovada quando cabe e quota sem mudar nada quando não cabe, teto literal de 1000000000 aceito e 1000000001 quota sem gravar, video/ogg com .ogg, existing mesmo com a cota cheia; mark_uploaded com p_actor: workspace inexistente P0002, viewer, agent, membership removida e workspace de que não é membro 42501, cruzado e inexistente false, editor e admin true sem mudar uploaded_at; asset enviado reservado de novo sem mudar nada; paths só dos enviados e do workspace; get para viewer e agent com o nome e sem path, vizinho, nulo e inexistente P0002; RLS, colunas sem path, sem escrita direta nem para o service_role, checks de path, mime, tamanho, sha256 e nome; bucket privado sem policy e sem gravação de authenticated e anon; permissões, uma versão de cada função e checks validados passaram (rollback proposital)';
end
$$;
