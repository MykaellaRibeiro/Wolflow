begin;

-- B4.2e1: disparo em grupo, parte 1 (só banco; desenho em docs/design/B4.2-grupos-whatsapp.md seções 1, 3, 4.3 e 7,
-- com as decisões de 13/10, docs/pendencias-tecnicas.md "Decisões do WhatsApp em 13/10", item f):
-- - gate wa_group_send_gate (closed, test, open): nasce closed; tabela sem grant para ninguém; muda só pela
--   set_wa_group_send_gate, também sem grant (Management API). O envio usa só este gate: closed não envia nada; test
--   envia só a grupo cujo nome começa com "MW teste" (os outros viram skipped out_of_filter); open envia a todos.
-- - wa_group_broadcasts (um disparo) e wa_group_broadcast_sends (uma mensagem de um disparo num grupo; nesta parte só
--   a parte text). Disparo vivo = scheduled, sending ou paused (até 20 por workspace).
-- - wa_accounts: group_send_next_at (intervalo sorteado de 60 a 180 s entre grupos), group_send_day e
--   group_send_count (teto de 200 mensagens por número por dia, no fuso do workspace). Ocultas (grant por coluna).
-- - RPCs do front (admin e editor; erros na ordem P0002 → 42501 → 22023): create, pause, resume e cancel.
-- - RPCs da worker (só service_role): enqueue_wa_group_sends, claim_wa_group_send e apply_wa_group_send_outcome.
-- - Ordem única de travas: workspace (advisory) → conta → for update da conta → disparo → envios → grupos. As marcas
--   "-- trava N:" no corpo das funções seguem essa ordem (o teste confere a ordem delas).
-- Fica para a e2: mídia (bucket mw-wa-media, parte media), update_wa_group_broadcast e release_wa_group_send; e3:
-- list e get para o front e o aviso de disparo pausado; e4: wa_group_report e a prova de concorrência.
-- Nenhuma função existente é trocada.

-- a) guarda: nada desta parte pode existir
do $$
begin
  if exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
             where n.nspname = 'manywolf'
               and c.relname in ('wa_group_send_gate', 'wa_group_broadcasts', 'wa_group_broadcast_sends'))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('set_wa_group_send_gate', 'create_wa_group_broadcast', 'pause_wa_group_broadcast',
                    'resume_wa_group_broadcast', 'cancel_wa_group_broadcast', 'enqueue_wa_group_sends',
                    'claim_wa_group_send', 'apply_wa_group_send_outcome', 'finish_wa_group_broadcast_if_done'))
     or exists (select 1 from information_schema.columns c
                where c.table_schema = 'manywolf' and c.table_name = 'wa_accounts'
                  and c.column_name in ('group_send_next_at', 'group_send_day', 'group_send_count')) then
    raise exception 'A B4.2e1 já foi aplicada em parte; nada foi aplicado.';
  end if;
end
$$;

-- b) colunas da conta para o ritmo e o teto; ocultas (o grant de select da wa_accounts é por coluna)
alter table manywolf.wa_accounts
  add column group_send_next_at timestamptz,
  add column group_send_day date,
  add column group_send_count int not null default 0;

-- c) gate: uma linha só; ninguém lê nem escreve fora das funções security definer
create table manywolf.wa_group_send_gate (
  id boolean primary key default true,
  mode text not null default 'closed',
  updated_at timestamptz not null default now(),
  constraint wa_group_send_gate_single check (id),
  constraint wa_group_send_gate_mode_check check (mode in ('closed', 'test', 'open'))
);
insert into manywolf.wa_group_send_gate (id, mode) values (true, 'closed');
alter table manywolf.wa_group_send_gate enable row level security;
revoke all on manywolf.wa_group_send_gate from public, anon, authenticated, service_role;

