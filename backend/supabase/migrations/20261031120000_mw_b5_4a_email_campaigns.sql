begin;

-- B5.4a: campanhas de e-mail no banco (desenho docs/design/B5.3-B5.7-email-marketing.md §3; decisões da dona de 14/10).
-- Nenhuma Edge: o mw-email-sender (B5.4b) e o descadastro (B5.4c) chamam as RPCs internas daqui.
-- 1) email_sender_settings: nome do remetente e endereço da empresa por workspace (o rodapé leva o endereço; sem ele o
--    agendamento é recusado); só admin edita;
-- 2) email_campaigns (o que o front lê, pela RLS e pelo Realtime) e email_campaign_snapshots (o congelado ao agendar:
--    html, texto, assunto, pré-cabeçalho, remetente, endereço, domínio; sem grant ao front). Estados draft →
--    scheduled → sending → done; paused (manual, domain_unverified, quota); canceled; failed. Trigger recusa transição
--    fora da lista; o front muda o estado só por RPC com revision;
-- 3) email_campaign_recipients (unique (campaign_id, contact_id), resend_email_id unique, unsubscribe_token_hash
--    unique) e email_campaign_batches (unique (campaign_id, batch_no), idempotency_key unique, payload_sha256,
--    attempts, first_sent_at, state). O token de descadastro é o HMAC-SHA256 (pgcrypto, em hex) do id do destinatário
--    com a chave mw_email_unsubscribe_key do Vault (o sender remonta o mesmo token ao repetir o lote); no banco só fica
--    o sha256 dele;
-- 4) público: contato do workspace com e-mail, com consentimento do e-mail atual, fora da lista de bloqueio e sem a
--    marca da L.19 (contacts.email_review_at is null); tags tag_any e tag_none. Conferido ao materializar e de novo
--    em cada lote (skipped_suppressed, skipped_review, skipped_consent, nessa ordem);
-- 5) tetos: até 50.000 destinatários por campanha; teto diário por workspace no fuso dele (email_send_quota): começa
--    em 500 e dobra no 1º lote do dia se no dia anterior houve envio com dado de entrega (delivered_at, da B5.5),
--    devolução abaixo de 2% e reclamação abaixo de 0,1%; máximo 50.000. Estourou: paused quota, que o claim retoma
--    sozinho no dia seguinte do fuso;
-- 6) email_send_gate (closed, test, open): nasce closed; muda só pela email_send_gate_set, sem grant (Management API).
--    test exige o workspace com nome "mw-prova-email-..." e todos os destinatários do lote em @resend.dev;
-- 7) email_suppressions imutável: trigger ENABLE ALWAYS recusa UPDATE, DELETE e TRUNCATE (o DELETE da cascata de um
--    workspace removido passa);
-- 8) remoção do domínio: email_domain_delete_begin trava a linha, recusa com campanha scheduled, sending ou paused
--    daquele domínio e grava email_domains.removing_at; email_domain_delete_abort limpa; email_domain_delete (trocada,
--    guarda de md5) recusa com campanha viva como última barreira. Domínio com a marca de até 10 minutos conta como
--    não verificado no schedule e no claim; marca mais velha não vale e é apagada pela próxima leitura com lock (schedule,
--    claim) ou sobrescrita pelo begin seguinte. A mw-email-domain passa a usar begin → DELETE no Resend → delete ou
--    abort na B5.4g;
-- 9) RPCs do front (authenticated; admin e editor escrevem, agent e viewer leem): email_sender_settings_save (admin),
--    email_campaign_save, email_campaign_estimate, email_campaign_schedule, email_campaign_pause, email_campaign_resume,
--    email_campaign_cancel. Internas (service_role): email_campaign_start, email_campaign_claim_batch,
--    email_campaign_batch_result, email_campaign_finish, email_domain_delete_begin, email_domain_delete_abort.
-- Erros: P0002 "Campanha não encontrada." (e "Workspace não encontrado." no save de campanha nova), depois 42501 "Só
-- admin e editor podem criar e enviar campanhas.", depois 40001 (conflito: "Esta campanha já começou e não pode ser
-- editada." e "A campanha foi alterada por outra pessoa. Recarregue."), depois 22023.

-- a) guarda: email_domain_delete tem de ser a da B5.2 (20261005120000:234), pelo md5 do prosrc com CRLF em LF; nada da
-- B5.4a pode existir; a publicação do Realtime existe e não é FOR ALL TABLES; o pgcrypto está em extensions
do $$
declare
  v_all boolean;
begin
  if to_regprocedure('extensions.hmac(text, text, text)') is null then
    raise exception 'O pgcrypto não está no schema extensions; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_domain_delete') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_domain_delete'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid, p_reason text'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '441cb1a57b34b655502b55216f6482e3') then
    raise exception 'A email_domain_delete do banco não é a da B5.2; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
             where n.nspname = 'manywolf' and c.relname in ('email_campaigns', 'email_campaign_snapshots',
               'email_campaign_recipients', 'email_campaign_batches', 'email_send_quota', 'email_send_gate',
               'email_sender_settings'))
     or exists (select 1 from pg_catalog.pg_attribute a
                where a.attrelid = 'manywolf.email_domains'::regclass and a.attname = 'removing_at' and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_trigger t where t.tgrelid = 'manywolf.email_suppressions'::regclass
                and not t.tgisinternal) then
    raise exception 'A B5.4a já está (em parte) no banco; nada foi aplicado.';
  end if;
  select p.puballtables into v_all from pg_catalog.pg_publication p where p.pubname = 'supabase_realtime';
  if not found then
    raise exception 'A publicação supabase_realtime não existe; nada foi aplicado.';
  end if;
  if v_all then
    raise exception 'A publicação supabase_realtime é FOR ALL TABLES; nada foi aplicado.';
  end if;
end
$$;

-- b) chave do token de descadastro no Vault (só o banco lê); criada uma vez, nunca impressa
do $$
begin
  if not exists (select 1 from vault.secrets s where s.name = 'mw_email_unsubscribe_key') then
    perform vault.create_secret(
      replace(gen_random_uuid()::text || gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
      'mw_email_unsubscribe_key', 'Manywolf: chave do token de descadastro do e-mail (B5.4a)');
  end if;
end
$$;

-- c) marca de remoção em andamento no domínio (fora do grant de colunas do front)
alter table manywolf.email_domains add column removing_at timestamptz;

-- d) remetente e endereço da empresa por workspace
create table manywolf.email_sender_settings (
  workspace_id uuid primary key references manywolf.workspaces(id) on delete cascade,
  from_name text not null,
  company_address text not null,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint email_sender_settings_from_name_check check (char_length(from_name) between 1 and 100
    and from_name = btrim(from_name) and from_name !~ '[\r\n"<>\\`]'),
  constraint email_sender_settings_address_check check (char_length(company_address) between 5 and 300
    and company_address = btrim(company_address) and company_address !~ '[<>]')
);

