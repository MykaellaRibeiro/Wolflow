begin;

-- Renovação amarrada ao token lido (B1.5b, revisão do Codex). O handler só lê o token se a conta ainda pode renovar
-- (connected, token de pelo menos 24 h e ainda não vencido), e o save e o fail só aplicam se token_issued_at ainda
-- for o lido. Reconexão no meio grava token e token_issued_at novos: o resultado da renovação fica obsoleto, no-op.

-- a) mesma assinatura da B1.5: a fila também exige token ainda não vencido
create or replace function manywolf.enqueue_ig_token_refresh()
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
    and a.token_expires_at > now()
    and a.token_issued_at <= now() - interval '24 hours'
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- b) token e emissão para a renovação, com as mesmas condições da fila no momento da leitura; senão null
create function manywolf.get_ig_token_for_refresh(p_ig_account_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('token', s.decrypted_secret, 'token_issued_at', a.token_issued_at)
  from manywolf.ig_accounts a
  join vault.decrypted_secrets s on s.id = a.vault_secret_id
  where a.id = p_ig_account_id
    and a.status = 'connected'
    and a.token_issued_at <= now() - interval '24 hours'
    and a.token_expires_at > now()
$$;

-- c) parâmetro novo: drop + create, sem overload
drop function manywolf.save_refreshed_ig_token(uuid, text, timestamptz);
create function manywolf.save_refreshed_ig_token(p_ig_account_id uuid, p_token text, p_expires_at timestamptz,
  p_expected_issued_at timestamptz)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_secret uuid;
  v_issued_at timestamptz;
begin
  if p_token is null or btrim(p_token) = '' or p_expires_at is null or p_expected_issued_at is null then
    raise exception 'O token, a validade e a emissão lida são obrigatórios.' using errcode = '22023';
  end if;

  select a.workspace_id, a.status, a.vault_secret_id, a.token_issued_at
    into v_workspace_id, v_status, v_secret, v_issued_at
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  -- fora de connected ou token trocado depois da leitura: resultado obsoleto, nada muda
  if v_status <> 'connected' or v_issued_at is distinct from p_expected_issued_at then
    return false;
  end if;

  perform vault.update_secret(v_secret, p_token);
  update manywolf.ig_accounts a
  set token_expires_at = p_expires_at, token_issued_at = now(), token_refresh_failures = 0, updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;
  return true;
end
$$;

drop function manywolf.fail_ig_token_refresh(uuid, boolean);
create function manywolf.fail_ig_token_refresh(p_ig_account_id uuid, p_invalid_token boolean,
  p_expected_issued_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_failures int;
  v_issued_at timestamptz;
begin
  if p_invalid_token is null or p_expected_issued_at is null then
    raise exception 'O tipo da falha e a emissão lida são obrigatórios.' using errcode = '22023';
  end if;

  select a.workspace_id, a.status, a.token_refresh_failures, a.token_issued_at
    into v_workspace_id, v_status, v_failures, v_issued_at
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  -- fora de connected ou token trocado depois da leitura: resultado obsoleto, nada muda
  if v_status <> 'connected' or v_issued_at is distinct from p_expected_issued_at then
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

revoke execute on function manywolf.enqueue_ig_token_refresh() from public, anon, authenticated;
revoke execute on function manywolf.get_ig_token_for_refresh(uuid) from public, anon, authenticated;
revoke execute on function manywolf.save_refreshed_ig_token(uuid, text, timestamptz, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.fail_ig_token_refresh(uuid, boolean, timestamptz) from public, anon, authenticated;
grant execute on function manywolf.enqueue_ig_token_refresh() to service_role;
grant execute on function manywolf.get_ig_token_for_refresh(uuid) to service_role;
grant execute on function manywolf.save_refreshed_ig_token(uuid, text, timestamptz, timestamptz) to service_role;
grant execute on function manywolf.fail_ig_token_refresh(uuid, boolean, timestamptz) to service_role;

commit;
