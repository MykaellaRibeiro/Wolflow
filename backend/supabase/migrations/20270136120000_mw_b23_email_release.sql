begin;

-- B23: e-mail liberado por workspace (levantamento de 05/11; 6 decisões da dona e do tech lead). A trava global
-- (email_send_gate) continua o freio de emergência: closed para tudo. O modo open deixa de existir; no lugar, released:
-- só sai campanha de workspace liberado pela Wolf. Esta migration NÃO muda o valor da trava.
-- 1) email_send_releases: uma linha por workspace liberado (quem liberou e quando, teto inicial, quem revogou e quando,
--    a pausa por reputação). Sem privilégio para ninguém; muda só pelas RPCs.
-- 2) email_send_release(workspace, por, teto, nota) e email_send_revoke(workspace, por): só service_role (o script
--    scripts/email-liberar.ts, pela Management API). Liberar grava o teto inicial (padrão 100) como o teto do dia; a
--    dobra segue a de hoje (email_daily_quota, até 50.000). Liberar de novo limpa a revogação e a pausa por reputação.
-- 3) email_send_allowed(workspace, teste): a regra única no lugar das 3 conferências da trava. closed: nada (gate_closed).
--    Envio de teste: qualquer modo diferente de closed (o domínio verificado e o resto continuam com quem chama).
--    Campanha: test só o workspace mw-prova-email-% (como hoje, gate_test_refused); released só o workspace liberado e não
--    revogado (not_released) e sem pausa por reputação (reputation).
-- 4) email_campaign_claim_batch (create or replace, corpo da B5.4b2): no released, a reputação do dia (devolução acima
--    de 4% ou reclamação acima de 0,1% dos enviados hoje no fuso do workspace) pausa o workspace; not_released e
--    reputation pausam a campanha com esse motivo e avisam o workspace; gate_closed e gate_test_refused como hoje.
-- 5) email_campaign_test_prepare e email_test_template_prepare (create or replace, corpos da B3e): a trava pela
--    email_send_allowed(workspace, true); a regra do @resend.dev no test continua.
-- 6) email_campaign_schedule (create or replace, corpo da B16b): com a trava em released, workspace não liberado recusa
--    "O envio de e-mail deste workspace ainda está em liberação pela Wolf." (22023), a última recusa (depois das de hoje).
-- 7) email_send_status(workspace) para o front (todo membro): liberado, teto_hoje, usado_hoje, motivo (freio,
--    em_liberacao, reputacao ou null).
-- 8) email_send_gate (check) e email_send_gate_set: closed, test e released; email_campaigns aceita pausa
--    not_released e reputation; email_send_quota aceita teto de 1 a 50.000 (era de 500), para o teto inicial 100.
-- Guarda: nada da B23; a trava fora de open; as 5 funções trocadas numa versão com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from information_schema.tables where table_schema = 'manywolf'
             and table_name = 'email_send_releases')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_send_allowed', 'email_send_release',
                  'email_send_revoke', 'email_send_status', 'email_reputation_trip')) then
    raise exception 'A B23 já está no banco; nada foi aplicado.';
  end if;
  if (select g.mode from manywolf.email_send_gate g where g.id) = 'open' then
    raise exception 'A trava do e-mail está em open; feche (closed) antes da B23. Nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('email_send_gate_set', 'email_campaign_claim_batch',
        'email_campaign_test_prepare', 'email_test_template_prepare', 'email_campaign_schedule')) <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.prosecdef
           and ((p.proname = 'email_send_gate_set' and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ea51b7cecc8a08ff5579aae2b6d1b241')
             or (p.proname = 'email_campaign_claim_batch' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3b7130b27a2597d82bfe4b2b7bf41ac3')
             or (p.proname = 'email_campaign_test_prepare' and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'aeced223513b259bbb0463a6271919f9')
             or (p.proname = 'email_test_template_prepare' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3b84b5e4d5849f2e5d2d03f3f5ad0e5a')
             or (p.proname = 'email_campaign_schedule' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '49e2c655eae3f02967b577b271c19934'))) <> 5
  then
    raise exception 'Funções do e-mail diferentes do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) a trava: closed, test e released (open deixa de existir); o valor no banco não muda
alter table manywolf.email_send_gate drop constraint email_send_gate_mode_check;
alter table manywolf.email_send_gate add constraint email_send_gate_mode_check
  check (mode in ('closed', 'test', 'released'));

create or replace function manywolf.email_send_gate_set(p_mode text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_mode is null or p_mode not in ('closed', 'test', 'released') then
    raise exception 'email_send_gate_set: modo inválido' using errcode = '22023';
  end if;
  update manywolf.email_send_gate g set mode = p_mode, updated_at = now() where g.id;
  return p_mode;
end
$$;

-- c) pausas novas da campanha
alter table manywolf.email_campaigns drop constraint email_campaigns_pause_check;
alter table manywolf.email_campaigns add constraint email_campaigns_pause_check
  check ((status = 'paused') = (pause_reason is not null)
    and (pause_reason is null or pause_reason in ('manual', 'domain_unverified', 'quota', 'not_released', 'reputation')));

-- d) liberação por workspace; o teto do dia passa a aceitar de 1 (o teto inicial da liberação) a 50.000
alter table manywolf.email_send_quota drop constraint email_send_quota_cap_check;
alter table manywolf.email_send_quota add constraint email_send_quota_cap_check check (daily_cap between 1 and 50000);

create table manywolf.email_send_releases (
  workspace_id uuid primary key references manywolf.workspaces(id) on delete cascade,
  released_by uuid references auth.users(id) on delete set null,
  released_at timestamptz not null default now(),
  initial_cap int not null default 100,
  revoked_by uuid references auth.users(id) on delete set null,
  revoked_at timestamptz,
  reputation_paused_at timestamptz,
  reputation_reason text,
  note text,
  updated_at timestamptz not null default now(),
  constraint email_send_releases_cap_check check (initial_cap between 1 and 50000),
  constraint email_send_releases_reputation_check check ((reputation_paused_at is null) = (reputation_reason is null)
    and (reputation_reason is null or reputation_reason in ('bounce', 'complaint'))),
  constraint email_send_releases_note_check check (note is null or (char_length(note) between 1 and 200
    and note = btrim(note) and note !~ '[[:cntrl:]]'))
);
alter table manywolf.email_send_releases enable row level security;
revoke all on table manywolf.email_send_releases from public, anon, authenticated, service_role;

-- e) a regra única: ok, gate_closed, gate_test_refused, not_released ou reputation
create function manywolf.email_send_allowed(p_workspace_id uuid, p_test boolean)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_gate text;
  v_rel manywolf.email_send_releases;
