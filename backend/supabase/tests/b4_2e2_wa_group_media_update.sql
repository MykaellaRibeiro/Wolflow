-- Disparo em grupo, parte 2 (B4.2e2, 20261109120000). Antes dela: PENDENTE. Depois: mídia pela flow_assets na create
-- (arquivo de fora P0002 antes do 42501; não enviado, tipo e tamanho fora do WhatsApp e legenda de 1025 com o texto
-- exato; legenda de 1024 aceita; texto vazio só com mídia) e as partes por tipo; claim com a parte media antes da text e
-- a mídia no retorno; arquivo que sumiu ou passou do tamanho pausa (media_invalid); failed media_invalid pausa; update
-- (P0002, 42501, estados, parte que saiu, revisão em conflito, regras da create, partes refeitas); release (dono,
-- pending, teto sem furar, intervalo que não volta, +5 min no 429, pausas, cancelado no meio); ordem das travas e
-- permissões. Cada chamada num comando e a leitura no seguinte (o subselect do mesmo comando lê o snapshot de antes da
-- chamada). O usuário é um que já existe em auth.users. Nada chama a Evolution nem o Storage.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  -- telefones de fixture obviamente fictícios (DDD 00 não existe), sorteados até não existirem em wa_accounts
  v_phone text;
  v_phone2 text;
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a uuid; v_x uuid;
  v_g1 uuid; v_g2 uuid; v_gx uuid;
  -- arquivos (flow_assets): os que servem e os que o WhatsApp recusa
  v_png uuid := gen_random_uuid(); v_png2 uuid := gen_random_uuid(); v_png3 uuid := gen_random_uuid();
  v_jpg_big uuid := gen_random_uuid(); v_mp4 uuid := gen_random_uuid(); v_mp4_big uuid := gen_random_uuid();
  v_aac uuid := gen_random_uuid(); v_m4a uuid := gen_random_uuid(); v_pdf uuid := gen_random_uuid();
  v_pdf_big uuid := gen_random_uuid(); v_wav uuid := gen_random_uuid(); v_mov uuid := gen_random_uuid();
  v_pend uuid := gen_random_uuid(); v_png_w2 uuid := gen_random_uuid();
  v_bA uuid; v_bB uuid; v_bC uuid; v_bD uuid; v_bE uuid; v_bF uuid; v_bG uuid; v_bH uuid; v_bT uuid;
  v_bU uuid; v_bS uuid; v_bP uuid; v_bR1 uuid; v_bR2 uuid; v_bR3 uuid; v_bw2 uuid;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_res jsonb;
  v_txt text;
  v_err text;
  v_n int;
  v_t timestamptz;
  v_today date;
  v_send bigint;
  v_attempt uuid;
  v_fn text;
  v_src text;
  v_prev int;
  v_pos int;
  i int;
  -- código do conflito de revisão: PT409 desde a B4.2e5 (20261126120000, regra do projeto para conflito chamado pelo
  -- PostgREST); 40001 só enquanto a update instalada ainda for a da B4.2e2
  v_conflito text;
