-- Aba Resultados do WhatsApp (B17, 20270123120000). Antes dela: PENDENTE. Depois:
-- a) tempo médio: estadias fechadas no período (p entra e sai 2 vezes: 30 e 20 min → 1500 s); a base que sai (b) fica
--    fora da média; quem ainda está (q, L, L2) e a base que ficou (c) contam à parte; o próprio número fica fora;
-- b) voto com telefone guarda quem votou e soma 1 em quem interagiu; voto só com LID pega o telefone que a
--    sincronização guardou para o mesmo jid (L2); sem telefone em lugar nenhum (L), "só LID"; voto retirado não soma;
-- c) mensagem de grupo: com a gravação desligada, nada; ligada, soma 1 por mensagem; o mesmo key.id gravado 2 vezes é
--    1 evento (store_wa_webhook_event) e processar o mesmo evento 2 vezes soma 1; grupo inativo e o próprio número não
--    contam; o nome vira o name do participante; nenhum texto vai para tabela ou RPC;
-- d) RPCs: resumo para qualquer papel; listas só para admin e editor (viewer e agent: 42501); outro workspace e grupo de
--    outro workspace: P0002; período, limite, ação e cursor fora: 22023; páginas sem repetir nem pular; o LID e o jid
--    nunca saem;
-- e) wa_group_forget_person (só admin) apaga a pessoa e zera quem votou, mantendo o hash;
-- f) retenção: 12 meses em atividade, eventos e quem saiu; nos votos zera quem votou; webhook_events da Evolution
--    processados ou ignorados com mais de 30 dias saem, o resto fica;
-- g) versões e privilégios.
-- Montagem como postgres; as RPCs como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid; v_wa1 uuid; v_wa2 uuid;
  v_inst1 text := 'mw-' || gen_random_uuid(); v_inst2 text := 'mw-' || gen_random_uuid();
  v_self text; v_self2 text;
  v_g uuid; v_gj text; v_g2 uuid; v_gj2 text; v_g3 uuid; v_gj3 text;
  v_pb text; v_pc text; v_pp text; v_pq text; v_pv text; v_pm text;
  v_lid text; v_lid2 text;
  v_s timestamptz := now() - interval '3 hours';
  v_tz text; v_from date; v_to date;
  v_b uuid; v_poll text;
  v_r jsonb; v_e text; v_id bigint; v_id2 bigint;
  v_full jsonb; v_page jsonb; v_cur text; v_seen jsonb := '[]'::jsonb; v_pages int := 0;
  v_out text := '';
  v_role text;
  v_old bigint; v_new bigint; v_pend bigint;
