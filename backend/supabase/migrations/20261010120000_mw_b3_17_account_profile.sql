begin;

-- Foto da conta renovada (B3.17): o link do CDN da Meta (profile_picture_url) expira em poucos dias e só era gravado
-- ao conectar. O job ig_media_sync (a cada 30 min por conta connected) passa a pedir GET /me?fields=profile_picture_url
-- no máximo uma vez por dia UTC com sucesso:
-- a) profile_synced_at = último sucesso, profile_attempt_at = última tentativa; as duas ocultas (o grant de select de
--    ig_accounts é por coluna, 20260924173630_mw_b1_3_ig_accounts.sql:50-51, e elas não entram);
-- b) reserva antes da chamada HTTP: passa só se a conta está connected com o token lido, sem sucesso no dia UTC e com a
--    última tentativa há mais de 1 h (ou nenhuma). Falha mantém o link antigo e libera nova tentativa depois de 1 h;
--    sucesso bloqueia até o dia seguinte. Duas reservas ao mesmo tempo: o UPDATE da segunda espera a primeira e não
--    passa mais no filtro;
-- c) gravação só de link https da Meta (host terminando em .cdninstagram.com ou .fbcdn.net, sem usuário nem porta, até
--    2048 caracteres), com a conta ainda connected e o token lido; outro formato dá 22023 sem mudar nada.
-- 190 segue o caminho atual (fail_ig_token_refresh, needs_reconnect com aviso). Só o service_role executa.

-- a) colunas
alter table manywolf.ig_accounts
  add column profile_synced_at timestamptz,
  add column profile_attempt_at timestamptz;

-- b) reserva da renovação do dia
create function manywolf.claim_ig_account_profile_refresh(p_ig_account_id uuid, p_expected_issued_at timestamptz)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_day_start timestamptz := date_trunc('day', now() at time zone 'UTC') at time zone 'UTC';
  v_id uuid;
begin
  if p_ig_account_id is null or p_expected_issued_at is null then
    raise exception 'A conta e a emissão lida são obrigatórias.' using errcode = '22023';
  end if;
  if not exists (select 1 from manywolf.ig_accounts a where a.id = p_ig_account_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  update manywolf.ig_accounts a
  set profile_attempt_at = now()
  where a.id = p_ig_account_id
    and a.status = 'connected'
    and a.token_issued_at = p_expected_issued_at
    and (a.profile_synced_at is null or a.profile_synced_at < v_day_start)
    and (a.profile_attempt_at is null or a.profile_attempt_at <= now() - interval '1 hour')
  returning a.id into v_id;
  return v_id is not null;
end
$$;

-- c) link novo da foto. Conta fora de connected ou token trocado depois da leitura: resultado obsoleto, nada muda
create function manywolf.save_ig_account_picture(p_ig_account_id uuid, p_url text, p_expected_issued_at timestamptz)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_issued_at timestamptz;
begin
  if p_ig_account_id is null or p_expected_issued_at is null then
    raise exception 'A conta e a emissão lida são obrigatórias.' using errcode = '22023';
  end if;
  select a.workspace_id, a.status, a.token_issued_at into v_workspace_id, v_status, v_issued_at
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if p_url is null or char_length(p_url) > 2048
     or p_url !~* '^https://([a-z0-9-]+\.)+(cdninstagram\.com|fbcdn\.net)(/|\?|$)' then
    raise exception 'Link da foto fora do formato.' using errcode = '22023';
  end if;
  if v_status <> 'connected' or v_issued_at is distinct from p_expected_issued_at then
    return false;
  end if;

  update manywolf.ig_accounts a
  set profile_picture_url = p_url, profile_synced_at = now(), updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;
  return true;
end
$$;

revoke execute on function manywolf.claim_ig_account_profile_refresh(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.save_ig_account_picture(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function manywolf.claim_ig_account_profile_refresh(uuid, timestamptz) to service_role;
grant execute on function manywolf.save_ig_account_picture(uuid, text, timestamptz) to service_role;

commit;
