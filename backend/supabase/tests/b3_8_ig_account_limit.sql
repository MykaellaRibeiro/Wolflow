-- Limite de 3 contas do Instagram por workspace (B3.8): save_ig_connection conta as contas fora de disconnected. A 4ª
-- nova sai limit_reached sem linha e sem segredo no Vault; reconectar não conta; needs_reconnect conta; disconnected
-- não conta, mas voltar acima do limite é recusado; already_connected vem antes do limite; o limite é por workspace.
-- A corrida com duas conexões roda em scripts/prova-b3-8.ts --corrida; aqui, a ordem dos locks só como smoke estrutural.
-- Segredo da conta: vault.secrets com o nome mw_ig_token_<id>; a recusa não cria nenhum mw_ig_token_ novo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_w2 uuid;
  v_a1 uuid;
  v_a2 uuid;
  v_a3 uuid;
  v_a4 uuid;
  v_r record;
  v_n int;
  v_src text;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;

  -- 1. três contas novas no mesmo workspace: connected, cada uma com o seu segredo
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig1', null, null, null, null, 'token-1', now() + interval '60 days');
  if v_r.result is distinct from 'connected' or v_r.ig_account_id is null then raise exception 'FALHOU 1: 1ª %', v_r.result; end if;
  v_a1 := v_r.ig_account_id;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig2', null, null, null, null, 'token-2', now() + interval '60 days');
  if v_r.result is distinct from 'connected' or v_r.ig_account_id is null then raise exception 'FALHOU 1: 2ª %', v_r.result; end if;
  v_a2 := v_r.ig_account_id;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig3', null, null, null, null, 'token-3', now() + interval '60 days');
  if v_r.result is distinct from 'connected' or v_r.ig_account_id is null then raise exception 'FALHOU 1: 3ª %', v_r.result; end if;
  v_a3 := v_r.ig_account_id;
  select count(*) into v_n from vault.secrets s
  where s.name in ('mw_ig_token_' || v_a1::text, 'mw_ig_token_' || v_a2::text, 'mw_ig_token_' || v_a3::text);
  if v_n is distinct from 3 then raise exception 'FALHOU 1: % segredos', v_n; end if;
  select count(*) into v_n from vault.secrets s where s.name like 'mw_ig_token_%';

  -- 2. 4ª nova: limit_reached, sem linha e sem segredo
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig4', null, null, null, null, 'token-4', now() + interval '60 days');
  if v_r.result is distinct from 'limit_reached' or v_r.ig_account_id is not null then
    raise exception 'FALHOU 2: 4ª devolveu % %', v_r.result, v_r.ig_account_id;
  end if;
  if exists (select 1 from manywolf.ig_accounts a where a.ig_user_id = v_tag || '_ig4')
     or (select count(*) from manywolf.ig_accounts a where a.workspace_id = v_w1) is distinct from 3::bigint
     or (select count(*) from vault.secrets s where s.name like 'mw_ig_token_%') is distinct from v_n::bigint then
    raise exception 'FALHOU 2: a 4ª recusada deixou linha ou segredo';
  end if;

  -- 3. reconectar a 3ª com o workspace cheio: reconnected, token novo, mesma linha
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig3', 'a3', null, null, 'BUSINESS', 'token-3b', now() + interval '60 days');
  if v_r.result is distinct from 'reconnected' or v_r.ig_account_id is distinct from v_a3 then
    raise exception 'FALHOU 3: reconectar a 3ª devolveu %', v_r.result;
  end if;
  if manywolf.get_ig_token(v_a3) is distinct from 'token-3b'
     or (select a.username from manywolf.ig_accounts a where a.id = v_a3) is distinct from 'a3' then
    raise exception 'FALHOU 3: reconexão da 3ª não gravou';
  end if;

  -- 4. needs_reconnect conta no limite; reconectar a needs_reconnect passa e volta a connected
  update manywolf.ig_accounts set status = 'needs_reconnect' where id = v_a2;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig4', null, null, null, null, 'token-4', now() + interval '60 days');
  if v_r.result is distinct from 'limit_reached' then raise exception 'FALHOU 4: com needs_reconnect a 4ª %', v_r.result; end if;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig2', null, null, null, null, 'token-2b', now() + interval '60 days');
  if v_r.result is distinct from 'reconnected' or v_r.ig_account_id is distinct from v_a2
     or (select a.status from manywolf.ig_accounts a where a.id = v_a2) is distinct from 'connected' then
    raise exception 'FALHOU 4: reconectar a needs_reconnect devolveu %', v_r.result;
  end if;

  -- 5. disconnected não conta: a 4ª entra; a desconectada que volta acima do limite é recusada e fica como estava
  update manywolf.ig_accounts set status = 'disconnected' where id = v_a3;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig4', null, null, null, null, 'token-4', now() + interval '60 days');
  if v_r.result is distinct from 'connected' or v_r.ig_account_id is null then
    raise exception 'FALHOU 5: com uma disconnected a 4ª %', v_r.result;
  end if;
  v_a4 := v_r.ig_account_id;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig3', 'outro', null, null, null, 'token-3c', now() + interval '60 days');
  if v_r.result is distinct from 'limit_reached' or v_r.ig_account_id is not null then
    raise exception 'FALHOU 5: a disconnected voltou acima do limite (%)', v_r.result;
  end if;
  if (select a.status || ':' || a.username from manywolf.ig_accounts a where a.id = v_a3) is distinct from 'disconnected:a3'
     -- B42c (20270181120000): a get_ig_token não devolve token de conta disconnected; o segredo é lido direto do Vault
     or (select s.decrypted_secret from manywolf.ig_accounts a join vault.decrypted_secrets s on s.id = a.vault_secret_id
         where a.id = v_a3) is distinct from 'token-3b' then
    raise exception 'FALHOU 5: a disconnected recusada mudou';
  end if;
  -- com vaga, a desconectada volta
  update manywolf.ig_accounts set status = 'disconnected' where id = v_a4;
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_ig3', null, null, null, null, 'token-3c', now() + interval '60 days');
  if v_r.result is distinct from 'reconnected' or v_r.ig_account_id is distinct from v_a3
     or (select a.status from manywolf.ig_accounts a where a.id = v_a3) is distinct from 'connected' then
    raise exception 'FALHOU 5: a disconnected com vaga devolveu %', v_r.result;
  end if;

  -- 6. o limite é por workspace: w2 conecta 3 com w1 cheio (a1, a2 e a3)
  for i in 1..3 loop
    select * into v_r from manywolf.save_ig_connection(v_w2, v_tag || '_w2ig' || i, null, null, null, null, 'token-w2', now() + interval '60 days');
    if v_r.result is distinct from 'connected' then raise exception 'FALHOU 6: % de w2 devolveu %', i, v_r.result; end if;
  end loop;

  -- 7. already_connected vem antes do limite: conta de w2 em w1 cheio e conta de w1 em w2 cheio
  select * into v_r from manywolf.save_ig_connection(v_w1, v_tag || '_w2ig1', null, null, null, null, 'token-x', now() + interval '60 days');
  if v_r.result is distinct from 'already_connected' then raise exception 'FALHOU 7: em w1 cheio %', v_r.result; end if;
  select * into v_r from manywolf.save_ig_connection(v_w2, v_tag || '_ig1', null, null, null, null, 'token-x', now() + interval '60 days');
  if v_r.result is distinct from 'already_connected' then raise exception 'FALHOU 7: em w2 cheio %', v_r.result; end if;
  if manywolf.get_ig_token(v_a1) is distinct from 'token-1' then raise exception 'FALHOU 7: token de a1 mudou'; end if;

  -- 8. smoke estrutural (a corrida com duas conexões não roda aqui): lock do workspace antes do lock da conta
  select p.prosrc into v_src
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'save_ig_connection';
  if position('mw_ig_workspace_accounts:' in v_src) = 0
     or position('mw_ig_workspace_accounts:' in v_src) > position('mw_ig_connection:' in v_src) then
    raise exception 'FALHOU 8: lock do workspace ausente ou depois do lock da conta';
  end if;

  -- 9. uma versão, security definer com search_path vazio; só service_role executa
  select count(*) into v_n
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'save_ig_connection' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n is distinct from 1 then raise exception 'FALHOU 9: % versões com security definer', v_n; end if;
  if has_function_privilege('anon', 'manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz)', 'execute') then
    raise exception 'FALHOU 9: permissões';
  end if;

  raise exception 'OK: 3 contas connected, 4ª limit_reached sem linha e sem segredo, reconectar a 3ª com o workspace cheio, needs_reconnect contando e reconectando, disconnected fora da conta, voltando acima do limite recusada sem mudança e com vaga reconnected, limite por workspace, already_connected antes do limite nos dois sentidos, lock do workspace antes do da conta, versão e permissões passaram (rollback proposital)';
end
$$;