-- e) portão do envio: uma linha só
create table manywolf.email_send_gate (
  id boolean primary key default true,
  mode text not null default 'closed',
  updated_at timestamptz not null default now(),
  constraint email_send_gate_one_row check (id),
  constraint email_send_gate_mode_check check (mode in ('closed', 'test', 'open'))
);
insert into manywolf.email_send_gate (id, mode) values (true, 'closed');

-- f) campanhas (o que o front lê)
create table manywolf.email_campaigns (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text not null,
  template_id uuid,
  subject text,
  preheader text,
  from_local text not null default 'contato',
  reply_to text,
  tag_any uuid[] not null default '{}',
  tag_none uuid[] not null default '{}',
  status text not null default 'draft',
  pause_reason text,
  paused_at timestamptz,
  failed_reason text,
  revision int not null default 1,
  scheduled_at timestamptz,
  started_at timestamptz,
  finished_at timestamptz,
  recipients_total int not null default 0,
  sent_count int not null default 0,
  skipped_count int not null default 0,
  unknown_count int not null default 0,
  failed_count int not null default 0,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint email_campaigns_id_workspace_key unique (id, workspace_id),
  constraint email_campaigns_template_fkey foreign key (template_id, workspace_id)
    references manywolf.email_templates (id, workspace_id),
  constraint email_campaigns_name_check check (char_length(name) between 1 and 120 and name = btrim(name)
    and name !~ '[\r\n]'),
  constraint email_campaigns_subject_check check (subject is null or (char_length(subject) between 1 and 200
    and subject = btrim(subject) and subject !~ '[\r\n"<>\\`]')),
  constraint email_campaigns_preheader_check check (preheader is null or (char_length(preheader) between 1 and 200
    and preheader = btrim(preheader) and preheader !~ '[\r\n<>]')),
  constraint email_campaigns_from_local_check check (from_local ~ '^[a-z0-9._-]{1,64}$'),
  constraint email_campaigns_reply_to_check check (reply_to is null or manywolf.email_is_valid(reply_to)),
  constraint email_campaigns_tags_check check (cardinality(tag_any) <= 50 and cardinality(tag_none) <= 50),
  constraint email_campaigns_status_check check (status in ('draft', 'scheduled', 'sending', 'paused', 'done',
    'canceled', 'failed')),
  constraint email_campaigns_pause_check check ((status = 'paused') = (pause_reason is not null)
    and (pause_reason is null or pause_reason in ('manual', 'domain_unverified', 'quota'))),
  constraint email_campaigns_scheduled_check check (status in ('draft', 'canceled') or scheduled_at is not null),
  constraint email_campaigns_failed_check check ((status = 'failed') = (failed_reason is not null)),
  constraint email_campaigns_revision_check check (revision >= 1)
);
create index email_campaigns_list_idx on manywolf.email_campaigns (workspace_id, created_at desc, id desc);
create index email_campaigns_due_idx on manywolf.email_campaigns (status, scheduled_at)
  where status in ('scheduled', 'sending', 'paused');

-- g) o congelado ao agendar (sem grant ao front)
create table manywolf.email_campaign_snapshots (
  campaign_id uuid primary key,
  workspace_id uuid not null,
  template_id uuid not null,
  html text not null,
  text text not null,
  variables text[] not null,
  subject text not null,
  preheader text,
  from_name text not null,
  from_local text not null,
  reply_to text,
  company_address text not null,
  email_domain_id uuid references manywolf.email_domains(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint email_campaign_snapshots_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.email_campaigns (id, workspace_id) on delete cascade
);
create index email_campaign_snapshots_domain_idx on manywolf.email_campaign_snapshots (email_domain_id);

-- h) destinatários e lotes
create table manywolf.email_campaign_recipients (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null,
  workspace_id uuid not null,
  contact_id uuid not null,
  email text not null,
  status text not null default 'queued',
  batch_no int,
  position int,
  resend_email_id text,
  unsubscribe_token_hash text not null,
  claimed_at timestamptz,
  sent_at timestamptz,
  delivered_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint email_campaign_recipients_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.email_campaigns (id, workspace_id) on delete cascade,
  constraint email_campaign_recipients_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade,
  constraint email_campaign_recipients_campaign_contact_key unique (campaign_id, contact_id),
  constraint email_campaign_recipients_resend_key unique (resend_email_id),
  constraint email_campaign_recipients_token_key unique (unsubscribe_token_hash),
  constraint email_campaign_recipients_email_check check (manywolf.email_is_valid(email)),
  constraint email_campaign_recipients_token_check check (unsubscribe_token_hash ~ '^[0-9a-f]{64}$'),
  constraint email_campaign_recipients_status_check check (status in ('queued', 'sending', 'sent', 'skipped_consent',
    'skipped_suppressed', 'skipped_review', 'unknown', 'failed', 'bounced', 'complained')),
  constraint email_campaign_recipients_batch_check check ((batch_no is null) = (status in ('queued',
    'skipped_consent', 'skipped_suppressed', 'skipped_review')) and (batch_no is null) = (position is null))
);
create index email_campaign_recipients_queue_idx on manywolf.email_campaign_recipients (campaign_id, status, id);
create index email_campaign_recipients_day_idx on manywolf.email_campaign_recipients (workspace_id, claimed_at)
  where claimed_at is not null;

create table manywolf.email_campaign_batches (
  campaign_id uuid not null,
  batch_no int not null,
  workspace_id uuid not null,
  idempotency_key text not null,
  payload_sha256 text,
  state text not null default 'sending',
  attempts int not null default 0,
  first_sent_at timestamptz not null default now(),
  claimed_at timestamptz not null default now(),
  next_attempt_at timestamptz,
  last_error_code text,
  updated_at timestamptz not null default now(),
  constraint email_campaign_batches_pkey primary key (campaign_id, batch_no),
  constraint email_campaign_batches_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.email_campaigns (id, workspace_id) on delete cascade,
  constraint email_campaign_batches_key_key unique (idempotency_key),
  constraint email_campaign_batches_state_check check (state in ('sending', 'retry', 'sent', 'unknown', 'failed')),
  constraint email_campaign_batches_attempts_check check (attempts between 0 and 5),
  constraint email_campaign_batches_sha_check check (payload_sha256 is null or payload_sha256 ~ '^[0-9a-f]{64}$'),
  constraint email_campaign_batches_error_check check (last_error_code is null or last_error_code ~ '^[a-z0-9_]{1,40}$')
);

