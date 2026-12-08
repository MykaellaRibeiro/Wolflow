begin;

-- B30 (ok do tech lead e da dona, 15/11): lote inteiro falhando por endereço inválido. A campanha "teste" (Wolf
-- Gestão, 15/11) tinha 11 destinatários, 10 em example.com e 1 Gmail; o Resend recusou o lote 1 inteiro
-- (validation_error: o /emails/batch valida no modo strict, o padrão, e recusa o lote todo) e os 11 ficaram failed.
-- Agora:
-- - email_is_reserved(p_email): domínio reservado (example.com/.net/.org, .test, .invalid, .example, .localhost e os
--   subdomínios deles), a mesma regra do mw-contact-import/csv.ts (RESERVED_DOMAIN_RE);
-- - status novo do destinatário 'skipped_invalid' (motivo "E-mail inválido"): no agendamento (email_campaign_audience,
--   veredito novo antes dos outros; a email_campaign_start grava o veredito como status) e no claim (sintaxe inválida
--   ou domínio reservado, conferido de novo na fila, como bloqueio e consentimento); a estimativa conta "invalidos";
-- - email_campaign_batch_rejected: o Resend recusou o lote com validation_error. Nada saiu (no strict, a recusa é do
--   lote todo); os apontados (posições) ficam failed com error_code 'validation_error' (motivo "Recusado pelo
--   provedor"); os outros voltam para a fila (queued, sem lote): sem apontados, um a um (send_alone: o claim manda cada
--   um num lote só dele); com apontados, juntos no próximo lote. Lote de 1 recusado: ele fica failed com o motivo. O
--   lote recusado fica 'split' (nunca é repetido); quem já saiu (sent) não é tocado;
-- - email_campaign_report: 'motivo' legível por contato ("E-mail inválido", "Recusado pelo provedor"; null nos outros).
-- email_campaign_audience, email_campaign_estimate, email_campaign_claim_batch e email_campaign_report: create or
-- replace com o corpo de hoje (md5 com CRLF trocado por LF) e só os trechos "B30"; mesma assinatura, atributos e grants.

-- a) guarda: a B30 já no banco recusa; as 4 funções numa versão, com o md5 (LF) de hoje
do $$
declare
  v_expected jsonb := jsonb_build_object(
    'email_campaign_audience', '0ac0b432a05a2b6037ce8c390e37cb49',
    'email_campaign_estimate', '299ac5541724c1e465b4fcfafad24e5a',
    'email_campaign_claim_batch', 'd9a60fad4bc8d3e5e4f23860e531efb3',
    'email_campaign_report', '30c81592903938c037cfc79a3dea181b');
  v_fn text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('email_is_reserved', 'email_campaign_batch_rejected')) then
    raise exception 'A B30 já está no banco; nada foi aplicado.';
  end if;
  for v_fn in select jsonb_object_keys(v_expected) loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_expected ->> v_fn) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) destinatário: status 'skipped_invalid' (sem lote, como os outros skipped), o motivo da recusa e o um a um
alter table manywolf.email_campaign_recipients
  add column error_code text,
  add column send_alone boolean not null default false,
  add constraint email_campaign_recipients_error_code_check
    check (error_code is null or error_code ~ '^[a-z0-9_]{1,40}$'),
  drop constraint email_campaign_recipients_status_check,
  add constraint email_campaign_recipients_status_check
    check (status in ('queued', 'sending', 'sent', 'skipped_consent', 'skipped_suppressed', 'skipped_review',
                      'skipped_invalid', 'unknown', 'failed', 'bounced', 'complained')),
  drop constraint email_campaign_recipients_batch_check,
  add constraint email_campaign_recipients_batch_check
    check ((batch_no is null) = (status in ('queued', 'skipped_consent', 'skipped_suppressed', 'skipped_review',
                                            'skipped_invalid'))
           and (batch_no is null) = (position is null));
-- lote recusado e dividido: 'split'
alter table manywolf.email_campaign_batches
  drop constraint email_campaign_batches_state_check,
  add constraint email_campaign_batches_state_check
    check (state in ('sending', 'retry', 'sent', 'unknown', 'failed', 'split'));

