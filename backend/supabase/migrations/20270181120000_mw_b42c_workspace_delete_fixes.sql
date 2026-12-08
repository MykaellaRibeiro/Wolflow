begin;

-- B42c · correções da conferência da B40 (planilha W100 a W103; pedido da dona, 24/11). Vai depois da B40, da B42 e
-- da B42b.
-- W100) Instagram: a assinatura da conta do cliente no Meta (subscribed_apps) sai ANTES do token. Nenhuma configuração
--       do app no Meta muda.
--       a) Desconectar (disconnect_ig_account): a conta fica disconnected na hora (a mesma resposta de antes); o token
--          fica no Vault só até o job ig_unsubscribe (mw-job-worker) cancelar a assinatura e sai logo depois. Meta que
--          falha de vez (token vencido, 4xx definitivo ou tentativas acabadas) apaga o token do mesmo jeito, com o
--          motivo em ig_accounts.meta_unsubscribe_result (cancelada, token_vencido, meta_recusou, tentativas ou prazo).
--          Enquanto espera, nenhum envio, leitura ou renovação usa esse token: get_ig_token não devolve token de conta
--          disconnected (get_ig_token_for_refresh, get_ig_token_for_sync e send_manual_message já exigiam connected).
--          Rede de segurança na ig_data_retention (cron diário que já existe): token de conta disconnected há mais de
--          1 dia sem job ig_unsubscribe vivo, ou há mais de 7 dias com qualquer job, sai com o motivo 'prazo'. O job
--          ig_unsubscribe também roda na empresa arquivada (claim_jobs; não envia nada).
--       b) Exclusão de empresa (mw-workspace-purge): o passo novo instagram_meta (workspace_deletion_ig_tokens dá os
--          tokens; a Edge cancela cada assinatura; token vencido conta como feito; W107: recusa definitiva e falha
--          passageira na última tentativa seguem com o motivo nas contagens do passo, então o Meta nunca deixa a
--          exclusão em "Falhou") vem antes do instagram, que recusa apagar token sem o instagram_meta 'ok'.
--       c) O evento de conta que não existe mais (ou está disconnected) é descartado na chegada pela mw-ig-webhook. Os
--          que já estão em webhook_events sem dono (nenhuma conta com o entry_id) saem com 30 dias na ig_data_retention.
-- W101) workspace_deletion_finish apaga os wa_results_links da empresa (também o tipo report da B22b, que a cascata não
--       leva) antes de apagar a empresa.
-- W102) workspace_delete_request: só empresa arquivada há pelo menos 24 h (hint arquivada_ha_pouco) e no máximo 3
--       empresas por pessoa em 24 h (hint limite_exclusoes; pedir de novo a mesma empresa não conta).
-- W103) workspace_delete_protected também protege o workspace do mw_wolf_workspace_id do Vault; a limpeza do Vault
--       (workspace_deletion_instagram, workspace_deletion_finish e o token do ig_unsubscribe) só apaga segredo com nome
--       'mw\_%'.
-- W105) o bloqueio automático da wolf_staff_code_confirm (3 códigos travados, B42b) faz o mesmo que o staff_block:
--       apaga as memberships 'staff' da pessoa e registra cada uma em workspace_access_log ('staff_block', sem quem fez:
--       foi o sistema), na mesma transação. Desbloquear não as devolve: a pessoa entra de novo pelo seletor.
-- Guarda: nada da B42c; a B40, a B42 e a B42b no banco; as 10 funções que mudam numa versão cada, com o md5 (LF) de
-- depois da B42b. Mesmas assinaturas, atributos e grants; as funções novas só service_role.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
             and c.table_name = 'ig_accounts' and c.column_name = 'meta_unsubscribe_result')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('ig_unsubscribe_target', 'ig_unsubscribe_finish',
                  'workspace_deletion_ig_tokens')) then
    raise exception 'A B42c já está no banco; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.workspace_deletions') is null or to_regclass('manywolf.public_name_changes') is null
     or to_regclass('manywolf.workspace_slug_tombstones') is null then
    raise exception 'A B40, a B42 e a B42b precisam estar no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('workspace_delete_request', 'd8edb7ac93e3155cd27f32b8f339aabe'),
      ('workspace_delete_protected', '648ff7767e1e1f0fc4b1ac3fe17f6d67'),
      ('workspace_deletion_step', 'ec5cae74dc4e88d66f027376e48d10ce'),
      ('workspace_deletion_instagram', '0ccaa85f68bab87bac17d75b46c25e77'),
      ('workspace_deletion_finish', '663184a66344b8e675429ed47b9cbc85'),
      ('disconnect_ig_account', 'b0f9048929f0be93b544340f844123e1'),
      ('ig_data_retention', 'ab88168a270c05b067b615070c9adb21'),
      ('claim_jobs', '05ea5924d25d15b0980bb96bc605f8e2'),
      ('get_ig_token', '2085f59a6639a5913a1532a54243dc12'),
      ('wolf_staff_code_confirm', '18e0db94543c656e71bae655299564c2') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) W100: o resultado do cancelamento da assinatura no Meta (sem grant para o front: o grant de authenticated em
-- ig_accounts é por coluna)
alter table manywolf.ig_accounts
  add column meta_unsubscribe_result text,
  add column meta_unsubscribe_at timestamptz,
  add constraint ig_accounts_meta_unsubscribe_check check (
    (meta_unsubscribe_result is null) = (meta_unsubscribe_at is null)
    and (meta_unsubscribe_result is null
         or meta_unsubscribe_result in ('cancelada', 'token_vencido', 'meta_recusou', 'tentativas', 'prazo')));

