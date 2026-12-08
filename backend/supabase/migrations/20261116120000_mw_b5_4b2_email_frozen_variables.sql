begin;

-- B5.4b2 (pendências da B5.4b, pend:2868-2915; decisões de 15/10). Depende da B5.4a (20261031120000) e da B5.4b
-- (20261115120000). A 20261108120000, antes reservada para a frente do e-mail, fica descartada.
-- 1) variáveis congeladas (desenho §3.1): email_campaign_recipients.variables (jsonb: first_name, name e os custom.<chave>
--    que o snapshot usa, com tipo e valor) é gravada pelo claim na 1ª vez que o lote é montado; toda repetição do mesmo
--    lote usa as gravadas (o payload não lê mais o contato atual). Editar o contato depois não muda o payload, e o
--    payload_sha256 do lote fica igual em toda tentativa. Fica no destinatário (não no lote) porque o payload é por
--    destinatário e o desenho põe as "variáveis usadas (jsonb)" nele; o front não lê destinatários (sem grant), então o
--    contrato do front não muda. Lote montado antes desta migration: congelado aqui (os em sending) ou na próxima
--    repetição;
-- 2) lote pelo tamanho: o claim limita a quantidade pelo tamanho estimado de cada e-mail (HTML e texto do snapshot,
--    4000 bytes de rodapé e cabeçalhos, as variáveis), abaixo de 25 MB por lote, com pelo menos 1. O teto do dia não
--    muda (só limita antes; este corte só diminui). O limite real do Resend para o lote é medido na B5.4e; a Edge
--    mw-email-sender usa a mesma conta e o mesmo teto como última barreira (um e-mail sozinho acima dele vira failed
--    com lote_grande, sem afetar os outros, que saem em lotes próprios).
-- Trocadas, com guarda de md5 do prosrc com CRLF em LF (a última definição é a da B5.4a): email_campaign_claim_batch
-- (20261031120000:825) e email_campaign_batch_payload (20261031120000:777). Mesma assinatura e retorno; create or
-- replace mantém as permissões. Nova: email_recipient_variables (interna, sem grant).

-- a) guarda
do $$
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_sender_next') then
    raise exception 'A B5.4b (20261115120000) não está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('email_campaign_claim_batch', 'email_campaign_batch_payload')) <> 2
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_claim_batch'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_campaign_id uuid'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '94e85f9f272d2dbb25d3f85d8550ce2b')
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_batch_payload'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_campaign_id uuid, p_batch_no integer, p_status text'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '7a92cb43dbb4aea6dbea32afafb6bb46') then
    raise exception 'A claim ou o payload do banco não são os da B5.4a; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_campaign_recipients'::regclass and a.attname = 'variables' and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_recipient_variables') then
    raise exception 'A B5.4b2 já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) variáveis congeladas por destinatário
alter table manywolf.email_campaign_recipients
  add column variables jsonb,
  add constraint email_campaign_recipients_variables_check check (variables is null or jsonb_typeof(variables) = 'object');

-- c) as variáveis do contato que o snapshot usa (a mesma montagem que o payload da B5.4a fazia na hora)
create function manywolf.email_recipient_variables(p_contact_id uuid, p_workspace_id uuid, p_variables text[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'first_name', c.first_name,
    'name', c.name,
    'custom', coalesce((
      select jsonb_object_agg(f.key, jsonb_build_object('type', f.field_type, 'value', v.value))
      from manywolf.custom_fields f
      join manywolf.contact_field_values v on v.field_id = f.id and v.contact_id = c.id and v.workspace_id = c.workspace_id
      where f.workspace_id = c.workspace_id and ('custom.' || f.key) = any (p_variables)), '{}'::jsonb))
  from manywolf.contacts c
  where c.id = p_contact_id and c.workspace_id = p_workspace_id
$$;
revoke execute on function manywolf.email_recipient_variables(uuid, uuid, text[])
  from public, anon, authenticated, service_role;

-- d) lote em aberto montado antes desta migration: congela agora
update manywolf.email_campaign_recipients r
set variables = manywolf.email_recipient_variables(r.contact_id, r.workspace_id, s.variables), updated_at = now()
from manywolf.email_campaign_snapshots s
where s.campaign_id = r.campaign_id and r.status = 'sending' and r.variables is null;

-- e) payload: as variáveis gravadas no destinatário, não o contato atual
create or replace function manywolf.email_campaign_batch_payload(p_campaign_id uuid, p_batch_no int, p_status text)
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
          'first_name', r.variables -> 'first_name',
          'name', r.variables -> 'name',
          'custom', coalesce(r.variables -> 'custom', '{}'::jsonb),
          'unsubscribe_token', encode(extensions.hmac(r.id::text, manywolf.email_unsubscribe_key(), 'sha256'), 'hex'))
        order by r.position)
      from manywolf.email_campaign_recipients r
      where r.campaign_id = b.campaign_id and r.batch_no = b.batch_no), '[]'::jsonb))
  from manywolf.email_campaign_batches b
  join manywolf.email_campaign_snapshots s on s.campaign_id = b.campaign_id
  left join manywolf.email_domains d on d.id = s.email_domain_id
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no
$$;

-- f) claim: congela as variáveis e limita o lote pelo tamanho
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

commit;
