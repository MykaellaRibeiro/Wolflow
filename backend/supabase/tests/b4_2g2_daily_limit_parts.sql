-- Teto diário com as partes que vão sair (B4.2g2, 20261201120000). Antes dela (a claim confere só a contagem
-- anterior): PENDENTE. Depois: com 199 e um grupo de áudio + texto (2 partes), nada é reservado (daily_limit, próximo
-- envio às 00:00 do dia seguinte no fuso do workspace, contagem 199, partes pending sem token); com 198, as 2 saem e o dia
-- fecha em 200; com 200, daily_limit; na virada do dia a contagem zera e o grupo sai; com 199 e 1 parte, sai e fecha em
-- 200; a retomada só do texto de um áudio já enviado devolve só a parte text (com a mídia no retorno) e conta 1. A
-- contagem nunca passa de 200. Cada chamada num comando e a leitura no seguinte. Telefone de fixture com DDD 00. Nada
-- chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_g1 uuid; v_g2 uuid; v_g3 uuid;
  v_aac uuid := gen_random_uuid();
  v_b1 uuid; v_b2 uuid;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_res jsonb;
  v_txt text;
  v_today date;
  v_tz text;
  v_media bigint;
  v_text bigint;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_send'
                   and position('v_count + v_n > c_daily_limit' in p.prosrc) > 0) then
    raise exception 'PENDENTE: teto diário com as partes do grupo ainda não aplicado (antes da 20261201120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id, timezone into v_w, v_tz;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, false, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true, false, false) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '3@g.us', 'MW teste 3', true, false, false) returning id into v_g3;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  values (v_aac, v_w, 'audio', 'audio/aac', 1000, md5(random()::text) || md5(random()::text), 'audio.aac',
    v_w::text || '/' || v_aac::text || '.' || manywolf.flow_asset_ext('audio', 'audio/aac'), v_user, now());
  -- b1: áudio com texto em g1 e g2 (2 partes por grupo); b2, depois: só texto em g3 (1 parte)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, started_at,
    text, mention_all, media_asset_id, group_count)
  values (v_w, v_a, v_phone, 'sending', now() - interval '2 minutes', now(), 'Oi', false, v_aac, 2) returning id into v_b1;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_w, v_b1, v_g1, 'media', 1), (v_w, v_b1, v_g1, 'text', 1), (v_w, v_b1, v_g2, 'media', 2),
    (v_w, v_b1, v_g2, 'text', 2);
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, started_at,
    text, group_count)
  values (v_w, v_a, v_phone, 'sending', now() - interval '1 minute', now(), 'Só texto', 1) returning id into v_b2;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_w, v_b2, v_g3, 'text', 1);
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  perform manywolf.set_wa_group_send_gate('open');
  v_today := (now() at time zone v_tz)::date;

  -- 1) 199 + 2 partes: nada reservado, próximo envio às 00:00 do dia seguinte, contagem 199, partes pending
  update manywolf.wa_accounts a set group_send_day = v_today, group_send_count = 199, group_send_next_at = null
  where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'daily_limit' or (v_res->>'next_at')::timestamptz <> (v_today + 1)::timestamp at time zone v_tz
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 199
     or (select a.group_send_next_at from manywolf.wa_accounts a where a.id = v_a)
        <> (v_today + 1)::timestamp at time zone v_tz
     or (select count(*) from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_b1 and s.status = 'pending' and s.attempt_token is null) <> 4 then
    raise exception 'FALHOU 1: 199 + 2 partes reservou ou não fechou o dia %', v_res;
  end if;

  -- 2) 198 + 2 partes: as 2 saem e o dia fecha em 200
  update manywolf.wa_accounts a set group_send_count = 198, group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g1 or jsonb_array_length(v_res->'parts') <> 2
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 200 then
    raise exception 'FALHOU 2: 198 + 2 partes %', v_res;
  end if;
  v_media := ((v_res->'parts')->0->>'send_id')::bigint;
  v_text := ((v_res->'parts')->1->>'send_id')::bigint;
  v_txt := (v_res->>'attempt_token');

  -- 3) 200: daily_limit, nada reservado
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'daily_limit'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 200
     or (select count(*) from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_b1 and s.group_id = v_g2 and s.status = 'pending') <> 2 then
    raise exception 'FALHOU 3: 200 %', v_res;
  end if;

  -- 4) virada do dia: o dia anterior com 200 zera e o grupo de 2 partes sai (contagem 2)
  update manywolf.wa_accounts a set group_send_day = v_today - 1, group_send_count = 200, group_send_next_at = null
  where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g2
     or (select a.group_send_count || ':' || a.group_send_day from manywolf.wa_accounts a where a.id = v_a)
        <> '2:' || v_today then
    raise exception 'FALHOU 4: virada do dia %', v_res;
  end if;

  -- 5) 199 + 1 parte: sai e fecha em 200
  update manywolf.wa_accounts a set group_send_count = 199, group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g3
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 200 then
    raise exception 'FALHOU 5: 199 + 1 parte %', v_res;
  end if;

  -- 6) retomada só do texto: o áudio de g1 saiu, o texto voltou (429); a claim seguinte devolve só a parte text, com a
  -- mídia no retorno, e conta 1
  v_txt := manywolf.apply_wa_group_send_outcome(v_media, v_txt::uuid, 'sent', 'M1', null, null);
  v_txt := manywolf.release_wa_group_send(v_text, (select s.attempt_token from manywolf.wa_group_broadcast_sends s
    where s.id = v_text), 'rate_limited');
  update manywolf.wa_accounts a set group_send_count = 10, group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_txt <> 'released' or v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g1
     or v_res->'parts' <> jsonb_build_array(jsonb_build_object('send_id', v_text, 'part', 'text'))
     or v_res->'media'->>'type' is distinct from 'audio'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 11
     or (select s.status from manywolf.wa_group_broadcast_sends s where s.id = v_media) <> 'sent' then
    raise exception 'FALHOU 6: retomada só do texto %', v_res;
  end if;

  -- 7) a marca de trava da conta continua a 1ª da claim (o for update da conta serializa dois claims do mesmo número)
  select p.prosrc into v_txt from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_send';
  if position('for update of a' in v_txt) = 0
     or position('for update of a' in v_txt) > position('v_count + v_n > c_daily_limit' in v_txt) then
    raise exception 'FALHOU 7: a conta não é travada antes do teto';
  end if;

  raise exception 'OK: B4.2g2: 199 + 2 partes não reserva nada (daily_limit, 00:00 do dia seguinte, contagem 199); 198 + 2 fecha em 200; 200 dá daily_limit; a virada do dia zera e o grupo de 2 sai; 199 + 1 fecha em 200; a retomada só do texto de um áudio enviado devolve só a parte text com a mídia no retorno e conta 1; a conta é travada antes do teto (rollback proposital)';
end
$$;