-- c) W100a: o job ig_unsubscribe (mw-job-worker)
-- o token da conta disconnected que ainda o guarda (só segredo mw_); null: nada a cancelar (reconectada, já sem token
-- ou de outro workspace)
create function manywolf.ig_unsubscribe_target(p_ig_account_id uuid, p_workspace_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('token', s.decrypted_secret, 'secret_id', a.vault_secret_id)
  from manywolf.ig_accounts a
  join vault.decrypted_secrets s on s.id = a.vault_secret_id
  where a.id = p_ig_account_id and a.workspace_id = p_workspace_id and a.status = 'disconnected'
    and s.name like 'mw\_%'
$$;

-- o fim do cancelamento: grava o motivo e apaga o token (o mesmo que o target leu, ainda disconnected; reconectada no
-- meio não muda nada). true: apagou agora
create function manywolf.ig_unsubscribe_finish(p_ig_account_id uuid, p_workspace_id uuid, p_secret_id uuid,
  p_result text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ig text;
  v_n int;
begin
  if p_result is null or p_result not in ('cancelada', 'token_vencido', 'meta_recusou', 'tentativas', 'prazo') then
    raise exception 'ig_unsubscribe_finish: motivo inválido' using errcode = '22023';
  end if;
  select a.ig_user_id into v_ig from manywolf.ig_accounts a
  where a.id = p_ig_account_id and a.workspace_id = p_workspace_id;
  if v_ig is null or p_secret_id is null then
    return false;
  end if;
  -- a mesma ordem de locks da save_ig_connection e da disconnect_ig_account
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_workspace_accounts:' || p_workspace_id::text, 0));
  if v_ig not like 'purged:%' then
    perform pg_advisory_xact_lock(hashtextextended('mw_ig_connection:' || v_ig, 0));
  end if;
  update manywolf.ig_accounts a
  set vault_secret_id = null, token_expires_at = null, meta_unsubscribe_result = p_result, meta_unsubscribe_at = now(),
      webhook_subscribed = case when p_result in ('cancelada', 'token_vencido') then false else a.webhook_subscribed end,
      updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = p_workspace_id and a.status = 'disconnected'
    and a.vault_secret_id = p_secret_id;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return false;
  end if;
  delete from vault.secrets s where s.id = p_secret_id and s.name like 'mw\_%';
  return true;
end
$$;

-- d) W100a: desconectar (corpo da B27): o token fica até o ig_unsubscribe; a resposta é a mesma de antes
create or replace function manywolf.disconnect_ig_account(p_ig_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_ig_user_id text;
  v_status text;
  v_secret uuid;
  v_at timestamptz;
begin
  select a.workspace_id, a.ig_user_id into v_ws, v_ig_user_id
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin']) then
    raise exception 'Sem permissão para desconectar esta conta.' using errcode = '42501';
  end if;

  -- a mesma ordem de locks da save_ig_connection: uma reconexão em curso termina antes ou começa depois
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_workspace_accounts:' || v_ws::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_connection:' || v_ig_user_id, 0));
  select a.status, a.vault_secret_id, a.disconnected_at into v_status, v_secret, v_at
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id and a.workspace_id = v_ws
  for update;

  if v_status = 'disconnected' and v_at is not null then
    return jsonb_build_object('disconnected', true, 'disconnected_at', v_at, 'purge_after', v_at + interval '30 days');
  end if;

  v_at := now();
  -- B42c (W100): o token fica no Vault só até o cancelamento da assinatura no Meta (job ig_unsubscribe); nada o usa
  -- enquanto isso (a conta já está disconnected)
  update manywolf.ig_accounts a
  set status = 'disconnected', disconnected_at = v_at, token_expires_at = null, meta_unsubscribe_result = null,
      meta_unsubscribe_at = null, updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_ws;
  if v_secret is not null then
    insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
    values (v_ws, 'ig_unsubscribe', jsonb_build_object('ig_account_id', p_ig_account_id),
      'ig_unsubscribe:' || p_ig_account_id::text || ':' || v_secret::text)
    on conflict (dedupe_key) do nothing;
  end if;

  return jsonb_build_object('disconnected', true, 'disconnected_at', v_at, 'purge_after', v_at + interval '30 days');
