-- Renovação do token do Instagram (B1.5): token_issued_at no save_ig_connection, fila, save, falhas, cron e permissões.
-- enqueue_ig_token_refresh olha todas as contas do projeto: as contagens de job são só das contas do teste.
-- B1.5b: save e fail com a emissão lida (p_expected_issued_at); os casos da versão antiga ficam no b1_5b.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_day text := to_char(now() at time zone 'UTC', 'YYYY-MM-DD');
  v_w1 uuid;
  v_w2 uuid;
  v_a5 uuid;
  v_a20 uuid;
  v_a2h uuid;
  v_arc uuid;
  v_adc uuid;
  v_a3 uuid;
  v_s text;
  v_n int;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;

  -- 1. save_ig_connection grava token_issued_at ao conectar e ao reconectar; o token novo zera as falhas
  select s.ig_account_id, s.result into v_a5, v_s
  from manywolf.save_ig_connection(v_w1, v_tag || '_ig5', 'a5', null, null, 'BUSINESS', 'token-1', now() + interval '60 days') s;
  if v_s is distinct from 'connected'
     or (select a.token_issued_at from manywolf.ig_accounts a where a.id = v_a5) is distinct from now() then
    raise exception 'FALHOU 1: conectar';
  end if;
  update manywolf.ig_accounts set token_issued_at = now() - interval '30 days', token_refresh_failures = 3 where id = v_a5;
  select s.result into v_s
  from manywolf.save_ig_connection(v_w1, v_tag || '_ig5', 'a5', null, null, 'BUSINESS', 'token-2', now() + interval '60 days') s;
  if v_s is distinct from 'reconnected'
     or (select a.token_issued_at from manywolf.ig_accounts a where a.id = v_a5) is distinct from now()
     or (select a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_a5) is distinct from 0
     or manywolf.get_ig_token(v_a5) is distinct from 'token-2' then
    raise exception 'FALHOU 1: reconectar';
  end if;

  -- 2. fila: só conta connected, vencendo em até 10 dias e com token de pelo menos 24 h
  update manywolf.ig_accounts
  set token_expires_at = now() + interval '5 days', token_issued_at = now() - interval '30 days'
  where id = v_a5;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_w1, v_tag || '_ig20', 'connected', now() + interval '20 days', now() - interval '30 days') returning id into v_a20;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_w1, v_tag || '_ig2h', 'connected', now() + interval '5 days', now() - interval '2 hours') returning id into v_a2h;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_w1, v_tag || '_igrc', 'needs_reconnect', now() + interval '5 days', now() - interval '30 days')
  returning id into v_arc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_w1, v_tag || '_igdc', 'disconnected', now() + interval '5 days', now() - interval '30 days')
  returning id into v_adc;

  perform manywolf.enqueue_ig_token_refresh();
  if (select count(*) from manywolf.jobs j
      where j.dedupe_key = 'ig_token_refresh:' || v_a5 || ':' || v_day and j.kind = 'ig_token_refresh'
        and j.workspace_id = v_w1 and j.payload = jsonb_build_object('ig_account_id', v_a5) and j.status = 'pending')
     is distinct from 1::bigint then
    raise exception 'FALHOU 2: conta a vencer em 5 dias fora da fila';
  end if;
  select count(*) into v_n from manywolf.jobs j
  where j.kind = 'ig_token_refresh' and j.payload->>'ig_account_id' in (v_a20::text, v_a2h::text, v_arc::text, v_adc::text);
  if v_n <> 0 then
    raise exception 'FALHOU 2: % jobs de contas que não entram (20 dias, token de 2 h, needs_reconnect, desconectada)', v_n;
  end if;
  -- 2ª chamada no mesmo dia: nenhum job novo
  v_n := manywolf.enqueue_ig_token_refresh();
  if v_n <> 0 or (select count(*) from manywolf.jobs j where j.payload->>'ig_account_id' = v_a5::text) is distinct from 1::bigint then
    raise exception 'FALHOU 2: 2ª chamada criou % jobs', v_n;
  end if;

  -- 3. save_refreshed_ig_token: troca o segredo, grava validade e emissão e zera as falhas
  update manywolf.ig_accounts set token_refresh_failures = 2 where id = v_a5;
  if not manywolf.save_refreshed_ig_token(v_a5, 'token-3', now() + interval '60 days', now() - interval '30 days') then
    raise exception 'FALHOU 3: save';
  end if;
  if manywolf.get_ig_token(v_a5) is distinct from 'token-3'
     or (select a.token_expires_at from manywolf.ig_accounts a where a.id = v_a5) is distinct from now() + interval '60 days'
     or (select a.token_issued_at from manywolf.ig_accounts a where a.id = v_a5) is distinct from now()
     or (select a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_a5) is distinct from 0
     or (select a.status from manywolf.ig_accounts a where a.id = v_a5) is distinct from 'connected' then
    raise exception 'FALHOU 3: estado depois do save';
  end if;
  -- conta fora de connected: nada muda
  if manywolf.save_refreshed_ig_token(v_arc, 'token-x', now() + interval '60 days', now() - interval '30 days')
     or (select a.token_expires_at from manywolf.ig_accounts a where a.id = v_arc) is distinct from now() + interval '5 days' then
    raise exception 'FALHOU 3: conta needs_reconnect alterada';
  end if;
  begin
    perform manywolf.save_refreshed_ig_token(v_a5, ' ', now() + interval '60 days', now());
    raise exception 'FALHOU 3: token vazio';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.save_refreshed_ig_token(v_a5, 'token-y', null, now());
    raise exception 'FALHOU 3: validade nula';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.save_refreshed_ig_token(gen_random_uuid(), 'token-y', now() + interval '60 days', now());
    raise exception 'FALHOU 3: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 4. erro 190: needs_reconnect na hora e 1 aviso
  v_s := manywolf.fail_ig_token_refresh(v_a5, true, now());
  if v_s is distinct from 'needs_reconnect'
     or (select a.status from manywolf.ig_accounts a where a.id = v_a5) is distinct from 'needs_reconnect' then
    raise exception 'FALHOU 4: 190 devolveu %', v_s;
  end if;
  if (select count(*) from manywolf.notifications n
      where n.workspace_id = v_w1 and n.kind = 'ig_account_needs_reconnect'
        and n.body = manywolf.notification_text('ig_account_needs_reconnect')) is distinct from 1::bigint then
    raise exception 'FALHOU 4: aviso';
  end if;

  -- 5. outro erro: soma uma falha; na 3ª seguida, needs_reconnect e 1 aviso
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_expires_at, token_issued_at)
  values (v_w2, v_tag || '_ig3', 'connected', now() + interval '5 days', now() - interval '30 days') returning id into v_a3;
  for i in 1..2 loop
    v_s := manywolf.fail_ig_token_refresh(v_a3, false, now() - interval '30 days');
    if v_s is distinct from 'connected'
       or (select a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_a3) is distinct from i
       or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w2) then
      raise exception 'FALHOU 5: falha %', i;
    end if;
  end loop;
  v_s := manywolf.fail_ig_token_refresh(v_a3, false, now() - interval '30 days');
  if v_s is distinct from 'needs_reconnect'
     or (select a.status || ':' || a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_a3)
        is distinct from 'needs_reconnect:3'
     or (select count(*) from manywolf.notifications n where n.workspace_id = v_w2 and n.kind = 'ig_account_needs_reconnect')
        is distinct from 1::bigint then
    raise exception 'FALHOU 5: 3ª falha devolveu %', v_s;
  end if;
  -- conta fora de connected: nada muda
  if manywolf.fail_ig_token_refresh(v_a3, false, now() - interval '30 days') is distinct from 'needs_reconnect'
     or manywolf.fail_ig_token_refresh(v_adc, true, now() - interval '30 days') is distinct from 'disconnected'
     or (select a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_a3) is distinct from 3
     or (select a.status || ':' || a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_adc)
        is distinct from 'disconnected:0' then
    raise exception 'FALHOU 5: conta fora de connected alterada';
  end if;
  begin
    perform manywolf.fail_ig_token_refresh(v_a3, null, now());
    raise exception 'FALHOU 5: tipo da falha nulo';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.fail_ig_token_refresh(gen_random_uuid(), false, now());
    raise exception 'FALHOU 5: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;

  -- 6. conta que virou needs_reconnect não entra na fila
  perform manywolf.enqueue_ig_token_refresh();
  if exists (select 1 from manywolf.jobs j where j.kind = 'ig_token_refresh' and j.payload->>'ig_account_id' = v_a3::text) then
    raise exception 'FALHOU 6: conta needs_reconnect na fila';
  end if;

  -- 7. cron diário às 09:00 UTC chamando a função direto
  if (select count(*) from cron.job c
      where c.jobname = 'mw-ig-token-refresh' and c.schedule = '0 9 * * *'
        and c.command = 'select manywolf.enqueue_ig_token_refresh()' and c.active) is distinct from 1::bigint then
    raise exception 'FALHOU 7: cron';
  end if;

  -- 8. uma versão de cada função
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('save_ig_connection', 'enqueue_ig_token_refresh', 'save_refreshed_ig_token', 'fail_ig_token_refresh');
  if v_n is distinct from 4 then raise exception 'FALHOU 8: % versões', v_n; end if;

  -- 9. authenticated não executa nenhuma
  set local role authenticated;
  begin
    perform manywolf.enqueue_ig_token_refresh();
    raise exception 'FALHOU 9: enqueue_ig_token_refresh';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.save_refreshed_ig_token(v_a5, 'token-z', now() + interval '60 days', now());
    raise exception 'FALHOU 9: save_refreshed_ig_token';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.fail_ig_token_refresh(v_a5, false, now());
    raise exception 'FALHOU 9: fail_ig_token_refresh';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.save_ig_connection(v_w1, v_tag || '_ig9', null, null, null, null, 'token-z', now());
    raise exception 'FALHOU 9: save_ig_connection';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: token_issued_at ao conectar e reconectar, fila com 5 dias sim e 20 dias, token de 2 h, needs_reconnect e desconectada não, 2ª chamada sem job novo, save com validade e falhas zeradas, 190 com needs_reconnect e 1 aviso, 3 falhas com needs_reconnect e 1 aviso, conta fora de connected sem mudança, cron, versões e permissões passaram (rollback proposital)';
end
$$;
