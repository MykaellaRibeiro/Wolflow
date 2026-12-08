begin;

-- Correções do envio manual (B3.3b) sobre 20260930120000_mw_b3_3_manual_send.sql:
-- a) send_manual_message, mesma assinatura: conta fora de connected e contato sem igsid recusados antes de gravar,
--    conversa resolvida reaberta no mesmo lock da pausa e rastro (raise log com o sqlstate) quando não acorda o worker;
-- b) fail_orphan_manual_messages, varredura do worker: mensagem manual que nenhum job vai concluir vira failed.

-- guarda: a send_manual_message do banco tem de ser a da B3.3 (20260930120000:16-105).
-- Corpo comparado pelo md5 do prosrc (guardado literalmente); assinatura e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'send_manual_message') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'send_manual_message'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_conversation_id uuid, p_body text, p_client_message_id uuid'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and md5(p.prosrc) = 'db759a245077af370fcc981bd1dbc9bd') then
    raise exception 'A send_manual_message do banco não é a da B3.3 (20260930120000); nada foi aplicado.';
  end if;
end
$$;

-- a) chamada do atendente. Mudanças sobre a B3.3: conta e igsid conferidos depois da repetição (repetir devolve a
-- mensagem mesmo com a conta desconectada depois), status 'open' no update da pausa e raise log no lugar do null
create or replace function manywolf.send_manual_message(p_conversation_id uuid, p_body text, p_client_message_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_channel text;
  v_ig_account_id uuid;
  v_contact_id uuid;
  v_last_inbound_at timestamptz;
  v_message_id uuid;
  v_status text;
begin
  if p_body is null
     or p_body !~ '[^\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]' then
    raise exception 'Escreva a mensagem antes de enviar.' using errcode = '22023';
  end if;
  if char_length(p_body) > 1000 then
    raise exception 'A mensagem pode ter até 1000 caracteres.' using errcode = '22023';
  end if;
  if p_client_message_id is null then
    raise exception 'O identificador da mensagem é obrigatório.' using errcode = '22023';
  end if;

  select c.workspace_id, c.channel, c.ig_account_id, c.contact_id
    into v_workspace_id, v_channel, v_ig_account_id, v_contact_id
  from manywolf.conversations c
  where c.id = p_conversation_id;
  -- conversa de outro workspace ou de quem não é membro: a mesma resposta de conversa inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite enviar mensagens.' using errcode = '42501';
  end if;
  if v_channel <> 'instagram' or v_ig_account_id is null then
    raise exception 'Esta conversa não é do Instagram.' using errcode = '22023';
  end if;

  -- 1º lock: conversa (conta + contato), o mesmo do upsert_ig_conversation, do ingest e do mark_message_sent
  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));

  select m.id, m.status into v_message_id, v_status
  from manywolf.messages m
  where m.conversation_id = p_conversation_id and m.client_message_id = p_client_message_id
    and m.workspace_id = v_workspace_id;
  if found then
    return jsonb_build_object('message_id', v_message_id, 'status', v_status, 'existed', true);
  end if;

  -- conta fora de connected: recusa na hora, sem gravar, em vez de falhar só no worker
  if not exists (select 1 from manywolf.ig_accounts a
                 where a.id = v_ig_account_id and a.workspace_id = v_workspace_id and a.status = 'connected') then
    raise exception 'A conta do Instagram precisa ser reconectada antes de enviar.' using errcode = '22023';
  end if;
  -- sem igsid não há para quem mandar DM; o mesmo vínculo que o get_manual_send_context lê
  if not exists (select 1 from manywolf.contact_channels cc
                 where cc.workspace_id = v_workspace_id and cc.contact_id = v_contact_id and cc.channel = 'instagram') then
    raise exception 'Esse contato só comentou. Responda pelo comentário ou espere ele mandar uma mensagem direta.'
      using errcode = '22023';
  end if;

  -- janela de 24 h: a mesma conta da lista (conversations_list: window_open)
  select c.last_inbound_at into v_last_inbound_at
  from manywolf.conversations c
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id;
  if v_last_inbound_at is null or v_last_inbound_at <= now() - interval '24 hours' then
    raise exception 'A janela de 24 horas fechou. O contato precisa mandar mensagem antes.' using errcode = '22023';
  end if;

  -- todo envio pausa a automação; responder reabre a conversa resolvida
  update manywolf.conversations c
  set automation_paused = true, status = 'open'
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id
    and (not c.automation_paused or c.status <> 'open');

  insert into manywolf.messages (workspace_id, conversation_id, direction, body, attachments, status, provider,
    sent_by, client_message_id)
  values (v_workspace_id, p_conversation_id, 'outbound', p_body, '[]'::jsonb, 'pending', 'instagram',
    auth.uid(), p_client_message_id)
  returning id into v_message_id;

  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_workspace_id, 'send_manual_message', jsonb_build_object('message_id', v_message_id),
    'manual_send:' || v_message_id);

  -- acorda o worker agora, com a mesma chamada do cron (20260924200440_mw_b1_8b_worker_cron.sql:4-9); o pg_net só
  -- envia depois do commit. Falha aqui não desfaz o envio: o cron pega o job no minuto seguinte
  begin
    perform net.http_post(
      url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-job-worker',
      headers := jsonb_build_object('Content-Type', 'application/json',
        'x-mw-cron-secret', (select s.decrypted_secret from vault.decrypted_secrets s where s.name = 'mw_cron_secret')),
      body := '{}'::jsonb,
      timeout_milliseconds := 55000);
  exception when others then
    -- só o sqlstate: nunca URL, header ou segredo
    raise log 'mw: send_manual_message sem acordar o worker (%)', sqlstate;
  end;

  return jsonb_build_object('message_id', v_message_id, 'status', 'pending', 'existed', false);