end
$$;

-- e) W100a: o token de conta disconnected não sai para envio nem leitura (corpo da B10e)
create or replace function manywolf.get_ig_token(p_ig_account_id uuid, p_workspace_id uuid DEFAULT NULL::uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    -- B42c (W100): o token que espera o cancelamento no Meta não é usado
    where a.id = p_ig_account_id and a.status <> 'disconnected');
end
$function$;

-- f) W100a: o ig_unsubscribe também na empresa arquivada (corpo da B42)
create or replace function manywolf.claim_jobs(p_kinds text[], p_limit integer DEFAULT 20, p_per_workspace integer DEFAULT 5)
 RETURNS SETOF manywolf.jobs
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  -- recupera presos sem esperar linhas travadas; esgotados viram dead. B10f: rascunho da IA preso vira dead em qualquer
  -- tentativa (a IA pode ter sido chamada; voltar para a fila chamaria de novo); a fail_orphan_ai_flow_drafts fecha o
  -- draft
  with presos as (
    select id
    from manywolf.jobs
    where status = 'running' and locked_at < now() - interval '10 minutes'
    for update skip locked
  )
  update manywolf.jobs j
  set status = case when j.attempts >= j.max_attempts or j.kind = 'ai_flow_draft' then 'dead' else 'pending' end,
      last_error = case when j.attempts >= j.max_attempts then 'tentativas esgotadas: worker não finalizou'
                        when j.kind = 'ai_flow_draft' then 'worker não finalizou: o rascunho da IA não é gerado de novo'
                        else j.last_error end,
      locked_at = null,
      claim_token = null,
      updated_at = now()
  from presos p
  where j.id = p.id;

  return query
  with travados as (
    select j.id, j.workspace_id, j.next_run_at
    from manywolf.jobs j
    where j.status = 'pending'
      and j.next_run_at <= now()
      and j.attempts < j.max_attempts
      and j.kind = any (p_kinds)
      -- B38: job de workspace arquivado não é pego (fica pending); só o processamento do webhook do WhatsApp
      -- (wa_process_event, só recebe) segue. B42: e a renovação do token do Instagram (ig_token_refresh, não envia).
      -- B42c: e o cancelamento da assinatura do Instagram no Meta (ig_unsubscribe, não envia)
      and (j.workspace_id is null or j.kind in ('wa_process_event', 'ig_token_refresh', 'ig_unsubscribe')
           or not exists (select 1 from manywolf.workspaces w where w.id = j.workspace_id and w.archived_at is not null))
    order by j.next_run_at, j.id
    limit p_limit * 5
    for update skip locked
  ),
  escolhidos as (
    select t.id
    from (
      select id, next_run_at,
             row_number() over (partition by workspace_id order by next_run_at, id) as rn
      from travados
    ) t
    where t.rn <= p_per_workspace
    order by t.next_run_at, t.id
    limit p_limit
  )
  update manywolf.jobs j
  set status = 'running', locked_at = now(), attempts = j.attempts + 1,
      claim_token = gen_random_uuid(), updated_at = now()
  from escolhidos e
  where j.id = e.id
  returning j.*;