-- d) disparo
create table manywolf.wa_group_broadcasts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  wa_account_id uuid not null,
  sender_phone text not null,
  status text not null default 'scheduled',
  pause_reason text,
  scheduled_at timestamptz not null,
  text text not null,
  mention_all boolean not null default false,
  group_count int not null,
  failed_reason text,
  created_by uuid,
  created_by_email text,
  started_at timestamptz,
  finished_at timestamptz,
  canceled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_group_broadcasts_account_fkey foreign key (wa_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete cascade,
  constraint wa_group_broadcasts_id_workspace_key unique (id, workspace_id),
  constraint wa_group_broadcasts_status_check
    check (status in ('scheduled', 'sending', 'paused', 'done', 'failed', 'canceled')),
  constraint wa_group_broadcasts_pause_check check (
    (status = 'paused') = (pause_reason is not null)
    and (pause_reason is null
      or pause_reason in ('user', 'account_disconnected', 'provider_error', 'media_invalid', 'number_changed'))),
  constraint wa_group_broadcasts_failed_check check (
    (status = 'failed') = (failed_reason is not null) and (failed_reason is null or failed_reason = 'late')),
  constraint wa_group_broadcasts_text_check check (char_length(text) between 1 and 4096 and btrim(text) <> ''),
  constraint wa_group_broadcasts_group_count_check check (group_count between 1 and 50)
);
create index wa_group_broadcasts_status_idx on manywolf.wa_group_broadcasts (status, scheduled_at);
create index wa_group_broadcasts_workspace_idx on manywolf.wa_group_broadcasts (workspace_id, created_at desc);
create index wa_group_broadcasts_account_idx on manywolf.wa_group_broadcasts (wa_account_id, status);

-- e) envio de um disparo num grupo (uma linha por parte; nesta parte só text)
create table manywolf.wa_group_broadcast_sends (
  id bigserial primary key,
  workspace_id uuid not null,
  broadcast_id uuid not null,
  group_id uuid not null,
  part text not null,
  position int not null,
  status text not null default 'pending',
  attempt_token uuid,
  sending_at timestamptz,
  sent_at timestamptz,
  provider_message_id text,
  error_code text,
  error_detail text,
  updated_at timestamptz not null default now(),
  constraint wa_group_broadcast_sends_broadcast_fkey foreign key (broadcast_id, workspace_id)
    references manywolf.wa_group_broadcasts (id, workspace_id) on delete cascade,
  constraint wa_group_broadcast_sends_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete cascade,
  constraint wa_group_broadcast_sends_key unique (broadcast_id, group_id, part),
  constraint wa_group_broadcast_sends_part_check check (part in ('text', 'media')),
  constraint wa_group_broadcast_sends_status_check
    check (status in ('pending', 'sending', 'sent', 'failed', 'unknown', 'skipped', 'canceled')),
  constraint wa_group_broadcast_sends_error_check check (error_code is null or error_code in ('not_member',
    'not_admin', 'out_of_filter', 'media_invalid', 'account_disconnected', 'provider_error', 'not_confirmed', 'canceled'))
);
create index wa_group_broadcast_sends_pending_idx on manywolf.wa_group_broadcast_sends (broadcast_id, position)
  where status = 'pending';
create index wa_group_broadcast_sends_group_idx on manywolf.wa_group_broadcast_sends (group_id);

-- f) leitura pelo membro; escrita só pelas RPCs
alter table manywolf.wa_group_broadcasts enable row level security;
alter table manywolf.wa_group_broadcast_sends enable row level security;
create policy wa_group_broadcasts_select_member on manywolf.wa_group_broadcasts for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy wa_group_broadcast_sends_select_member on manywolf.wa_group_broadcast_sends for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
revoke all on manywolf.wa_group_broadcasts, manywolf.wa_group_broadcast_sends from public, anon, authenticated,
  service_role;
revoke all on sequence manywolf.wa_group_broadcast_sends_id_seq from public, anon, authenticated, service_role;
-- created_by_email, attempt_token e error_detail ficam de fora
grant select (id, workspace_id, wa_account_id, sender_phone, status, pause_reason, scheduled_at, text, mention_all,
  group_count, failed_reason, created_by, started_at, finished_at, canceled_at, created_at, updated_at)
  on manywolf.wa_group_broadcasts to authenticated;
grant select (id, workspace_id, broadcast_id, group_id, part, position, status, sending_at, sent_at,
  provider_message_id, error_code, updated_at) on manywolf.wa_group_broadcast_sends to authenticated;

