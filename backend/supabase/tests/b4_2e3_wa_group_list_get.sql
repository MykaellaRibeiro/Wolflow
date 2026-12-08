-- Disparo em grupo, parte 3 (B4.2e3, 20261113120000). Antes dela: PENDENTE. Depois: list e get para cada papel só no
-- próprio workspace (P0002 fora dele, inexistente e nulo); colunas proibidas fora do alcance (select *, coluna direta,
-- iscas na lista e no detalhe); paginação sem repetir nem pular com created_at igual; filtros e erros com o texto
-- exato; status do grupo pelas partes e as contagens; aviso de pausado uma vez por pausa, pelo caminho real (claim) e
-- por motivo, com o texto exato, nenhum para a pausa do usuário nem para outro workspace; Realtime (publicação e
-- REPLICA IDENTITY) e permissões. Cada chamada num comando e a leitura no seguinte (o subselect do mesmo comando lê o
-- snapshot de antes da chamada). O usuário é um que já existe em auth.users. Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  -- telefones de fixture obviamente fictícios (DDD 00 não existe), sorteados até não existirem em wa_accounts
  v_phone text;
  v_phone2 text;
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a uuid; v_x uuid;
  v_g1 uuid; v_g2 uuid; v_g3 uuid; v_gx uuid;
  v_png uuid := gen_random_uuid();
  v_aac uuid := gen_random_uuid();
  v_b uuid[] := '{}';
  v_b1 uuid; v_b2 uuid; v_b3 uuid; v_b4 uuid; v_bw2 uuid;
  v_id uuid;
  v_isca_token uuid := gen_random_uuid();
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_res jsonb;
  v_rows jsonb;
  v_expected uuid[];
  v_seen uuid[] := '{}';
  v_page uuid[];
  v_cur_at timestamptz;
  v_cur_id uuid;
  v_txt text;
  v_err text;
  v_n int;
  v_body text;
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts') then
    raise exception 'PENDENTE: lista, detalhe e aviso de pausado do disparo em grupo ainda não aplicados (antes da 20261113120000)';
  end if;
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

  -- 0) w1 (o usuário é admin; fuso de São Paulo) com a conta A, 3 grupos e 2 arquivos; w2 (sem o usuário) com a conta
  -- X, o grupo GX e um disparo
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Sao_Paulo') returning id into v_w1;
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
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '3@g.us', 'MW teste 3', true, false, false) returning id into v_g3;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_x, v_tag || 'x@g.us', 'MW teste X', true) returning id into v_gx;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  select x.id, v_w1, x.kind, x.mime, 1000, md5(random()::text) || md5(random()::text), x.name,
    v_w1::text || '/' || x.id::text || '.' || manywolf.flow_asset_ext(x.kind, x.mime), v_user, now()
  from (values (v_png, 'image', 'image/png', 'foto.png'), (v_aac, 'audio', 'audio/aac', 'audio.aac'))
    x(id, kind, mime, name);
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, group_count)
  values (v_w2, v_x, v_phone2, now() + interval '10 minutes', 'outro', 1) returning id into v_bw2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_w2, v_bw2, v_gx, 'text', 1);

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) 7 disparos em w1 (no mesmo comando de transação: created_at igual em todos): b1 com imagem em 3 grupos, b2 com
  -- áudio e texto em 2 grupos, b3 a b7 só texto
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_b1 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2, v_g3], p_scheduled_at => now() + interval '10 minutes',
    p_text => 'legenda', p_mention_all => false, p_media_asset_id => v_png);
  v_b2 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'áudio', p_mention_all => false,
    p_media_asset_id => v_aac);
  v_b3 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'três', p_mention_all => false);
  v_b4 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'quatro', p_mention_all => false);
  for i in 5..7 loop
    v_id := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'mais ' || i, p_mention_all => false);
  end loop;
  reset role;
  -- b1 em envio: g1 sent (com o id da Evolution de isca), g2 failed not_member (com o detalhe de isca), g3 sending (com o
  -- token de isca); b2: g1 com a mídia sent e o texto pending, g2 pending
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_b1;
  update manywolf.wa_group_broadcast_sends s set status = 'sent', sent_at = now(), provider_message_id = 'ISCA-PMID'
  where s.broadcast_id = v_b1 and s.group_id = v_g1;
  update manywolf.wa_group_broadcast_sends s set status = 'failed', error_code = 'not_member', error_detail = 'ISCA-DETALHE'
  where s.broadcast_id = v_b1 and s.group_id = v_g2;
  update manywolf.wa_group_broadcast_sends s set status = 'sending', sending_at = now(), attempt_token = v_isca_token
  where s.broadcast_id = v_b1 and s.group_id = v_g3;
  update manywolf.wa_group_broadcast_sends s set status = 'sent', sent_at = now(), provider_message_id = 'ISCA-PMID2'
  where s.broadcast_id = v_b2 and s.group_id = v_g1 and s.part = 'media';

  -- 2) cada papel lê só o próprio workspace: a lista e a leitura direta pela RLS trazem os 7 de w1 (nunca o de w2); o
  -- detalhe abre
  foreach v_txt in array array['admin', 'editor', 'agent', 'viewer'] loop
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    select count(*)::int, count(*) filter (where l.id = v_bw2)::int into v_n, i
    from manywolf.list_wa_group_broadcasts(v_w1, null, 100) l;
    if v_n <> 7 or i <> 0 then raise exception 'FALHOU 2a (%): lista com % linhas', v_txt, v_n; end if;
    -- B4.2e3b: o usuário é real (:43) e a RLS também mostra os workspaces reais dele; a contagem fica restrita a w1 e w2
    -- (os 7 de w1; o de w2 tem de sumir pela RLS)
    select count(*)::int into v_n from manywolf.wa_group_broadcasts b where b.workspace_id in (v_w1, v_w2);
    if v_n <> 7 then raise exception 'FALHOU 2b (%): RLS com % linhas', v_txt, v_n; end if;
    select count(*)::int into v_n from manywolf.wa_group_broadcast_sends s where s.workspace_id in (v_w1, v_w2);
    if v_n <> 12 then raise exception 'FALHOU 2c (%): RLS dos envios com % linhas', v_txt, v_n; end if;
    v_res := manywolf.get_wa_group_broadcast(v_b1);
    if (v_res->>'id')::uuid is distinct from v_b1 then raise exception 'FALHOU 2d (%): get %', v_txt, v_res; end if;
    reset role;
  end loop;

  -- 3) fora do workspace, inexistente e nulo: P0002 com o texto exato
  set local role authenticated;
  foreach v_txt in array array['w2', 'nulo'] loop
    v_err := null;
    begin
      perform manywolf.list_wa_group_broadcasts(case v_txt when 'w2' then v_w2 end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Workspace não encontrado.' then raise exception 'FALHOU 3a (%): %', v_txt, v_err; end if;
  end loop;
  foreach v_txt in array array['w2', 'inexistente', 'nulo'] loop
    v_err := null;
    begin
      perform manywolf.get_wa_group_broadcast(case v_txt when 'w2' then v_bw2 when 'inexistente' then gen_random_uuid() end);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Disparo não encontrado.' then raise exception 'FALHOU 3b (%): %', v_txt, v_err; end if;
  end loop;
  reset role;

  -- 4) colunas proibidas: select * e coluna direta dão 42501; a lista e o detalhe não levam token, id da Evolution,
  -- detalhe técnico, e-mail de quem criou, jid nem path (iscas)
  set local role authenticated;
  foreach v_txt in array array['b *', 'b created_by_email', 's *', 's attempt_token', 's error_detail',
    's provider_message_id'] loop
    v_err := null;
    begin
      execute format('select %s from manywolf.%s limit 1', split_part(v_txt, ' ', 2),
        case left(v_txt, 1) when 'b' then 'wa_group_broadcasts' else 'wa_group_broadcast_sends' end);
    exception when others then v_err := sqlstate;
    end;
    if v_err is distinct from '42501' then raise exception 'FALHOU 4a (%): %', v_txt, v_err; end if;
  end loop;
  v_res := manywolf.get_wa_group_broadcast(v_b1);
  select jsonb_agg(to_jsonb(l)) into v_rows from manywolf.list_wa_group_broadcasts(v_w1, null, 100) l;
  reset role;
  foreach v_txt in array array['ISCA', v_isca_token::text, 'attempt_token', 'error_detail', 'provider_message_id',
    'created_by_email', 'group_jid', v_tag, 'sender_phone', v_phone, v_w1::text || '/'] loop
    if position(v_txt in v_res::text) > 0 or position(v_txt in v_rows::text) > 0 then
      raise exception 'FALHOU 4b: "%" na lista ou no detalhe', v_txt;
    end if;
  end loop;

  -- 5) paginação de 3 em 3 pelo cursor (created_at, id): 3, 3, 1 e 0, na ordem created_at desc e id desc, sem repetir
  -- nem pular (os 7 têm o mesmo created_at)
  select array_agg(b.id order by b.created_at desc, b.id desc) into v_expected
  from manywolf.wa_group_broadcasts b where b.workspace_id = v_w1;
  set local role authenticated;
  for i in 1..4 loop
    select array_agg(l.id order by l.created_at desc, l.id desc) into v_page
    from manywolf.list_wa_group_broadcasts(v_w1, null, 3, v_cur_at, v_cur_id) l;
    v_page := coalesce(v_page, '{}');
    if v_page is distinct from coalesce(v_expected[(i - 1) * 3 + 1:least(i * 3, 7)], '{}') then
      raise exception 'FALHOU 5a: página % = %', i, v_page;
    end if;
    v_seen := v_seen || v_page;
    select l.created_at, l.id into v_cur_at, v_cur_id
    from manywolf.list_wa_group_broadcasts(v_w1, null, 3, v_cur_at, v_cur_id) l
    order by l.created_at, l.id limit 1;
  end loop;
  if cardinality(v_seen) <> 7 or (select count(distinct x) from unnest(v_seen) x) <> 7 then
    raise exception 'FALHOU 5b: % ids vistos', cardinality(v_seen);
  end if;
  -- filtro de status
  select count(*)::int into v_n from manywolf.list_wa_group_broadcasts(v_w1, array['sending']) l where l.id = v_b1;
  select count(*)::int into i from manywolf.list_wa_group_broadcasts(v_w1, array['sending']);
  if v_n <> 1 or i <> 1 then raise exception 'FALHOU 5c: filtro sending % %', v_n, i; end if;
  select count(*)::int into i from manywolf.list_wa_group_broadcasts(v_w1, array['paused', 'done']);
  if i <> 0 then raise exception 'FALHOU 5d: filtro paused e done %', i; end if;
  -- erros de página, filtro e cursor
  foreach v_txt in array array['limite0', 'limite101', 'limitenulo', 'status_x', 'status_vazio', 'status_nulo',
    'cursor_meio'] loop
    v_err := null;
    begin
      perform manywolf.list_wa_group_broadcasts(v_w1,
        case v_txt when 'status_x' then array['x'] when 'status_vazio' then '{}'::text[]
          when 'status_nulo' then array[null::text] end,
        case v_txt when 'limite0' then 0 when 'limite101' then 101 when 'limitenulo' then null else 50 end,
        case v_txt when 'cursor_meio' then now() end, null);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from (case
         when v_txt like 'limite%' then '22023 Escolha de 1 a 100 disparos por página.'
         when v_txt like 'status%' then '22023 Filtro de status inválido.'
         else '22023 Cursor da página inválido.' end) then
      raise exception 'FALHOU 5e (%): %', v_txt, v_err;
    end if;
  end loop;
  reset role;

  -- 6) status do grupo pelas partes e contagens; detalhe com grupos na ordem, partes com media antes de text e o arquivo
  -- sem path
  select to_jsonb(l) into v_res from manywolf.list_wa_group_broadcasts(v_w1, null, 100) l where l.id = v_b1;
  if (v_res->>'groups_sent')::int <> 1 or (v_res->>'groups_failed')::int <> 1 or (v_res->>'groups_sending')::int <> 1
     or (v_res->>'groups_pending')::int <> 0 or v_res->>'media_type' <> 'image' or v_res->>'media_name' <> 'foto.png'
     or (v_res->>'revision')::int <> 1 or v_res->>'status' <> 'sending' then
    raise exception 'FALHOU 6a: linha de b1 %', v_res;
  end if;
  select to_jsonb(l) into v_res from manywolf.list_wa_group_broadcasts(v_w1, null, 100) l where l.id = v_b2;
  if (v_res->>'groups_pending')::int <> 2 or (v_res->>'groups_sent')::int <> 0 or v_res->>'media_type' <> 'audio' then
    raise exception 'FALHOU 6b: linha de b2 %', v_res;
  end if;
  set local role authenticated;
  v_res := manywolf.get_wa_group_broadcast(v_b1);
  reset role;
  if jsonb_array_length(v_res->'groups') <> 3
     or (select string_agg(g->>'position' || ':' || (g->>'group_id' = v_g1::text or g->>'group_id' = v_g2::text
           or g->>'group_id' = v_g3::text)::text || ':' || (g->>'status'), ',' order by (g->>'position')::int)
         from jsonb_array_elements(v_res->'groups') g) <> '1:true:sent,2:true:failed,3:true:sending'
     or v_res->'groups'->0->>'group_id' <> v_g1::text or v_res->'groups'->0->>'subject' <> 'MW teste 1'
     or v_res->'groups'->1->'parts'->0->>'error_code' <> 'not_member'
     or v_res->'media' is distinct from jsonb_build_object('asset_id', v_png, 'type', 'image', 'mime', 'image/png',
          'name', 'foto.png', 'size_bytes', 1000)
     or v_res->>'text' <> 'legenda' then
    raise exception 'FALHOU 6c: detalhe de b1 %', v_res;
  end if;
  set local role authenticated;
  v_res := manywolf.get_wa_group_broadcast(v_b2);
  reset role;
  if v_res->'groups'->0->>'status' <> 'pending'
     or (select string_agg(p->>'part' || ':' || (p->>'status'), ',') from jsonb_array_elements(v_res->'groups'->0->'parts') p)
        <> 'media:sent,text:pending' then
    raise exception 'FALHOU 6d: detalhe de b2 %', v_res;
  end if;
  set local role authenticated;
  v_res := manywolf.get_wa_group_broadcast(v_b3);
  reset role;
  if v_res->'media' <> 'null'::jsonb or v_res->'groups'->0->>'status' <> 'pending' then
    raise exception 'FALHOU 6e: detalhe só de texto %', v_res;
  end if;

  -- 7) aviso de pausado. Caminho real: b3 em envio (agendado para 20/10 12:30 UTC, 09:30 em São Paulo) e a conta
  -- desconectada; o claim pausa (account_disconnected) e sai 1 aviso do workspace com o texto exato. b1 fica pausado
  -- pelo usuário antes (sem aviso)
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'user' where b.id = v_b1;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now(),
    scheduled_at = '2026-10-20 12:30:00+00' where b.id = v_b3;
  perform manywolf.set_wa_group_send_gate('open');
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w1, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_body := 'O disparo em grupo de 20/10 às 09:30 foi pausado porque o número de WhatsApp desconectou. Reconecte o '
    || 'número e retome o disparo.';
  if v_res->>'result' <> 'account_disconnected'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1) <> 1
     or (select n.kind || '|' || n.body || '|' || coalesce(n.user_id::text, 'todos') || '|'
           || coalesce(n.read_at::text, 'não lido')
         from manywolf.notifications n where n.workspace_id = v_w1)
        is distinct from 'wa_group_broadcast_paused|' || v_body || '|todos|não lido' then
    raise exception 'FALHOU 7a: aviso pelo claim %', v_res;
  end if;
  -- de novo: o claim não pausa o que já está pausado; update paused → paused não avisa
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'account_disconnected',
    updated_at = now() where b.id = v_b3;
  if (select count(*) from manywolf.notifications n where n.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU 7b: aviso repetido sem pausa nova';
  end if;
  -- cada pausa nova com o seu motivo: um aviso por pausa
  update manywolf.wa_accounts a set status = 'connected' where a.id = v_a;
  foreach v_txt in array array['media_invalid', 'number_changed', 'provider_error'] loop
    update manywolf.wa_group_broadcasts b set status = 'sending', pause_reason = null where b.id = v_b3;
    update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = v_txt where b.id = v_b3;
  end loop;
  if (select string_agg(n.body, ' # ' order by n.body collate "C") from manywolf.notifications n
      where n.workspace_id = v_w1 and n.kind = 'wa_group_broadcast_paused'
        and n.body <> v_body) is distinct from
     'O disparo em grupo de 20/10 às 09:30 foi pausado porque o WhatsApp não respondeu. Retome o disparo mais tarde.'
     || ' # O disparo em grupo de 20/10 às 09:30 foi pausado porque o arquivo não pode ser enviado. Troque o arquivo e '
     || 'retome o disparo.'
     || ' # O disparo em grupo de 20/10 às 09:30 foi pausado porque o número conectado não é o mesmo do disparo. '
     || 'Conecte o número do disparo e retome.' then
    raise exception 'FALHOU 7c: textos por motivo';
  end if;
  -- pausa do usuário (pela RPC) não avisa; w2 nunca recebe
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_txt := manywolf.pause_wa_group_broadcast(v_b4);
  reset role;
  if v_txt <> 'paused' or (select count(*) from manywolf.notifications n where n.workspace_id = v_w1) <> 4
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w2) then
    raise exception 'FALHOU 7d: pausa do usuário avisou ou w2 recebeu';
  end if;

  -- 8) Realtime: wa_group_broadcasts na supabase_realtime com REPLICA IDENTITY DEFAULT; os envios fora; o trigger ligado
  if not exists (select 1 from pg_catalog.pg_publication_tables t
                 where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf'
                   and t.tablename = 'wa_group_broadcasts')
     or exists (select 1 from pg_catalog.pg_publication_tables t
                where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf'
                  and t.tablename = 'wa_group_broadcast_sends')
     or (select c.relreplident from pg_catalog.pg_class c where c.oid = 'manywolf.wa_group_broadcasts'::regclass) <> 'd'
     or (select t.tgenabled from pg_catalog.pg_trigger t
         where t.tgrelid = 'manywolf.wa_group_broadcasts'::regclass and t.tgname = 'wa_group_broadcasts_paused_notify')
        is distinct from 'O' then
    raise exception 'FALHOU 8: Realtime ou trigger';
  end if;

  -- 9) permissões: list e get para authenticated (não anon); as internas para ninguém; colunas ocultas
  if not has_function_privilege('authenticated',
       'manywolf.list_wa_group_broadcasts(uuid, text[], integer, timestamptz, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.list_wa_group_broadcasts(uuid, text[], integer, timestamptz, uuid)',
       'execute')
     or not has_function_privilege('authenticated', 'manywolf.get_wa_group_broadcast(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.get_wa_group_broadcast(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_send_rollup(text[])', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_send_rollup(text[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_broadcast_paused_notify()', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_broadcast_paused_notify()', 'execute')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'provider_message_id', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'attempt_token', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'error_detail', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'status', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'created_by_email', 'SELECT')
     or (select p.proargnames::text from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'list_wa_group_broadcasts')
        ~ '(attempt_token|error_detail|provider_message_id|created_by_email|group_jid|sender_phone|path)' then
    raise exception 'FALHOU 9: permissões';
  end if;

  raise exception 'OK: B4.2e3: admin, editor, agent e viewer leem pela lista, pela RLS e pelo detalhe só os 7 disparos do próprio workspace; lista e detalhe de fora, inexistente e nulo P0002; select * e colunas proibidas 42501, iscas fora da lista e do detalhe; paginação 3, 3, 1 e 0 com created_at igual sem repetir nem pular; filtro de status; erros de página, filtro e cursor com o texto exato; status do grupo pelas partes, contagens, grupos na ordem, media antes de text, arquivo sem path; aviso de pausado pelo claim com o texto exato, uma vez por pausa, um por motivo, nenhum para a pausa do usuário nem para outro workspace; Realtime com REPLICA IDENTITY DEFAULT e os envios fora; permissões (rollback proposital)';
end
$$;