end
$function$;

-- g) W100a e W100c: a rotina diária (corpo da B27c) com a rede de segurança do token e os eventos sem dono
create or replace function manywolf.ig_data_retention()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_n int := 0;
  v_r jsonb;
  v_acc record;
  v_batch int;
  i int;
begin
  for v_id in
    select a.id from manywolf.ig_accounts a
    where a.status = 'disconnected' and a.disconnected_at <= now() - interval '30 days'
    order by a.disconnected_at
  loop
    -- B27c: uma conta por vez; o erro de uma desfaz só ela, vai para o log (o id interno e o código) e a rotina segue.
    -- Conta pulada pelo purge (reconectada no meio) não conta
    begin
      v_r := manywolf.ig_account_purge(v_id);
      if not (v_r ? 'skipped') then
        v_n := v_n + 1;
      end if;
    exception when others then
      raise warning 'mw-ig-data-retention: conta % não apagada (%: %)', v_id, sqlstate, sqlerrm;
    end;
  end loop;

  -- B42c (W100a): o token da conta desconectada não fica no Vault: sem job ig_unsubscribe vivo há mais de 1 dia, ou
  -- com qualquer job há mais de 7 dias, sai com o motivo 'prazo'
  for v_acc in
    select a.id, a.workspace_id, a.vault_secret_id from manywolf.ig_accounts a
    where a.status = 'disconnected' and a.vault_secret_id is not null and a.disconnected_at <= now() - interval '1 day'
      and (a.disconnected_at <= now() - interval '7 days'
           or not exists (select 1 from manywolf.jobs j
                          where j.kind = 'ig_unsubscribe' and j.status in ('pending', 'running')
                            and j.payload ->> 'ig_account_id' = a.id::text))
    order by a.disconnected_at
  loop
    begin
      perform manywolf.ig_unsubscribe_finish(v_acc.id, v_acc.workspace_id, v_acc.vault_secret_id, 'prazo');
    exception when others then
      raise warning 'mw-ig-data-retention: token da conta % não apagado (%: %)', v_acc.id, sqlstate, sqlerrm;
    end;
  end loop;

  -- B42c (W100c): eventos do Instagram sem dono (nenhuma conta com o entry_id) com mais de 30 dias, em lotes de 5.000
  -- (até 10 por dia; o resto no dia seguinte)
  for i in 1 .. 10 loop
    delete from manywolf.webhook_events e
    where e.id in (select w.id from manywolf.webhook_events w
                   where w.provider = 'instagram' and w.received_at < now() - interval '30 days'
                     and not exists (select 1 from manywolf.ig_accounts a where a.ig_user_id = w.payload ->> 'entry_id')
                   limit 5000);
    get diagnostics v_batch = row_count;
    exit when v_batch < 5000;
  end loop;
  return v_n;
end
$$;

-- h) W100b: os tokens das contas do Instagram da empresa na vez (a Edge cancela cada assinatura antes do passo
-- instagram); só segredo mw_
create function manywolf.workspace_deletion_ig_tokens(p_id uuid, p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
begin
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'token', s.decrypted_secret) order by a.id)
                   from manywolf.ig_accounts a
                   join vault.decrypted_secrets s on s.id = a.vault_secret_id
                   where a.workspace_id = v_d.workspace_id and s.name like 'mw\_%'), '[]'::jsonb);
