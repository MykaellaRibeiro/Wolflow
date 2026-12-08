begin;

-- Correções da revisão do Codex na B4.1 (a31e1cb), antes da B4.2. Mesmas assinaturas e retornos: create or replace
-- sem overload.
-- (2) upsert_wa_contact acha o contato pelo telefone com e sem o 9 (phone_match_key da B5.1), não só pelo canal.
-- (3)(4) store_wa_webhook_event resolve a conta pela instância antes de gravar: instância desconhecida não grava evento
--        nem job (P0002); o job nasce com o workspace da conta.
-- (5) aceite do risco sem FK para auth.users (a autoria não some com o usuário) e com o e-mail de quem aceitou.
-- (6) start_wa_connection: pending_qr parado há mais de 15 min expira (qr_expired) e é reaproveitado na conexão nova.

-- a) guarda: as 4 funções do banco têm de ser as da B4.1 (20261002140000_mw_b4_1_wa_accounts.sql:129-162, 168-229,
-- 472-498 e 502-535). Corpo comparado pelo md5 do prosrc com CRLF convertido em LF e recusado se sobrar \r; assinatura
-- e atributos por igualdade. A coluna do e-mail ainda não existe
do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('upsert_wa_contact', 'p_workspace_id uuid, p_phone text, p_name text', 'uuid',
        'd55664b8c16e00a6698e66eb6359b8c3'),
      ('start_wa_connection', 'p_workspace_id uuid, p_wa_account_id uuid',
        'TABLE(wa_account_id uuid, evolution_instance text, result text)', '0b26cf5dbbf2a73769748dfe8c8368e8'),
      ('store_wa_webhook_event', 'p_event_id text, p_payload jsonb', 'bigint', '18fef985be147de3a1b95cbf9bac08cd'),
      ('accept_wa_private_send_risk', 'p_wa_account_id uuid, p_terms_version text', 'boolean',
        '6a230f0ea9ccd50c8578c1e5527ce028')
    ) v(fn, args, res, body_md5)
  loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = r.fn) <> 1
       or not exists (
         select 1
         from pg_catalog.pg_proc p
         join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         join pg_catalog.pg_language l on l.oid = p.prolang
         where n.nspname = 'manywolf' and p.proname = r.fn
           and pg_catalog.pg_get_function_identity_arguments(p.oid) = r.args
           and pg_catalog.pg_get_function_result(p.oid) = r.res
           and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
           and p.proconfig = array['search_path=""']
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = r.body_md5) then
      raise exception 'A % do banco não é a da B4.1 (20261002140000); nada foi aplicado.', r.fn;
    end if;
  end loop;
  if exists (
       select 1 from pg_catalog.pg_attribute a
       where a.attrelid = 'manywolf.wa_accounts'::regclass and a.attname = 'private_send_risk_accepted_email'
         and not a.attisdropped) then
    raise exception 'A B4.1b já foi aplicada em parte (private_send_risk_accepted_email existe); nada foi aplicado.';
  end if;
end
$$;

-- b) (5) autoria do aceite: a FK com on delete set null cai só se existir com esse alvo (auth.users, só essa coluna);
-- o uuid fica sem FK, como quem importou e quem consentiu na B5.1 (20261003120000:45-58). O e-mail é a fotografia de
-- quem aceitou e fica fora do select de authenticated (o grant de 20261002140000:553-555 é por coluna)
do $$
declare
  v_name text;
begin
  select c.conname into v_name
  from pg_catalog.pg_constraint c
  where c.conrelid = 'manywolf.wa_accounts'::regclass and c.contype = 'f'
    and c.confrelid = 'auth.users'::regclass
    and c.conkey = array[(select a.attnum from pg_catalog.pg_attribute a
                          where a.attrelid = 'manywolf.wa_accounts'::regclass
                            and a.attname = 'private_send_risk_accepted_by')]::int2[];
  if v_name is not null then
    execute format('alter table manywolf.wa_accounts drop constraint %I', v_name);
  end if;
end
$$;

alter table manywolf.wa_accounts add column private_send_risk_accepted_email text;

