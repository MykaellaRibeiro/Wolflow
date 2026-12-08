begin;

-- B5.4a2: conflito de revisão das campanhas com errcode PT409 no lugar do 40001 (regra das 3 frentes, vinda da [B] na
-- B3.11b, 20261121120000). O 40001 é o código de falha de serialização e o PostgREST repete sozinho a transação que
-- falha com ele: com a revisão velha, cada tentativa falha de novo e a chamada fica sem resposta ~2 min. O PT409 não é
-- repetido e sai pelo PostgREST como HTTP 409, com a mesma mensagem. Só o errcode muda nas 5 RPCs do front
-- (email_campaign_save, email_campaign_schedule, email_campaign_pause, email_campaign_resume, email_campaign_cancel):
-- corpos, mensagens, assinaturas e atributos iguais; create or replace mantém os grants (authenticated).
-- Guarda: uma versão de cada, a assinatura e o md5 da última definição (save, pause, resume e cancel da B5.4a,
-- 20261031120000; schedule da B5.4h, 20261122120000).

-- a) guarda
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_save') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_save'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_id uuid, p_revision integer, p_name text, p_template_id uuid, p_subject text, p_preheader text, p_from_local text, p_reply_to text, p_tag_any uuid[], p_tag_none uuid[]'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '18ae1e021922cbf0e7b8d70a4fd73290') then
    raise exception 'email_campaign_save do banco não é a de 20261031120000 (uma versão, md5 18ae1e021922cbf0e7b8d70a4fd73290); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_schedule') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_schedule'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid, p_revision integer, p_local timestamp without time zone, p_timezone text'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '7a81e38cb90f1e2679d48ad3235a481f') then
    raise exception 'email_campaign_schedule do banco não é a de 20261122120000 (uma versão, md5 7a81e38cb90f1e2679d48ad3235a481f); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_pause') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_pause'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid, p_revision integer'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '651ccf6dde5502e9e3cf6fd939bb954d') then
    raise exception 'email_campaign_pause do banco não é a de 20261031120000 (uma versão, md5 651ccf6dde5502e9e3cf6fd939bb954d); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_resume') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_resume'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid, p_revision integer'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c60fd4a24cc74cb39e91abdf0adcb78b') then
    raise exception 'email_campaign_resume do banco não é a de 20261031120000 (uma versão, md5 c60fd4a24cc74cb39e91abdf0adcb78b); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_cancel') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_cancel'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_id uuid, p_revision integer'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '45d0475ec97a0045b3b498b21d08ea47') then
    raise exception 'email_campaign_cancel do banco não é a de 20261031120000 (uma versão, md5 45d0475ec97a0045b3b498b21d08ea47); nada foi aplicado.';
  end if;
end
$$;

-- b) email_campaign_save: igual, com PT409 no conflito
create or replace function manywolf.email_campaign_save(p_workspace_id uuid, p_id uuid, p_revision int, p_name text,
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
      raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = 'PT409';
    end if;
    if p_revision is distinct from v_row.revision then
      raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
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

-- c) email_campaign_schedule: igual, com PT409 no conflito
create or replace function manywolf.email_campaign_schedule(p_id uuid, p_revision int, p_local timestamp, p_timezone text)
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

  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    preheader, from_name, from_local, reply_to, company_address, email_domain_id, footer_reason, workspace_name)
  values (v_row.id, v_row.workspace_id, v_tpl.id, v_tpl.html, v_tpl.text, v_tpl.variables, v_row.subject,
    v_row.preheader, v_sender.from_name, v_row.from_local, v_row.reply_to, v_sender.company_address, v_domain.id,
    v_sender.footer_reason, (select w.name from manywolf.workspaces w where w.id = v_row.workspace_id));
  update manywolf.email_campaigns c
  set status = 'scheduled', scheduled_at = v_at, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = v_row.id
  returning * into v_row;
  return jsonb_build_object('revision', v_row.revision, 'scheduled_at', v_row.scheduled_at, 'elegiveis', v_eligible);
end
$$;

-- d) email_campaign_pause: igual, com PT409 no conflito
create or replace function manywolf.email_campaign_pause(p_id uuid, p_revision int)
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
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  update manywolf.email_campaigns c
  set status = 'paused', pause_reason = 'manual', paused_at = now(), revision = c.revision + 1,
      updated_by = auth.uid(), updated_at = now()
  where c.id = p_id
  returning * into v_row;
  return jsonb_build_object('status', v_row.status, 'revision', v_row.revision);
end
$$;

-- e) email_campaign_resume: igual, com PT409 no conflito
create or replace function manywolf.email_campaign_resume(p_id uuid, p_revision int)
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
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  update manywolf.email_campaigns c
  set status = case when c.started_at is null then 'scheduled' else 'sending' end, pause_reason = null,
      paused_at = null, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = p_id
  returning * into v_row;
  return jsonb_build_object('status', v_row.status, 'revision', v_row.revision);
end
$$;

-- f) email_campaign_cancel: igual, com PT409 no conflito
create or replace function manywolf.email_campaign_cancel(p_id uuid, p_revision int)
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
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  update manywolf.email_campaigns c
  set status = 'canceled', pause_reason = null, paused_at = null, finished_at = now(), revision = c.revision + 1,
      updated_by = auth.uid(), updated_at = now()
  where c.id = p_id
  returning * into v_row;
  return jsonb_build_object('status', v_row.status, 'revision', v_row.revision);
end
$$;

commit;