end
$$;

-- i) W100b: o passo instagram_meta (corpo da B40)
create or replace function manywolf.workspace_deletion_step(p_id uuid, p_token uuid, p_step text, p_counts jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_counts jsonb := coalesce(p_counts, '{}'::jsonb);
begin
  -- B42c (W100b): instagram_meta, o cancelamento das assinaturas no Meta, antes do passo instagram
  if p_step is null or p_step not in ('whatsapp', 'instagram_meta', 'email', 'storage') then
    raise exception 'workspace_deletion_step: passo inválido' using errcode = '22023';
  end if;
  if jsonb_typeof(v_counts) <> 'object' or exists (select 1 from jsonb_each(v_counts) e
                                                   where jsonb_typeof(e.value) <> 'number' or e.key !~ '^[a-z_]{1,30}$') then
    raise exception 'workspace_deletion_step: só contagens' using errcode = '22023';
  end if;
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  update manywolf.workspace_deletions d
  set steps = d.steps || jsonb_build_object(p_step, v_counts || jsonb_build_object('status', 'ok', 'at', now())),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', p_step, 'status', 'ok');
end
$$;

-- j) W100b e W103: o passo instagram (corpo da B40): com token, só depois do instagram_meta; Vault só mw_
create or replace function manywolf.workspace_deletion_instagram(p_id uuid, p_token uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_acc record;
  v_accounts int := 0;
  v_tokens int := 0;
  v_events int := 0;
  v_n int;
  v_secret uuid;
begin
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  if (v_d.steps -> 'whatsapp' ->> 'status') is distinct from 'ok' then
    raise exception 'workspace_deletion_instagram: o WhatsApp ainda não saiu' using errcode = '22023';
  end if;
  -- B42c (W100b): o token só sai depois de a assinatura no Meta ter saído
  if (v_d.steps -> 'instagram_meta' ->> 'status') is distinct from 'ok'
     and exists (select 1 from manywolf.ig_accounts a
                 where a.workspace_id = v_d.workspace_id and a.vault_secret_id is not null) then
    raise exception 'workspace_deletion_instagram: a assinatura no Meta ainda não saiu' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_workspace_accounts:' || v_d.workspace_id::text, 0));
  for v_acc in
    select a.id, a.ig_user_id from manywolf.ig_accounts a where a.workspace_id = v_d.workspace_id order by a.id
  loop
    if v_acc.ig_user_id not like 'purged:%' then
      perform pg_advisory_xact_lock(hashtextextended('mw_ig_connection:' || v_acc.ig_user_id, 0));
    end if;
    select a.vault_secret_id into v_secret from manywolf.ig_accounts a where a.id = v_acc.id for update;
    if v_secret is not null then
      -- B42c (W103): só segredo mw_
      delete from vault.secrets v where v.id = v_secret and v.name like 'mw\_%';
      get diagnostics v_n = row_count;
      v_tokens := v_tokens + v_n;
    end if;
    update manywolf.ig_accounts a
    set status = 'disconnected', disconnected_at = coalesce(a.disconnected_at, now()), vault_secret_id = null,
        token_expires_at = null, webhook_subscribed = false, updated_at = now()
    where a.id = v_acc.id;
    if v_acc.ig_user_id like 'purged:%' then
      with d as (delete from manywolf.webhook_events e
                 where e.provider = 'instagram' and md5(e.payload ->> 'entry_id') = split_part(v_acc.ig_user_id, ':', 2)
                 returning 1)
      select count(*) into v_n from d;
    else
      with d as (delete from manywolf.webhook_events e
                 where e.provider = 'instagram' and e.payload ->> 'entry_id' = v_acc.ig_user_id
                 returning 1)
      select count(*) into v_n from d;
    end if;
    v_events := v_events + v_n;
    v_accounts := v_accounts + 1;
  end loop;
  update manywolf.workspace_deletions d
  set steps = d.steps || jsonb_build_object('instagram', jsonb_build_object('status', 'ok', 'at', now(),
        'contas', v_accounts, 'tokens', v_tokens, 'eventos', v_events)),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', 'instagram', 'status', 'ok', 'contas', v_accounts, 'tokens', v_tokens,
    'eventos', v_events);