-- c) (2) contato do WhatsApp. Canal whatsapp já existe: passa direto, sem lock (não espera importação). Sem canal: o
-- lock do lote da importação CSV (mw_contact_import_ws, 20261004210000:97) e o do telefone, e o canal conferido de
-- novo; depois o contato pela chave do telefone (com e sem o 9, phone_match_key, 20261003120000:30-38, a mesma busca
-- do contact_import_resolve, 20261003130000:129-135). 1 contato: ganha o canal. Mais de 1: não escolhe; cria o
-- contato do WhatsApp e avisa o workspace para a equipe juntar. Sem deadlock com a importação: quando espera o lock do
-- workspace, o evento ainda não alterou linha de contacts (o nome só é gravado em evento de um contato só; participante
-- de grupo vem sem nome)
create or replace function manywolf.upsert_wa_contact(p_workspace_id uuid, p_phone text, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_contact_id uuid;
  v_matches int;
  v_match uuid;
begin
  if p_workspace_id is null or p_phone is null or p_phone !~ '^[0-9]{8,15}$' then
    raise exception 'upsert_wa_contact: workspace e telefone em dígitos obrigatórios' using errcode = '22023';
  end if;

  select cc.contact_id into v_contact_id
  from manywolf.contact_channels cc
  where cc.workspace_id = p_workspace_id and cc.channel = 'whatsapp' and cc.external_id = p_phone;

  if v_contact_id is null then
    perform pg_advisory_xact_lock(hashtextextended('mw_contact_import_ws:' || p_workspace_id::text, 0));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || ':whatsapp:' || p_phone, 0));
    -- outro evento pode ter criado o canal enquanto este esperava
    select cc.contact_id into v_contact_id
    from manywolf.contact_channels cc
    where cc.workspace_id = p_workspace_id and cc.channel = 'whatsapp' and cc.external_id = p_phone;
  end if;

  if v_contact_id is null then
    select count(*)::int, (array_agg(m.id))[1] into v_matches, v_match
    from (select c.id from manywolf.contacts c
          where c.workspace_id = p_workspace_id and c.phone is not null
            and manywolf.phone_match_key(c.phone) = manywolf.phone_match_key('+' || p_phone)
          limit 2) m;

    if v_matches = 1 then
      v_contact_id := v_match;
    else
      if v_matches > 1 then
        perform manywolf.notify_workspace(p_workspace_id, 'wa_contact_ambiguous',
          'Um número de WhatsApp tem o mesmo telefone de mais de um contato. Junte os contatos repetidos.');
      end if;
      insert into manywolf.contacts (workspace_id, name, phone)
      values (p_workspace_id, p_name, '+' || p_phone)
      returning id into v_contact_id;
      insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
      values (p_workspace_id, v_contact_id, 'whatsapp', p_phone);
      return v_contact_id;
    end if;

    insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
    values (p_workspace_id, v_contact_id, 'whatsapp', p_phone);
  end if;

  if p_name is not null then
    update manywolf.contacts c
    set name = p_name, updated_at = now()
    where c.id = v_contact_id and c.workspace_id = p_workspace_id and c.name is null;
  end if;

  return v_contact_id;
end
$$;

-- d) (6) conexão pedida pelo admin. Sob o lock do workspace, pending_qr parado há mais de 15 min (QR nunca lido ou
-- instância que não chegou a ser criada) vira disconnected com qr_expired, sem aviso (o número nunca conectou). Conta
-- nova reaproveita a qr_expired mais antiga que nunca conectou (sem phone): mesma instância, reconnecting, e o
-- mw-wa-connect segue pelo connect (404 recria). O resto como na B4.1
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

  if v_id is null then
    select a.id, a.evolution_instance into v_id, v_instance
    from manywolf.wa_accounts a
    where a.workspace_id = p_workspace_id and a.provider = 'evolution' and a.status = 'disconnected'
      and a.status_reason = 'qr_expired' and a.phone is null
    order by a.created_at, a.id
    limit 1
    for update;
  end if;

  if v_id is not null then
    update manywolf.wa_accounts a
    set status = 'pending_qr', status_reason = null, status_event_at = now(), updated_at = now()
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

-- e) (3)(4) evento da Evolution: a conta pela instância antes de gravar. Instância desconhecida: P0002, sem evento nem
-- job (o mw-wa-webhook responde 200 e a Evolution não reenvia). O job nasce com o workspace da conta (cota por
-- workspace no claim_jobs e falha visível no list_failed_jobs). O resto como na B4.1
create or replace function manywolf.store_wa_webhook_event(p_event_id text, p_payload jsonb)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id bigint;
  v_workspace_id uuid;
begin
  if p_event_id is null or btrim(p_event_id) = '' or p_payload is null then
    raise exception 'store_wa_webhook_event: event_id e payload obrigatórios' using errcode = '22023';
  end if;

  select a.workspace_id into v_workspace_id
  from manywolf.wa_accounts a
  where a.provider = 'evolution' and a.evolution_instance = p_payload->>'instance';
  if v_workspace_id is null then
    raise exception 'store_wa_webhook_event: instância desconhecida' using errcode = 'P0002';
  end if;

  insert into manywolf.webhook_events (provider, event_id, payload)
  values ('evolution', p_event_id, p_payload)
  on conflict (provider, event_id) do nothing
  returning id into v_id;
  if v_id is null then
    return null;
  end if;

  -- sem on conflict: job que não entra desfaz o evento
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (v_workspace_id, 'wa_process_event', jsonb_build_object('webhook_event_id', v_id), 'wa_process_event:' || v_id);
  return v_id;
end
$$;

-- f) (5) aceite do risco: grava também o e-mail de quem aceitou (auth.users no momento do aceite). O resto como na B4.1
create or replace function manywolf.accept_wa_private_send_risk(p_wa_account_id uuid, p_terms_version text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_provider text;
begin
  select a.workspace_id, a.provider into v_workspace_id, v_provider
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id;
  -- número de outro workspace ou de quem não é membro: a mesma resposta de número inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode aceitar o risco do disparo no privado.' using errcode = '42501';
  end if;
  if v_provider <> 'evolution' then
    raise exception 'O aceite de risco vale só para número conectado por QR Code.' using errcode = '22023';
  end if;
  if p_terms_version is null or btrim(p_terms_version) = '' or char_length(p_terms_version) > 20 then
    raise exception 'Versão dos termos inválida.' using errcode = '22023';
  end if;

  update manywolf.wa_accounts a
  set private_send_risk_accepted_at = now(), private_send_risk_accepted_by = auth.uid(),
      private_send_risk_accepted_email = (select u.email from auth.users u where u.id = auth.uid()),
      private_send_risk_terms_version = p_terms_version, updated_at = now()
  where a.id = p_wa_account_id and a.workspace_id = v_workspace_id and a.private_send_risk_accepted_at is null;
  return found;
end
$$;

commit;