-- i) teto diário por workspace
create table manywolf.email_send_quota (
  workspace_id uuid primary key references manywolf.workspaces(id) on delete cascade,
  daily_cap int not null default 500,
  cap_day date not null,
  updated_at timestamptz not null default now(),
  constraint email_send_quota_cap_check check (daily_cap between 500 and 50000)
);

-- j) transições permitidas do estado da campanha; o resto é recusado para qualquer papel
create function manywolf.email_campaigns_transition()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status is distinct from old.status and (old.status, new.status) not in (
      ('draft', 'scheduled'), ('draft', 'canceled'),
      ('scheduled', 'sending'), ('scheduled', 'paused'), ('scheduled', 'canceled'), ('scheduled', 'failed'),
      ('sending', 'paused'), ('sending', 'done'), ('sending', 'canceled'), ('sending', 'failed'),
      ('paused', 'sending'), ('paused', 'scheduled'), ('paused', 'canceled')) then
    raise exception 'email_campaigns: transição % → % recusada', old.status, new.status using errcode = '22023';
  end if;
  return new;
end
$$;
create trigger email_campaigns_transition before update on manywolf.email_campaigns
  for each row execute function manywolf.email_campaigns_transition();
alter table manywolf.email_campaigns enable always trigger email_campaigns_transition;

-- k) lista de bloqueio imutável: só entra endereço novo; o DELETE da cascata de um workspace removido passa
create function manywolf.email_suppressions_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    if not exists (select 1 from manywolf.workspaces w where w.id = old.workspace_id) then
      return old;
    end if;
  end if;
  raise exception 'A lista de bloqueio não muda: só entra endereço novo.' using errcode = 'P0001';
end
$$;
create trigger email_suppressions_immutable before update or delete on manywolf.email_suppressions
  for each row execute function manywolf.email_suppressions_immutable();
create trigger email_suppressions_no_truncate before truncate on manywolf.email_suppressions
  for each statement execute function manywolf.email_suppressions_immutable();
alter table manywolf.email_suppressions enable always trigger email_suppressions_immutable;
alter table manywolf.email_suppressions enable always trigger email_suppressions_no_truncate;

-- l) auxiliares internas
-- domínio com campanha viva (scheduled, sending ou paused)
create function manywolf.email_domain_has_live_campaign(p_domain_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from manywolf.email_campaign_snapshots s
                 join manywolf.email_campaigns c on c.id = s.campaign_id and c.workspace_id = s.workspace_id
                 where s.email_domain_id = p_domain_id and c.status in ('scheduled', 'sending', 'paused'))
$$;

-- público com o veredito de cada contato (a ordem dos skipped é a da lista de contatos: bloqueio, revisão, consentimento)
create function manywolf.email_campaign_audience(p_workspace_id uuid, p_tag_any uuid[], p_tag_none uuid[])
returns table (contact_id uuid, email text, verdict text)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.email,
    case
      when exists (select 1 from manywolf.email_suppressions s where s.workspace_id = c.workspace_id and s.email = c.email)
        then 'skipped_suppressed'
      when c.email_review_at is not null then 'skipped_review'
      when not exists (select 1 from manywolf.contact_email_consents x
                       where x.contact_id = c.id and x.workspace_id = c.workspace_id and x.email = c.email)
        then 'skipped_consent'
      else 'eligible'
    end
  from manywolf.contacts c
  where c.workspace_id = p_workspace_id and c.email is not null and manywolf.email_is_valid(c.email)
    and (coalesce(cardinality(p_tag_any), 0) = 0 or exists (
      select 1 from manywolf.contact_tags t
      where t.contact_id = c.id and t.workspace_id = c.workspace_id and t.tag_id = any (p_tag_any)))
    and not exists (
      select 1 from manywolf.contact_tags t
      where t.contact_id = c.id and t.workspace_id = c.workspace_id and t.tag_id = any (coalesce(p_tag_none, '{}')))
$$;

-- token de descadastro (64 hex): HMAC-SHA256 do id do destinatário com a chave do Vault; no banco só fica o sha256 dele
create function manywolf.email_unsubscribe_key()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select s.decrypted_secret from vault.decrypted_secrets s where s.name = 'mw_email_unsubscribe_key'
$$;

-- teto do dia no fuso do workspace e o que já saiu hoje; no 1º uso do dia avalia o dia anterior (dobra ou mantém)
create function manywolf.email_daily_quota(p_workspace_id uuid)
returns table (cap int, used_today int)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_today date;
  v_start timestamptz;
  v_q manywolf.email_send_quota;
  v_sent int;
  v_bounced int;
  v_complained int;
  v_known boolean;
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_today := (now() at time zone v_tz)::date;
  v_start := v_today::timestamp at time zone v_tz;
  insert into manywolf.email_send_quota (workspace_id, daily_cap, cap_day)
  values (p_workspace_id, 500, v_today)
  on conflict (workspace_id) do nothing;
  select * into v_q from manywolf.email_send_quota q where q.workspace_id = p_workspace_id for update;
  if v_q.cap_day < v_today then
    select count(*) filter (where r.status in ('sent', 'bounced', 'complained')),
           count(*) filter (where r.status = 'bounced'),
           count(*) filter (where r.status = 'complained'),
           coalesce(bool_or(r.delivered_at is not null), false)
      into v_sent, v_bounced, v_complained, v_known
    from manywolf.email_campaign_recipients r
    where r.workspace_id = p_workspace_id
      and r.claimed_at >= (v_today - 1)::timestamp at time zone v_tz and r.claimed_at < v_start;
    if v_sent > 0 and v_known and v_bounced * 100 < 2 * v_sent and v_complained * 1000 < v_sent then
      v_q.daily_cap := least(v_q.daily_cap * 2, 50000);
    end if;
    update manywolf.email_send_quota q
    set daily_cap = v_q.daily_cap, cap_day = v_today, updated_at = now()
    where q.workspace_id = p_workspace_id;
  end if;
  return query
  select v_q.daily_cap, (select count(*)::int from manywolf.email_campaign_recipients r
                         where r.workspace_id = p_workspace_id and r.claimed_at >= v_start
                           and r.status in ('sending', 'sent', 'unknown', 'failed', 'bounced', 'complained'));
end
$$;