-- c) domínio reservado (RFC 2606 e 6761); e-mail nulo ou sem @ não é reservado (a sintaxe é da email_is_valid)
create function manywolf.email_is_reserved(p_email text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(lower(split_part(p_email, '@', 2)) ~ '(^|\.)(example\.(com|net|org)|test|invalid|example|localhost)$',
    false)
$$;

-- d) público da campanha: o veredito skipped_invalid antes dos outros
create or replace function manywolf.email_campaign_audience(p_workspace_id uuid, p_tag_any uuid[], p_tag_none uuid[])
returns table(contact_id uuid, email text, verdict text)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.email,
    case
      -- B30: domínio reservado nunca recebe
      when manywolf.email_is_reserved(c.email) then 'skipped_invalid'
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

-- e) estimativa: os inválidos contados à parte
create or replace function manywolf.email_campaign_estimate(p_workspace_id uuid, p_tag_any uuid[], p_tag_none uuid[])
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
      'a_revisar', count(*) filter (where a.verdict = 'skipped_review'),
      -- B30
      'invalidos', count(*) filter (where a.verdict = 'skipped_invalid'))
    into v_out
  from manywolf.email_campaign_audience(p_workspace_id, p_tag_any, p_tag_none) a;
  return v_out;
end
$$;

-- f) claim: inválido pulado na fila; o destinatário marcado um a um sai num lote só dele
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
  -- B30: e-mail inválido ou de domínio reservado vira skipped_invalid; o marcado um a um vem primeiro e sai sozinho
  with q as (
    select r.id, r.email, r.contact_id, r.send_alone,
      case
        when not manywolf.email_is_valid(r.email) or manywolf.email_is_reserved(r.email) then 'skipped_invalid'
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
    order by r.send_alone desc, r.id
    limit 100
    for update of r
  ), skip as (
    update manywolf.email_campaign_recipients r set status = q.verdict, updated_at = now()
    from q where r.id = q.id and q.verdict <> 'ok'
    returning r.id
  )
  select array_agg(q.id order by q.id) into v_ids
  from (select q.id, row_number() over (order by q.send_alone desc, q.id) as rn, bool_or(q.send_alone) over () as alone
        from q where q.verdict = 'ok') q
  where q.rn <= case when q.alone then 1 else v_take end;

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

