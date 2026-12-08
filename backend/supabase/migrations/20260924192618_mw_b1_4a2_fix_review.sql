begin;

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
       token_expires_at, status, connected_at, updated_at)
    values
      (p_workspace_id, p_ig_user_id, p_username, p_name, p_profile_picture_url, p_account_type,
       p_token_expires_at, 'connected', now(), now())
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