-- contadores da campanha a partir dos destinatários
create function manywolf.email_campaign_refresh_counts(p_campaign_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update manywolf.email_campaigns c
  set recipients_total = r.total, sent_count = r.sent, skipped_count = r.skipped, unknown_count = r.unknown,
      failed_count = r.failed, updated_at = now()
  from (select count(*)::int as total,
               count(*) filter (where x.status in ('sent', 'bounced', 'complained'))::int as sent,
               count(*) filter (where x.status like 'skipped_%')::int as skipped,
               count(*) filter (where x.status = 'unknown')::int as unknown,
               count(*) filter (where x.status = 'failed')::int as failed
        from manywolf.email_campaign_recipients x where x.campaign_id = p_campaign_id) r
  where c.id = p_campaign_id
$$;

-- campanha para o front: P0002 (inexistente, de outro workspace ou de quem não é membro), depois 42501 na escrita
create function manywolf.email_campaign_for_user(p_id uuid, p_write boolean)
returns manywolf.email_campaigns
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_id for update;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if p_write and not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;
  return v_row;
end
$$;

-- tags do workspace (até 50 em cada lista)
create function manywolf.email_campaign_tags_ok(p_workspace_id uuid, p_tag_any uuid[], p_tag_none uuid[])
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if coalesce(cardinality(p_tag_any), 0) > 50 or coalesce(cardinality(p_tag_none), 0) > 50 then
    raise exception 'Escolha até 50 tags.' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(coalesce(p_tag_any, '{}') || coalesce(p_tag_none, '{}')) as t(id)
             where t.id is null
                or not exists (select 1 from manywolf.tags g where g.id = t.id and g.workspace_id = p_workspace_id)) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
end
$$;

-- m) front: remetente e endereço da empresa (só admin)
create function manywolf.email_sender_settings_save(p_workspace_id uuid, p_from_name text, p_company_address text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(p_from_name);
  v_address text := btrim(p_company_address);
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode editar o remetente e o endereço.' using errcode = '42501';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 100 or v_name ~ '[\r\n"<>\\`]'
     or v_address is null or char_length(v_address) not between 5 and 300 or v_address ~ '[<>]' then
    raise exception 'Preencha o nome do remetente (até 100 caracteres) e o endereço da empresa (de 5 a 300).'
      using errcode = '22023';
  end if;
  insert into manywolf.email_sender_settings (workspace_id, from_name, company_address, updated_by, updated_at)
  values (p_workspace_id, v_name, v_address, auth.uid(), now())
  on conflict (workspace_id) do update
  set from_name = excluded.from_name, company_address = excluded.company_address, updated_by = excluded.updated_by,
      updated_at = now();
  return true;
end
$$;

-- n) front: salvar rascunho (novo com p_id nulo; existente com a revisão). Só draft é editável
create function manywolf.email_campaign_save(p_workspace_id uuid, p_id uuid, p_revision int, p_name text,
  p_template_id uuid, p_subject text, p_preheader text, p_from_local text, p_reply_to text, p_tag_any uuid[],
  p_tag_none uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_name text := btrim(p_name);
  v_subject text := nullif(btrim(p_subject), '');
  v_preheader text := nullif(btrim(p_preheader), '');
  v_from text := coalesce(nullif(btrim(p_from_local), ''), 'contato');
  v_reply text := nullif(btrim(p_reply_to), '');
begin
  if p_id is null then
    if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
    end if;
  else
    v_row := manywolf.email_campaign_for_user(p_id, true);
    if v_row.workspace_id is distinct from p_workspace_id then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if v_row.status <> 'draft' then
      raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = '40001';
    end if;
    if p_revision is distinct from v_row.revision then
      raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = '40001';
    end if;
  end if;
  perform manywolf.email_campaign_tags_ok(p_workspace_id, p_tag_any, p_tag_none);
  if p_template_id is not null and not exists (
      select 1 from manywolf.email_templates t
      where t.id = p_template_id and t.workspace_id = p_workspace_id and t.deleted_at is null) then
    raise exception 'Escolha um modelo salvo.' using errcode = '22023';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 120 or v_name ~ '[\r\n]'
     or (v_subject is not null and (char_length(v_subject) > 200 or v_subject ~ '[\r\n"<>\\`]'))
     or (v_preheader is not null and (char_length(v_preheader) > 200 or v_preheader ~ '[\r\n<>]'))
     or v_from !~ '^[a-z0-9._-]{1,64}$'
     or (v_reply is not null and not manywolf.email_is_valid(v_reply)) then
    raise exception 'Dados da campanha inválidos.' using errcode = '22023';
  end if;

  if p_id is null then
    insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, preheader, from_local, reply_to,
      tag_any, tag_none, created_by, updated_by)
    values (p_workspace_id, v_name, p_template_id, v_subject, v_preheader, v_from, v_reply,
      coalesce(p_tag_any, '{}'), coalesce(p_tag_none, '{}'), auth.uid(), auth.uid())
    returning * into v_row;
  else
    update manywolf.email_campaigns c
    set name = v_name, template_id = p_template_id, subject = v_subject, preheader = v_preheader, from_local = v_from,
        reply_to = v_reply, tag_any = coalesce(p_tag_any, '{}'), tag_none = coalesce(p_tag_none, '{}'),
        revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
    where c.id = p_id
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row.id, 'revision', v_row.revision);
end
$$;

