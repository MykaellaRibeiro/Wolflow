-- Renovação amarrada ao token lido (B1.5b): token vencido fora da fila, get_ig_token_for_refresh só com conta que
-- pode renovar, e save e fail com a emissão antiga sem efeito (reconexão no meio preservada).
-- As contas nascem pelo save_ig_connection, com segredo no Vault: o null do get_ig_token_for_refresh vem da regra.
-- B3.8: até 3 contas por workspace; _exp e _rc ficam em w2.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_w2 uuid;
  v_ok uuid;
  v_dc uuid;
  v_2h uuid;
  v_exp uuid;
  v_rc uuid;
  v_j jsonb;
  v_old timestamptz := now() - interval '30 days';
  v_s text;
  v_n int;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  select s.ig_account_id into v_ok
  from manywolf.save_ig_connection(v_w1, v_tag || '_ok', null, null, null, null, 'token-ok', now() + interval '5 days') s;
  select s.ig_account_id into v_dc
  from manywolf.save_ig_connection(v_w1, v_tag || '_dc', null, null, null, null, 'token-dc', now() + interval '5 days') s;
  select s.ig_account_id into v_2h
  from manywolf.save_ig_connection(v_w1, v_tag || '_2h', null, null, null, null, 'token-2h', now() + interval '5 days') s;
  select s.ig_account_id into v_exp
  from manywolf.save_ig_connection(v_w2, v_tag || '_exp', null, null, null, null, 'token-exp', now() - interval '1 day') s;
  select s.ig_account_id into v_rc
  from manywolf.save_ig_connection(v_w2, v_tag || '_rc', null, null, null, null, 'token-rc', now() + interval '5 days') s;
  update manywolf.ig_accounts set token_issued_at = v_old where id in (v_ok, v_dc, v_exp, v_rc);
  update manywolf.ig_accounts set token_issued_at = now() - interval '2 hours' where id = v_2h;
  update manywolf.ig_accounts set status = 'disconnected' where id = v_dc;
  update manywolf.ig_accounts set status = 'needs_reconnect' where id = v_rc;

  -- 1. fila: token vencido fica fora; o elegível entra
  perform manywolf.enqueue_ig_token_refresh();
  if not exists (select 1 from manywolf.jobs j where j.kind = 'ig_token_refresh' and j.payload->>'ig_account_id' = v_ok::text)
     or exists (select 1 from manywolf.jobs j where j.kind = 'ig_token_refresh' and j.payload->>'ig_account_id' = v_exp::text) then
    raise exception 'FALHOU 1: fila com token vencido ou sem o elegível';
  end if;

  -- 2. get_ig_token_for_refresh: token e emissão só da conta que pode renovar
  v_j := manywolf.get_ig_token_for_refresh(v_ok);
  if v_j->>'token' is distinct from 'token-ok' or (v_j->>'token_issued_at')::timestamptz is distinct from v_old then
    raise exception 'FALHOU 2: conta elegível devolveu %', v_j - 'token';
  end if;
  if manywolf.get_ig_token_for_refresh(v_dc) is not null then raise exception 'FALHOU 2: desconectada'; end if;
  if manywolf.get_ig_token_for_refresh(v_2h) is not null then raise exception 'FALHOU 2: token de 2 h'; end if;
  if manywolf.get_ig_token_for_refresh(v_exp) is not null then raise exception 'FALHOU 2: token vencido'; end if;
  if manywolf.get_ig_token_for_refresh(v_rc) is not null then raise exception 'FALHOU 2: needs_reconnect'; end if;
  if manywolf.get_ig_token_for_refresh(gen_random_uuid()) is not null then raise exception 'FALHOU 2: conta inexistente'; end if;

  -- 3. reconexão entre a leitura e o resultado: save e fail com a emissão antiga não mudam nada
  perform manywolf.save_ig_connection(v_w1, v_tag || '_ok', null, null, null, null, 'token-reconectado', now() + interval '60 days');
  if manywolf.save_refreshed_ig_token(v_ok, 'token-renovado', now() + interval '59 days', v_old) then
    raise exception 'FALHOU 3: save com a emissão antiga aplicou';
  end if;
  v_s := manywolf.fail_ig_token_refresh(v_ok, true, v_old);
  if v_s is distinct from 'connected'
     or manywolf.get_ig_token(v_ok) is distinct from 'token-reconectado'
     or (select a.token_expires_at from manywolf.ig_accounts a where a.id = v_ok) is distinct from now() + interval '60 days'
     or (select a.token_issued_at from manywolf.ig_accounts a where a.id = v_ok) is distinct from now()
     or (select a.status || ':' || a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_ok) is distinct from 'connected:0'
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1) then
    raise exception 'FALHOU 3: reconexão no meio não preservada (fail devolveu %)', v_s;
  end if;
  -- com a emissão atual aplica (cada chamada na sua instrução: a leitura na mesma expressão não veria a mudança)
  if not manywolf.save_refreshed_ig_token(v_ok, 'token-renovado', now() + interval '59 days', now()) then
    raise exception 'FALHOU 3: save com a emissão atual';
  end if;
  if manywolf.get_ig_token(v_ok) is distinct from 'token-renovado' then
    raise exception 'FALHOU 3: token depois do save com a emissão atual';
  end if;
  v_s := manywolf.fail_ig_token_refresh(v_ok, false, now());
  if v_s is distinct from 'connected'
     or (select a.token_refresh_failures from manywolf.ig_accounts a where a.id = v_ok) is distinct from 1 then
    raise exception 'FALHOU 3: fail com a emissão atual (devolveu %)', v_s;
  end if;
  begin
    perform manywolf.save_refreshed_ig_token(v_ok, 'token-x', now() + interval '60 days', null);
    raise exception 'FALHOU 3: save sem a emissão lida';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.fail_ig_token_refresh(v_ok, false, null);
    raise exception 'FALHOU 3: fail sem a emissão lida';
  exception when sqlstate '22023' then null;
  end;

  -- 4. uma versão de cada função e nenhuma assinatura antiga
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('enqueue_ig_token_refresh', 'get_ig_token_for_refresh', 'save_refreshed_ig_token', 'fail_ig_token_refresh');
  if v_n is distinct from 4
     or to_regprocedure('manywolf.save_refreshed_ig_token(uuid, text, timestamptz)') is not null
     or to_regprocedure('manywolf.fail_ig_token_refresh(uuid, boolean)') is not null then
    raise exception 'FALHOU 4: % versões ou assinatura antiga', v_n;
  end if;

  -- 5. authenticated não executa get_ig_token_for_refresh
  set local role authenticated;
  begin
    perform manywolf.get_ig_token_for_refresh(v_ok);
    raise exception 'FALHOU 5: get_ig_token_for_refresh';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: token vencido fora da fila, get_ig_token_for_refresh null para desconectada, token de 2 h, vencido, needs_reconnect e inexistente, save e fail com a emissão antiga sem efeito (reconexão preservada), com a atual aplicam, versões e permissões passaram (rollback proposital)';
end
$$;