begin
  if not exists (select 1 from information_schema.columns c
                 where c.table_schema = 'manywolf' and c.table_name = 'wa_group_broadcasts'
                   and c.column_name = 'media_asset_id') then
    raise exception 'PENDENTE: mídia, edição e devolução do disparo em grupo ainda não aplicadas (antes da 20261109120000)';
  end if;
  select case when position('errcode = ''40001''' in p.prosrc) > 0 then '40001' else 'PT409' end into v_conflito
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast';
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  loop
    v_phone2 := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when v_phone2 <> v_phone and not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone2);
  end loop;

  -- 0) w1 (o usuário é admin) com a conta A connected, os grupos e os arquivos; w2 (sem o usuário) com a conta X, o
  -- grupo GX e um arquivo
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone2, now(), now()) returning id into v_x;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '1@g.us', 'MW teste 1', true, false, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '2@g.us', 'MW teste 2', true, false, false) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_x, v_tag || 'x@g.us', 'MW teste X', true) returning id into v_gx;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, x.ws, x.kind, x.mime, x.size, md5(random()::text) || md5(random()::text), x.name,
    x.ws::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext(x.kind, x.mime), v_user, x.up
  from (values
    (v_png, v_w1, 'image', 'image/png', 5000000, 'foto.png', now()),
    (v_png2, v_w1, 'image', 'image/png', 1000, 'some.png', now()),
    (v_png3, v_w1, 'image', 'image/png', 2000, 'cresce.png', now()),
    (v_jpg_big, v_w1, 'image', 'image/jpeg', 5000001, 'grande.jpg', now()),
    (v_mp4, v_w1, 'video', 'video/mp4', 16000000, 'video.mp4', now()),
    (v_mp4_big, v_w1, 'video', 'video/mp4', 16000001, 'grande.mp4', now()),
    (v_aac, v_w1, 'audio', 'audio/aac', 1000, 'audio.aac', now()),
    (v_m4a, v_w1, 'audio', 'audio/mp4', 2000, 'audio.m4a', now()),
    (v_pdf, v_w1, 'file', 'application/pdf', 3000, 'tabela.pdf', now()),
    (v_pdf_big, v_w1, 'file', 'application/pdf', 16000001, 'grande.pdf', now()),
    (v_wav, v_w1, 'audio', 'audio/wav', 1000, 'audio.wav', now()),
    (v_mov, v_w1, 'video', 'video/quicktime', 1000, 'video.mov', now()),
    (v_pend, v_w1, 'image', 'image/png', 1000, 'subindo.png', null::timestamptz),
    (v_png_w2, v_w2, 'image', 'image/png', 1000, 'outro.png', now())
  ) x(id, ws, kind, mime, size, name, up);

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) create: arquivo de outro workspace ou inexistente é P0002, também para o viewer (antes do 42501)
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  foreach v_txt in array array['w2', 'nenhum'] loop
    v_err := null;
    begin
      perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false,
        p_media_asset_id => case v_txt when 'w2' then v_png_w2 else gen_random_uuid() end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Arquivo não encontrado.' then raise exception 'FALHOU 1a (%): %', v_txt, v_err; end if;
  end loop;
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false, p_media_asset_id => v_png_w2);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_err is distinct from 'P0002 Arquivo não encontrado.' then raise exception 'FALHOU 1b: viewer %', v_err; end if;
  v_err := null;
  set local role authenticated;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false, p_media_asset_id => v_png);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then raise exception 'FALHOU 1c: %', v_err; end if;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;

  -- 2) create: 22023 com o texto exato (não enviado; tipo; tamanho; legenda de 1025; texto vazio ou longo)
  set local role authenticated;
  foreach v_txt in array array['pend', 'wav', 'mov', 'jpg_big', 'mp4_big', 'pdf_big', 'legenda_png', 'legenda_pdf',
    'legenda_mp4', 'vazio', 'nulo', 'audio_longo'] loop
    v_err := null;
    begin
      perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes',
        p_text => case v_txt when 'legenda_png' then repeat('a', 1025) when 'legenda_pdf' then repeat('a', 1025)
          when 'legenda_mp4' then repeat('a', 1025) when 'vazio' then '   ' when 'nulo' then null
          when 'audio_longo' then repeat('a', 4097) else 'oi' end, p_mention_all => false,
        p_media_asset_id => case v_txt when 'pend' then v_pend when 'wav' then v_wav when 'mov' then v_mov when 'jpg_big' then v_jpg_big
          when 'mp4_big' then v_mp4_big when 'pdf_big' then v_pdf_big when 'legenda_png' then v_png
          when 'legenda_pdf' then v_pdf when 'legenda_mp4' then v_mp4 when 'audio_longo' then v_aac end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from (case
         when v_txt = 'pend' then '22023 O arquivo ainda não terminou de enviar.'
         when v_txt in ('wav', 'mov') then '22023 Use imagem PNG ou JPG, vídeo MP4, áudio AAC ou M4A, ou PDF.'
         when v_txt in ('jpg_big', 'mp4_big', 'pdf_big') then '22023 A imagem pode ter até 5 MB; vídeo, áudio e PDF, até 16 MB.'
         when v_txt like 'legenda%' then '22023 Com imagem, vídeo ou PDF, o texto pode ter até 1024 caracteres.'
         else '22023 O texto precisa ter de 1 a 4096 caracteres.' end) then
      raise exception 'FALHOU 2 (%): %', v_txt, v_err;
    end if;
  end loop;
  reset role;

  -- 3) create com mídia: legenda de 1024 aceita no teto de 5000000; vídeo de 16000000 sem texto (texto nulo); áudio com
  -- texto (media e text por grupo, @todos); áudio sem texto; PDF com legenda; áudio com 4096 de texto. Partes por tipo
  set local role authenticated;
  v_bA := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes',
    p_text => repeat('b', 1024), p_mention_all => false, p_media_asset_id => v_png);
  v_bB := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => '  ', p_mention_all => false, p_media_asset_id => v_mp4);
  v_bC := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi @todos', p_mention_all => true,
    p_media_asset_id => v_aac);
  v_bD := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => null, p_mention_all => false, p_media_asset_id => v_m4a);
  v_bE := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes',
    p_text => 'Segue o PDF @Todos', p_mention_all => true, p_media_asset_id => v_pdf);
  v_bF := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => repeat('c', 4096), p_mention_all => false,
    p_media_asset_id => v_aac);
  v_bG := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'some', p_mention_all => false, p_media_asset_id => v_png2);
  v_bH := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'cresce', p_mention_all => false, p_media_asset_id => v_png3);
  reset role;
  if (select count(*) from manywolf.wa_group_broadcasts b
      where b.id = v_bA and b.media_asset_id = v_png and char_length(b.text) = 1024 and not b.mention_all
        and b.revision = 1 and b.status = 'scheduled') <> 1
     or (select count(*) from manywolf.wa_group_broadcasts b
         where b.id = v_bB and b.media_asset_id = v_mp4 and b.text is null and not b.mention_all) <> 1
     or (select count(*) from manywolf.wa_group_broadcasts b
         where b.id = v_bC and b.text = 'Oi @todos' and b.mention_all) <> 1
     or (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_bD and b.text is null) <> 1
     or (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_bE and b.mention_all) <> 1
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bA) is distinct from '1:media,2:media'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bB) is distinct from '1:media'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bC)
        is distinct from '1:media,1:text,2:media,2:text'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bD) is distinct from '1:media'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bE) is distinct from '1:media,2:media'
     or (select string_agg(s.position || ':' || s.part, ',' order by s.position, s.part)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bF) is distinct from '1:media,1:text' then
    raise exception 'FALHOU 3: disparos com mídia e partes por tipo';
  end if;
  -- o banco recusa texto nulo sem mídia mesmo fora das RPCs (check)
  v_err := null;
  begin
    update manywolf.wa_group_broadcasts b set text = null, media_asset_id = null where b.id = v_bA;
  exception when others then v_err := sqlstate;
  end;
  if v_err is distinct from '23514' then raise exception 'FALHOU 3b: check de texto sem mídia %', v_err; end if;

  -- 4) claim (gate open): áudio com texto sai media e depois text, com a mídia no retorno; texto sozinho sai sem mídia
  perform manywolf.set_wa_group_send_gate('open');
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w1, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bC;
  update manywolf.wa_accounts a set group_send_next_at = null, group_send_day = null, group_send_count = 0
  where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g1
     or jsonb_array_length(v_res->'parts') <> 2
     or (v_res->'parts')->0->>'part' <> 'media' or (v_res->'parts')->1->>'part' <> 'text'
     or v_res->>'text' <> 'Oi @todos' or (v_res->>'mention_all')::boolean is not true
     or v_res->'media' is distinct from jsonb_build_object('type', 'audio', 'mime', 'audio/aac', 'file_name', 'audio.aac',
          'bucket', 'mw-flow-assets', 'path', v_w1::text || '/' || v_aac::text || '.aac')
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 2 then
    raise exception 'FALHOU 4a: claim com áudio e texto %', v_res;
  end if;
  v_txt := manywolf.apply_wa_group_send_outcome(((v_res->'parts')->0->>'send_id')::bigint,
    (v_res->>'attempt_token')::uuid, 'sent', 'M1', null, null);
  v_txt := manywolf.apply_wa_group_send_outcome(((v_res->'parts')->1->>'send_id')::bigint,
    (v_res->>'attempt_token')::uuid, 'sent', 'M2', null, null);
  set local role authenticated;
  v_txt := manywolf.cancel_wa_group_broadcast(v_bC);
  v_bT := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'só texto', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bT;
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or v_res->'media' <> 'null'::jsonb or jsonb_array_length(v_res->'parts') <> 1
     or (v_res->'parts')->0->>'part' <> 'text' or v_res->>'text' <> 'só texto' then
    raise exception 'FALHOU 4b: claim só de texto %', v_res;
  end if;
  v_txt := manywolf.apply_wa_group_send_outcome(((v_res->'parts')->0->>'send_id')::bigint,
    (v_res->>'attempt_token')::uuid, 'sent', 'T1', null, null);
  if (select b.status from manywolf.wa_group_broadcasts b where b.id = v_bT) <> 'done' then
    raise exception 'FALHOU 4b: disparo só de texto não terminou';
  end if;

  -- 5) arquivo que sumiu, ou que passou do tamanho do WhatsApp, pausa o disparo (media_invalid) sem marcar nada
  delete from manywolf.flow_assets a where a.id = v_png2;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bG;
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'empty'
     or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bG)
        is distinct from 'paused:media_invalid'
     or exists (select 1 from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bG and s.status <> 'pending')
  then
    raise exception 'FALHOU 5a: arquivo sumido %', v_res;
  end if;
  update manywolf.flow_assets a set size_bytes = 6000000 where a.id = v_png3;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bH;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'empty'
     or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bH)
        is distinct from 'paused:media_invalid'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 3 then
    raise exception 'FALHOU 5b: arquivo acima do tamanho %', v_res;
  end if;

  -- 6) failed media_invalid pausa o disparo; o outro grupo continua pending
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bE;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or v_res->'media'->>'type' <> 'document' or v_res->>'text' <> 'Segue o PDF @Todos'
     or jsonb_array_length(v_res->'parts') <> 1 then
    raise exception 'FALHOU 6a: claim do PDF %', v_res;
  end if;
  v_txt := manywolf.apply_wa_group_send_outcome(((v_res->'parts')->0->>'send_id')::bigint,
    (v_res->>'attempt_token')::uuid, 'failed', null, 'media_invalid', 'HTTP 400');
  if v_txt <> 'failed'
     or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bE)
        is distinct from 'paused:media_invalid'
     or (select string_agg(s.position || ':' || s.status, ',' order by s.position)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bE) is distinct from '1:failed,2:pending' then
    raise exception 'FALHOU 6b: failed media_invalid %', v_txt;
  end if;

  -- 7) update: P0002 (disparo, grupo e arquivo de fora) → 42501 → estados e parte que saiu (22023) → revisão (40001)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, group_count)
  values (v_w2, v_x, v_phone2, now() + interval '10 minutes', 'outro', 1) returning id into v_bw2;
  set local role authenticated;
  v_bU := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'editar', p_mention_all => false);
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  foreach v_txt in array array['disparo', 'grupo', 'arquivo'] loop
    v_err := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => case v_txt when 'disparo' then v_bw2 else v_bU end, p_expected_revision => 1,
        p_group_ids => case v_txt when 'grupo' then array[v_gx] else array[v_g1] end, p_scheduled_at => now() + interval '10 minutes', p_text => 'x', p_mention_all => false,
        p_media_asset_id => case v_txt when 'arquivo' then v_png_w2 end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from (case v_txt when 'disparo' then 'P0002 Disparo não encontrado.'
         when 'grupo' then 'P0002 Grupo não encontrado.' else 'P0002 Arquivo não encontrado.' end) then
      raise exception 'FALHOU 7a (%): %', v_txt, v_err;
    end if;
  end loop;
  reset role;
  foreach v_txt in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    v_err := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 1, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'x', p_mention_all => false);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    reset role;
    if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then
      raise exception 'FALHOU 7b (%): %', v_txt, v_err;
    end if;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  -- revisão: a lida (1) passa e devolve 2; a mesma de novo é conflito
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 2, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'x', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from v_conflito || ' O disparo foi alterado por outra pessoa. Recarregue.' then
    raise exception 'FALHOU 7c: revisão errada %', v_err;
  end if;
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 1, p_group_ids => array[v_g2, v_g1], p_scheduled_at => now() + interval '3 hours', p_text => 'Nova @TODOS', p_mention_all => true,
    p_media_asset_id => v_png);
  reset role;
  if v_n <> 2
     or (select count(*) from manywolf.wa_group_broadcasts b
         where b.id = v_bU and b.revision = 2 and b.text = 'Nova @TODOS' and b.mention_all and b.media_asset_id = v_png
           and b.group_count = 2 and b.scheduled_at = now() + interval '3 hours' and b.status = 'scheduled') <> 1
     or (select string_agg(s.position || ':' || s.part || ':' || s.status || ':' || (s.group_id = v_g2)::text, ','
                           order by s.position)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bU)
        is distinct from '1:media:pending:true,2:media:pending:false' then
    raise exception 'FALHOU 7d: update %', v_n;
  end if;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 1, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'x', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from v_conflito || ' O disparo foi alterado por outra pessoa. Recarregue.' then
    raise exception 'FALHOU 7e: revisão velha %', v_err;
  end if;
  -- as regras da create valem na update (arquivo, legenda, texto vazio sem mídia, grupos, horário)
  foreach v_txt in array array['wav', 'legenda', 'vazio', 'repetido', 'cedo', 'pend'] loop
    v_err := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 2,
        p_group_ids => case v_txt when 'repetido' then array[v_g1, v_g1] else array[v_g1] end,
        p_scheduled_at => case v_txt when 'cedo' then now() + interval '1 minute' else now() + interval '10 minutes' end,
        p_text => case v_txt when 'legenda' then repeat('a', 1025) when 'vazio' then '' else 'x' end, p_mention_all => false,
        p_media_asset_id => case v_txt when 'wav' then v_wav when 'legenda' then v_mp4 when 'pend' then v_pend end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from (case v_txt
         when 'wav' then '22023 Use imagem PNG ou JPG, vídeo MP4, áudio AAC ou M4A, ou PDF.'
         when 'legenda' then '22023 Com imagem, vídeo ou PDF, o texto pode ter até 1024 caracteres.'
         when 'vazio' then '22023 O texto precisa ter de 1 a 4096 caracteres.'
         when 'repetido' then '22023 Grupo repetido no disparo.'
         when 'cedo' then '22023 O horário precisa ser de 2 minutos a 60 dias a partir de agora.'
         else '22023 O arquivo ainda não terminou de enviar.' end) then
      raise exception 'FALHOU 7f (%): %', v_txt, v_err;
    end if;
  end loop;
  -- de volta a só texto: partes text, sem arquivo
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 2, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'texto', p_mention_all => false, p_media_asset_id => null);
  reset role;
  if v_n <> 3 or (select string_agg(s.position || ':' || s.part, ',' order by s.position)
                  from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bU) is distinct from '1:text,2:text'
     or (select b.media_asset_id from manywolf.wa_group_broadcasts b where b.id = v_bU) is not null then
    raise exception 'FALHOU 7g: volta a texto %', v_n;
  end if;
  -- estados recusados: sending, done, failed e canceled
  foreach v_txt in array array['sending', 'done', 'failed', 'canceled'] loop
    update manywolf.wa_group_broadcasts b set status = v_txt, pause_reason = null,
      failed_reason = case when v_txt = 'failed' then 'late' end where b.id = v_bU;
    set local role authenticated;
    v_err := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bU, p_expected_revision => 3, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'x', p_mention_all => false);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    reset role;
    if v_err is distinct from '22023 Só dá para editar disparo agendado ou pausado.' then
      raise exception 'FALHOU 7h (%): %', v_txt, v_err;
    end if;
  end loop;
  -- pausado com parte em sending, sent ou unknown: recusado
  set local role authenticated;
  v_bS := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'saiu', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'user', started_at = now()
  where b.id = v_bS;
  foreach v_txt in array array['sending', 'sent', 'unknown'] loop
    update manywolf.wa_group_broadcast_sends s set status = v_txt,
      error_code = case when v_txt = 'unknown' then 'not_confirmed' end
    where s.broadcast_id = v_bS and s.position = 1;
    set local role authenticated;
    v_err := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bS, p_expected_revision => 1, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'x', p_mention_all => false);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    reset role;
    if v_err is distinct from '22023 O disparo já começou a enviar e não pode mais ser editado.' then
      raise exception 'FALHOU 7i (%): %', v_txt, v_err;
    end if;
  end loop;
  -- pausado por mídia recusada (parte failed, nada saiu): troca o arquivo, continua pausado, started_at zerado, e o
  -- resume volta a scheduled
  set local role authenticated;
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bE, p_expected_revision => 1, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '1 hour', p_text => 'Agora em imagem', p_mention_all => false,
    p_media_asset_id => v_png);
  reset role;
  if v_n <> 2
     or (select b.status || ':' || b.pause_reason || ':' || (b.started_at is null)::text
         from manywolf.wa_group_broadcasts b where b.id = v_bE) is distinct from 'paused:media_invalid:true'
     or (select string_agg(s.position || ':' || s.part || ':' || s.status, ',' order by s.position)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bE)
        is distinct from '1:media:pending,2:media:pending' then
    raise exception 'FALHOU 7j: update do pausado por mídia %', v_n;
  end if;
  set local role authenticated;
  v_txt := manywolf.resume_wa_group_broadcast(v_bE);
  reset role;
  if v_txt <> 'scheduled' then raise exception 'FALHOU 7j: resume depois da edição %', v_txt; end if;
  -- pausado pelo usuário depois de começar, sem nada saído: editável, continua pausado
  set local role authenticated;
  v_bP := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'pausado', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'user', started_at = now()
  where b.id = v_bP;
  set local role authenticated;
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bP, p_expected_revision => 1, p_group_ids => array[v_g2], p_scheduled_at => now() + interval '20 minutes', p_text => 'pausado 2', p_mention_all => false);
  reset role;
  if v_n <> 2 or (select b.status || ':' || (b.started_at is null)::text from manywolf.wa_group_broadcasts b
                  where b.id = v_bP) is distinct from 'paused:true' then
    raise exception 'FALHOU 7k: update do pausado pelo usuário %', v_n;
  end if;
  -- limpa os vivos que não entram no release
  set local role authenticated;
  foreach v_txt in array array[v_bA, v_bB, v_bD, v_bE, v_bF, v_bG, v_bH, v_bS, v_bP]::text[] loop
    perform manywolf.cancel_wa_group_broadcast(v_txt::uuid);
  end loop;
  reset role;

  -- 8) release: dono do token; volta a pending; teto descontado; intervalo que não volta; 429 com +5 min; teto de
  -- outro dia não descontado; pausas; cancelado no meio; parte que já não está em sending
  v_today := (now() at time zone (select w.timezone from manywolf.workspaces w where w.id = v_w1))::date;
  set local role authenticated;
  v_bR1 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'r1', p_mention_all => false);
  v_bR2 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '20 minutes', p_text => 'r2', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id in (v_bR1, v_bR2);
  update manywolf.wa_accounts a set group_send_next_at = null, group_send_day = v_today, group_send_count = 10
  where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  v_t := (v_res->>'next_at')::timestamptz;
  if v_res->>'result' <> 'claimed' or (v_res->>'broadcast_id')::uuid <> v_bR1
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 11 then
    raise exception 'FALHOU 8a: claim %', v_res;
  end if;
  v_txt := manywolf.release_wa_group_send(v_send, gen_random_uuid(), 'retry');
  if v_txt <> 'not_owner' then raise exception 'FALHOU 8b: token errado %', v_txt; end if;
  v_err := null;
  begin
    perform manywolf.release_wa_group_send(v_send, v_attempt, 'outro');
  exception when others then v_err := sqlstate;
  end;
  if v_err is distinct from '22023' then raise exception 'FALHOU 8c: motivo fora da lista %', v_err; end if;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'retry');
  if v_txt <> 'released'
     or (select s.status || ':' || (s.attempt_token is null)::text || ':' || (s.sending_at is null)::text
         from manywolf.wa_group_broadcast_sends s where s.id = v_send) is distinct from 'pending:true:true'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 10
     or (select a.group_send_next_at from manywolf.wa_accounts a where a.id = v_a) is distinct from v_t
     or (select b.status from manywolf.wa_group_broadcasts b where b.id = v_bR1) <> 'sending' then
    raise exception 'FALHOU 8d: retry %', v_txt;
  end if;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'retry');
  if v_txt <> 'not_owner' then raise exception 'FALHOU 8e: release repetido %', v_txt; end if;
  -- antes do intervalo o claim espera (o release não liberou o intervalo)
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'wait' then raise exception 'FALHOU 8f: intervalo furado %', v_res; end if;
  -- 429: next_at vai a agora + 5 min
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'rate_limited');
  if v_txt <> 'released'
     or (select a.group_send_next_at from manywolf.wa_accounts a where a.id = v_a)
        is distinct from now() + interval '5 minutes'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 10 then
    raise exception 'FALHOU 8g: 429 %', v_txt;
  end if;
  -- 429 com o próximo envio já mais longe que 5 min: não volta
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  update manywolf.wa_accounts a set group_send_next_at = now() + interval '10 minutes' where a.id = v_a;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'rate_limited');
  if v_txt <> 'released'
     or (select a.group_send_next_at from manywolf.wa_accounts a where a.id = v_a)
        is distinct from now() + interval '10 minutes' then
    raise exception 'FALHOU 8h: 429 puxou o intervalo para trás %', v_txt;
  end if;
  -- claim contado em outro dia: o release não desconta do dia de hoje
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  update manywolf.wa_group_broadcast_sends s set sending_at = now() - interval '1 day' where s.id = v_send;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'retry');
  if v_txt <> 'released' or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 11 then
    raise exception 'FALHOU 8i: teto de outro dia descontado %', v_txt;
  end if;
  -- account_disconnected pausa os disparos sending da conta (r1 e r2)
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'account_disconnected');
  if v_txt <> 'released'
     or (select string_agg(b.status || ':' || b.pause_reason, ',' order by b.scheduled_at)
         from manywolf.wa_group_broadcasts b where b.id in (v_bR1, v_bR2))
        is distinct from 'paused:account_disconnected,paused:account_disconnected'
     or (select s.status from manywolf.wa_group_broadcast_sends s where s.id = v_send) <> 'pending' then
    raise exception 'FALHOU 8j: account_disconnected %', v_txt;
  end if;
  -- provider_error pausa só o disparo da parte
  update manywolf.wa_group_broadcasts b set status = 'sending', pause_reason = null where b.id = v_bR1;
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'provider_error');
  if v_txt <> 'released'
     or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bR1)
        is distinct from 'paused:provider_error'
     or (select b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_bR2) <> 'account_disconnected' then
    raise exception 'FALHOU 8k: provider_error %', v_txt;
  end if;
  -- cancelado no meio: a parte devolvida vira canceled
  update manywolf.wa_group_broadcasts b set status = 'sending', pause_reason = null where b.id = v_bR1;
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  set local role authenticated;
  v_txt := manywolf.cancel_wa_group_broadcast(v_bR1);
  reset role;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'retry');
  if v_txt <> 'canceled'
     or (select s.status || ':' || s.error_code from manywolf.wa_group_broadcast_sends s where s.id = v_send)
        is distinct from 'canceled:canceled'
     or exists (select 1 from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bR1 and s.status <> 'canceled')
  then
    raise exception 'FALHOU 8l: cancelado no meio %', v_txt;
  end if;
  -- parte que a varredura já passou a unknown: not_owner, nunca volta a pending
  set local role authenticated;
  v_bR3 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '5 minutes', p_text => 'r3', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bR3;
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  v_attempt := (v_res->>'attempt_token')::uuid;
  if (v_res->>'broadcast_id')::uuid <> v_bR3 then raise exception 'FALHOU 8m: claim de r3 %', v_res; end if;
  update manywolf.wa_group_broadcast_sends s set status = 'unknown', error_code = 'not_confirmed' where s.id = v_send;
  v_txt := manywolf.release_wa_group_send(v_send, v_attempt, 'retry');
  if v_txt <> 'not_owner'
     or (select s.status from manywolf.wa_group_broadcast_sends s where s.id = v_send) <> 'unknown' then
    raise exception 'FALHOU 8m: unknown voltou %', v_txt;
  end if;

  -- 9) ordem das travas no código (workspace → conta → disparo → envios → grupos): as marcas "-- trava N:" em ordem
  foreach v_fn in array array['create_wa_group_broadcast', 'update_wa_group_broadcast', 'claim_wa_group_send',
    'apply_wa_group_send_outcome', 'release_wa_group_send'] loop
    select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = v_fn;
    v_prev := 0;
    v_n := 0;
    for i in 1..5 loop
      v_pos := position('-- trava ' || i || ':' in v_src);
      continue when v_pos = 0;
      if v_pos < v_prev then raise exception 'FALHOU 9: % com a trava % fora de ordem', v_fn, i; end if;
      v_prev := v_pos;
      v_n := v_n + 1;
    end loop;
    if v_n < 2 or position('-- trava 2:' in v_src) = 0 then raise exception 'FALHOU 9: % sem as travas', v_fn; end if;
  end loop;

  -- 10) permissões: uma create só; front para authenticated; release só service_role; as internas para ninguém;
  -- colunas novas visíveis ao membro
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'create_wa_group_broadcast') <> 1
     or not has_function_privilege('authenticated',
       'manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)',
       'execute')
     or not has_function_privilege('authenticated',
       'manywolf.update_wa_group_broadcast(uuid, integer, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.update_wa_group_broadcast(uuid, integer, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)',
       'execute')
     or not has_function_privilege('service_role', 'manywolf.release_wa_group_send(bigint, uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.release_wa_group_send(bigint, uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.release_wa_group_send(bigint, uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role',
       'manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_media_type(text, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_media_type(text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_media_problem(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_media_problem(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_media_check(uuid, uuid, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_media_check(uuid, uuid, text)', 'execute')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'media_asset_id', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'revision', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'created_by_email', 'SELECT')
     or has_table_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'UPDATE') then
    raise exception 'FALHOU 10: permissões';
  end if;

  raise exception 'OK: B4.2e2: create com arquivo de fora ou inexistente P0002 (também para o viewer, antes do 42501); 22023 com o texto exato para não enviado, wav e mov, jpg de 5000001, mp4 e pdf de 16000001, legenda de 1025 (png, pdf e mp4), texto vazio ou nulo sem mídia e áudio com 4097; aceitos png de 5000000 com legenda de 1024, mp4 de 16000000 sem texto, áudio com e sem texto, áudio com 4096, pdf; partes por tipo e check de texto sem mídia; claim com media antes de text e a mídia no retorno, texto sozinho sem mídia; arquivo sumido e acima do tamanho pausam media_invalid sem marcar; failed media_invalid pausa; update com P0002 (disparo, grupo e arquivo de fora), 42501, revisão em conflito (40001), regras da create, estados sending, done, failed e canceled recusados, parte em sending, sent ou unknown recusada, pausado por mídia e pelo usuário editáveis com started_at zerado; release com token, motivo fora da lista, pending, teto descontado, intervalo mantido, 429 com +5 min e sem voltar, teto de outro dia, account_disconnected, provider_error, cancelado no meio e unknown; ordem das travas; permissões (rollback proposital)';
end
$$;