-- o) front: estimativa do público (todo membro lê)
create function manywolf.email_campaign_estimate(p_workspace_id uuid, p_tag_any uuid[], p_tag_none uuid[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  perform manywolf.email_campaign_tags_ok(p_workspace_id, p_tag_any, p_tag_none);
  select jsonb_build_object(
      'elegiveis', count(*) filter (where a.verdict = 'eligible'),
      'sem_consentimento', count(*) filter (where a.verdict = 'skipped_consent'),
      'bloqueados', count(*) filter (where a.verdict = 'skipped_suppressed'),
      'a_revisar', count(*) filter (where a.verdict = 'skipped_review'))
    into v_out
  from manywolf.email_campaign_audience(p_workspace_id, p_tag_any, p_tag_none) a;
  return v_out;
end
$$;

-- p) front: agendar (hora local e fuso da tela; grava em UTC). Congela o snapshot. Trava a linha do domínio, em série
-- com o email_domain_delete_begin
create function manywolf.email_campaign_schedule(p_id uuid, p_revision int, p_local timestamp, p_timezone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_tpl manywolf.email_templates;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_at timestamptz;
  v_eligible int;
begin
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if v_row.status <> 'draft' then
    raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = '40001';
  end if;
  if p_revision is distinct from v_row.revision then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = '40001';
  end if;
  select * into v_tpl from manywolf.email_templates t
  where t.id = v_row.template_id and t.workspace_id = v_row.workspace_id and t.deleted_at is null;
  if not found then
    raise exception 'Escolha um modelo salvo.' using errcode = '22023';
  end if;
  if v_row.subject is null or p_local is null or p_timezone is null
     or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = p_timezone) then
    raise exception 'Dados da campanha inválidos.' using errcode = '22023';
  end if;
  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_row.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de agendar.' using errcode = '22023';
  end if;
  v_at := p_local at time zone p_timezone;
  if v_at < now() + interval '5 minutes' then
    raise exception 'Agende para pelo menos 5 minutos a partir de agora.' using errcode = '22023';
  end if;
  if v_at > now() + interval '30 days' then
    raise exception 'Agende para no máximo 30 dias a partir de agora.' using errcode = '22023';
  end if;
  select * into v_domain from manywolf.email_domains d where d.workspace_id = v_row.workspace_id for update;
  if found and v_domain.removing_at <= now() - interval '10 minutes' then
    update manywolf.email_domains d set removing_at = null where d.id = v_domain.id;
    v_domain.removing_at := null;
  end if;
  if v_domain.id is null or v_domain.status <> 'verified' or v_domain.removing_at is not null then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;
  select count(*) into v_eligible
  from manywolf.email_campaign_audience(v_row.workspace_id, v_row.tag_any, v_row.tag_none) a
  where a.verdict = 'eligible';
  if v_eligible > 50000 then
    raise exception 'A campanha pode ter até 50.000 destinatários.' using errcode = '22023';
  end if;

  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    preheader, from_name, from_local, reply_to, company_address, email_domain_id)
  values (v_row.id, v_row.workspace_id, v_tpl.id, v_tpl.html, v_tpl.text, v_tpl.variables, v_row.subject,
    v_row.preheader, v_sender.from_name, v_row.from_local, v_row.reply_to, v_sender.company_address, v_domain.id);
  update manywolf.email_campaigns c
  set status = 'scheduled', scheduled_at = v_at, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = v_row.id
  returning * into v_row;
  return jsonb_build_object('revision', v_row.revision, 'scheduled_at', v_row.scheduled_at, 'elegiveis', v_eligible);
end
$$;

-- q) front: pausar, retomar, cancelar. Estado que não permite a ação: o front estava com a campanha velha (40001)
create function manywolf.email_campaign_pause(p_id uuid, p_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if p_revision is distinct from v_row.revision or v_row.status not in ('scheduled', 'sending') then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = '40001';
  end if;
  update manywolf.email_campaigns c
  set status = 'paused', pause_reason = 'manual', paused_at = now(), revision = c.revision + 1,
      updated_by = auth.uid(), updated_at = now()
  where c.id = p_id
  returning * into v_row;
  return jsonb_build_object('status', v_row.status, 'revision', v_row.revision);
end
$$;

create function manywolf.email_campaign_resume(p_id uuid, p_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if p_revision is distinct from v_row.revision or v_row.status <> 'paused' then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = '40001';
  end if;
  update manywolf.email_campaigns c
  set status = case when c.started_at is null then 'scheduled' else 'sending' end, pause_reason = null,
      paused_at = null, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = p_id
  returning * into v_row;
  return jsonb_build_object('status', v_row.status, 'revision', v_row.revision);
end
$$;

create function manywolf.email_campaign_cancel(p_id uuid, p_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if p_revision is distinct from v_row.revision or v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = '40001';
  end if;
  update manywolf.email_campaigns c
  set status = 'canceled', pause_reason = null, paused_at = null, finished_at = now(), revision = c.revision + 1,
      updated_by = auth.uid(), updated_at = now()
  where c.id = p_id
  returning * into v_row;
  return jsonb_build_object('status', v_row.status, 'revision', v_row.revision);
end
$$;

-- r) interna: começar (materializa os destinatários da campanha agendada e vencida)
create function manywolf.email_campaign_start(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_key text := manywolf.email_unsubscribe_key();
  v_eligible int;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found then
    return jsonb_build_object('started', false, 'status', 'gone');
  end if;
  if v_row.status <> 'scheduled' or v_row.scheduled_at > now() then
    return jsonb_build_object('started', false, 'status', v_row.status);
  end if;
  if v_key is null then
    raise exception 'email_campaign_start: chave de descadastro ausente no Vault' using errcode = 'P0001';
  end if;
  select count(*) into v_eligible
  from manywolf.email_campaign_audience(v_row.workspace_id, v_row.tag_any, v_row.tag_none) a
  where a.verdict = 'eligible';
  if v_eligible > 50000 then
    update manywolf.email_campaigns c
    set status = 'failed', failed_reason = 'too_many_recipients', finished_at = now(), revision = c.revision + 1,
        updated_at = now()
    where c.id = v_row.id;
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_failed',
      'A campanha ' || v_row.name || ' não foi enviada: a campanha pode ter até 50.000 destinatários.');
    return jsonb_build_object('started', false, 'status', 'failed');
  end if;
  insert into manywolf.email_campaign_recipients (id, campaign_id, workspace_id, contact_id, email, status,
    unsubscribe_token_hash)
  select a.id, v_row.id, v_row.workspace_id, a.contact_id, a.email,
    case when a.verdict = 'eligible' then 'queued' else a.verdict end,
    encode(sha256(convert_to(encode(extensions.hmac(a.id::text, v_key, 'sha256'), 'hex'), 'UTF8')), 'hex')
  from (select gen_random_uuid() as id, x.contact_id, x.email, x.verdict
        from manywolf.email_campaign_audience(v_row.workspace_id, v_row.tag_any, v_row.tag_none) x) a
  on conflict (campaign_id, contact_id) do nothing;
  update manywolf.email_campaigns c
  set status = 'sending', started_at = now(), revision = c.revision + 1, updated_at = now()
  where c.id = v_row.id;
  perform manywolf.email_campaign_refresh_counts(v_row.id);
  return jsonb_build_object('started', true, 'status', 'sending', 'queued', v_eligible);
end
$$;

-- conteúdo de um lote para o sender: o snapshot, a chave e cada destinatário com dados, campos usados e token
create function manywolf.email_campaign_batch_payload(p_campaign_id uuid, p_batch_no int, p_status text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'status', p_status,
    'campaign_id', b.campaign_id,
    'batch_no', b.batch_no,
    'idempotency_key', b.idempotency_key,
    'attempts', b.attempts,
    'from', jsonb_build_object('name', s.from_name, 'local', s.from_local, 'domain', d.name),
    'reply_to', s.reply_to,
    'subject', s.subject,
    'preheader', s.preheader,
    'html', s.html,
    'text', s.text,
    'company_address', s.company_address,
    'recipients', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', r.id,
          'position', r.position,
          'email', r.email,
          'first_name', c.first_name,
          'name', c.name,
          'custom', coalesce((
            select jsonb_object_agg(f.key, jsonb_build_object('type', f.field_type, 'value', v.value))
            from manywolf.custom_fields f
            join manywolf.contact_field_values v on v.field_id = f.id and v.contact_id = c.id
              and v.workspace_id = c.workspace_id
            where f.workspace_id = c.workspace_id and ('custom.' || f.key) = any (s.variables)), '{}'::jsonb),
          'unsubscribe_token', encode(extensions.hmac(r.id::text, manywolf.email_unsubscribe_key(), 'sha256'), 'hex'))
        order by r.position)
      from manywolf.email_campaign_recipients r
      join manywolf.contacts c on c.id = r.contact_id and c.workspace_id = r.workspace_id
      where r.campaign_id = b.campaign_id and r.batch_no = b.batch_no), '[]'::jsonb))
  from manywolf.email_campaign_batches b
  join manywolf.email_campaign_snapshots s on s.campaign_id = b.campaign_id
  left join manywolf.email_domains d on d.id = s.email_domain_id
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no
$$;

