begin;

-- Renovação diária do token do Instagram (B1.5). A Meta só renova token com pelo menos 24 h e ainda não vencido;
-- o token renovado vale 60 dias a partir da renovação. O mw-job-worker faz a chamada (kind ig_token_refresh).

-- a) emissão do token atual e falhas seguidas de renovação
alter table manywolf.ig_accounts
  add column token_issued_at timestamptz,
  add column token_refresh_failures int not null default 0;
update manywolf.ig_accounts set token_issued_at = connected_at where token_issued_at is null;

-- b) mesma assinatura e corpo da B1.4a2: grava token_issued_at ao conectar e ao reconectar; token novo zera as falhas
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

  -- serializa conexões da mesma conta até o fim da transação
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_connection:' || p_ig_user_id, 0));

  select a.id, a.workspace_id, a.vault_secret_id
    into v_id, v_ws, v_secret
  from manywolf.ig_accounts a
  where a.ig_user_id = p_ig_user_id
  for update;

  if v_id is not null and v_ws is distinct from p_workspace_id then
    return query select null::uuid, 'already_connected'::text;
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

-- c) fila da renovação: conta connected, vencendo em até 10 dias e com token de pelo menos 24 h;
-- um job por conta e dia UTC (rodar duas vezes no dia não duplica). Devolve quantos jobs criou
create function manywolf.enqueue_ig_token_refresh()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select a.workspace_id, 'ig_token_refresh', jsonb_build_object('ig_account_id', a.id),
    'ig_token_refresh:' || a.id::text || ':' || to_char(now() at time zone 'UTC', 'YYYY-MM-DD')
  from manywolf.ig_accounts a
  where a.status = 'connected'
    and a.token_expires_at <= now() + interval '10 days'
    and a.token_issued_at <= now() - interval '24 hours'
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- d) renovação com sucesso: segredo no Vault, validade, emissão e falhas numa transação.
-- Conta que saiu de connected no meio (desconectada ou needs_reconnect): nada muda, devolve false
create function manywolf.save_refreshed_ig_token(p_ig_account_id uuid, p_token text, p_expires_at timestamptz)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_secret uuid;
begin
  if p_token is null or btrim(p_token) = '' or p_expires_at is null then
    raise exception 'O token e a validade são obrigatórios.' using errcode = '22023';
  end if;

  select a.workspace_id, a.status, a.vault_secret_id into v_workspace_id, v_status, v_secret
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if v_status <> 'connected' then
    return false;
  end if;

  perform vault.update_secret(v_secret, p_token);
  update manywolf.ig_accounts a
  set token_expires_at = p_expires_at, token_issued_at = now(), token_refresh_failures = 0, updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;
  return true;
end
$$;

-- e) renovação com falha: soma uma falha; token inválido (190) ou a 3ª falha seguida viram needs_reconnect, com o
-- aviso ig_account_needs_reconnect. Conta fora de connected: nada muda. Devolve o status da conta depois
create function manywolf.fail_ig_token_refresh(p_ig_account_id uuid, p_invalid_token boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_failures int;
begin
  if p_invalid_token is null then
    raise exception 'O tipo da falha é obrigatório.' using errcode = '22023';
  end if;

  select a.workspace_id, a.status, a.token_refresh_failures into v_workspace_id, v_status, v_failures
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if v_status <> 'connected' then
    return v_status;
  end if;

  v_failures := v_failures + 1;
  update manywolf.ig_accounts a
  set token_refresh_failures = v_failures, updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;

  if p_invalid_token or v_failures >= 3 then
    perform manywolf.mark_ig_account_needs_reconnect(p_ig_account_id);
    perform manywolf.notify_workspace(v_workspace_id, 'ig_account_needs_reconnect',
      manywolf.notification_text('ig_account_needs_reconnect'));
    return 'needs_reconnect';
  end if;
  return 'connected';
end
$$;

revoke execute on function manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.enqueue_ig_token_refresh() from public, anon, authenticated;
revoke execute on function manywolf.save_refreshed_ig_token(uuid, text, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.fail_ig_token_refresh(uuid, boolean) from public, anon, authenticated;
grant execute on function manywolf.save_ig_connection(uuid, text, text, text, text, text, text, timestamptz) to service_role;
grant execute on function manywolf.enqueue_ig_token_refresh() to service_role;
grant execute on function manywolf.save_refreshed_ig_token(uuid, text, timestamptz) to service_role;
grant execute on function manywolf.fail_ig_token_refresh(uuid, boolean) to service_role;

-- f) todo dia às 09:00 UTC, direto no banco (sem HTTP); o mw-job-worker processa os jobs no minuto seguinte
select cron.schedule('mw-ig-token-refresh', '0 9 * * *', $$select manywolf.enqueue_ig_token_refresh()$$);

commit;