begin
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  if v_gate is null or v_gate = 'closed' then
    return 'gate_closed';
  end if;
  -- envio de teste: só para a equipe; a trava diferente de closed basta (o domínio e o resto, quem chama confere)
  if p_test then
    return 'ok';
  end if;
  if v_gate = 'test' then
    return case when exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id
                             and w.name like 'mw-prova-email-%') then 'ok' else 'gate_test_refused' end;
  end if;
  select * into v_rel from manywolf.email_send_releases r where r.workspace_id = p_workspace_id;
  if not found or v_rel.revoked_at is not null then
    return 'not_released';
  end if;
  if v_rel.reputation_paused_at is not null then
    return 'reputation';
  end if;
  return 'ok';
end
$$;

-- f) reputação do dia (fuso do workspace, os destinatários pegos hoje): devolução acima de 4% ou reclamação acima de
--    0,1% dos enviados pausa o workspace liberado; devolve o motivo (bounce, complaint) ou null
create function manywolf.email_reputation_trip(p_workspace_id uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_sent int;
  v_bounced int;
  v_complained int;
  v_reason text;
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := (now() at time zone v_tz)::date::timestamp at time zone v_tz;
  select count(*) filter (where r.status in ('sent', 'bounced', 'complained')),
         count(*) filter (where r.status = 'bounced'),
         count(*) filter (where r.status = 'complained')
    into v_sent, v_bounced, v_complained
  from manywolf.email_campaign_recipients r
  where r.workspace_id = p_workspace_id and r.claimed_at >= v_start;
  if v_sent = 0 then
    return null;
  end if;
  v_reason := case when v_bounced * 100 > 4 * v_sent then 'bounce'
                   when v_complained * 1000 > v_sent then 'complaint' end;
  if v_reason is not null then
    update manywolf.email_send_releases r
    set reputation_paused_at = now(), reputation_reason = v_reason, updated_at = now()
    where r.workspace_id = p_workspace_id and r.reputation_paused_at is null;
  end if;
  return v_reason;
end
$$;

-- g) liberar e revogar (só service_role; o script scripts/email-liberar.ts)
create function manywolf.email_send_release(p_workspace_id uuid, p_released_by uuid, p_initial_cap int default 100,
  p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_note text := nullif(btrim(p_note), '');
  v_rel manywolf.email_send_releases;
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  if not found then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_released_by is null or not exists (select 1 from auth.users u where u.id = p_released_by) then
    raise exception 'Usuário de quem libera inválido.' using errcode = '22023';
  end if;
  if p_initial_cap is null or p_initial_cap not between 1 and 50000 then
    raise exception 'O teto inicial vai de 1 a 50.000.' using errcode = '22023';
  end if;
  if v_note is not null and (char_length(v_note) > 200 or v_note ~ '[[:cntrl:]]') then
    raise exception 'Nota inválida.' using errcode = '22023';
  end if;
  insert into manywolf.email_send_releases (workspace_id, released_by, released_at, initial_cap, note)
  values (p_workspace_id, p_released_by, now(), p_initial_cap, v_note)
  on conflict (workspace_id) do update
  set released_by = excluded.released_by, released_at = excluded.released_at, initial_cap = excluded.initial_cap,
      note = excluded.note, revoked_by = null, revoked_at = null, reputation_paused_at = null,
      reputation_reason = null, updated_at = now()
  returning * into v_rel;
  -- o teto inicial vale como o teto de hoje; a dobra (email_daily_quota) começa a valer amanhã
  insert into manywolf.email_send_quota (workspace_id, daily_cap, cap_day)
  values (p_workspace_id, p_initial_cap, (now() at time zone v_tz)::date)
  on conflict (workspace_id) do update
  set daily_cap = excluded.daily_cap, cap_day = excluded.cap_day, updated_at = now();
  return jsonb_build_object('workspace_id', v_rel.workspace_id, 'released_at', v_rel.released_at,
    'initial_cap', v_rel.initial_cap);
end
$$;

create function manywolf.email_send_revoke(p_workspace_id uuid, p_revoked_by uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rel manywolf.email_send_releases;
begin
  if p_revoked_by is null or not exists (select 1 from auth.users u where u.id = p_revoked_by) then
    raise exception 'Usuário de quem revoga inválido.' using errcode = '22023';
  end if;
  update manywolf.email_send_releases r
  set revoked_by = p_revoked_by, revoked_at = now(), updated_at = now()
  where r.workspace_id = p_workspace_id and r.revoked_at is null
  returning * into v_rel;
  if not found then
    raise exception 'Workspace sem liberação ativa.' using errcode = 'P0002';
  end if;
  return jsonb_build_object('workspace_id', v_rel.workspace_id, 'revoked_at', v_rel.revoked_at);
end
$$;

-- h) estado do envio para o front (todo membro)
create function manywolf.email_send_status(p_workspace_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_allowed text;
  v_cap int;
  v_used int;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.memberships m
                                           where m.workspace_id = p_workspace_id and m.user_id = auth.uid()) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  v_allowed := manywolf.email_send_allowed(p_workspace_id, false);
  if v_allowed in ('ok', 'reputation') then
    select q.cap, q.used_today into v_cap, v_used from manywolf.email_daily_quota(p_workspace_id) q;
  end if;
  return jsonb_build_object('liberado', v_allowed = 'ok', 'teto_hoje', v_cap, 'usado_hoje', v_used,
    'motivo', case v_allowed when 'ok' then null when 'not_released' then 'em_liberacao'
                             when 'reputation' then 'reputacao' else 'freio' end);
end
$$;

-- i) claim (corpo da B5.4b2, 20261116120000:126-305): a trava pela email_send_allowed, a reputação e as pausas
create or replace function manywolf.email_campaign_claim_batch(p_campaign_id uuid)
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
  v_allowed text;
  v_reason text;
  v_ws_name text;
  v_tz text;
  v_batch manywolf.email_campaign_batches;
  v_cap int;
  v_used int;
  v_take int;
  v_ids uuid[];
  v_no int;
  v_keep uuid[] := '{}';
  v_vars jsonb[] := '{}';
  v_id uuid;
  v_v jsonb;
  v_base bigint;
  v_size bigint;
  v_sum bigint := 0;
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

  -- B23: a trava pela email_send_allowed; no released, a reputação do dia antes de qualquer lote
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  v_allowed := manywolf.email_send_allowed(v_row.workspace_id, false);
  if v_allowed = 'ok' and v_gate = 'released' then
    v_reason := manywolf.email_reputation_trip(v_row.workspace_id);
    if v_reason is not null then
      v_allowed := 'reputation';
    end if;
  end if;
  if v_allowed in ('gate_closed', 'gate_test_refused') then
    return jsonb_build_object('status', v_allowed);
  end if;
  if v_allowed in ('not_released', 'reputation') then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = v_allowed, paused_at = now(), revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id;
    if v_allowed = 'not_released' then
      perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_paused_not_released',
        'A campanha ' || v_row.name || ' foi pausada: o envio de e-mail deste workspace está em liberação pela Wolf.');
    else
      perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_paused_reputation',
        'A campanha ' || v_row.name || ' foi pausada pela Wolf: devoluções ou reclamações acima do limite hoje. '
        || 'A Wolf confere antes de liberar de novo.');
    end if;
    return jsonb_build_object('status', 'paused', 'reason', v_allowed);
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
      -- lote montado antes da B5.4b2 (sem variáveis gravadas): congela agora; as próximas repetições usam estas
      update manywolf.email_campaign_recipients r
      set variables = manywolf.email_recipient_variables(r.contact_id, r.workspace_id, v_snap.variables), updated_at = now()
      where r.campaign_id = v_row.id and r.batch_no = v_batch.batch_no and r.variables is null;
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

  -- variáveis do contato congeladas agora (desenho §3.1: toda repetição do lote usa estas) e o tamanho estimado de cada
  -- e-mail (HTML e texto do snapshot, 4000 bytes de rodapé e cabeçalhos, as variáveis): o lote para antes de passar de
  -- 25 MB, com pelo menos 1 (o teto do dia já limitou a quantidade acima; este corte só a diminui)
  v_base := octet_length(v_snap.html) + octet_length(v_snap.text) + 4000;
  for v_id, v_v in
    select x.id, manywolf.email_recipient_variables(r.contact_id, r.workspace_id, v_snap.variables)
    from unnest(v_ids) with ordinality as x(id, ordinality)
    join manywolf.email_campaign_recipients r on r.id = x.id
    order by x.ordinality
  loop
    v_size := v_base + coalesce(octet_length(v_v::text), 0);
    exit when cardinality(v_keep) > 0 and v_sum + v_size > 25000000;
    v_keep := array_append(v_keep, v_id);
    v_vars := array_append(v_vars, v_v);
    v_sum := v_sum + v_size;
  end loop;

  select coalesce(max(b.batch_no), 0) + 1 into v_no from manywolf.email_campaign_batches b where b.campaign_id = v_row.id;
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key)
  values (v_row.id, v_no, v_row.workspace_id, 'mw-camp-' || v_row.id::text || '-' || v_no::text);
  update manywolf.email_campaign_recipients r
  set status = 'sending', batch_no = v_no, position = p.position, variables = p.vars, claimed_at = now(), updated_at = now()
  from (select x.id, x.vars, x.ordinality::int - 1 as position
        from unnest(v_keep, v_vars) with ordinality as x(id, vars, ordinality)) p
  where r.id = p.id;
  perform manywolf.email_campaign_refresh_counts(v_row.id);
  return manywolf.email_campaign_batch_payload(v_row.id, v_no, 'claimed');
