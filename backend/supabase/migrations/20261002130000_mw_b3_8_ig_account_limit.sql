begin;

-- Limite de 3 contas do Instagram por workspace (B3.8), antes do front (F1.1 Canais), que até aqui só travava na tela.
-- save_ig_connection conta as contas do workspace fora de disconnected; conta nova ou disconnected voltando com 3 já
-- ativas: (null, 'limit_reached'), antes do insert e do segredo no Vault. Reconectar conta connected ou needs_reconnect
-- não conta. Lock do workspace antes do lock da conta (ordem fixa): duas conexões ao mesmo tempo não passam de 3.
-- Mesma assinatura e retorno: create or replace sem overload.

-- a) guarda: a save_ig_connection do banco tem de ser a da B1.5 (20260929150000_mw_b1_5_token_refresh.sql:13-95).
-- Corpo comparado pelo md5 do prosrc com CRLF convertido em LF e recusado se sobrar \r; assinatura e atributos por
-- igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'save_ig_connection') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'save_ig_connection'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_workspace_id uuid, p_ig_user_id text, p_username text, p_name text, p_profile_picture_url text, '
             'p_account_type text, p_token text, p_token_expires_at timestamp with time zone'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(ig_account_id uuid, result text)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '01ef4c47e6abd2cc80cdae9c432cdc03') then
    raise exception 'A save_ig_connection do banco não é a da B1.5 (20260929150000); nada foi aplicado.';
  end if;
end
$$;

-- b) corpo da B1.5 com o lock do workspace e o limite; o resto igual
create or replace function manywolf.save_ig_connection(
  p_workspace_id uuid,
  p_ig_user_id text,
  p_username text,
  p_name text,
  p_profile_picture_url text,
  p_account_type text,
  p_token text,
  p_token_expires_at timestamptz
)
returns table (ig_account_id uuid, result text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_ws uuid;
  v_secret uuid;
  v_status text;
begin
  if p_workspace_id is null then
    raise exception 'save_ig_connection: workspace obrigatório' using errcode = '22023';
  end if;
  if p_ig_user_id is null or btrim(p_ig_user_id) = '' then
    raise exception 'save_ig_connection: ig_user_id obrigatório' using errcode = '22023';
  end if;
  if p_token is null or btrim(p_token) = '' then
    raise exception 'save_ig_connection: token obrigatório' using errcode = '22023';
  end if;

  -- serializa conexões do mesmo workspace (limite) e depois da mesma conta, sempre nesta ordem, até o fim da transação
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_workspace_accounts:' || p_workspace_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_connection:' || p_ig_user_id, 0));

  select a.id, a.workspace_id, a.vault_secret_id, a.status
    into v_id, v_ws, v_secret, v_status
  from manywolf.ig_accounts a
  where a.ig_user_id = p_ig_user_id
  for update;

  if v_id is not null and v_ws is distinct from p_workspace_id then
    return query select null::uuid, 'already_connected'::text;
    return;
  end if;

  -- até 3 contas fora de disconnected por workspace; a desconectada que volta conta como nova
  if (v_id is null or v_status = 'disconnected')
     and (select count(*) from manywolf.ig_accounts a
          where a.workspace_id = p_workspace_id and a.status <> 'disconnected') >= 3 then
    return query select null::uuid, 'limit_reached'::text;
    return;
  end if;

  if v_id is null then
    insert into manywolf.ig_accounts
      (workspace_id, ig_user_id, username, name, profile_picture_url, account_type,
       token_expires_at, token_issued_at, status, connected_at, updated_at)
    values
      (p_workspace_id, p_ig_user_id, p_username, p_name, p_profile_picture_url, p_account_type,
       p_token_expires_at, now(), 'connected', now(), now())
    returning id into v_id;

    v_secret := vault.create_secret(p_token, 'mw_ig_token_' || v_id::text, 'Manywolf: token do Instagram');
    update manywolf.ig_accounts set vault_secret_id = v_secret where id = v_id;

    return query select v_id, 'connected'::text;
    return;
  end if;

  if v_secret is null then
    v_secret := vault.create_secret(p_token, 'mw_ig_token_' || v_id::text, 'Manywolf: token do Instagram');
  else
    perform vault.update_secret(v_secret, p_token);
  end if;

  update manywolf.ig_accounts
  set username = p_username,
      name = p_name,
      profile_picture_url = p_profile_picture_url,
      account_type = p_account_type,
      token_expires_at = p_token_expires_at,
      token_issued_at = now(),
      token_refresh_failures = 0,
      vault_secret_id = v_secret,
      status = 'connected',
      updated_at = now()
  where id = v_id;

  return query select v_id, 'reconnected'::text;
end
$$;

revoke execute on function manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz) to service_role;

commit;