-- g) gate: só pela Management API (sem grant); devolve o modo gravado
create function manywolf.set_wa_group_send_gate(p_mode text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_mode is null or p_mode not in ('closed', 'test', 'open') then
    raise exception 'set_wa_group_send_gate: modo closed, test ou open' using errcode = '22023';
  end if;
  update manywolf.wa_group_send_gate g set mode = p_mode, updated_at = now() where g.id;
  return p_mode;
end
$$;

-- h) disparo sem pending nem sending vai a done (chamada só de dentro das RPCs, com o disparo já travado)
create function manywolf.finish_wa_group_broadcast_if_done(p_broadcast_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.wa_group_broadcasts b
  set status = 'done', finished_at = now(), updated_at = now()
  where b.id = p_broadcast_id and b.status = 'sending'
    and not exists (select 1 from manywolf.wa_group_broadcast_sends s
                    where s.broadcast_id = p_broadcast_id and s.status in ('pending', 'sending'));
  return found;
end
$$;

-- i) criar disparo (admin e editor). Texto de 1 a 4096; 1 a 50 grupos da conta, sem repetir; horário de agora + 2 min a
-- agora + 60 dias; conta connected; até 20 disparos vivos no workspace (contados com o lock do workspace).
-- mention_all quando o texto tem @todos (sem diferenciar maiúscula); o texto sai como foi escrito
create function manywolf.create_wa_group_broadcast(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_scheduled_at timestamptz, p_text text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_live constant int := 20;
  v_status text;
  v_phone text;
  v_id uuid;
  v_n int;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- trava 1: workspace (o limite de disparos vivos)
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || p_workspace_id::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_status, v_phone
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null
  for update;
  if not found then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_ids is not null and exists (
       select 1 from unnest(p_group_ids) gid
       where gid is null or not exists (select 1 from manywolf.wa_groups g
         where g.id = gid and g.wa_account_id = p_wa_account_id and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if v_status <> 'connected' or v_phone is null then
    raise exception 'Conecte o número antes de agendar o disparo.' using errcode = '22023';
  end if;
  if p_group_ids is null or cardinality(p_group_ids) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(p_group_ids) gid) <> cardinality(p_group_ids) then
    raise exception 'Grupo repetido no disparo.' using errcode = '22023';
  end if;
  if p_scheduled_at is null or p_scheduled_at < now() + interval '2 minutes'
     or p_scheduled_at > now() + interval '60 days' then
    raise exception 'O horário precisa ser de 2 minutos a 60 dias a partir de agora.' using errcode = '22023';
  end if;
  if p_text is null or btrim(p_text) = '' or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  select count(*) into v_n from manywolf.wa_group_broadcasts b
  where b.workspace_id = p_workspace_id and b.status in ('scheduled', 'sending', 'paused');
  if v_n >= c_max_live then
    raise exception 'Este workspace já tem 20 disparos agendados, pausados ou em envio.' using errcode = '22023';
  end if;

  -- trava 3: disparo (novo)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, mention_all,
    group_count, created_by, created_by_email)
  values (p_workspace_id, p_wa_account_id, v_phone, p_scheduled_at, p_text, p_text ~* '@todos',
    cardinality(p_group_ids), auth.uid(), (select u.email from auth.users u where u.id = auth.uid()))
  returning id into v_id;
  -- trava 4: envios (a FK trava os grupos em key share: trava 5)
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select p_workspace_id, v_id, g.gid, 'text', g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos);
  return v_id;
end
$$;