end
$$;

-- j) envio de teste da campanha (corpo da B3e, 20270107120000:387-535): a trava pela email_send_allowed
create or replace function manywolf.email_campaign_test_prepare(p_user_id uuid, p_campaign_id uuid, p_member_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_role text;
  v_gate text;
  v_ws_name text;
  v_tpl manywolf.email_templates;
  v_snap manywolf.email_campaign_snapshots;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_html text;
  v_text text;
  v_subject text;
  v_preheader text;
  v_from_name text;
  v_from_local text;
  v_reply text;
  v_address text;
  v_reason text;
  v_name text;
  v_used int;
  v_id uuid;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id;
  if not found then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_row.workspace_id and m.user_id = p_user_id;
  if v_role is null then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;

  -- gate (B23): envio de teste com a trava diferente de closed, liberado ou não; no test, os membros em @resend.dev
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_row.workspace_id;
  if manywolf.email_send_allowed(v_row.workspace_id, true) <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- membros: de 1 a 5, distintos, todos do workspace e com e-mail de login
  if p_member_ids is null or cardinality(p_member_ids) not between 1 and 5
     or exists (select 1 from unnest(p_member_ids) x(id) where x.id is null)
     or (select count(distinct x.id) from unnest(p_member_ids) x(id)) <> cardinality(p_member_ids)
     or (select count(*) from manywolf.memberships m join auth.users u on u.id = m.user_id
         where m.workspace_id = v_row.workspace_id and m.user_id = any (p_member_ids)
           and u.email is not null and btrim(u.email) <> '') <> cardinality(p_member_ids) then
    raise exception 'Escolha de 1 a 5 membros do workspace.' using errcode = '22023';
  end if;
  if v_gate = 'test' and exists (select 1 from auth.users u
                                 where u.id = any (p_member_ids) and lower(btrim(u.email)) not like '%@resend.dev') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  if v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
    raise exception 'Esta campanha não aceita mais envio de teste.' using errcode = '22023';
  end if;
  if v_row.status = 'draft' then
    -- rascunho: o modelo e os campos atuais
    select * into v_tpl from manywolf.email_templates t
    where t.id = v_row.template_id and t.workspace_id = v_row.workspace_id and t.deleted_at is null;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    if v_row.subject is null then
      raise exception 'Dados da campanha inválidos.' using errcode = '22023';
    end if;
    select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_row.workspace_id;
    if not found then
      raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
    end if;
    v_html := v_tpl.html;
    v_text := v_tpl.text;
    v_subject := v_row.subject;
    v_preheader := v_row.preheader;
    v_from_name := v_sender.from_name;
    v_from_local := v_row.from_local;
    v_reply := v_row.reply_to;
    v_address := v_sender.company_address;
    v_reason := v_sender.footer_reason;
    v_name := v_ws_name;
    select * into v_domain from manywolf.email_domains d where d.workspace_id = v_row.workspace_id;
  else
    -- agendada, em andamento ou pausada: o congelado
    select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    v_html := v_snap.html;
    v_text := v_snap.text;
    v_subject := v_snap.subject;
    v_preheader := v_snap.preheader;
    v_from_name := v_snap.from_name;
    v_from_local := v_snap.from_local;
    v_reply := v_snap.reply_to;
    v_address := v_snap.company_address;
    v_reason := v_snap.footer_reason;
    v_name := coalesce(v_snap.workspace_name, v_ws_name);
    select * into v_domain from manywolf.email_domains d
    where d.id = v_snap.email_domain_id and d.workspace_id = v_row.workspace_id;
  end if;
  -- B3e: membro descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_row.workspace_id and u.id = any (p_member_ids)) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- teto por workspace, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_row.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_row.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + cardinality(p_member_ids) > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, campaign_id, requested_by, member_ids, recipients)
  values (v_row.workspace_id, v_row.id, p_user_id, p_member_ids, cardinality(p_member_ids))
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'campaign_id', v_row.id,
    'workspace_name', v_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'footer_reason', v_reason,
    'recipients', (select jsonb_agg(jsonb_build_object('user_id', x.id, 'email', lower(btrim(u.email)))
                                    order by x.ordinality)
                   from unnest(p_member_ids) with ordinality as x(id, ordinality)
                   join auth.users u on u.id = x.id));