begin
  if not exists (select 1 from information_schema.tables
                 where table_schema = 'manywolf' and table_name = 'wa_group_activity') then
    raise exception 'PENDENTE: aba Resultados do WhatsApp ainda não aplicada (antes da 20270123120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  create function pg_temp.num() returns text language sql as $f$
    select '5599' || lpad((floor(random() * 1e9))::bigint::text, 9, '0') $f$;
  v_self := pg_temp.num(); v_self2 := pg_temp.num(); v_pb := pg_temp.num(); v_pc := pg_temp.num();
  v_pp := pg_temp.num(); v_pq := pg_temp.num(); v_pv := pg_temp.num(); v_pm := pg_temp.num();
  v_lid := '7' || lpad((floor(random() * 1e13))::bigint::text, 14, '0') || '@lid';
  v_lid2 := '8' || lpad((floor(random() * 1e13))::bigint::text, 14, '0') || '@lid';

  -- montagem: w1 (admin) com a conta, G (ativo) e G3 (inativo); w2 (sem o usuário) com G2
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', v_inst1, 'connected', v_self, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa1;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', v_inst2, 'connected', v_self2, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa2;
  v_gj := v_tag || '1@g.us'; v_gj2 := v_tag || '2@g.us'; v_gj3 := v_tag || '3@g.us';
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj, 'MW teste 1', true) returning id into v_g;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_wa2, v_gj2, 'MW teste 2', true) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj3, 'MW teste 3', false) returning id into v_g3;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_w1;
  v_from := ((now() - interval '1 day') at time zone v_tz)::date;
  v_to := (now() at time zone v_tz)::date;

  -- webhook de entrada ou saída (gravado e processado)
  create function pg_temp.hook(p_inst text, p_gj text, p_action text, p_jid text, p_at timestamptz)
  returns void language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', 'gpu:' || gen_random_uuid(), jsonb_build_object('event', 'group-participants.update',
      'instance', p_inst, 'data', jsonb_build_object('id', p_gj, 'action', p_action,
        'participants', jsonb_build_array(p_jid))), p_at)
    returning id into v_id;
    perform manywolf.ingest_wa_event(v_id);
  end
  $f$;
  -- voto (gravado e processado); devolve o resultado da ingest
  create function pg_temp.vote(p_inst text, p_poll text, p_gj text, p_hash text, p_jid text, p_phone text,
    p_name text, p_opts jsonb, p_at timestamptz) returns jsonb language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', 'vote:' || gen_random_uuid(), jsonb_build_object('event', 'poll.vote', 'instance', p_inst,
      'data', jsonb_strip_nulls(jsonb_build_object('poll_id', p_poll, 'group_jid', p_gj, 'voter_hash', p_hash,
        'voter_jid', p_jid, 'voter_phone', p_phone, 'voter_name', p_name, 'options', p_opts,
        'at', (extract(epoch from p_at) * 1000)::bigint))), p_at)
    returning id into v_id;
    return manywolf.ingest_wa_event(v_id);
  end
  $f$;
  -- envelope group.message como o mw-wa-webhook monta (com um campo a mais de texto, para provar que não vai adiante)
  create function pg_temp.msg(p_inst text, p_gj text, p_key text, p_jid text, p_phone text, p_name text)
  returns bigint language sql as $f$
    select manywolf.store_wa_webhook_event('gmsg:' || p_inst || ':' || p_key, jsonb_build_object('event',
      'group.message', 'instance', p_inst, 'data', jsonb_strip_nulls(jsonb_build_object('group_jid', p_gj,
        'sender_jid', p_jid, 'sender_phone', p_phone, 'sender_name', p_name, 'message_id', p_key,
        'text', 'SEGREDO_TEXTO_B17'))))
  $f$;

  -- a) base (b, c, o próprio número) na 1ª sincronização; depois p entra e sai 2 vezes, q e L entram, b sai; L2 entra
  -- pela sincronização com o telefone
  perform manywolf.apply_wa_group_members(v_g, v_s, jsonb_build_array(v_pb || '@s.whatsapp.net',
    v_pc || '@s.whatsapp.net', v_self || '@s.whatsapp.net'), true);
  perform manywolf.apply_wa_group_members(v_g2, v_s, jsonb_build_array(v_self2 || '@s.whatsapp.net'), true);
  perform pg_temp.hook(v_inst1, v_gj, 'add', v_pp || '@s.whatsapp.net', v_s + interval '10 minutes');
  perform pg_temp.hook(v_inst1, v_gj, 'add', v_pq || '@s.whatsapp.net', v_s + interval '20 minutes');
  perform pg_temp.hook(v_inst1, v_gj, 'add', v_lid, v_s + interval '30 minutes');
  perform pg_temp.hook(v_inst1, v_gj, 'remove', v_pp || '@s.whatsapp.net', v_s + interval '40 minutes');
  perform pg_temp.hook(v_inst1, v_gj, 'add', v_pp || '@s.whatsapp.net', v_s + interval '50 minutes');
  perform pg_temp.hook(v_inst1, v_gj, 'remove', v_pb || '@s.whatsapp.net', v_s + interval '60 minutes');
  perform pg_temp.hook(v_inst1, v_gj, 'remove', v_pp || '@s.whatsapp.net', v_s + interval '70 minutes');
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '80 minutes', jsonb_build_array(
    jsonb_build_object('id', v_lid2, 'phoneNumber', v_pm || '@s.whatsapp.net')), false);
  perform pg_temp.hook(v_inst2, v_gj2, 'add', v_pv || '@s.whatsapp.net', v_s + interval '15 minutes');

  -- b) votos numa enquete nossa em G
  v_poll := v_tag || 'POLL';
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w1, v_wa1, v_self, 'done', now(), 'Qual?', array['Opção A', 'Opção B'], 1) returning id into v_b;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w1, v_b, v_g, 'poll', 1, 'sent', now(), v_poll);
  v_r := pg_temp.vote(v_inst1, v_poll, v_gj, repeat('a', 64), v_pv || '@s.whatsapp.net', v_pv, 'Votante Um',
    '["Opção A"]', now() - interval '2 hours');
  if v_r->>'reason' is distinct from 'counted' then raise exception 'FALHOU b1: voto com telefone %', v_r; end if;
  v_r := pg_temp.vote(v_inst1, v_poll, v_gj, repeat('b', 64), v_lid2, null, 'Votante Lid', '["Opção B"]',
    now() - interval '110 minutes');
  v_r := pg_temp.vote(v_inst1, v_poll, v_gj, repeat('c', 64), v_lid, null, null, '["Opção A"]',
    now() - interval '100 minutes');
  -- retirar (opções vazias) não soma
  v_r := pg_temp.vote(v_inst1, v_poll, v_gj, repeat('a', 64), v_pv || '@s.whatsapp.net', v_pv, 'Votante Um', '[]',
    now() - interval '90 minutes');
  if v_r->>'reason' is distinct from 'removed' then raise exception 'FALHOU b2: retirar %', v_r; end if;
  select string_agg(coalesce(v.voter_phone, '-') || '/' || coalesce(v.voter_name, '-') || '/' || (v.voter_jid is not null)::text,
    ',' order by v.voter_hash) into v_e
  from manywolf.wa_group_poll_votes v where v.broadcast_id = v_b;
  if v_e is distinct from v_pv || '/Votante Um/true,-/Votante Lid/true,-/-/true' then
    raise exception 'FALHOU b3: quem votou %', v_e;
  end if;
  select string_agg(coalesce(x.phone, '-') || ':' || x.votes, ',' order by coalesce(x.phone, '-') || ':' || x.votes)
  into v_e
  from manywolf.wa_group_activity x where x.group_id = v_g;
  if v_e is distinct from (select string_agg(y, ',' order by y) from unnest(array['-:1', v_pm || ':1', v_pv || ':1']) y) then
    raise exception 'FALHOU b4: votos em quem interagiu %', v_e;
  end if;

  -- c) mensagens: desligada não grava; ligada soma; o mesmo key.id é 1 evento; reprocessar não soma
  update manywolf.wa_group_capture set messages_enabled = false;
  v_r := manywolf.ingest_wa_event(pg_temp.msg(v_inst1, v_gj, v_tag || 'K0', v_pq || '@s.whatsapp.net', v_pq, 'Quem Q'));
  if v_r->>'reason' is distinct from 'disabled'
     or exists (select 1 from manywolf.wa_group_activity x where x.group_id = v_g and x.phone = v_pq) then
    raise exception 'FALHOU c1: desligada %', v_r;
  end if;
  update manywolf.wa_group_capture set messages_enabled = true;
  v_id := pg_temp.msg(v_inst1, v_gj, v_tag || 'K1', v_pq || '@s.whatsapp.net', v_pq, 'Quem Q');
  v_id2 := pg_temp.msg(v_inst1, v_gj, v_tag || 'K1', v_pq || '@s.whatsapp.net', v_pq, 'Quem Q');
  if v_id is null or v_id2 is not null then
    raise exception 'FALHOU c2: o mesmo key.id gravou % e %', v_id, v_id2;
  end if;
  v_r := manywolf.ingest_wa_event(v_id);
  v_r := manywolf.ingest_wa_event(v_id);
  v_r := manywolf.ingest_wa_event(pg_temp.msg(v_inst1, v_gj, v_tag || 'K2', v_pq || '@s.whatsapp.net', v_pq, 'Quem Q'));
  if (select x.messages from manywolf.wa_group_activity x where x.group_id = v_g and x.phone = v_pq) is distinct from 2
     or (select gp.name from manywolf.wa_group_participants gp
         where gp.group_id = v_g and gp.participant_jid = v_pq || '@s.whatsapp.net') is distinct from 'Quem Q' then
    raise exception 'FALHOU c3: mensagens de q ou o nome';
  end if;
  v_r := manywolf.ingest_wa_event(pg_temp.msg(v_inst1, v_gj3, v_tag || 'K3', v_pq || '@s.whatsapp.net', v_pq, 'Quem Q'));
  if v_r->>'reason' is distinct from 'group_inactive' then raise exception 'FALHOU c4: grupo inativo %', v_r; end if;
  v_r := manywolf.ingest_wa_event(pg_temp.msg(v_inst1, v_gj, v_tag || 'K4', v_self || '@s.whatsapp.net', v_self, 'Eu'));
  if v_r->>'reason' is distinct from 'self' then raise exception 'FALHOU c5: o próprio número %', v_r; end if;
  if exists (select 1 from manywolf.wa_group_activity x where x::text like '%SEGREDO_TEXTO_B17%')
     or exists (select 1 from manywolf.wa_group_participants gp where gp::text like '%SEGREDO_TEXTO_B17%')
     or exists (select 1 from manywolf.wa_group_events e where e::text like '%SEGREDO_TEXTO_B17%') then
    raise exception 'FALHOU c6: texto de mensagem fora do webhook_events';
  end if;

  -- d) RPCs como admin
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_group_results_summary(v_w1, v_from, v_to, v_g);
  if v_r is distinct from jsonb_build_object('entradas', 5, 'saidas', 3, 'estadias_fechadas', 2,
       'tempo_medio_segundos', 1500, 'ainda_no_grupo', 3, 'ja_estavam', 1, 'pessoas_que_interagiram', 4,
       'mensagens', 2, 'votos', 3) then
    raise exception 'FALHOU d1: resumo %', v_r;
  end if;
  if manywolf.wa_group_results_summary(v_w1, v_from, v_to) is distinct from v_r then
    raise exception 'FALHOU d2: resumo de todos os grupos de w1 diferente do de G';
  end if;
  v_full := manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, null, null, 100);
  if jsonb_array_length(v_full->'items') <> 8 or v_full->'next_cursor' <> 'null'::jsonb then
    raise exception 'FALHOU d3: movimentos %', v_full;
  end if;
  select string_agg(i->>'action' || ':' || coalesce(i->>'stay_seconds', '-') || ':' || (i->>'so_lid'), ','
                    order by o) into v_e
  from jsonb_array_elements(v_full->'items') with ordinality t(i, o);
  if v_e is distinct from 'add:-:false,remove:1200:false,remove:-:false,add:-:false,remove:1800:false,add:-:true,'
       || 'add:-:false,add:-:false' then
    raise exception 'FALHOU d4: movimentos na ordem %', v_e;
  end if;
  -- páginas de 3: sem repetir nem pular
  v_cur := null;
  loop
    v_page := manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, null, v_cur, 3);
    v_seen := v_seen || (v_page->'items');
    v_pages := v_pages + 1;
    v_cur := v_page->>'next_cursor';
    exit when v_cur is null or v_pages > 5;
  end loop;
  if v_pages <> 3 or v_seen is distinct from v_full->'items' then
    raise exception 'FALHOU d5: % páginas, juntas iguais à lista inteira: %', v_pages, v_seen = v_full->'items';
  end if;
  v_out := v_out || v_full::text;
  v_page := manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, 'remove', null, 100);
  if jsonb_array_length(v_page->'items') <> 3 then raise exception 'FALHOU d6: filtro de saídas %', v_page; end if;
  v_full := manywolf.wa_group_interactions(v_w1, v_g, v_from, v_to, null, 100);
  select string_agg(coalesce(i->>'name', '-') || ':' || coalesce(i->>'phone', '-') || ':' || (i->>'so_lid') || ':'
                    || (i->>'messages') || ':' || (i->>'votes'), ',' order by i->>'last_at' desc) into v_e
  from jsonb_array_elements(v_full->'items') i;
  if jsonb_array_length(v_full->'items') <> 4
     or v_e is distinct from 'Quem Q:' || v_pq || ':false:2:0,-:-:true:0:1,Votante Lid:' || v_pm || ':false:0:1,Votante Um:'
       || v_pv || ':false:0:1' then
    raise exception 'FALHOU d7: quem interagiu %', v_e;
  end if;
  v_seen := '[]'::jsonb; v_pages := 0; v_cur := null;
  loop
    v_page := manywolf.wa_group_interactions(v_w1, v_g, v_from, v_to, v_cur, 1);
    v_seen := v_seen || (v_page->'items');
    v_pages := v_pages + 1;
    v_cur := v_page->>'next_cursor';
    exit when v_cur is null or v_pages > 6;
  end loop;
  if v_pages <> 4 or v_seen is distinct from v_full->'items' then
    raise exception 'FALHOU d8: páginas de quem interagiu (% páginas)', v_pages;
  end if;
  v_out := v_out || v_full::text || v_r::text;
  if v_out like '%@lid%' or v_out like '%s.whatsapp.net%' or v_out like '%SEGREDO_TEXTO_B17%' then
    raise exception 'FALHOU d9: jid, LID ou texto numa RPC';
  end if;
  -- erros de entrada
  v_e := '';
  begin perform manywolf.wa_group_results_summary(v_w1, v_from, v_from + 92); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, null, null, 0); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, null, null, 101); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, 'x', null, 10); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_movements(v_w1, v_g, v_from, v_to, null, 'não é cursor', 10); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_interactions(v_w1, v_g, v_from, v_to, encode(convert_to('1.zz', 'UTF8'), 'base64'), 10);
    v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  -- outro workspace e grupo de outro workspace
  begin perform manywolf.wa_group_results_summary(v_w2, v_from, v_to); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_movements(v_w1, v_g2, v_from, v_to); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.wa_group_results_summary(v_w1, v_from, v_to, v_g2); v_e := v_e || 'aceito|';
  exception when others then v_e := v_e || sqlstate || '|'; end;
  reset role;
  if v_e is distinct from '22023|22023|22023|22023|22023|22023|P0002|P0002|P0002|' then
    raise exception 'FALHOU d10: erros %', v_e;
  end if;

  -- papéis: viewer e agent veem o resumo e recebem 42501 nas listas e no esquecer; editor vê as listas, não esquece
  foreach v_role in array array['viewer', 'agent', 'editor'] loop
    update manywolf.memberships set role = v_role where workspace_id = v_w1 and user_id = v_user;
    perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
    set local role authenticated;
    v_e := v_role || ':';
    begin perform manywolf.wa_group_results_summary(v_w1, v_from, v_to, v_g); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || '|'; end;
    begin perform manywolf.wa_group_movements(v_w1, v_g, v_from, v_to); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
    begin perform manywolf.wa_group_interactions(v_w1, v_g, v_from, v_to); v_e := v_e || 'ok|';
    exception when others then v_e := v_e || sqlstate || '|'; end;
    begin perform manywolf.wa_group_forget_person(v_w1, v_pq); v_e := v_e || 'ok';
    exception when others then v_e := v_e || sqlstate; end;
    reset role;
    -- PL/pgSQL: o esperado numa variável antes do IF (nunca CASE dentro da condição)
    v_out := case v_role when 'editor' then 'editor:ok|ok|ok|42501'
             else v_role || ':ok|42501 Só admin e editor veem nomes e números.|42501|42501' end;
    if v_e is distinct from v_out then
      raise exception 'FALHOU d11: %', v_e;
    end if;
  end loop;
  update manywolf.memberships set role = 'admin' where workspace_id = v_w1 and user_id = v_user;

  -- e) esquecer q e v (admin); o voto de v fica (o hash), sem quem votou
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_r := manywolf.wa_group_forget_person(v_w1, v_pq);
  v_r := v_r || jsonb_build_object('v', manywolf.wa_group_forget_person(v_w1, v_pv));
  v_e := '';
  begin perform manywolf.wa_group_forget_person(v_w1, '12ab'); v_e := 'aceito';
  exception when others then v_e := sqlstate; end;
  reset role;
  -- WA auditoria 14/11 (quando já no banco): também os webhook_events da Evolution com a pessoa (q: a entrada e as 4
  -- mensagens; v: os 2 votos), e nenhum fica
  if v_r is distinct from jsonb_build_object('participantes', 1, 'eventos', 1, 'atividade', 1, 'votos', 0,
       'v', jsonb_build_object('participantes', 0, 'eventos', 0, 'atividade', 1, 'votos', 1))
       || (case when exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                            where n.nspname = 'manywolf' and p.proname = 'wa_group_forget_person'
                              and p.prosrc like '%WA auditoria 14/11%')
          then jsonb_build_object('webhooks', 5, 'v', jsonb_build_object('participantes', 0, 'eventos', 0,
            'atividade', 1, 'votos', 1, 'webhooks', 2)) else '{}'::jsonb end)
     or v_e <> '22023'
     or exists (select 1 from manywolf.wa_group_participants gp where gp.workspace_id = v_w1 and gp.phone = v_pq)
     or (select v.voter_phone is null and v.voter_name is null and v.voter_jid is null and v.voter_hash = repeat('a', 64)
         from manywolf.wa_group_poll_votes v where v.broadcast_id = v_b and v.voter_hash = repeat('a', 64)) is not true
     or not exists (select 1 from manywolf.wa_group_events e where e.group_id = v_g2) then
    raise exception 'FALHOU e: esquecer % / %', v_r, v_e;
  end if;

  -- f) retenção
  insert into manywolf.wa_group_activity (workspace_id, group_id, day, participant_jid, phone, messages, votes, first_at,
    last_at)
  values (v_w1, v_g, (now() - interval '13 months')::date, v_tag || 'velho', null, 1, 0, now() - interval '13 months',
    now() - interval '13 months');
  insert into manywolf.wa_group_events (workspace_id, group_id, webhook_event_id, participant_jid, phone, action,
    occurred_at)
  values (v_w1, v_g, null, v_tag || 'velho', null, 'add', now() - interval '13 months');
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, left_at, changed_at, changed_pos)
  values (v_w1, v_g, v_tag || 'saiu', now() - interval '13 months', now() - interval '13 months', 1);
  update manywolf.wa_group_poll_votes v set voted_at = now() - interval '13 months'
  where v.broadcast_id = v_b and v.voter_hash = repeat('b', 64);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at, status)
  values ('evolution', v_tag || ':velho', '{}'::jsonb, now() - interval '31 days', 'processed') returning id into v_old;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at, status)
  values ('evolution', v_tag || ':novo', '{}'::jsonb, now() - interval '29 days', 'processed') returning id into v_new;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at, status)
  values ('evolution', v_tag || ':pendente', '{}'::jsonb, now() - interval '31 days', 'pending') returning id into v_pend;
  perform manywolf.wa_group_retention();
  if exists (select 1 from manywolf.wa_group_activity x where x.participant_jid = v_tag || 'velho')
     or exists (select 1 from manywolf.wa_group_events e where e.participant_jid = v_tag || 'velho')
     or exists (select 1 from manywolf.wa_group_participants gp where gp.participant_jid = v_tag || 'saiu')
     or (select v.voter_jid is null and v.voter_name is null and v.voter_hash = repeat('b', 64)
         from manywolf.wa_group_poll_votes v where v.broadcast_id = v_b and v.voter_hash = repeat('b', 64)) is not true
     or exists (select 1 from manywolf.webhook_events w where w.id = v_old)
     or not exists (select 1 from manywolf.webhook_events w where w.id = v_new)
     or not exists (select 1 from manywolf.webhook_events w where w.id = v_pend)
     or not exists (select 1 from manywolf.wa_group_activity x where x.group_id = v_g) then
    raise exception 'FALHOU f: retenção';
  end if;

  -- g) versões e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'apply_wa_poll_vote', 'apply_wa_group_activity',
        'wa_group_messages_enabled', 'wa_results_cursor_decode', 'wa_group_results_summary', 'wa_group_movements',
        'wa_group_interactions', 'wa_group_forget_person', 'wa_group_retention')) <> 10
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_group_results_summary', 'wa_group_movements',
                  'wa_group_interactions', 'wa_group_forget_person')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']
                       or not has_function_privilege('authenticated', p.oid, 'execute')
                       or has_function_privilege('anon', p.oid, 'execute')
                       or has_function_privilege('service_role', p.oid, 'execute')))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('apply_wa_group_activity', 'wa_results_cursor_decode',
                  'wa_group_retention')
                  and (has_function_privilege('authenticated', p.oid, 'execute')
                       or has_function_privilege('service_role', p.oid, 'execute')))
     or not has_function_privilege('service_role', 'manywolf.wa_group_messages_enabled()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_messages_enabled()', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_group_activity', 'select')
     or has_table_privilege('authenticated', 'manywolf.wa_group_capture', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_group_capture', 'update') then
    raise exception 'FALHOU g: versões ou privilégios';
  end if;

  raise exception 'OK: B17: tempo médio só das estadias fechadas (base fora, quem está à parte); voto guarda quem votou e o LID pega o telefone da sincronização; mensagem só com a gravação ligada, 1 por key.id, sem texto; resumo para todos, listas só para admin e editor, P0002, 42501 e 22023, páginas sem repetir nem pular, sem jid; esquecer pessoa; retenção; versões e privilégios (rollback proposital)';
end
$$;