-- s) interna: pegar o próximo lote (até 100). Lock do team inteiro (um claim por vez em todo o envio) e da campanha.
-- Confere estado, domínio (senão paused domain_unverified e aviso), portão, teto do dia e, por destinatário,
-- consentimento, bloqueio e a marca da L.19. O lote é gravado com a chave antes de qualquer destinatário virar sending.
-- Lote em retry vencido sai de novo com a mesma chave; lote sem resposta há mais de 2 min também (mesma chave)
create function manywolf.email_campaign_claim_batch(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_snap manywolf.email_campaign_snapshots;
  v_domain manywolf.email_domains;
  v_gate text;
  v_ws_name text;
  v_tz text;
  v_batch manywolf.email_campaign_batches;
  v_cap int;
  v_used int;
  v_take int;
  v_ids uuid[];
  v_no int;
begin
  perform pg_advisory_xact_lock(hashtextextended('mw_email_send_team', 0));
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found then
    return jsonb_build_object('status', 'gone');
  end if;
  select w.name, w.timezone into v_ws_name, v_tz from manywolf.workspaces w where w.id = v_row.workspace_id;

  -- pausa por teto: volta sozinha no dia seguinte do fuso
  if v_row.status = 'paused' and v_row.pause_reason = 'quota'
     and (v_row.paused_at at time zone v_tz)::date < (now() at time zone v_tz)::date then
    update manywolf.email_campaigns c
    set status = 'sending', pause_reason = null, paused_at = null, revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id
    returning * into v_row;
  end if;
  if v_row.status <> 'sending' then
    return jsonb_build_object('status', v_row.status);
  end if;

  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  if v_gate is distinct from 'open' and v_gate is distinct from 'test' then
    return jsonb_build_object('status', 'gate_closed');
  end if;
  if v_gate = 'test' and v_ws_name not like 'mw-prova-email-%' then
    return jsonb_build_object('status', 'gate_test_refused');
  end if;

  select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
  select * into v_domain from manywolf.email_domains d where d.id = v_snap.email_domain_id for update;
  if found and v_domain.removing_at <= now() - interval '10 minutes' then
    update manywolf.email_domains d set removing_at = null where d.id = v_domain.id;
    v_domain.removing_at := null;
  end if;
  if v_domain.id is null or v_domain.status <> 'verified' or v_domain.removing_at is not null then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = 'domain_unverified', paused_at = now(), revision = c.revision + 1,
        updated_at = now()
    where c.id = v_row.id;
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_paused_domain',
      'A campanha ' || v_row.name || ' foi pausada porque o domínio de envio não está verificado.');
    return jsonb_build_object('status', 'paused', 'reason', 'domain_unverified');
  end if;

  -- lote em aberto: retry vencido ou sem resposta há mais de 2 min sai de novo; passou de 5 tentativas ou de 24 h do
  -- 1º envio vira unknown e nunca é reenviado
  for v_batch in
    select * from manywolf.email_campaign_batches b
    where b.campaign_id = v_row.id and b.state in ('sending', 'retry')
    order by b.batch_no
    for update
  loop
    if v_batch.attempts >= 5 or now() > v_batch.first_sent_at + interval '24 hours' then
      update manywolf.email_campaign_batches b set state = 'unknown', updated_at = now()
      where b.campaign_id = v_row.id and b.batch_no = v_batch.batch_no;
      update manywolf.email_campaign_recipients r set status = 'unknown', updated_at = now()
      where r.campaign_id = v_row.id and r.batch_no = v_batch.batch_no and r.status = 'sending';
      perform manywolf.email_campaign_refresh_counts(v_row.id);
      continue;
    end if;
    if (v_batch.state = 'retry' and v_batch.next_attempt_at <= now())
       or (v_batch.state = 'sending' and v_batch.claimed_at < now() - interval '2 minutes') then
      update manywolf.email_campaign_batches b
      set state = 'sending', claimed_at = now(), next_attempt_at = null, updated_at = now()
      where b.campaign_id = v_row.id and b.batch_no = v_batch.batch_no;
      return manywolf.email_campaign_batch_payload(v_row.id, v_batch.batch_no, 'retry');
    end if;
    return jsonb_build_object('status', 'wait', 'batch_no', v_batch.batch_no,
      'next_attempt_at', coalesce(v_batch.next_attempt_at, v_batch.claimed_at + interval '2 minutes'));
  end loop;

  -- teto do dia
  select q.cap, q.used_today into v_cap, v_used from manywolf.email_daily_quota(v_row.workspace_id) q;
  if v_used >= v_cap then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = 'quota', paused_at = now(), revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id;
    return jsonb_build_object('status', 'paused', 'reason', 'quota', 'daily_cap', v_cap);
  end if;
  v_take := least(100, v_cap - v_used);

  -- confere de novo cada destinatário da fila, na ordem, até completar o lote
  with q as (
    select r.id, r.email, r.contact_id,
      case
        when exists (select 1 from manywolf.email_suppressions s where s.workspace_id = r.workspace_id and s.email = r.email)
          then 'skipped_suppressed'
        when exists (select 1 from manywolf.contacts c where c.id = r.contact_id and c.email_review_at is not null)
          then 'skipped_review'
        when not exists (select 1 from manywolf.contacts c
                         join manywolf.contact_email_consents x on x.contact_id = c.id and x.workspace_id = c.workspace_id
                           and x.email = c.email
                         where c.id = r.contact_id and c.email = r.email)
          then 'skipped_consent'
        else 'ok'
      end as verdict
    from manywolf.email_campaign_recipients r
    where r.campaign_id = v_row.id and r.status = 'queued'
    order by r.id
    limit 100
    for update of r
  ), skip as (
    update manywolf.email_campaign_recipients r set status = q.verdict, updated_at = now()
    from q where r.id = q.id and q.verdict <> 'ok'
    returning r.id
  )
  select array_agg(q.id order by q.id) into v_ids
  from (select q.id from q where q.verdict = 'ok' order by q.id limit v_take) q;

  if v_ids is null then
    perform manywolf.email_campaign_refresh_counts(v_row.id);
    if exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_row.id and r.status = 'queued') then
      return jsonb_build_object('status', 'skipped_only');
    end if;
    return jsonb_build_object('status', 'empty');
  end if;
  if v_gate = 'test' and exists (select 1 from manywolf.email_campaign_recipients r
                                 where r.id = any (v_ids) and r.email not like '%@resend.dev') then
    return jsonb_build_object('status', 'gate_test_refused');
  end if;

  select coalesce(max(b.batch_no), 0) + 1 into v_no from manywolf.email_campaign_batches b where b.campaign_id = v_row.id;
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key)
  values (v_row.id, v_no, v_row.workspace_id, 'mw-camp-' || v_row.id::text || '-' || v_no::text);
  update manywolf.email_campaign_recipients r
  set status = 'sending', batch_no = v_no, position = p.position, claimed_at = now(), updated_at = now()
  from (select x.id, x.ordinality::int - 1 as position from unnest(v_ids) with ordinality as x(id, ordinality)) p
  where r.id = p.id;
  perform manywolf.email_campaign_refresh_counts(v_row.id);
  return manywolf.email_campaign_batch_payload(v_row.id, v_no, 'claimed');