end
$$;

-- b) varredura do worker (worker.ts, junto das outras): mensagem manual em pending ou sending criada há mais de
-- 10 min cujo job send_manual_message está dead ou não existe vira failed. Fecha o que o job não fechou: erro de banco
-- no próprio apply final e timeout da última tentativa depois do claim (o claim_jobs deixa o job dead,
-- 20260924195257_mw_b1_8a2_fix_review.sql:21). Locks na ordem do apply_manual_send_outcome: conversa e depois a
-- linha da mensagem (pending e sending ainda não têm mid). Conversas em ordem da chave do lock: duas varreduras
-- simultâneas travam na mesma ordem. Devolve quantas fechou; repetir não muda nada
create function manywolf.fail_orphan_manual_messages()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_m record;
  v_count int := 0;
begin
  for v_m in
    select m.id, m.workspace_id,
           hashtextextended(c.ig_account_id::text || ':' || c.contact_id::text, 0) as lock_key
    from manywolf.messages m
    join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
    where m.direction = 'outbound' and m.run_id is null and m.client_message_id is not null
      and m.status in ('pending', 'sending') and m.created_at < now() - interval '10 minutes'
      and not exists (select 1 from manywolf.jobs j
                      where j.dedupe_key = 'manual_send:' || m.id::text and j.status <> 'dead')
    order by lock_key, m.id
  loop
    perform pg_advisory_xact_lock(v_m.lock_key);

    -- de novo com o lock: o worker pode ter fechado a mensagem antes
    perform 1
    from manywolf.messages m
    where m.id = v_m.id and m.workspace_id = v_m.workspace_id and m.status in ('pending', 'sending')
      and not exists (select 1 from manywolf.jobs j
                      where j.dedupe_key = 'manual_send:' || m.id::text and j.status <> 'dead')
    for update of m;
    if found then
      perform manywolf.mark_message_failed(v_m.id, 'unconfirmed',
        'Não confirmamos o envio. Confira no Instagram antes de reenviar.');
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end
$$;

revoke execute on function manywolf.fail_orphan_manual_messages() from public, anon, authenticated;
grant execute on function manywolf.fail_orphan_manual_messages() to service_role;

commit;