end
$$;

-- k) envio de teste do modelo (corpo da B3e, 20270107120000:538-622): a trava pela email_send_allowed
create or replace function manywolf.email_test_template_prepare(p_user_id uuid, p_template_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tpl manywolf.email_templates;
  v_role text;
  v_gate text;
  v_ws_name text;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_email text;
  v_used int;
  v_id uuid;
begin
  select * into v_tpl from manywolf.email_templates t where t.id = p_template_id and t.deleted_at is null;
  if not found then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_tpl.workspace_id and m.user_id = p_user_id;
  if v_role is null then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;

  -- gate (B23): envio de teste com a trava diferente de closed, liberado ou não (o destino é o próprio login)
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_tpl.workspace_id;
  if manywolf.email_send_allowed(v_tpl.workspace_id, true) <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_tpl.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
  end if;
  -- B3e: quem clicou e está descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_tpl.workspace_id and u.id = p_user_id) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  select * into v_domain from manywolf.email_domains d where d.workspace_id = v_tpl.workspace_id;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- o destino: só o e-mail de login de quem clicou
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if v_email is null or v_email = '' then
    raise exception 'email_test_template_prepare: usuário sem e-mail de login' using errcode = '22023';
  end if;

  -- teto por workspace, o mesmo do teste de campanha, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_tpl.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_tpl.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + 1 > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, template_id, requested_by, member_ids, recipients)
  values (v_tpl.workspace_id, v_tpl.id, p_user_id, array[p_user_id], 1)
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'template_id', v_tpl.id,
    'workspace_name', v_ws_name,
    'from', jsonb_build_object('name', v_sender.from_name, 'local', 'contato', 'domain', v_domain.name),
    'reply_to', null,
    'subject', '[Teste] ' || v_tpl.name,
    'preheader', null,
    'html', v_tpl.html,
    'text', v_tpl.text,
    'company_address', v_sender.company_address,
    'footer_reason', v_sender.footer_reason,
    'recipients', jsonb_build_array(jsonb_build_object('user_id', p_user_id, 'email', v_email)));