-- g) lote recusado pelo Resend com validation_error. p_positions: as posições que a mensagem apontou (nulo ou vazio:
-- nenhuma). Devolve applied, state, failed e requeued
create function manywolf.email_campaign_batch_rejected(p_campaign_id uuid, p_batch_no int, p_idempotency_key text,
  p_payload_sha256 text, p_positions int[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch manywolf.email_campaign_batches;
  v_n int;
  v_failed int;
  v_requeued int;
  v_state text;
begin
  if p_payload_sha256 is null or p_payload_sha256 !~ '^[0-9a-f]{64}$'
     or exists (select 1 from unnest(p_positions) x(p) where x.p is null or x.p not between 0 and 99) then
    raise exception 'email_campaign_batch_rejected: entrada inválida' using errcode = '22023';
  end if;
  select * into v_batch from manywolf.email_campaign_batches b
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no for update;
  if not found or v_batch.idempotency_key is distinct from p_idempotency_key then
    raise exception 'email_campaign_batch_rejected: lote não encontrado' using errcode = 'P0002';
  end if;
  if v_batch.payload_sha256 is not null and v_batch.payload_sha256 <> p_payload_sha256 then
    raise exception 'email_campaign_batch_rejected: o lote não pode mudar entre as tentativas' using errcode = '22023';
  end if;
  if v_batch.state <> 'sending' then
    return jsonb_build_object('applied', false, 'state', v_batch.state);
  end if;

  select count(*) into v_n from manywolf.email_campaign_recipients r
  where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
  -- recusados: os apontados; lote de 1, ele mesmo
  update manywolf.email_campaign_recipients r
  set status = 'failed', error_code = 'validation_error', updated_at = now()
  where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending'
    and (v_n = 1 or r.position = any (coalesce(p_positions, '{}')));
  get diagnostics v_failed = row_count;
  -- os outros voltam para a fila, sem lote e fora do teto do dia (claimed_at nulo); sem apontados, um a um
  update manywolf.email_campaign_recipients r
  set status = 'queued', batch_no = null, position = null, claimed_at = null,
      send_alone = r.send_alone or v_failed = 0, updated_at = now()
  where r.campaign_id = p_campaign_id and r.batch_no = p_batch_no and r.status = 'sending';
  get diagnostics v_requeued = row_count;

  update manywolf.email_campaign_batches b
  set state = case when v_requeued > 0 then 'split' else 'failed' end, payload_sha256 = p_payload_sha256,
      last_error_code = 'validation_error', updated_at = now()
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no
  returning b.state into v_state;
  perform manywolf.email_campaign_refresh_counts(p_campaign_id);
  return jsonb_build_object('applied', true, 'state', v_state, 'failed', v_failed, 'requeued', v_requeued);
end
$$;

-- h) relatório: o motivo legível por contato
create or replace function manywolf.email_campaign_report(p_workspace_id uuid, p_campaign_id uuid,
  p_limit integer default 100, p_after uuid default null::uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_totals jsonb;
  v_list jsonb;
  v_n int;
  v_next uuid;
begin
  if p_workspace_id is null or p_campaign_id is null
     or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer'])
     or not exists (select 1 from manywolf.email_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if p_limit is null or p_limit not between 1 and 200 then
    raise exception 'Use um limite de 1 a 200.' using errcode = '22023';
  end if;

  select jsonb_build_object(
      'enviados', count(*) filter (where r.sent_at is not null),
      'entregues', count(*) filter (where r.delivered_at is not null),
      'aberturas', count(*) filter (where r.opened_at is not null),
      'cliques', count(*) filter (where r.clicked_at is not null),
      'bounces', count(*) filter (where r.status = 'bounced'),
      'descadastros', count(*) filter (where r.unsubscribed_at is not null))
    into v_totals
  from manywolf.email_campaign_recipients r
  where r.campaign_id = p_campaign_id and r.workspace_id = p_workspace_id;

  -- B30: motivo legível
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'contact_id', x.contact_id, 'nome', x.name, 'email', x.email, 'status', x.status,
      'sent_at', x.sent_at, 'delivered_at', x.delivered_at, 'opened_at', x.opened_at, 'clicked_at', x.clicked_at,
      'open_count', x.open_count, 'click_count', x.click_count, 'unsubscribed_at', x.unsubscribed_at,
      'motivo', case when x.status = 'skipped_invalid' then 'E-mail inválido'
                     when x.status = 'failed' and x.error_code = 'validation_error' then 'Recusado pelo provedor' end)
      order by x.id),
      '[]'::jsonb),
    count(*)
    into v_list, v_n
  from (select r.id, r.contact_id, c.name, r.email, r.status, r.sent_at, r.delivered_at, r.opened_at, r.clicked_at,
               r.open_count, r.click_count, r.unsubscribed_at, r.error_code
        from manywolf.email_campaign_recipients r
        left join manywolf.contacts c on c.id = r.contact_id and c.workspace_id = r.workspace_id
        where r.campaign_id = p_campaign_id and r.workspace_id = p_workspace_id
          and (p_after is null or r.id > p_after)
        order by r.id
        limit p_limit) x;
  if v_n = p_limit then
    v_next := (v_list -> (v_n - 1) ->> 'id')::uuid;
    if not exists (select 1 from manywolf.email_campaign_recipients r
                   where r.campaign_id = p_campaign_id and r.workspace_id = p_workspace_id and r.id > v_next) then
      v_next := null;
    end if;
  end if;
  return jsonb_build_object('totais', v_totals, 'contatos', v_list, 'proximo', v_next);
end
$$;

-- i) permissões: email_is_reserved sem uso direto (as funções de definer chamam); a recusa do lote só service_role
revoke all on function manywolf.email_is_reserved(text) from public, anon, authenticated, service_role;
revoke all on function manywolf.email_campaign_batch_rejected(uuid, int, text, text, int[])
  from public, anon, authenticated, service_role;
grant execute on function manywolf.email_campaign_batch_rejected(uuid, int, text, text, int[]) to service_role;

commit;
