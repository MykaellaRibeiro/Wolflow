begin;

-- B4.2i + L.39: segurança e saúde da conta do WhatsApp.
-- 1) B4.2i (achado do Codex na B4.1b, pend:421-423): a vaga de pending_qr expirado (qr_expired, sem número) era
--    reaproveitada com a mesma evolution_instance; um open de QR antigo daquela instância chegava com o mesmo nome e
--    conectava a conta reaberta. Agora a vaga só é reaproveitada depois que a limpeza apagou a instância
--    (evolution_deleted_at preenchido, decisão de 05/11) e volta com um nome novo (mw-<uuid novo>, evolution_deleted_at
--    limpo); evento do nome antigo cai em instância desconhecida. Vaga ainda não apagada fica para a limpeza de 24 h e o
--    start cria conta nova. O mw-wa-connect não muda: connect do nome novo dá 404 e ele cria a instância.
-- 2) L.39: mark_wa_account_missing (só service_role, chamada pelo mw-wa-worker quando o connectionState dá 404): conta
--    connected com a mesma instância vira disconnected (instance_missing) e o workspace recebe o mesmo aviso do close
--    do webhook (wa_account_disconnected, no máximo 1 por 24 h pelo notify_workspace). Repetir não muda nada.

-- a) guarda: B4.2i já no banco recusa; start_wa_connection numa versão, com o md5 (LF) de hoje (20261101120000)
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'mark_wa_account_missing') then
    raise exception 'A B4.2i já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'start_wa_connection') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'start_wa_connection'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '2c8e1094196a7065d118366a5687d6e1') then
    raise exception 'start_wa_connection diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) start_wa_connection: igual à B4.2j (20261101120000) menos a vaga reaproveitada (só com a instância já apagada, e
-- com nome novo). Mesma assinatura: create or replace mantém os grants
create or replace function manywolf.start_wa_connection(p_workspace_id uuid, p_wa_account_id uuid)
returns table (wa_account_id uuid, evolution_instance text, result text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_instance text;
  v_status text;
  v_active int;
begin
  if p_workspace_id is null then
    raise exception 'start_wa_connection: workspace obrigatório' using errcode = '22023';
  end if;

  -- duas conexões ao mesmo tempo no workspace não passam do limite
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_workspace:' || p_workspace_id::text, 0));

  update manywolf.wa_accounts a
  set status = 'disconnected', status_reason = 'qr_expired', status_event_at = now(), updated_at = now()
  where a.workspace_id = p_workspace_id and a.status = 'pending_qr'
    and a.status_event_at < now() - interval '15 minutes';

  if p_wa_account_id is not null then
    select a.id, a.evolution_instance, a.status into v_id, v_instance, v_status
    from manywolf.wa_accounts a
    where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
      and a.removed_at is null
    for update;
    if v_id is null then
      return query select null::uuid, null::text, 'not_found'::text;
      return;
    end if;
    if v_status = 'connected' then
      return query select v_id, v_instance, 'already_connected'::text;
      return;
    end if;
    if v_status = 'pending_qr' then
      return query select v_id, v_instance, 'pending'::text;
      return;
    end if;
  end if;

  select count(*) into v_active
  from manywolf.wa_accounts a
  where a.workspace_id = p_workspace_id and a.status <> 'disconnected';
  if v_active >= 3 then
    return query select null::uuid, null::text, 'limit_reached'::text;
    return;
  end if;

  if v_id is not null then
    update manywolf.wa_accounts a
    set status = 'pending_qr', status_reason = null, status_event_at = now(), disconnect_requested_at = null,
        updated_at = now()
    where a.id = v_id and a.workspace_id = p_workspace_id;
    return query select v_id, v_instance, 'reconnecting'::text;
    return;
  end if;

  -- B4.2i: vaga só com a instância já apagada pela limpeza, e com nome novo (QR antigo não conecta a conta reaberta)
  select a.id into v_id
  from manywolf.wa_accounts a
  where a.workspace_id = p_workspace_id and a.provider = 'evolution' and a.status = 'disconnected'
    and a.status_reason = 'qr_expired' and a.phone is null and a.removed_at is null
    and a.evolution_deleted_at is not null
  order by a.created_at, a.id
  limit 1
  for update;

  if v_id is not null then
    v_instance := 'mw-' || gen_random_uuid()::text;
    update manywolf.wa_accounts a
    set status = 'pending_qr', status_reason = null, status_event_at = now(), disconnect_requested_at = null,
        evolution_instance = v_instance, evolution_deleted_at = null, updated_at = now()
    where a.id = v_id and a.workspace_id = p_workspace_id;
    return query select v_id, v_instance, 'reconnecting'::text;
    return;
  end if;

  v_id := gen_random_uuid();
  v_instance := 'mw-' || v_id::text;
  insert into manywolf.wa_accounts (id, workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_id, p_workspace_id, 'evolution', v_instance, 'pending_qr', now());
  return query select v_id, v_instance, 'created'::text;
end
$$;

-- c) L.39: instância que não existe mais na Evolution (connectionState 404). true quando desconectou
create function manywolf.mark_wa_account_missing(p_wa_account_id uuid, p_instance text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  update manywolf.wa_accounts a
  set status = 'disconnected', status_reason = 'instance_missing', status_event_at = now(), updated_at = now()
  where a.id = p_wa_account_id and a.provider = 'evolution' and a.status = 'connected'
    and a.evolution_instance = p_instance and a.removed_at is null
  returning a.workspace_id into v_workspace_id;
  if v_workspace_id is null then
    return false;
  end if;
  perform manywolf.notify_workspace(v_workspace_id, 'wa_account_disconnected',
    'Um número de WhatsApp desconectou. Leia o QR Code de novo para reconectar.');
  return true;
end
$$;

revoke execute on function manywolf.mark_wa_account_missing(uuid, text) from public, anon, authenticated;
grant execute on function manywolf.mark_wa_account_missing(uuid, text) to service_role;

commit;
