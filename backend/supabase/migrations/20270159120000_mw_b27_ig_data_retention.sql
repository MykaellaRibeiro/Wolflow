begin;

-- B27: exclusão de dados do Instagram em 30 dias (dona, 13/11). A política publicada (/privacidade e
-- /exclusao-de-dados) promete: "depois da desconexão ou de um pedido de exclusão, apagamos os dados em até 30 dias".
-- Até aqui nenhuma função levava uma conta do Instagram para disconnected e não havia a data da desconexão; decisão da
-- dona (13/11): botão Desconectar, só admin; needs_reconnect não conta.
-- 1) ig_accounts.disconnected_at (nova).
-- 2) disconnect_ig_account(conta) (authenticated, só admin do workspace da conta; senão 42501 com o mesmo texto para
--    conta inexistente): sob os locks da save_ig_connection (workspace e depois conta), apaga o token do Vault na hora e
--    marca disconnected com a data; de novo, devolve a mesma data. Reconectar (save_ig_connection, sem mudança) volta
--    para connected e cria outro token: a rotina só olha disconnected.
-- 3) ig_erase_contact_data(workspace, contato, contas) (interna, sem grant): apaga, desse contato e só nessas contas do
--    Instagram, os eventos do webhook (pelo id do contato no Instagram), os runs dos gatilhos dessas contas (com passos
--    e respostas públicas, em cascata), as conversas (com as mensagens) e os comentários. Sem nenhum outro dado (outra
--    conversa, comentário ou run, canal de WhatsApp, e-mail, telefone, venda, grupo, campanha ou consentimento de
--    e-mail), o contato sai. Com outro dado e sem nada de outra conta do Instagram, fica sem o vínculo com o Instagram
--    (canal instagram, username, foto e marcas do perfil). Com dado de outra conta do Instagram, fica como está.
-- 4) ig_account_purge(conta) (service_role): cada contato da conta pela 3, o que sobrar da conta (comentário sem
--    contato, eventos do webhook da conta) e o token, se ainda houver. A linha da conta fica (status e data).
-- 5) ig_data_retention() (service_role; cron diário mw-ig-data-retention, como dono, direto no banco): conta
--    disconnected há mais de 30 dias pela 4. Idempotente; roda todo dia, então o que a Meta ainda mandar depois também
--    sai.
-- 6) ig_contact_erase(@usuario, aplicar) (service_role; scripts/excluir-instagram.ts): pedido por e-mail. Acha o
--    contato pelo username em todos os workspaces e apaga pela 3, em todas as contas do Instagram do workspace. Sem
--    aplicar, faz o mesmo dentro de um bloco desfeito no fim e devolve o que sairia.
-- Nada de WolfOS: só o schema manywolf e os segredos mw_ig_token_* do Vault. Guarda: nada da B27; has_role e
-- save_ig_connection numa versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'ig_accounts'
             and column_name = 'disconnected_at')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('disconnect_ig_account', 'ig_erase_contact_data',
                  'ig_account_purge', 'ig_data_retention', 'ig_contact_erase'))
     or exists (select 1 from cron.job c where c.jobname = 'mw-ig-data-retention') then
    raise exception 'A B27 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('has_role', 'af22970335ad9a2f286157e87a5f6164'),
                             ('save_ig_connection', '32da6da008dad3e8ce1464c056a4bdd7') loop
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

-- b) data da desconexão
alter table manywolf.ig_accounts add column disconnected_at timestamptz;

-- c) botão Desconectar
create function manywolf.disconnect_ig_account(p_ig_account_id uuid)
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

  if v_secret is not null then
    delete from vault.secrets s where s.id = v_secret;
  end if;
  v_at := now();
  update manywolf.ig_accounts a
  set status = 'disconnected', disconnected_at = v_at, vault_secret_id = null, token_expires_at = null,
      updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_ws;

  return jsonb_build_object('disconnected', true, 'disconnected_at', v_at, 'purge_after', v_at + interval '30 days');
end
$$;