end
$$;

-- k) W101 e W103: o banco (corpo da B42b): os links de resultados antes da empresa; Vault só mw_
create or replace function manywolf.workspace_deletion_finish(p_id uuid, p_token uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_d manywolf.workspace_deletions;
  v_ws manywolf.workspaces;
  v_out jsonb := '{}'::jsonb;
  v_n int;
begin
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  if exists (select 1 from unnest(array['whatsapp', 'instagram', 'email', 'storage']) s(k)
             where (v_d.steps -> s.k ->> 'status') is distinct from 'ok') then
    raise exception 'workspace_deletion_finish: passo anterior sem ok' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = v_d.workspace_id for update;
  if found then
    if v_ws.archived_at is null or v_ws.delete_requested_at is null then
      raise exception 'workspace_deletion_finish: a empresa não está marcada para apagar' using errcode = '22023';
    end if;
    if manywolf.workspace_delete_protected(v_ws.id) then
      raise exception 'workspace_deletion_finish: empresa da Wolf' using errcode = '42501';
    end if;

    -- segredos do Vault que a cascata não leva (B42c, W103: só os de nome mw_)
    with d as (delete from vault.secrets s where s.name like 'mw\_%' and s.id in (
                 select a.vault_secret_id from manywolf.ig_accounts a
                 where a.workspace_id = v_ws.id and a.vault_secret_id is not null
                 union all
                 select m.token_vault_id from manywolf.meta_capi_settings m
                 where m.workspace_id = v_ws.id and m.token_vault_id is not null
                 union all
                 select s.secret_vault_id from manywolf.sales_sources s
                 where s.workspace_id = v_ws.id and s.secret_vault_id is not null)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('segredos', v_n);
    -- eventos crus dos webhooks sem workspace_id: Evolution pela instância, vendas pela fonte
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'evolution'
                 and e.payload ->> 'instance' in (select a.evolution_instance from manywolf.wa_accounts a
                                                  where a.workspace_id = v_ws.id and a.evolution_instance is not null)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('eventos_whatsapp', v_n);
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'sales'
                 and split_part(e.event_id, ':', 1) in (select s.id::text from manywolf.sales_sources s
                                                         where s.workspace_id = v_ws.id)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('eventos_vendas', v_n);
    delete from manywolf.contact_import_purge p where p.workspace_id = v_ws.id;
    -- B42c (W101): os links de resultados (campanha, e-mail e o relatório do cliente da B22b, que não tem campanha e a
    -- cascata não leva); o nome público de cada um sai junto, em cascata
    with d as (delete from manywolf.wa_results_links k where k.workspace_id = v_ws.id returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('links_resultados', v_n);
    -- os contatos antes (com os grupos, vendas e comentários ainda no banco, o SET NULL do contato nessas linhas não
    -- depende da ordem da cascata) e depois a empresa, com tudo em cascata
    -- B42b (W096): o endereço atual e os antigos ficam reservados para sempre (os links dela, que estão debaixo dele,
    -- dão não encontrado e nenhuma outra empresa os pega)
    insert into manywolf.workspace_slug_tombstones (slug)
    select s.slug from manywolf.workspace_slugs s where s.workspace_id = v_ws.id
    on conflict (slug) do nothing;
    delete from manywolf.contacts c where c.workspace_id = v_ws.id;
    delete from manywolf.workspaces w where w.id = v_ws.id;
    v_out := v_out || jsonb_build_object('workspace', 1);
  else
    v_out := v_out || jsonb_build_object('workspace', 0);
  end if;

  update manywolf.workspace_deletions d
  set status = 'done', claim_token = null, locked_at = null, last_error = null, finished_at = now(),
      steps = d.steps || jsonb_build_object('database', v_out || jsonb_build_object('status', 'ok', 'at', now())),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', 'database', 'status', 'ok') || v_out;
end
$function$;

-- l) W103: a empresa da Wolf também pelo mw_wolf_workspace_id do Vault (corpo da B40)
create or replace function manywolf.workspace_delete_protected(p_workspace_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from manywolf.email_domain_root_grants g where g.workspace_id = p_workspace_id)
      or exists (select 1 from manywolf.email_domains d
                 where d.workspace_id = p_workspace_id and manywolf.email_domain_reserved_name(d.name))
      -- B42c (W103): o workspace da Wolf gravado no Vault
      or exists (select 1 from vault.decrypted_secrets s
                 where s.name = 'mw_wolf_workspace_id' and btrim(s.decrypted_secret) = p_workspace_id::text)
$$;

-- m) W102: o pedido (corpo da B40): arquivada há 24 h e até 3 empresas por pessoa em 24 h
create or replace function manywolf.workspace_delete_request(p_id uuid, p_confirm_name text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_ws manywolf.workspaces;
  v_d manywolf.workspace_deletions;
  v_at timestamptz := now();
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- a mesma trava de restaurar e renomear: nenhum dos dois corre junto com o pedido
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = p_id for update;
  if not found then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;
  if v_ws.archived_at is null then
    raise exception 'Arquive a empresa antes de apagar.' using errcode = '22023';
  end if;
  -- B42c (W102): só depois de 24 h arquivada (o que estava rodando antes de arquivar já terminou)
  if v_ws.archived_at > v_at - interval '24 hours' then
    raise exception 'A empresa precisa estar arquivada há pelo menos 24 horas para ser apagada.'
      using errcode = '22023', hint = 'arquivada_ha_pouco';
  end if;
  if p_confirm_name is null or lower(btrim(p_confirm_name)) <> lower(btrim(v_ws.name)) then
    raise exception 'Digite o nome da empresa para confirmar.' using errcode = '22023';
  end if;
  if manywolf.workspace_delete_protected(p_id) then
    raise exception 'Esta empresa é da Wolf e não pode ser apagada.' using errcode = '22023';
  end if;

  select * into v_d from manywolf.workspace_deletions d where d.workspace_id = p_id for update;
  if not found then
    -- B42c (W102): no máximo 3 empresas por pessoa em 24 h (pedir de novo a mesma empresa não conta)
    perform pg_advisory_xact_lock(hashtextextended('mw_workspace_deletions_by:' || auth.uid()::text, 0));
    if (select count(*) from manywolf.workspace_deletions d
        where d.requested_by = auth.uid() and d.requested_at > v_at - interval '24 hours') >= 3 then
      raise exception 'Você já pediu 3 exclusões nas últimas 24 horas. Tente de novo mais tarde.'
        using errcode = '22023', hint = 'limite_exclusoes';
    end if;
    insert into manywolf.workspace_deletions (workspace_id, workspace_name, requested_by, requested_at)
    values (p_id, v_ws.name, auth.uid(), v_at)
    returning * into v_d;
  elsif v_d.status = 'failed' then
    -- o que falhou volta para a fila: os passos 'ok' ficam e não rodam de novo; nova rodada de 5 tentativas
    update manywolf.workspace_deletions d
    set status = 'pending', attempts = 0, next_run_at = v_at, last_error = null, notified_at = null,
        requests = d.requests + 1, updated_at = v_at
    where d.id = v_d.id
    returning * into v_d;
  end if;
  if v_ws.delete_requested_at is null then
    update manywolf.workspaces w set delete_requested_at = v_at where w.id = p_id;
  end if;
  return jsonb_build_object('id', v_d.id, 'workspace_id', p_id, 'name', v_d.workspace_name, 'status', 'apagando',
    'requested_at', v_d.requested_at);
end
$$;

-- n) W105: o bloqueio automático tira as memberships da equipe (corpo da B42b)
create or replace function manywolf.wolf_staff_code_confirm(p_user_id uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_c manywolf.wolf_staff_codes;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or v_email is null or not manywolf.wolf_staff_email_ok(v_email) then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- B42: 8 dígitos
  if p_code is null or p_code !~ '^[0-9]{8}$' then
    raise exception 'Digite os 8 números do código.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  select * into v_staff from manywolf.wolf_staff s where s.user_id = p_user_id for update;
  if found and v_staff.blocked_at is not null then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- B42b: verificado há mais de 90 dias pede um código novo
  if found and v_staff.verified_at > now() - interval '90 days' and v_staff.email = v_email then
    return jsonb_build_object('status', 'verified');
  end if;
  select * into v_c from manywolf.wolf_staff_codes c
  where c.user_id = p_user_id and c.used_at is null
  order by c.created_at desc, c.id
  limit 1
  for update;
  if not found or v_staff.user_id is null then
    return jsonb_build_object('status', 'no_code');
  end if;
  if v_c.attempts >= 5 then
    return jsonb_build_object('status', 'locked');
  end if;
  if v_c.expires_at <= now() then
    return jsonb_build_object('status', 'expired');
  end if;
  -- B42: comparação em tempo constante
  if not manywolf.ct_equal(v_c.code_hash, manywolf.wolf_staff_code_hash(p_user_id, p_code)) then
    update manywolf.wolf_staff_codes c set attempts = c.attempts + 1 where c.id = v_c.id;
    -- B42b (W084): no 3º código travado desde o último acerto ou desbloqueio, a pessoa fica bloqueada (sai pelo
    -- staff_unblock)
    if v_c.attempts + 1 >= 5 and (
        select count(*) from manywolf.wolf_staff_codes c
        where c.user_id = p_user_id and c.attempts >= 5
          and c.created_at > coalesce(greatest(
            (select max(e.created_at) from manywolf.wolf_staff_events e where e.user_id = p_user_id and e.action = 'unblock'),
            (select max(k.used_at) from manywolf.wolf_staff_codes k where k.user_id = p_user_id)), '-infinity')) >= 3 then
      update manywolf.wolf_staff s
      set blocked_at = now(), blocked_reason = 'Bloqueado: 3 códigos travados por erro.', blocked_by = null, updated_at = now()
      where s.user_id = p_user_id;
      insert into manywolf.wolf_staff_events (user_id, actor_id, action, reason)
      values (p_user_id, null, 'block', '3 códigos travados por erro');
      -- B42c (W105): como o staff_block, as memberships da equipe saem na mesma transação, cada uma no registro (sem
      -- quem fez: foi o sistema); as 'direct' ficam. Desbloquear não as devolve
      with d as (delete from manywolf.memberships m where m.user_id = p_user_id and m.source = 'staff'
                 returning m.workspace_id)
      insert into manywolf.workspace_access_log (workspace_id, user_id, action, target_user_id)
      select d.workspace_id, null, 'staff_block', p_user_id from d;
      return jsonb_build_object('status', 'blocked', 'restantes', 0);
    end if;
    return jsonb_build_object('status', case when v_c.attempts + 1 >= 5 then 'locked' else 'wrong' end,
      'restantes', 5 - (v_c.attempts + 1));
  end if;
  update manywolf.wolf_staff_codes c set used_at = now() where c.id = v_c.id;
  update manywolf.wolf_staff s set email = v_email, verified_at = now(), updated_at = now() where s.user_id = p_user_id;
  return jsonb_build_object('status', 'verified');
end
$function$;

-- o) grants: as novas só service_role (mw-job-worker e mw-workspace-purge); as trocadas mantêm os de antes
revoke execute on function manywolf.ig_unsubscribe_target(uuid, uuid), manywolf.ig_unsubscribe_finish(uuid, uuid, uuid, text),
  manywolf.workspace_deletion_ig_tokens(uuid, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.ig_unsubscribe_target(uuid, uuid), manywolf.ig_unsubscribe_finish(uuid, uuid, uuid, text),
  manywolf.workspace_deletion_ig_tokens(uuid, uuid)
  to service_role;

commit;