end
$$;

-- l) agendamento (corpo da B16b, 20270128120000:143-218): workspace não liberado recusa no released
create or replace function manywolf.email_campaign_schedule(p_id uuid, p_revision integer, p_local timestamp without time zone, p_timezone text)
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
  -- B16: a UTM resolvida agora, congelada no snapshot (o domínio de rastreio em skip_hosts)
  v_utm jsonb;
begin
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if v_row.status <> 'draft' then
    raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = 'PT409';
  end if;
  if p_revision is distinct from v_row.revision then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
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
  -- B23: com a trava em released, só o workspace liberado pela Wolf agenda
  if (select g.mode from manywolf.email_send_gate g where g.id) = 'released'
     and manywolf.email_send_allowed(v_row.workspace_id, false) = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  end if;
  v_utm := manywolf.utm_with_id(manywolf.utm_resolve(v_row.workspace_id, 'email', v_row.utm,
    manywolf.utm_slug(v_row.name)), 'e', v_row.id);
  if v_utm is not null then
    v_utm := v_utm || jsonb_build_object('skip_hosts', case when v_domain.tracking_subdomain is null then '[]'::jsonb
      else jsonb_build_array(v_domain.tracking_subdomain || '.' || v_domain.name) end);
  end if;

  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    preheader, from_name, from_local, reply_to, company_address, email_domain_id, footer_reason, workspace_name, utm)
  values (v_row.id, v_row.workspace_id, v_tpl.id, v_tpl.html, v_tpl.text, v_tpl.variables, v_row.subject,
    v_row.preheader, v_sender.from_name, v_row.from_local, v_row.reply_to, v_sender.company_address, v_domain.id,
    v_sender.footer_reason, (select w.name from manywolf.workspaces w where w.id = v_row.workspace_id), v_utm);
  update manywolf.email_campaigns c
  set status = 'scheduled', scheduled_at = v_at, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = v_row.id
  returning * into v_row;
  return jsonb_build_object('revision', v_row.revision, 'scheduled_at', v_row.scheduled_at, 'elegiveis', v_eligible);
end
$$;

-- n) privilégios: a regra e a reputação só por dentro; liberar e revogar só service_role; o estado, todo membro
revoke execute on function manywolf.email_send_allowed(uuid, boolean), manywolf.email_reputation_trip(uuid)
  from public, anon, authenticated, service_role;
revoke execute on function manywolf.email_send_release(uuid, uuid, int, text), manywolf.email_send_revoke(uuid, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.email_send_release(uuid, uuid, int, text), manywolf.email_send_revoke(uuid, uuid)
  to service_role;
revoke execute on function manywolf.email_send_status(uuid) from public, anon, service_role;
grant execute on function manywolf.email_send_status(uuid) to authenticated;

commit;
