begin;

-- L.38: grupos reais do WhatsApp por conta. A conta nasce DESLIGADA: segue o filtro de prova de hoje
-- (MW_WA_SYNC_ONLY_PREFIX no mw-wa-webhook e no mw-wa-worker: com ele só os grupos "MW teste…", sem ele só
-- connection.update). Ligada pela Wolf (scripts/wa-liberar.ts, decisões de 06/11: por conta; a conta desligada mantém o
-- secret), todos os grupos daquela conta entram, além das mensagens privadas, do status de entrega e do evento de
-- participante. O teto de 500 grupos ativos e a ordem por tamanho (apply_wa_group_sync) não mudam; a gravação de
-- mensagens de grupo (B17a, wa_group_capture) continua como está.
-- 1) wa_accounts.sync_released_at, sync_released_by e sync_released_phone: sem privilégio para o front (o grant de
--    authenticated na tabela é por coluna). Liberada vale só com o número de agora igual ao liberado: a conta que
--    reconectar com outro número volta a filtrar.
-- 2) wa_account_sync_release e wa_account_sync_revoke: só service_role (o script, pela Management API). Ligar pede conta
--    connected com número e enfileira a sincronização dos grupos; desligar volta a filtrar (os dados já gravados ficam).
-- 3) wa_sync_released(p_instance): só service_role (o mw-wa-webhook, com cache de 1 min por instância).

-- a) guarda: L.38 já no banco recusa
do $$
begin
  if exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
             and c.table_name = 'wa_accounts' and c.column_name = 'sync_released_at')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_account_sync_release', 'wa_account_sync_revoke',
                  'wa_sync_released')) then
    raise exception 'A L.38 já está no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) a liberação na conta
alter table manywolf.wa_accounts
  add column sync_released_at timestamptz,
  add column sync_released_by uuid,
  add column sync_released_phone text,
  add constraint wa_accounts_sync_released_check check (
    (sync_released_at is null and sync_released_by is null and sync_released_phone is null)
    or (sync_released_at is not null and sync_released_by is not null and sync_released_phone is not null));

-- c) ligar: conta da Evolution connected, com número e não removida; repetir atualiza quem e quando
create function manywolf.wa_account_sync_release(p_wa_account_id uuid, p_released_by uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a manywolf.wa_accounts;
begin
  select * into v_a from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.provider = 'evolution' and a.removed_at is null
  for update;
  if v_a.id is null then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if p_released_by is null or not exists (select 1 from auth.users u where u.id = p_released_by) then
    raise exception 'Usuário de quem libera inválido.' using errcode = '22023';
  end if;
  if v_a.status <> 'connected' or v_a.phone is null then
    raise exception 'Só um número conectado pode ser liberado.' using errcode = '22023';
  end if;
  update manywolf.wa_accounts a
  set sync_released_at = now(), sync_released_by = p_released_by, sync_released_phone = v_a.phone, updated_at = now()
  where a.id = v_a.id;
  -- os grupos reais vêm na próxima invocação do mw-wa-worker (não espera a sincronização diária)
  perform manywolf.enqueue_wa_job(v_a.workspace_id, 'wa_group_sync', v_a.id,
    jsonb_build_object('wa_account_id', v_a.id), interval '5 minutes');
  return jsonb_build_object('wa_account_id', v_a.id, 'workspace_id', v_a.workspace_id, 'released_at', now(),
    'final', right(v_a.phone, 4));
end
$$;

-- d) desligar: volta ao filtro de prova; os grupos, membros e contatos já gravados ficam
create function manywolf.wa_account_sync_revoke(p_wa_account_id uuid, p_revoked_by uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_a manywolf.wa_accounts;
begin
  select * into v_a from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.provider = 'evolution' and a.removed_at is null
  for update;
  if v_a.id is null then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if p_revoked_by is null or not exists (select 1 from auth.users u where u.id = p_revoked_by) then
    raise exception 'Usuário de quem revoga inválido.' using errcode = '22023';
  end if;
  if v_a.sync_released_at is null then
    raise exception 'Número sem liberação ativa.' using errcode = '22023';
  end if;
  update manywolf.wa_accounts a
  set sync_released_at = null, sync_released_by = null, sync_released_phone = null, updated_at = now()
  where a.id = v_a.id;
  return jsonb_build_object('wa_account_id', v_a.id, 'workspace_id', v_a.workspace_id, 'revoked_at', now());
end
$$;

-- e) a conta desta instância está liberada (número de agora igual ao liberado)
create function manywolf.wa_sync_released(p_instance text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from manywolf.wa_accounts a
                 where a.provider = 'evolution' and a.evolution_instance = p_instance and a.removed_at is null
                   and a.sync_released_at is not null and a.phone = a.sync_released_phone);
$$;

revoke execute on function manywolf.wa_account_sync_release(uuid, uuid), manywolf.wa_account_sync_revoke(uuid, uuid),
  manywolf.wa_sync_released(text) from public, anon, authenticated;
grant execute on function manywolf.wa_account_sync_release(uuid, uuid), manywolf.wa_account_sync_revoke(uuid, uuid),
  manywolf.wa_sync_released(text) to service_role;

commit;