-- j) pausar, retomar e cancelar (admin e editor). O disparo é lido sem trava para achar workspace e conta; depois as
-- travas na ordem e a leitura de novo. pause: scheduled ou sending → paused (user); já pausado devolve paused sem
-- mudar. resume: só paused; conta connected com o mesmo número; volta a scheduled (nenhum envio saiu e o horário ainda é
-- futuro) ou a sending. cancel: scheduled, paused ou sending → canceled, com os pending canceled; já cancelado devolve
-- canceled. Disparo terminado (done, failed, canceled): 22023
create function manywolf.pause_wa_group_broadcast(p_broadcast_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status into v_status from manywolf.wa_group_broadcasts b
  where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status = 'paused' then
    return 'paused';
  end if;
  if v_status not in ('scheduled', 'sending') then
    raise exception 'O disparo já terminou.' using errcode = '22023';
  end if;
  update manywolf.wa_group_broadcasts b
  set status = 'paused', pause_reason = 'user', updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws;
  return 'paused';
end
$$;

create function manywolf.resume_wa_group_broadcast(p_broadcast_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_acc_status text;
  v_phone text;
  v_status text;
  v_sender text;
  v_started timestamptz;
  v_scheduled timestamptz;
  v_new text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_acc_status, v_phone from manywolf.wa_accounts a
  where a.id = v_acc and a.workspace_id = v_ws and a.removed_at is null for update;
  -- trava 3: disparo
  select b.status, b.sender_phone, b.started_at, b.scheduled_at into v_status, v_sender, v_started, v_scheduled
  from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status <> 'paused' then
    raise exception 'O disparo não está pausado.' using errcode = '22023';
  end if;
  if v_acc_status is distinct from 'connected' then
    raise exception 'Conecte o número do disparo antes de retomar.' using errcode = '22023';
  end if;
  if v_phone is distinct from v_sender then
    raise exception 'O número conectado não é o mesmo do disparo.' using errcode = '22023';
  end if;
  v_new := case when v_started is null and v_scheduled > now() then 'scheduled' else 'sending' end;
  update manywolf.wa_group_broadcasts b
  set status = v_new, pause_reason = null, updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws;
  return v_new;
end
$$;

create function manywolf.cancel_wa_group_broadcast(p_broadcast_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status into v_status from manywolf.wa_group_broadcasts b
  where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status = 'canceled' then
    return 'canceled';
  end if;
  if v_status not in ('scheduled', 'paused', 'sending') then
    raise exception 'O disparo já terminou.' using errcode = '22023';
  end if;
  update manywolf.wa_group_broadcasts b
  set status = 'canceled', pause_reason = null, canceled_at = now(), finished_at = now(), updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws;
  -- trava 4: envios (os que já estão em sending terminam com o resultado real)
  update manywolf.wa_group_broadcast_sends s
  set status = 'canceled', error_code = 'canceled', updated_at = now()
  where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws and s.status = 'pending';
  return 'canceled';
end
$$;

-- k) worker: no começo de cada invocação, uma conta por vez (travas na ordem): sending há mais de 2 min vira unknown
-- (not_confirmed; nunca volta a pending); scheduled que passou 60 min sem sair vira failed (late) com os pending
-- canceled; scheduled vencido vai a sending; disparo sem pending nem sending vai a done; e 1 job wa_group_send por conta
-- com pending de disparo sending e group_send_next_at vencido (enqueue_wa_job: não duplica job aberto nem na janela de
-- 1 min). Devolve as contagens
create function manywolf.enqueue_wa_group_sends()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_acc record;
  v_b record;
  v_unknown int := 0;
  v_late int := 0;
  v_started int := 0;
  v_done int := 0;
  v_jobs int := 0;
  v_n int;
begin
  for v_acc in
    select distinct a.id, a.workspace_id
    from manywolf.wa_accounts a
    join manywolf.wa_group_broadcasts b on b.wa_account_id = a.id and b.workspace_id = a.workspace_id
    where b.status in ('scheduled', 'sending')
    order by a.id
  loop
    -- trava 2: conta, for update
    perform 1 from manywolf.wa_accounts a where a.id = v_acc.id and a.workspace_id = v_acc.workspace_id for update;
    -- trava 3: disparos da conta
    for v_b in
      select b.id, b.status, b.scheduled_at from manywolf.wa_group_broadcasts b
      where b.wa_account_id = v_acc.id and b.workspace_id = v_acc.workspace_id and b.status in ('scheduled', 'sending')
      order by b.id
      for update
    loop
      if v_b.status = 'sending' then
        -- trava 4: envios
        update manywolf.wa_group_broadcast_sends s
        set status = 'unknown', error_code = 'not_confirmed', updated_at = now()
        where s.broadcast_id = v_b.id and s.status = 'sending' and s.sending_at < now() - interval '2 minutes';
        get diagnostics v_n = row_count;
        v_unknown := v_unknown + v_n;
        if manywolf.finish_wa_group_broadcast_if_done(v_b.id) then
          v_done := v_done + 1;
        end if;
      elsif v_b.scheduled_at <= now() - interval '60 minutes' then
        update manywolf.wa_group_broadcasts b
        set status = 'failed', failed_reason = 'late', finished_at = now(), updated_at = now()
        where b.id = v_b.id;
        update manywolf.wa_group_broadcast_sends s
        set status = 'canceled', error_code = 'canceled', updated_at = now()
        where s.broadcast_id = v_b.id and s.status = 'pending';
        v_late := v_late + 1;
      elsif v_b.scheduled_at <= now() then
        update manywolf.wa_group_broadcasts b
        set status = 'sending', started_at = coalesce(b.started_at, now()), updated_at = now()
        where b.id = v_b.id;
        v_started := v_started + 1;
      end if;
    end loop;
    if exists (select 1 from manywolf.wa_accounts a
               join manywolf.wa_group_broadcasts b on b.wa_account_id = a.id and b.status = 'sending'
               join manywolf.wa_group_broadcast_sends s on s.broadcast_id = b.id and s.status = 'pending'
               where a.id = v_acc.id and a.status = 'connected'
                 and (a.group_send_next_at is null or a.group_send_next_at <= now())) then
      if manywolf.enqueue_wa_job(v_acc.workspace_id, 'wa_group_send', v_acc.id,
           jsonb_build_object('wa_account_id', v_acc.id), interval '1 minute') then
        v_jobs := v_jobs + 1;
      end if;
    end if;
  end loop;
  return jsonb_build_object('unknown', v_unknown, 'late', v_late, 'started', v_started, 'done', v_done, 'jobs', v_jobs);
end
$$;

-- l) worker: pega o próximo grupo da conta, numa transação com as travas na ordem. Confere o dono do job
-- (wa_group_send, running, claim_token); gate closed não envia; conta fora de connected pausa os disparos sending
-- (account_disconnected); número diferente do sender_phone pausa o disparo (number_changed); antes de
-- group_send_next_at espera; teto de 200 por dia no fuso do workspace (virada do dia zera; estourou, o próximo envio fica
-- para 00:00 do dia seguinte nesse fuso). Grupo a grupo (disparo mais antigo por scheduled_at, depois position): com o
-- gate test, nome fora de "MW teste" vira skipped (out_of_filter); número que não é membro, skipped (not_member);
-- grupo só de admin sem o número admin, skipped (not_admin); skipped não conta no teto. O grupo escolhido tem as partes
-- marcadas sending com attempt_token novo (commitado antes do HTTP), soma no teto e sorteia o próximo de 60 a 180 s
create function manywolf.claim_wa_group_send(p_wa_account_id uuid, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_test_prefix constant text := 'MW teste';
  c_daily_limit constant int := 200;
  v_gate text;
  v_ws uuid;
  v_status text;
  v_phone text;
  v_next timestamptz;
  v_day date;
  v_count int;
  v_tz text;
  v_today date;
  v_send record;
  v_group record;
  v_token uuid;
  v_parts jsonb;
  v_n int;
begin
  if not exists (select 1 from manywolf.jobs j
                 where j.id = p_job_id and j.kind = 'wa_group_send' and j.status = 'running'
                   and j.claim_token = p_claim_token and j.payload->>'wa_account_id' = p_wa_account_id::text) then
    return jsonb_build_object('result', 'not_owner');
  end if;
  select g.mode into v_gate from manywolf.wa_group_send_gate g where g.id;
  if v_gate is distinct from 'test' and v_gate is distinct from 'open' then
    return jsonb_build_object('result', 'gate_closed');
  end if;

  -- trava 2: conta, for update
  select a.workspace_id, a.status, a.phone, a.group_send_next_at, a.group_send_day, a.group_send_count, w.timezone
  into v_ws, v_status, v_phone, v_next, v_day, v_count, v_tz
  from manywolf.wa_accounts a
  join manywolf.workspaces w on w.id = a.workspace_id
  where a.id = p_wa_account_id and a.removed_at is null
  for update of a;
  if v_ws is null then
    return jsonb_build_object('result', 'no_account');
  end if;
  if v_status <> 'connected' then
    -- trava 3: disparos
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'account_disconnected', updated_at = now()
    where b.wa_account_id = p_wa_account_id and b.workspace_id = v_ws and b.status = 'sending';
    return jsonb_build_object('result', 'account_disconnected');
  end if;
  if v_next is not null and v_next > now() then
    return jsonb_build_object('result', 'wait', 'next_at', v_next);
  end if;
  v_today := (now() at time zone v_tz)::date;
  if v_day is distinct from v_today then
    v_count := 0;
    update manywolf.wa_accounts a set group_send_day = v_today, group_send_count = 0
    where a.id = p_wa_account_id and a.workspace_id = v_ws;
  end if;
  if v_count >= c_daily_limit then
    v_next := (v_today + 1)::timestamp at time zone v_tz;
    update manywolf.wa_accounts a set group_send_next_at = v_next where a.id = p_wa_account_id and a.workspace_id = v_ws;
    return jsonb_build_object('result', 'daily_limit', 'next_at', v_next);
  end if;

  loop
    -- trava 3: disparo (o mais antigo com pending), depois trava 4: envios
    select s.broadcast_id, s.group_id, s.position, b.sender_phone, b.text, b.mention_all into v_send
    from manywolf.wa_group_broadcasts b
    join manywolf.wa_group_broadcast_sends s on s.broadcast_id = b.id and s.status = 'pending'
    where b.wa_account_id = p_wa_account_id and b.workspace_id = v_ws and b.status = 'sending'
    order by b.scheduled_at, b.id, s.position, s.id
    limit 1;
    if not found then
      return jsonb_build_object('result', 'empty');
    end if;
    perform 1 from manywolf.wa_group_broadcasts b where b.id = v_send.broadcast_id and b.status = 'sending' for update;
    if not found then
      continue;
    end if;
    if v_send.sender_phone is distinct from v_phone then
      update manywolf.wa_group_broadcasts b
      set status = 'paused', pause_reason = 'number_changed', updated_at = now()
      where b.id = v_send.broadcast_id;
      continue;
    end if;
    perform 1 from manywolf.wa_group_broadcast_sends s
    where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending' for update;
    -- trava 5: grupo
    select g.group_jid, g.subject, g.self_is_member, g.self_is_admin, g.announce into v_group
    from manywolf.wa_groups g where g.id = v_send.group_id and g.workspace_id = v_ws for share;
    if v_gate = 'test' and (v_group.subject is null or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix)
       or v_group.self_is_member is not true
       or (v_group.announce is true and v_group.self_is_admin is not true) then
      update manywolf.wa_group_broadcast_sends s
      set status = 'skipped', updated_at = now(),
          error_code = case
            when v_gate = 'test' and (v_group.subject is null
              or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix) then 'out_of_filter'
            when v_group.self_is_member is not true then 'not_member'
            else 'not_admin' end
      where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending';
      perform manywolf.finish_wa_group_broadcast_if_done(v_send.broadcast_id);
      continue;
    end if;

    v_token := gen_random_uuid();
    with marked as (
      update manywolf.wa_group_broadcast_sends s
      set status = 'sending', attempt_token = v_token, sending_at = now(), updated_at = now()
      where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending'
      returning s.id, s.part
    )
    select jsonb_agg(jsonb_build_object('send_id', m.id, 'part', m.part) order by m.part desc), count(*)::int
    into v_parts, v_n from marked m;
    v_next := now() + make_interval(secs => 60 + floor(random() * 121)::int);
    update manywolf.wa_accounts a
    set group_send_next_at = v_next, group_send_count = v_count + v_n
    where a.id = p_wa_account_id and a.workspace_id = v_ws;
    return jsonb_build_object('result', 'claimed', 'broadcast_id', v_send.broadcast_id, 'group_id', v_send.group_id,
      'group_jid', v_group.group_jid, 'text', v_send.text, 'mention_all', v_send.mention_all,
      'attempt_token', v_token, 'parts', v_parts, 'next_at', v_next);
  end loop;
end
$$;

-- m) worker: resultado de uma parte, só de quem tem o attempt_token e com a parte em sending (senão not_owner).
-- sent grava sent_at e provider_message_id; failed e unknown gravam o código (lista fechada) e o detalhe técnico
-- (oculto); failed com not_member ou not_admin desliga self_is_member ou self_is_admin do grupo. Disparo sem pending nem
-- sending vai a done
create function manywolf.apply_wa_group_send_outcome(p_send_id bigint, p_attempt_token uuid, p_outcome text,
  p_provider_message_id text, p_error_code text, p_error_detail text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_broadcast uuid;
  v_group uuid;
  v_status text;
  v_token uuid;
begin
  if p_outcome is null or p_outcome not in ('sent', 'failed', 'unknown')
     or (p_outcome = 'sent' and p_error_code is not null)
     or (p_outcome <> 'sent' and (p_error_code is null or p_error_code not in ('not_member', 'not_admin',
       'media_invalid', 'account_disconnected', 'provider_error', 'not_confirmed'))) then
    raise exception 'apply_wa_group_send_outcome: resultado sent, failed ou unknown com código da lista'
      using errcode = '22023';
  end if;
  select s.workspace_id, b.wa_account_id, s.broadcast_id, s.group_id into v_ws, v_acc, v_broadcast, v_group
  from manywolf.wa_group_broadcast_sends s join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id
  where s.id = p_send_id;
  if v_ws is null then
    return 'not_owner';
  end if;
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  perform 1 from manywolf.wa_group_broadcasts b where b.id = v_broadcast and b.workspace_id = v_ws for update;
  -- trava 4: envio
  select s.status, s.attempt_token into v_status, v_token
  from manywolf.wa_group_broadcast_sends s where s.id = p_send_id and s.workspace_id = v_ws for update;
  if v_status <> 'sending' or v_token is distinct from p_attempt_token or p_attempt_token is null then
    return 'not_owner';
  end if;
  update manywolf.wa_group_broadcast_sends s
  set status = p_outcome, sent_at = case when p_outcome = 'sent' then now() end,
      provider_message_id = case when p_outcome = 'sent' then left(p_provider_message_id, 200) end,
      error_code = p_error_code, error_detail = left(p_error_detail, 500), updated_at = now()
  where s.id = p_send_id and s.workspace_id = v_ws;
  -- trava 5: grupo
  if p_outcome = 'failed' and p_error_code = 'not_member' then
    update manywolf.wa_groups g set self_is_member = false, self_is_admin = false, updated_at = now()
    where g.id = v_group and g.workspace_id = v_ws;
  elsif p_outcome = 'failed' and p_error_code = 'not_admin' then
    update manywolf.wa_groups g set self_is_admin = false, updated_at = now()
    where g.id = v_group and g.workspace_id = v_ws;
  end if;
  perform manywolf.finish_wa_group_broadcast_if_done(v_broadcast);
  return p_outcome;
end
$$;

-- n) permissões: front para authenticated; worker só service_role; gate e a interna, ninguém (só a Management API)
revoke execute on function manywolf.set_wa_group_send_gate(text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.finish_wa_group_broadcast_if_done(uuid) from public, anon, authenticated, service_role;
revoke execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text) from public, anon;
revoke execute on function manywolf.pause_wa_group_broadcast(uuid) from public, anon;
revoke execute on function manywolf.resume_wa_group_broadcast(uuid) from public, anon;
revoke execute on function manywolf.cancel_wa_group_broadcast(uuid) from public, anon;
revoke execute on function manywolf.enqueue_wa_group_sends() from public, anon, authenticated;
revoke execute on function manywolf.claim_wa_group_send(uuid, bigint, uuid) from public, anon, authenticated;
revoke execute on function manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text) to authenticated;
grant execute on function manywolf.pause_wa_group_broadcast(uuid) to authenticated;
grant execute on function manywolf.resume_wa_group_broadcast(uuid) to authenticated;
grant execute on function manywolf.cancel_wa_group_broadcast(uuid) to authenticated;
grant execute on function manywolf.enqueue_wa_group_sends() to service_role;
grant execute on function manywolf.claim_wa_group_send(uuid, bigint, uuid) to service_role;
grant execute on function manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text) to service_role;

commit;