end
$$;

-- t) interna: resultado de uma tentativa do lote. sent (ids do Resend na ordem das posições), rate_limited (429, não
-- gasta tentativa), transient (timeout, rede, 5xx: tentativa a mais; espera de 1, 2, 4 e 8 min), failed (4xx
-- definitivo). Mesma chave e mesmo payload_sha256 em toda repetição. Só vale para o lote em sending
create function manywolf.email_campaign_batch_result(p_campaign_id uuid, p_batch_no int, p_idempotency_key text,
  p_payload_sha256 text, p_outcome text, p_resend_ids jsonb, p_error_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch manywolf.email_campaign_batches;
  v_n int;
  v_state text;
begin
  if p_outcome is null or p_outcome not in ('sent', 'rate_limited', 'transient', 'failed')
     or p_payload_sha256 is null or p_payload_sha256 !~ '^[0-9a-f]{64}$'
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,40}$') then
    raise exception 'email_campaign_batch_result: entrada inválida' using errcode = '22023';
  end if;
  select * into v_batch from manywolf.email_campaign_batches b
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no for update;
  if not found or v_batch.idempotency_key is distinct from p_idempotency_key then
    raise exception 'email_campaign_batch_result: lote não encontrado' using errcode = 'P0002';
  end if;
  if v_batch.payload_sha256 is not null and v_batch.payload_sha256 <> p_payload_sha256 then
    raise exception 'email_campaign_batch_result: o lote não pode mudar entre as tentativas' using errcode = '22023';
  end if;
  if v_batch.state <> 'sending' then
    return jsonb_build_object('applied', false, 'state', v_batch.state);
  end if;

  if p_outcome = 'sent' then
    select count(*) into v_n from manywolf.email_campaign_recipients r
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no;
    if jsonb_typeof(p_resend_ids) is distinct from 'array' or jsonb_array_length(p_resend_ids) <> v_n
       or exists (select 1 from jsonb_array_elements(p_resend_ids) e(v)
                  where jsonb_typeof(e.v) <> 'string' or char_length(e.v #>> '{}') not between 1 and 100) then
      raise exception 'email_campaign_batch_result: ids do Resend fora do formato' using errcode = '22023';
    end if;
    update manywolf.email_campaign_recipients r
    set status = 'sent', resend_email_id = p_resend_ids ->> r.position, sent_at = now(), updated_at = now()
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
    update manywolf.email_campaign_batches b
    set state = 'sent', payload_sha256 = p_payload_sha256, last_error_code = null, updated_at = now()
    where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
  elsif p_outcome = 'rate_limited' then
    update manywolf.email_campaign_batches b
    set state = 'retry', payload_sha256 = p_payload_sha256, next_attempt_at = now() + interval '30 seconds',
        last_error_code = coalesce(p_error_code, 'rate_limited'), updated_at = now()
    where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
  elsif p_outcome = 'transient' then
    if v_batch.attempts + 1 >= 5 or now() > v_batch.first_sent_at + interval '24 hours' then
      update manywolf.email_campaign_batches b
      set state = 'unknown', attempts = least(v_batch.attempts + 1, 5), payload_sha256 = p_payload_sha256,
          last_error_code = coalesce(p_error_code, 'transient'), updated_at = now()
      where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
      update manywolf.email_campaign_recipients r set status = 'unknown', updated_at = now()
      where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
    else
      update manywolf.email_campaign_batches b
      set state = 'retry', attempts = v_batch.attempts + 1, payload_sha256 = p_payload_sha256,
          next_attempt_at = now() + interval '1 minute' * power(2, v_batch.attempts),
          last_error_code = coalesce(p_error_code, 'transient'), updated_at = now()
      where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
    end if;
  else
    update manywolf.email_campaign_batches b
    set state = 'failed', payload_sha256 = p_payload_sha256, last_error_code = coalesce(p_error_code, 'failed'),
        updated_at = now()
    where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
    update manywolf.email_campaign_recipients r set status = 'failed', updated_at = now()
    where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
  end if;
  perform manywolf.email_campaign_refresh_counts(p_campaign_id);
  select b.state into v_state from manywolf.email_campaign_batches b
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no;
  return jsonb_build_object('applied', true, 'state', v_state);
end
$$;

-- u) interna: fechar a campanha sem fila nem lote em aberto (done e aviso)
create function manywolf.email_campaign_finish(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found then
    return jsonb_build_object('status', 'gone');
  end if;
  if v_row.status <> 'sending'
     or exists (select 1 from manywolf.email_campaign_recipients r
                where r.campaign_id = v_row.id and r.status in ('queued', 'sending'))
     or exists (select 1 from manywolf.email_campaign_batches b
                where b.campaign_id = v_row.id and b.state in ('sending', 'retry')) then
    return jsonb_build_object('status', v_row.status, 'finished', false);
  end if;
  perform manywolf.email_campaign_refresh_counts(v_row.id);
  update manywolf.email_campaigns c
  set status = 'done', finished_at = now(), revision = c.revision + 1, updated_at = now()
  where c.id = v_row.id
  returning * into v_row;
  perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_done',
    'A campanha ' || v_row.name || ' terminou: ' || v_row.sent_count || ' e-mails enviados.');
  return jsonb_build_object('status', 'done', 'finished', true, 'sent', v_row.sent_count);
end
$$;

-- v) remoção do domínio em 3 passos (a mw-email-domain usa na B5.4g): begin trava a linha, recusa com campanha viva e
-- grava a marca; abort limpa a marca (DELETE no Resend falhou); delete (abaixo) conclui
create function manywolf.email_domain_delete_begin(p_workspace_id uuid, p_domain_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform 1 from manywolf.email_domains d where d.id = p_domain_id and d.workspace_id = p_workspace_id for update;
  if not found then
    raise exception 'Domínio de envio não encontrado.' using errcode = 'P0002';
  end if;
  if manywolf.email_domain_has_live_campaign(p_domain_id) then
    raise exception 'Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.'
      using errcode = '22023';
  end if;
  update manywolf.email_domains d set removing_at = now() where d.id = p_domain_id;
  return true;
end
$$;

create function manywolf.email_domain_delete_abort(p_workspace_id uuid, p_domain_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_domains d set removing_at = null
  where d.id = p_domain_id and d.workspace_id = p_workspace_id and d.removing_at is not null;
  return found;
end
$$;

-- w) email_domain_delete da B5.2 (20261005120000:234-283) mais a recusa com campanha viva (última barreira); a marca
-- some com a linha
create or replace function manywolf.email_domain_delete(p_id uuid, p_reason text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_reason is null or p_reason not in ('removed', 'released', 'expired') then
    raise exception 'email_domain_delete: motivo inválido' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found then
    return false;
  end if;
  if p_reason = 'released' and v_row.status <> 'creating' then
    return false;
  end if;
  if p_reason = 'expired'
     and not (v_row.status <> 'creating' and v_row.verified_at is null
              and v_row.created_at < now() - interval '7 days') then
    return false;
  end if;
  if manywolf.email_domain_has_live_campaign(p_id) then
    raise exception 'Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.'
      using errcode = '22023';
  end if;

  delete from manywolf.email_domains d where d.id = p_id and d.workspace_id = v_row.workspace_id;
  if p_reason = 'expired' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_expired',
      'O domínio de envio ' || v_row.name || ' foi removido porque não foi verificado em 7 dias. '
      || 'Cadastre de novo quando os registros DNS estiverem publicados.');
  end if;
  return true;
end
$$;

-- x) portão: sem grant; a Management API (postgres) muda
create function manywolf.email_send_gate_set(p_mode text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_mode is null or p_mode not in ('closed', 'test', 'open') then
    raise exception 'email_send_gate_set: modo inválido' using errcode = '22023';
  end if;
  update manywolf.email_send_gate g set mode = p_mode, updated_at = now() where g.id;
  return p_mode;
end
$$;

-- y) RLS, grants e Realtime
alter table manywolf.email_sender_settings enable row level security;
alter table manywolf.email_send_gate enable row level security;
alter table manywolf.email_campaigns enable row level security;
alter table manywolf.email_campaign_snapshots enable row level security;
alter table manywolf.email_campaign_recipients enable row level security;
alter table manywolf.email_campaign_batches enable row level security;
alter table manywolf.email_send_quota enable row level security;
create policy email_campaigns_select_member on manywolf.email_campaigns for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy email_sender_settings_select_member on manywolf.email_sender_settings for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

