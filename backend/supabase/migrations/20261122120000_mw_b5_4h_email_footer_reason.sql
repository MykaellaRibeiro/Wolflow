begin;

-- B5.4h: rodapé com a frase do motivo personalizada por workspace (decisões de 15/10, pend:B5.4f item (f)). O endereço
-- da empresa e o link "Descadastrar" continuam fixos e obrigatórios; só a frase "Você recebeu este e-mail porque..."
-- passa a poder ser do workspace.
-- 1) email_sender_settings.footer_reason (null = o texto padrão de hoje, com o nome do workspace). Regra, no check da
--    tabela (vale por todos os caminhos) e na RPC (com o texto claro): de 10 a 300 caracteres, sem espaço nas pontas,
--    sem caractere de controle (quebra de linha, tab), sem < ou >, e nada que pareça link ou domínio (http:, https:,
--    www., ://, letra ou dígito seguido de ponto e 2 letras, como loja.com.br).
-- 2) email_sender_footer_save(p_workspace_id, p_footer_reason), só admin (authenticated): trim; vazio volta a null;
--    devolve a frase gravada (ou null). A email_sender_settings_save não muda (o front de hoje segue igual). Sem a
--    linha de remetente e endereço, recusa (o rodapé sem endereço não existe).
-- 3) email_campaign_snapshots.footer_reason e workspace_name, gravados pela email_campaign_schedule (a frase e o nome
--    congelados ao agendar, regra da B5.4b2); email_campaign_batch_payload devolve os dois; email_campaign_test_prepare
--    segue a regra da B5.4d (decisão de 15/10): rascunho com a frase e o nome atuais; agendada, em andamento ou pausada
--    com os congelados no snapshot (o que vai sair de verdade). Snapshot antigo tem os dois null: o envio (e o teste)
--    usa o texto padrão e o nome atual, como hoje (a mw-email-sender aceita a resposta com e sem os campos novos e é
--    publicada antes).
-- Guarda: as 3 funções trocadas com o md5 conferido (texto da B5.4a, da B5.4b2 e da B5.4d) e nenhum lote aberto
-- (sending ou retry): com a tabela de lotes travada até o fim, nenhum lote é montado nem repetido durante a troca.

-- a) guarda
do $$
declare
  v_md5 jsonb;
begin
  if to_regclass('manywolf.email_sender_settings') is null or to_regclass('manywolf.email_campaign_snapshots') is null
     or to_regclass('manywolf.email_campaign_batches') is null then
    raise exception 'Tabelas da B5.4a ausentes; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid in ('manywolf.email_sender_settings'::regclass, 'manywolf.email_campaign_snapshots'::regclass)
               and a.attname in ('footer_reason', 'workspace_name') and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_sender_footer_save') then
    raise exception 'A B5.4h já está (em parte) no banco; nada foi aplicado.';
  end if;
  select jsonb_object_agg(p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('email_campaign_schedule', 'email_campaign_batch_payload', 'email_campaign_test_prepare');
  if v_md5 is distinct from jsonb_build_object(
       'email_campaign_schedule', '8489884e4a3469852b8dc687a235b1ef',
       'email_campaign_batch_payload', 'd7ab23835d0a758a9fac1b1c7f6dd0f2',
       'email_campaign_test_prepare', '7df4bbe44db5192311a39900b85f92ed') then
    raise exception 'schedule, payload ou test_prepare diferente do esperado (%); nada foi aplicado.', v_md5;
  end if;
  lock table manywolf.email_campaign_batches in share row exclusive mode;
  if exists (select 1 from manywolf.email_campaign_batches b where b.state in ('sending', 'retry')) then
    raise exception 'Há lote de campanha aberto (sending ou retry); nada foi aplicado. Rode de novo quando fechar.';
  end if;
end
$$;

-- b) colunas
alter table manywolf.email_sender_settings
  add column footer_reason text,
  add constraint email_sender_settings_footer_reason_check check (footer_reason is null or (
    char_length(footer_reason) between 10 and 300 and footer_reason = btrim(footer_reason) and footer_reason !~ '[[:cntrl:]<>]'
    and footer_reason !~* '(https?:|www\.|://|[[:alnum:]_-]\.[[:alpha:]]{2,})'));
alter table manywolf.email_campaign_snapshots
  add column footer_reason text,
  add column workspace_name text;

-- c) front: gravar a frase (só admin)
create function manywolf.email_sender_footer_save(p_workspace_id uuid, p_footer_reason text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(p_footer_reason, E' \t\r\n'), '');
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode editar o rodapé.' using errcode = '42501';
  end if;
  if v_reason is not null and not (char_length(v_reason) between 10 and 300 and v_reason = btrim(v_reason) and v_reason !~ '[[:cntrl:]<>]'
    and v_reason !~* '(https?:|www\.|://|[[:alnum:]_-]\.[[:alpha:]]{2,})') then
    raise exception 'O motivo do rodapé precisa ter de 10 a 300 caracteres, em uma linha, sem link nem endereço de site e sem os sinais < e >.'
      using errcode = '22023';
  end if;
  update manywolf.email_sender_settings s
  set footer_reason = v_reason, updated_by = auth.uid(), updated_at = now()
  where s.workspace_id = p_workspace_id;
  if not found then
    raise exception 'Cadastre o nome do remetente e o endereço da empresa antes de personalizar o rodapé.'
      using errcode = '22023';
  end if;
  return v_reason;
end
$$;
revoke execute on function manywolf.email_sender_footer_save(uuid, text) from public, anon, service_role;
grant execute on function manywolf.email_sender_footer_save(uuid, text) to authenticated;

-- d) agendar: congela também a frase e o nome do workspace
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

-- e) payload: devolve a frase e o nome congelados (null no snapshot antigo)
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
    'footer_reason', s.footer_reason,
    'workspace_name', s.workspace_name,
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

-- f) envio de teste: rascunho com a frase e o nome atuais; com snapshot, os congelados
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

  -- gate: chave única de "nada sai"
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_row.workspace_id;
  if v_gate is distinct from 'open' and not (v_gate = 'test' and v_ws_name like 'mw-prova-email-%') then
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

commit;