-- d) os dados do Instagram de um contato, nas contas dadas
create function manywolf.ig_erase_contact_data(p_workspace_id uuid, p_contact_id uuid, p_ig_account_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_igsids text[];
  v_entries text[];
  v_runs uuid[];
  v_events int;
  v_n_runs int;
  v_messages int;
  v_conversations int;
  v_comments int;
  v_fate text;
begin
  if p_workspace_id is null or p_contact_id is null or p_ig_account_ids is null then
    raise exception 'ig_erase_contact_data: workspace, contato e contas obrigatórios' using errcode = '22023';
  end if;

  select coalesce(array_agg(cc.external_id), '{}') into v_igsids
  from manywolf.contact_channels cc
  where cc.workspace_id = p_workspace_id and cc.contact_id = p_contact_id and cc.channel = 'instagram';
  select coalesce(array_agg(a.ig_user_id), '{}') into v_entries
  from manywolf.ig_accounts a
  where a.workspace_id = p_workspace_id and a.id = any (p_ig_account_ids);

  -- eventos do webhook dessas contas com o contato (mensagem, clique, leitura e comentário)
  with d as (
    delete from manywolf.webhook_events e
    where e.provider = 'instagram' and e.payload ->> 'entry_id' = any (v_entries)
      and (e.payload -> 'event' -> 'sender' ->> 'id' = any (v_igsids)
           or e.payload -> 'event' -> 'recipient' ->> 'id' = any (v_igsids)
           or e.payload -> 'event' -> 'value' -> 'from' ->> 'id' = any (v_igsids))
    returning 1)
  select count(*) into v_events from d;

  -- runs dos gatilhos dessas contas; quem apontava para eles como interrupção perde o ponteiro
  select coalesce(array_agg(r.id), '{}') into v_runs
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.workspace_id = p_workspace_id and r.contact_id = p_contact_id and t.ig_account_id = any (p_ig_account_ids);
  update manywolf.flow_runs r set interrupted_by_run_id = null
  where r.workspace_id = p_workspace_id and r.interrupted_by_run_id = any (v_runs) and not (r.id = any (v_runs));
  delete from manywolf.flow_runs r where r.workspace_id = p_workspace_id and r.id = any (v_runs);
  v_n_runs := coalesce(array_length(v_runs, 1), 0);

  select count(*) into v_messages
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where c.workspace_id = p_workspace_id and c.contact_id = p_contact_id and c.ig_account_id = any (p_ig_account_ids);
  with d as (
    delete from manywolf.conversations c
    where c.workspace_id = p_workspace_id and c.contact_id = p_contact_id and c.ig_account_id = any (p_ig_account_ids)
    returning 1)
  select count(*) into v_conversations from d;

  with d as (
    delete from manywolf.ig_comments ic
    where ic.workspace_id = p_workspace_id and ic.contact_id = p_contact_id and ic.ig_account_id = any (p_ig_account_ids)
    returning 1)
  select count(*) into v_comments from d;

  if not exists (select 1 from manywolf.conversations c where c.workspace_id = p_workspace_id and c.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.ig_comments ic
                     where ic.workspace_id = p_workspace_id and ic.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.flow_runs r where r.workspace_id = p_workspace_id and r.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.contact_channels cc
                     where cc.workspace_id = p_workspace_id and cc.contact_id = p_contact_id and cc.channel <> 'instagram')
     and not exists (select 1 from manywolf.contacts ct where ct.id = p_contact_id and ct.workspace_id = p_workspace_id
                       and (ct.email is not null or ct.phone is not null))
     and not exists (select 1 from manywolf.sales s where s.workspace_id = p_workspace_id and s.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.wa_group_participants g
                     where g.workspace_id = p_workspace_id and g.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.wa_group_events g
                     where g.workspace_id = p_workspace_id and g.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.email_campaign_recipients er
                     where er.workspace_id = p_workspace_id and er.contact_id = p_contact_id)
     and not exists (select 1 from manywolf.contact_email_consents ec
                     where ec.workspace_id = p_workspace_id and ec.contact_id = p_contact_id) then
    delete from manywolf.contacts ct where ct.id = p_contact_id and ct.workspace_id = p_workspace_id;
    v_fate := 'deleted';
  elsif exists (select 1 from manywolf.conversations c
                where c.workspace_id = p_workspace_id and c.contact_id = p_contact_id and c.ig_account_id is not null)
     or exists (select 1 from manywolf.ig_comments ic where ic.workspace_id = p_workspace_id and ic.contact_id = p_contact_id)
     or exists (select 1 from manywolf.flow_runs r where r.workspace_id = p_workspace_id and r.contact_id = p_contact_id) then
    v_fate := 'kept_other_instagram';
  else
    delete from manywolf.contact_channels cc
    where cc.workspace_id = p_workspace_id and cc.contact_id = p_contact_id and cc.channel = 'instagram';
    update manywolf.contacts ct
    set username = null, avatar_url = null, profile_checked_at = null, profile_retry_at = null, updated_at = now()
    where ct.id = p_contact_id and ct.workspace_id = p_workspace_id;
    v_fate := 'unlinked';
  end if;

  return jsonb_build_object('contact', v_fate, 'webhook_events', v_events, 'runs', v_n_runs,
    'conversations', v_conversations, 'messages', v_messages, 'comments', v_comments);
end
$$;

-- e) tudo de uma conta do Instagram (a linha da conta fica)
create function manywolf.ig_account_purge(p_ig_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_ig_user_id text;
  v_secret uuid;
  v_contact uuid;
  v_r jsonb;
  v_contacts jsonb := '{}'::jsonb;
  v_total jsonb := jsonb_build_object('webhook_events', 0, 'runs', 0, 'conversations', 0, 'messages', 0, 'comments', 0);
  v_k text;
  v_n int;
begin
  select a.workspace_id, a.ig_user_id, a.vault_secret_id into v_ws, v_ig_user_id, v_secret
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if v_ws is null then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  for v_contact in
    select c.contact_id from manywolf.conversations c where c.workspace_id = v_ws and c.ig_account_id = p_ig_account_id
    union
    select ic.contact_id from manywolf.ig_comments ic
    where ic.workspace_id = v_ws and ic.ig_account_id = p_ig_account_id and ic.contact_id is not null
    union
    select r.contact_id from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    where r.workspace_id = v_ws and t.ig_account_id = p_ig_account_id
  loop
    v_r := manywolf.ig_erase_contact_data(v_ws, v_contact, array[p_ig_account_id]);
    v_contacts := jsonb_set(v_contacts, array[v_r ->> 'contact'],
      to_jsonb(coalesce((v_contacts ->> (v_r ->> 'contact'))::int, 0) + 1));
    foreach v_k in array array['webhook_events', 'runs', 'conversations', 'messages', 'comments'] loop
      v_total := jsonb_set(v_total, array[v_k], to_jsonb((v_total ->> v_k)::int + (v_r ->> v_k)::int));
    end loop;
  end loop;

  -- o que sobrou da conta: comentário sem contato e os eventos do webhook da conta (leituras, comentários próprios)
  with d as (delete from manywolf.ig_comments ic where ic.workspace_id = v_ws and ic.ig_account_id = p_ig_account_id
             returning 1)
  select count(*) into v_n from d;
  v_total := jsonb_set(v_total, '{comments}', to_jsonb((v_total ->> 'comments')::int + v_n));
  with d as (delete from manywolf.webhook_events e where e.provider = 'instagram' and e.payload ->> 'entry_id' = v_ig_user_id
             returning 1)
  select count(*) into v_n from d;
  v_total := jsonb_set(v_total, '{webhook_events}', to_jsonb((v_total ->> 'webhook_events')::int + v_n));

  if v_secret is not null then
    delete from vault.secrets s where s.id = v_secret;
    update manywolf.ig_accounts a set vault_secret_id = null, token_expires_at = null, updated_at = now()
    where a.id = p_ig_account_id and a.workspace_id = v_ws;
  end if;

  return v_total || jsonb_build_object('contacts', v_contacts, 'token', v_secret is not null);
end
$$;

-- f) rotina diária: conta desconectada há mais de 30 dias
create function manywolf.ig_data_retention()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_n int := 0;
begin
  for v_id in
    select a.id from manywolf.ig_accounts a
    where a.status = 'disconnected' and a.disconnected_at <= now() - interval '30 days'
    order by a.disconnected_at
  loop
    perform manywolf.ig_account_purge(v_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end
$$;

-- g) pedido de exclusão pelo @ (scripts/excluir-instagram.ts)
create function manywolf.ig_contact_erase(p_username text, p_apply boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text := lower(btrim(ltrim(btrim(coalesce(p_username, '')), '@')));
  v_row record;
  v_r jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if v_username !~ '^[a-z0-9._]{1,30}$' or p_apply is null then
    raise exception 'Informe o @ do Instagram (letras, números, ponto e sublinhado, até 30).' using errcode = '22023';
  end if;

  for v_row in
    select ct.id, ct.workspace_id, w.name as workspace
    from manywolf.contacts ct
    join manywolf.workspaces w on w.id = ct.workspace_id
    where lower(ct.username) = v_username
    order by w.name, ct.created_at
  loop
    if p_apply then
      v_r := manywolf.ig_erase_contact_data(v_row.workspace_id, v_row.id, array(
        select a.id from manywolf.ig_accounts a where a.workspace_id = v_row.workspace_id));
    else
      -- prévia exata: a mesma exclusão num bloco desfeito no fim (a variável fica com o resultado)
      begin
        v_r := manywolf.ig_erase_contact_data(v_row.workspace_id, v_row.id, array(
          select a.id from manywolf.ig_accounts a where a.workspace_id = v_row.workspace_id));
        raise exception using errcode = 'MWB27';
      exception when sqlstate 'MWB27' then
        null;
      end;
    end if;
    v_out := v_out || jsonb_build_array(v_r || jsonb_build_object('workspace', v_row.workspace,
      'contact_id', left(v_row.id::text, 8)));
  end loop;

  return jsonb_build_object('username', v_username, 'applied', p_apply, 'contacts', v_out);
end
$$;

revoke execute on function manywolf.disconnect_ig_account(uuid) from public, anon;
grant execute on function manywolf.disconnect_ig_account(uuid) to authenticated;
revoke execute on function manywolf.ig_erase_contact_data(uuid, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke execute on function manywolf.ig_account_purge(uuid) from public, anon, authenticated;
revoke execute on function manywolf.ig_data_retention() from public, anon, authenticated;
revoke execute on function manywolf.ig_contact_erase(text, boolean) from public, anon, authenticated;
grant execute on function manywolf.ig_account_purge(uuid) to service_role;
grant execute on function manywolf.ig_data_retention() to service_role;
grant execute on function manywolf.ig_contact_erase(text, boolean) to service_role;

-- h) cron diário às 05:29 UTC (02:29 em Recife), como dono, direto no banco: sem HTTP e sem segredo
select cron.schedule('mw-ig-data-retention', '29 5 * * *', $$select manywolf.ig_data_retention()$$);

commit;
