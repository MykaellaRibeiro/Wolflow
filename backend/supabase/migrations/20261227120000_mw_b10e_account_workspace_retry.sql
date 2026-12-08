begin;

-- B10e (05-BACKEND regras gerais, 01-PRD R17, 02-TRD: 0 DM duplicada e isolamento entre workspaces):
-- a) as 9 RPCs de service_role que o mw-job-worker chama com id de conta recebem p_workspace_id uuid default null, no
--    fim: conta que existe em outro workspace dá P0002 "Conta do Instagram não encontrada."; o null segue como antes
--    (vira obrigatório na B10i). As 3 de token passam de sql a plpgsql para poder recusar; o resto do corpo é igual.
-- b) claim_outbound_send_until: vaga numa conta de outro workspace (o da mensagem) dá o mesmo P0002, sem mudar nada.
-- c) ig_list_media: conta que o usuário não vê (RLS) dá o mesmo P0002 em vez da lista vazia.
-- d) claim_outbound_send fica só como peça interna da claim_outbound_send_until (SECURITY DEFINER): nenhum papel além
--    do dono executa.
-- e) "tentar de novo" de run_flow e send_manual_message (só admin, P0002 → 42501 → 22023): libera só quando é certo
--    que a DM não saiu; o resto recusa com o motivo da send_job_retry_block, que a list_failed_jobs também mostra.
-- f) aviso no sino quando run_flow ou send_manual_message vira dead: gatilho com o filtro no WHEN, 1 linha por admin,
--    1 aviso enquanto não lido, renovado a cada 24 h (o padrão do notify_workspace); tipo send_failed.

-- guarda: cada função alterada na versão esperada (md5 com LF), numa versão só e com os atributos de hoje; nada da B10e
do $$
declare
  v_row record;
  v_bad text[] := '{}';
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'get_ig_token' and p.pronargs = 2)
     or exists (select 1 from pg_catalog.pg_trigger t
                where t.tgrelid = 'manywolf.jobs'::regclass and t.tgname = 'jobs_send_dead_notify') then
    raise exception 'A B10e já foi aplicada (get_ig_token com workspace ou o gatilho do dead); nada foi aplicado.';
  end if;
  for v_row in
    select e.fn, e.md5, e.secdef, e.vol,
      (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = e.fn) as versions,
      (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = e.fn
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = e.md5 and p.prosecdef = e.secdef and p.provolatile = e.vol
         and p.proconfig = array['search_path=""']) as matching
    from (values
      ('get_ig_token', 'e4063894dd7187c3d85fac06d6064402', true, 's'),
      ('get_ig_token_for_refresh', '9bae33606fb767d65ebd33c73ab149b6', true, 's'),
      ('get_ig_token_for_sync', '568e240fa99d2494ede64861ef38c767', true, 's'),
      ('claim_ig_account_profile_refresh', 'a326633dfb6cd80bf6357c09db54db63', true, 'v'),
      ('fail_ig_token_refresh', '91940aa1cc359208350ce8b38b13498b', true, 'v'),
      ('save_ig_account_picture', '42d6ceb0c34ed621383f1759a1218584', true, 'v'),
      ('save_ig_contact_profile', '85272d61ef549d996516011ff2b59921', true, 'v'),
      ('save_refreshed_ig_token', 'de7c0e2d0a86de33f2e9deb5e2f2bb5e', true, 'v'),
      ('upsert_ig_media', 'ab02d63f914472f0c3da1c0cb0ce8507', true, 'v'),
      ('ig_list_media', '65c91f12c677234e696dec79ef005466', false, 's'),
      ('claim_outbound_send_until', '144d9f37a9db8e4f766b3617d5aa11b0', true, 'v'),
      ('claim_outbound_send', 'e7c014e37c04ce2718d2436df657a55c', true, 'v'),
      ('retry_job', '0ac9215231fbaf37510ca5a302aebc02', true, 'v'),
      ('list_failed_jobs', '9c4517d4d1a7f59e0f084dd4950194a6', true, 's'),
      ('notification_text', '5e4b75d1f3cff071e362dc26fc6f52a0', false, 'i')
    ) as e(fn, md5, secdef, vol)
  loop
    if v_row.versions <> 1 or v_row.matching <> 1 then
      v_bad := v_bad || v_row.fn;
    end if;
  end loop;
  if cardinality(v_bad) > 0 then
    raise exception 'Funções fora da versão esperada (%); nada foi aplicado.', array_to_string(v_bad, ', ');
  end if;
  if to_regprocedure('manywolf.send_job_retry_block(bigint)') is not null
     or to_regprocedure('manywolf.jobs_send_dead_notify()') is not null then
    raise exception 'send_job_retry_block ou jobs_send_dead_notify já existem; nada foi aplicado.';
  end if;