revoke all on table manywolf.email_sender_settings, manywolf.email_send_gate, manywolf.email_campaigns,
  manywolf.email_campaign_snapshots, manywolf.email_campaign_recipients, manywolf.email_campaign_batches,
  manywolf.email_send_quota from public, anon, authenticated, service_role;
grant select on manywolf.email_campaigns, manywolf.email_sender_settings to authenticated;

do $$
begin
  if not exists (select 1 from pg_catalog.pg_publication_tables t
                 where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf' and t.tablename = 'email_campaigns') then
    alter publication supabase_realtime add table manywolf.email_campaigns;
  end if;
end
$$;

-- auxiliares e trigger: ninguém de fora executa
revoke execute on function manywolf.email_campaigns_transition(), manywolf.email_suppressions_immutable(),
  manywolf.email_domain_has_live_campaign(uuid),
  manywolf.email_campaign_audience(uuid, uuid[], uuid[]), manywolf.email_unsubscribe_key(),
  manywolf.email_daily_quota(uuid), manywolf.email_campaign_refresh_counts(uuid),
  manywolf.email_campaign_for_user(uuid, boolean), manywolf.email_campaign_tags_ok(uuid, uuid[], uuid[]),
  manywolf.email_campaign_batch_payload(uuid, int, text), manywolf.email_send_gate_set(text)
  from public, anon, authenticated, service_role;
-- front: só authenticated (depende da membership do auth.uid())
revoke execute on function manywolf.email_sender_settings_save(uuid, text, text),
  manywolf.email_campaign_save(uuid, uuid, int, text, uuid, text, text, text, text, uuid[], uuid[]),
  manywolf.email_campaign_estimate(uuid, uuid[], uuid[]),
  manywolf.email_campaign_schedule(uuid, int, timestamp, text), manywolf.email_campaign_pause(uuid, int),
  manywolf.email_campaign_resume(uuid, int), manywolf.email_campaign_cancel(uuid, int)
  from public, anon, service_role;
grant execute on function manywolf.email_sender_settings_save(uuid, text, text),
  manywolf.email_campaign_save(uuid, uuid, int, text, uuid, text, text, text, text, uuid[], uuid[]),
  manywolf.email_campaign_estimate(uuid, uuid[], uuid[]),
  manywolf.email_campaign_schedule(uuid, int, timestamp, text), manywolf.email_campaign_pause(uuid, int),
  manywolf.email_campaign_resume(uuid, int), manywolf.email_campaign_cancel(uuid, int)
  to authenticated;
-- internas: só service_role
revoke execute on function manywolf.email_campaign_start(uuid), manywolf.email_campaign_claim_batch(uuid),
  manywolf.email_campaign_batch_result(uuid, int, text, text, text, jsonb, text), manywolf.email_campaign_finish(uuid),
  manywolf.email_domain_delete_begin(uuid, uuid), manywolf.email_domain_delete_abort(uuid, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.email_campaign_start(uuid), manywolf.email_campaign_claim_batch(uuid),
  manywolf.email_campaign_batch_result(uuid, int, text, text, text, jsonb, text), manywolf.email_campaign_finish(uuid),
  manywolf.email_domain_delete_begin(uuid, uuid), manywolf.email_domain_delete_abort(uuid, uuid)
  to service_role;
-- a trocada: permissões como as da B5.2 (só service_role)
revoke execute on function manywolf.email_domain_delete(uuid, text) from public, anon, authenticated;
grant execute on function manywolf.email_domain_delete(uuid, text) to service_role;

commit;