end
$$;

-- a) as 9 RPCs por conta: drop da assinatura antiga (sem overload) e a nova com p_workspace_id default null
drop function manywolf.get_ig_token(uuid);
drop function manywolf.get_ig_token_for_refresh(uuid);
drop function manywolf.get_ig_token_for_sync(uuid);
drop function manywolf.claim_ig_account_profile_refresh(uuid, timestamptz);
drop function manywolf.fail_ig_token_refresh(uuid, boolean, timestamptz);
drop function manywolf.save_ig_account_picture(uuid, text, timestamptz);
drop function manywolf.save_ig_contact_profile(uuid, uuid, text, text, text);
drop function manywolf.save_refreshed_ig_token(uuid, text, timestamptz, timestamptz);
drop function manywolf.upsert_ig_media(uuid, jsonb);

create function manywolf.get_ig_token(p_ig_account_id uuid, p_workspace_id uuid default null)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  return (
    select s.decrypted_secret
    from manywolf.ig_accounts a
    join vault.decrypted_secrets s on s.id = a.vault_secret_id
    where a.id = p_ig_account_id);
end
$$;

create function manywolf.get_ig_token_for_refresh(p_ig_account_id uuid, p_workspace_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  return (
    select jsonb_build_object('token', s.decrypted_secret, 'token_issued_at', a.token_issued_at)
    from manywolf.ig_accounts a
    join vault.decrypted_secrets s on s.id = a.vault_secret_id
    where a.id = p_ig_account_id
      and a.status = 'connected'
      and a.token_issued_at <= now() - interval '24 hours'
      and a.token_expires_at > now());
end
$$;

create function manywolf.get_ig_token_for_sync(p_ig_account_id uuid, p_workspace_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  return (
    select jsonb_build_object('token', s.decrypted_secret, 'token_issued_at', a.token_issued_at)
    from manywolf.ig_accounts a
    join vault.decrypted_secrets s on s.id = a.vault_secret_id
    where a.id = p_ig_account_id and a.status = 'connected');
end
$$;

create function manywolf.claim_ig_account_profile_refresh(p_ig_account_id uuid, p_expected_issued_at timestamptz,
  p_workspace_id uuid default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_day_start timestamptz := date_trunc('day', now() at time zone 'UTC') at time zone 'UTC';
  v_id uuid;
begin
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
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

create function manywolf.fail_ig_token_refresh(p_ig_account_id uuid, p_invalid_token boolean,
  p_expected_issued_at timestamptz, p_workspace_id uuid default null)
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
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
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

create function manywolf.save_ig_account_picture(p_ig_account_id uuid, p_url text, p_expected_issued_at timestamptz,
  p_workspace_id uuid default null)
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
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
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
  -- cada rótulo do host com 1 a 63 de [a-z0-9-] sem hífen na ponta, domínio da Meta, depois / ou ? ou fim; sem "#"
  if p_url is null or char_length(p_url) > 2048 or strpos(p_url, '#') > 0
     or p_url !~* '^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+(cdninstagram\.com|fbcdn\.net)([/?][^#]*)?$' then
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

create function manywolf.save_ig_contact_profile(p_ig_account_id uuid, p_contact_id uuid, p_outcome text,
  p_username text, p_name text, p_workspace_id uuid default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_old text;
  v_username text;
  v_name text;
  v_retry interval;
begin
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if p_outcome is null or p_outcome not in ('ok', 'denied', 'transient', 'unavailable', 'permission', 'paused',
    'paused_unavailable') then
    raise exception 'Resultado da busca de perfil inválido.' using errcode = '22023';
  end if;

  select a.workspace_id into v_workspace_id
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id and a.status = 'connected';
  if not found then
    raise exception 'Conta do Instagram não conectada.' using errcode = 'P0002';
  end if;

  select ct.username into v_old
  from manywolf.contacts ct
  where ct.id = p_contact_id and ct.workspace_id = v_workspace_id
    and exists (select 1 from manywolf.conversations cv
                where cv.contact_id = ct.id and cv.workspace_id = v_workspace_id
                  and cv.ig_account_id = p_ig_account_id and cv.channel = 'instagram')
  for update;
  if not found then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;

  if p_outcome = 'paused' then
    perform manywolf.pause_ig_account_sends(p_ig_account_id, now() + interval '1 hour');
    perform manywolf.notify_workspace(v_workspace_id, 'ig_account_paused',
      manywolf.notification_text('ig_account_paused'));
    return false;
  end if;

  v_username := case when p_outcome = 'ok' then nullif(btrim(p_username), '') end;
  v_name := case when p_outcome = 'ok' then nullif(btrim(p_name), '') end;
  v_retry := case when p_outcome = 'transient' then interval '1 hour' else interval '7 days' end;

  update manywolf.contacts ct
  set username = coalesce(ct.username, v_username),
      name = coalesce(ct.name, v_name),
      profile_checked_at = now(),
      profile_retry_at = now() + v_retry,
      updated_at = now()
  where ct.id = p_contact_id and ct.workspace_id = v_workspace_id;

  if p_outcome in ('unavailable', 'paused_unavailable') then
    perform manywolf.mark_contact_unreachable(p_contact_id);
  end if;
  -- B10c: 368 + 1545041 na busca de perfil: a pausa vai na mesma transação da marca
  if p_outcome = 'paused_unavailable' then
    perform manywolf.pause_ig_account_sends(p_ig_account_id, now() + interval '1 hour');
    perform manywolf.notify_workspace(v_workspace_id, 'ig_account_paused',
      manywolf.notification_text('ig_account_paused'));
    return false;
  end if;
  if p_outcome = 'permission' then
    perform manywolf.notify_workspace(v_workspace_id, 'ig_permission_error',
      manywolf.notification_text('ig_permission_error'));
  end if;

  return v_old is null and v_username is not null;
end
$$;

create function manywolf.save_refreshed_ig_token(p_ig_account_id uuid, p_token text, p_expires_at timestamptz,
  p_expected_issued_at timestamptz, p_workspace_id uuid default null)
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
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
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

create function manywolf.upsert_ig_media(p_ig_account_id uuid, p_items jsonb, p_workspace_id uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_n int;
begin
  -- B10e: conta de outro workspace (o do job): P0002
  if p_workspace_id is not null and exists (select 1 from manywolf.ig_accounts a
      where a.id = p_ig_account_id and a.workspace_id <> p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'A lista de posts é obrigatória.' using errcode = '22023';
  end if;
  select a.workspace_id into v_workspace_id from manywolf.ig_accounts a where a.id = p_ig_account_id;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  insert into manywolf.ig_media as m (workspace_id, ig_account_id, media_id, media_type, caption, media_url,
    thumbnail_url, permalink, posted_at, synced_at)
  select distinct on (i->>'id') v_workspace_id, p_ig_account_id, i->>'id', i->>'media_type', left(i->>'caption', 2200),
    i->>'media_url', i->>'thumbnail_url', i->>'permalink', (i->>'timestamp')::timestamptz, now()
  from jsonb_array_elements(p_items) i
  where jsonb_typeof(i) = 'object' and btrim(coalesce(i->>'id', '')) <> '' and i->>'timestamp' is not null
  order by i->>'id'
  on conflict (media_id) do update
  set media_type = excluded.media_type,
      caption = excluded.caption,
      media_url = excluded.media_url,
      thumbnail_url = excluded.thumbnail_url,
      permalink = excluded.permalink,
      posted_at = excluded.posted_at,
      synced_at = excluded.synced_at
  where m.ig_account_id = excluded.ig_account_id and m.workspace_id = excluded.workspace_id;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

revoke execute on function manywolf.get_ig_token(uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.get_ig_token_for_refresh(uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.get_ig_token_for_sync(uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.claim_ig_account_profile_refresh(uuid, timestamptz, uuid) from public, anon, authenticated;
revoke execute on function manywolf.fail_ig_token_refresh(uuid, boolean, timestamptz, uuid) from public, anon, authenticated;
revoke execute on function manywolf.save_ig_account_picture(uuid, text, timestamptz, uuid) from public, anon, authenticated;
revoke execute on function manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)
  from public, anon, authenticated;
revoke execute on function manywolf.save_refreshed_ig_token(uuid, text, timestamptz, timestamptz, uuid)
  from public, anon, authenticated;
revoke execute on function manywolf.upsert_ig_media(uuid, jsonb, uuid) from public, anon, authenticated;
grant execute on function manywolf.get_ig_token(uuid, uuid) to service_role;
grant execute on function manywolf.get_ig_token_for_refresh(uuid, uuid) to service_role;
grant execute on function manywolf.get_ig_token_for_sync(uuid, uuid) to service_role;
grant execute on function manywolf.claim_ig_account_profile_refresh(uuid, timestamptz, uuid) to service_role;
grant execute on function manywolf.fail_ig_token_refresh(uuid, boolean, timestamptz, uuid) to service_role;
grant execute on function manywolf.save_ig_account_picture(uuid, text, timestamptz, uuid) to service_role;
grant execute on function manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid) to service_role;
grant execute on function manywolf.save_refreshed_ig_token(uuid, text, timestamptz, timestamptz, uuid) to service_role;
grant execute on function manywolf.upsert_ig_media(uuid, jsonb, uuid) to service_role;

-- b) B10c3 + vaga na conta da mensagem; resto igual (create or replace mantém os grants)
create or replace function manywolf.claim_outbound_send_until(p_message_id uuid, p_not_after timestamptz,
  p_slot_ig_account_id uuid, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slot timestamptz;
begin
  -- B10e: vaga numa conta de outro workspace (o da mensagem): P0002, sem mudar nada
  if p_slot_ig_account_id is not null and exists (
      select 1 from manywolf.messages m join manywolf.ig_accounts a on a.id = p_slot_ig_account_id
      where m.id = p_message_id and a.workspace_id <> m.workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if p_not_after is null then
    raise exception 'O prazo do envio é obrigatório.' using errcode = '22023';
  end if;
  -- prazo já vencido: nada muda; a Edge fecha pela conferência inicial, sem envio
  if clock_timestamp() >= p_not_after then
    return jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null);
  end if;

  -- claim (run e mensagem) e depois a vaga (contador), a mesma ordem da apply_send_outcome; qualquer recusa desfaz o
  -- bloco inteiro
  begin
    if not manywolf.claim_outbound_send(p_message_id, p_job_id, p_claim_token) then
      raise exception 'A mensagem não pôde ser reservada para envio.' using errcode = 'MWNOC';
    end if;
    if p_slot_ig_account_id is not null then
      v_slot := manywolf.reserve_private_reply_slot(p_slot_ig_account_id);
      if v_slot is null then
        raise exception 'Limite de respostas privadas por hora atingido.' using errcode = 'MW750';
      end if;
    end if;
    -- o prazo de novo, no relógio real, depois de obter os locks e logo antes de confirmar
    if clock_timestamp() >= p_not_after then
      raise exception 'O prazo do envio venceu.' using errcode = 'MWDLN';
    end if;
  exception
    when sqlstate 'MWNOC' then
      return jsonb_build_object('claimed', false, 'reason', 'not_claimed', 'slot_window_start', null);
    when sqlstate 'MW750' then
      return jsonb_build_object('claimed', false, 'reason', 'slots_full', 'slot_window_start', null);
    when sqlstate 'MWDLN' then
      return jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null);
  end;
  return jsonb_build_object('claimed', true, 'reason', null, 'slot_window_start', v_slot);
end
$$;

-- c) B1.10 + conta que o usuário não vê; resto igual (create or replace mantém os grants)
create or replace function manywolf.ig_list_media(p_ig_account_id uuid, p_cursor text default null)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_ts timestamptz;
  v_id uuid;
  v_items jsonb;
  v_n int;
  v_next text;
begin
  -- B10e: conta de outro workspace ou que não existe (a RLS de ig_accounts só mostra as do usuário): P0002
  if not exists (select 1 from manywolf.ig_accounts a where a.id = p_ig_account_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if p_cursor is not null then
    begin
      v_ts := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
      v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
    exception when others then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end;
  end if;

  -- 31 linhas: a 31ª só diz se há próxima página
  select coalesce(jsonb_agg(to_jsonb(p) order by p.posted_at desc, p.id desc), '[]'::jsonb), count(*)
    into v_items, v_n
  from (
    select m.id, m.media_id, m.media_type, m.media_url, m.thumbnail_url, m.caption, m.permalink, m.posted_at
    from manywolf.ig_media m
    where m.ig_account_id = p_ig_account_id
      and m.posted_at is not null
      and (v_ts is null or (m.posted_at, m.id) < (v_ts, v_id))
    order by m.posted_at desc, m.id desc
    limit 31
  ) p;

  if v_n > 30 then
    v_items := v_items - 30;
    v_next := encode(convert_to((v_items->29->>'posted_at') || '|' || (v_items->29->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- d) claim_outbound_send só interna (a claim_outbound_send_until é SECURITY DEFINER e chama como dono)
revoke execute on function manywolf.claim_outbound_send(uuid, bigint, uuid) from public, anon, authenticated, service_role;

-- e) motivo de não tentar de novo um run_flow ou send_manual_message (null: é certo que a DM não saiu e pode tentar);
-- interna, chamada pela retry_job e pela list_failed_jobs
create function manywolf.send_job_retry_block(p_job_id bigint)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  c_cautious constant text := 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.';
  c_window constant text := 'A janela de 24 h fechou. Aguarde o contato responder.';
  v_ws uuid;
  v_kind text;
  v_payload jsonb;
  v_status text;
  v_code text;
  v_conversation uuid;
  v_last timestamptz;
  v_run record;
  v_account_status text;
  v_commented timestamptz;
begin
  select j.workspace_id, j.kind, j.payload into v_ws, v_kind, v_payload from manywolf.jobs j where j.id = p_job_id;

  if v_kind = 'send_manual_message' then
    select m.status, m.error_code, m.conversation_id into v_status, v_code, v_conversation
    from manywolf.messages m
    where m.id::text = v_payload->>'message_id' and m.workspace_id = v_ws and m.direction = 'outbound'
      and m.run_id is null and m.client_message_id is not null;
    if not found then return c_cautious; end if;
    if v_status in ('sent', 'delivered', 'read') then return 'A mensagem já foi enviada.'; end if;
    if v_status = 'sending' or (v_status = 'failed' and v_code = 'unconfirmed') then return c_cautious; end if;
    if v_status = 'failed' then return 'A mensagem não foi enviada. Envie de novo pela conversa.'; end if;
    if v_status <> 'pending' then return c_cautious; end if;
    select c.last_inbound_at into v_last
    from manywolf.conversations c where c.id = v_conversation and c.workspace_id = v_ws;
    if v_last is null or v_last <= now() - interval '24 hours' then return c_window; end if;
    return null;
  end if;

  if v_kind = 'run_flow' then
    select r.id, r.status, r.current_node_id, r.contact_id, r.source_ref, r.private_reply_sent_at,
      t.kind as trigger_kind, t.ig_account_id, f.deleted_at
      into v_run
    from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
    join manywolf.flows f on f.id = v.flow_id and f.workspace_id = r.workspace_id
    where r.id::text = v_payload->>'run_id' and r.workspace_id = v_ws;
    if not found then return c_cautious; end if;
    if v_run.deleted_at is not null then return 'O fluxo foi apagado.'; end if;
    if v_run.status in ('completed', 'failed', 'ended_window_closed', 'skipped_paused', 'expired') then
      return 'Este fluxo já terminou para este contato.';
    end if;
    if v_run.status = 'interrupted' then return 'Este fluxo foi interrompido por um comentário novo do contato.'; end if;
    if v_run.status in ('waiting_input', 'waiting_delay') then
      return 'Este fluxo está aguardando o contato e continua sozinho.';
    end if;
    if v_run.status <> 'running' then return c_cautious; end if;

    -- mensagem do nó atual: ausente ou pending pode; o resto não
    select m.status, m.error_code into v_status, v_code
    from manywolf.messages m
    where m.run_id = v_run.id and m.workspace_id = v_ws and m.node_id = v_run.current_node_id
      and m.direction = 'outbound'
    order by m.created_at desc
    limit 1;
    if found then
      if v_status in ('sent', 'delivered', 'read') then return 'A mensagem já foi enviada.'; end if;
      if v_status = 'sending' or (v_status = 'failed' and v_code = 'unconfirmed') then return c_cautious; end if;
      if v_status = 'failed' then return 'A mensagem não foi enviada. Envie de novo pela conversa.'; end if;
      if v_status <> 'pending' then return c_cautious; end if;
    end if;

    select a.status into v_account_status
    from manywolf.ig_accounts a where a.id = v_run.ig_account_id and a.workspace_id = v_ws;
    if v_account_status is distinct from 'connected' then
      return 'A conta do Instagram precisa ser reconectada antes de tentar de novo.';
    end if;

    -- o canal do próximo envio, como o motor decide: private reply (comentário, ainda sem resposta) até 7 dias do
    -- comentário; o resto, DM dentro de 24 h da última mensagem do contato
    if v_run.trigger_kind = 'ig_comment' and v_run.private_reply_sent_at is null then
      select ic.commented_at into v_commented
      from manywolf.ig_comments ic
      where ic.workspace_id = v_ws and ic.ig_account_id = v_run.ig_account_id and ic.comment_id = v_run.source_ref;
      if v_commented is null or v_commented <= now() - interval '7 days' then
        return 'Passaram 7 dias desde o comentário.';
      end if;
    else
      select c.last_inbound_at into v_last
      from manywolf.conversations c
      where c.workspace_id = v_ws and c.ig_account_id = v_run.ig_account_id and c.contact_id = v_run.contact_id;
      if v_last is null or v_last <= now() - interval '24 hours' then return c_window; end if;
    end if;
    return null;
  end if;
  return null;
end
$$;

revoke execute on function manywolf.send_job_retry_block(bigint) from public, anon, authenticated, service_role;

-- B1.11b + run_flow e send_manual_message pela send_job_retry_block; os outros kinds como antes
create or replace function manywolf.retry_job(p_job_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_kind text;
  v_status text;
  v_payload jsonb;
  v_block text;
begin
  select j.workspace_id into v_workspace_id
  from manywolf.jobs j
  where j.id = p_job_id;
  if v_workspace_id is null or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Tarefa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin']) then
    raise exception 'Seu papel neste workspace não permite reprocessar tarefas.' using errcode = '42501';
  end if;

  select j.kind, j.status, j.payload into v_kind, v_status, v_payload
  from manywolf.jobs j
  where j.id = p_job_id and j.workspace_id = v_workspace_id
  for update;
  if v_status not in ('dead', 'failed') then
    return jsonb_build_object('job_id', p_job_id, 'requeued', false);
  end if;
  if v_kind in ('run_flow', 'send_manual_message') then
    -- B10e: só quando é certo que a DM não saiu; o motivo é o mesmo da list_failed_jobs
    v_block := manywolf.send_job_retry_block(p_job_id);
    if v_block is not null then
      raise exception '%', v_block using errcode = '22023';
    end if;
  else
    if v_kind not in ('ig_token_refresh', 'ig_media_sync') then
      raise exception 'Esta tarefa não pode ser reprocessada.' using errcode = '22023';
    end if;
    if not exists (select 1 from manywolf.ig_accounts a
                   where a.id::text = v_payload->>'ig_account_id' and a.workspace_id = v_workspace_id
                     and a.status = 'connected') then
      raise exception 'A conta do Instagram precisa ser reconectada antes de reprocessar.' using errcode = '22023';
    end if;
  end if;

  update manywolf.jobs j
  set status = 'pending', max_attempts = j.attempts + 1, next_run_at = now(), locked_at = null, claim_token = null,
      updated_at = now()
  where j.id = p_job_id and j.workspace_id = v_workspace_id;
  return jsonb_build_object('job_id', p_job_id, 'requeued', true);
end
$$;

-- B1.11b + motivo e can_retry de run_flow e send_manual_message pela send_job_retry_block; os outros como antes
create or replace function manywolf.list_failed_jobs(p_workspace_id uuid)
returns table (id bigint, kind text, status text, attempts int, failed_at timestamptz, reason text, can_retry boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Sem permissão para ver as tarefas deste workspace.' using errcode = '42501';
  end if;

  return query
  select j.id, j.kind, j.status, j.attempts, j.updated_at,
         case when j.kind in ('run_flow', 'send_manual_message')
              then coalesce(b.block, 'A mensagem não foi enviada. Você pode tentar de novo.')
              else manywolf.job_failure_text(j.kind, j.last_error) end,
         case when j.kind in ('run_flow', 'send_manual_message') then b.block is null
              else (j.kind in ('ig_token_refresh', 'ig_media_sync') and exists (
                select 1 from manywolf.ig_accounts a
                where a.id::text = j.payload->>'ig_account_id' and a.workspace_id = j.workspace_id
                  and a.status = 'connected')) end
  from manywolf.jobs j
  cross join lateral (
    select case when j.kind in ('run_flow', 'send_manual_message') then manywolf.send_job_retry_block(j.id) end as block
  ) b
  where j.workspace_id = p_workspace_id and j.status in ('dead', 'failed')
  order by j.updated_at desc, j.id desc
  limit 100;
end
$$;

-- f) aviso no dead: tipo send_failed (o resto da notification_text igual; create or replace mantém os grants)
create or replace function manywolf.notification_text(p_kind text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_kind
    when 'ig_account_paused' then
      'O Instagram bloqueou os envios da conta temporariamente. Os envios voltam quando a pausa terminar.'
    when 'ig_account_needs_reconnect' then 'A conexão com o Instagram expirou. Reconecte a conta.'
    when 'ig_permission_error' then
      'O Instagram recusou o envio por falta de permissão. Reconecte a conta; se continuar, fale com o suporte.'
    when 'send_failed' then 'Há mensagens que não conseguimos enviar. Veja em Configurações › Falhas.'
  end
$$;

-- 1 linha por admin do workspace do job; sem 2º aviso enquanto o anterior não for lido, até 24 h (notify_workspace)
create function manywolf.jobs_send_dead_notify()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.workspace_id is null then
    return null;
  end if;
  -- dois jobs virando dead ao mesmo tempo: um só aviso por admin
  perform pg_advisory_xact_lock(hashtextextended('notify:' || new.workspace_id::text || ':send_failed', 0));
  insert into manywolf.notifications (workspace_id, user_id, kind, body)
  select new.workspace_id, m.user_id, 'send_failed', manywolf.notification_text('send_failed')
  from manywolf.memberships m
  where m.workspace_id = new.workspace_id and m.role = 'admin'
    and not exists (
      select 1 from manywolf.notifications n
      where n.workspace_id = new.workspace_id and n.user_id = m.user_id and n.kind = 'send_failed'
        and n.read_at is null and n.created_at > now() - interval '24 hours');
  return null;
end
$$;

revoke execute on function manywolf.jobs_send_dead_notify() from public, anon, authenticated, service_role;

-- o filtro no WHEN: os jobs do WhatsApp e do e-mail nem chamam a função
create trigger jobs_send_dead_notify
  after update of status on manywolf.jobs
  for each row
  when (new.status = 'dead' and old.status is distinct from 'dead' and new.kind in ('run_flow', 'send_manual_message'))
  execute function manywolf.jobs_send_dead_notify();

commit;
