begin;

-- B5.4d: envio de teste (desenho docs/design/B5.3-B5.7-email-marketing.md §3.6 e §7; decisões de 15/10). A Edge
-- mw-email-send-test confere o login e chama, com service_role, email_campaign_test_prepare(p_user_id, ...) com o
-- usuário do JWT; o banco decide tudo e reserva; a Edge envia pelo Resend e grava o resultado.
-- 1) email_test_sends: uma linha por chamada (só ids, contagens, estado e código de erro; nunca corpo nem e-mail), para
--    o teto e para auditoria. Sem grant;
-- 2) email_campaign_test_prepare (só service_role), nesta ordem:
--    P0002 "Campanha não encontrada." (inexistente, ou o usuário não é membro do workspace dela);
--    42501 "Só admin e editor podem criar e enviar campanhas.";
--    gate (22023 "O envio de e-mails está desligado no momento."): closed recusa; test só em workspace
--    mw-prova-email-…; open libera;
--    22023 "Escolha de 1 a 5 membros do workspace." (nulo, vazio, mais de 5, repetido, de outro workspace, inexistente,
--    sem e-mail); no gate test, membro fora de @resend.dev recusa com o texto do gate (a conta precisa dos membros já
--    conferidos);
--    22023 "Esta campanha não aceita mais envio de teste." (done, canceled, failed);
--    rascunho: modelo e campos atuais (22023 "Escolha um modelo salvo.", "Dados da campanha inválidos." sem assunto,
--    "Cadastre o endereço da empresa antes de enviar o teste."); agendada, em andamento ou pausada: o snapshot;
--    22023 "O domínio de envio precisa estar verificado." (sem domínio, não verified, ou com marca de remoção de até
--    10 minutos);
--    53400 "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.": até 20 destinatários de teste
--    por hora por workspace, somados sob advisory lock do workspace (duas chamadas juntas ficam em série). Valor
--    provisório até a dona confirmar (desenho §9);
--    só então reserva a linha e devolve o conteúdo: assunto com "[Teste] ", os e-mails de login dos membros (a
--    identidade que o auth já conhece; nada digitado), o nome do workspace para o rodapé;
-- 3) email_campaign_test_result (só service_role): reserved → sent ou failed, uma vez;
-- 4) email_test_members(p_workspace_id) (authenticated; admin e editor): user_id e e-mail de login dos membros do
--    workspace, para a tela escolher quem recebe. P0002 "Workspace não encontrado.", 42501 o texto de campanhas.
-- Nenhuma função existente é trocada.

-- a) guarda: a B5.4b2 está no banco (claim e payload pelo md5 do prosrc com CRLF em LF); nada da B5.4d existe
do $$
begin
  if not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_claim_batch'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3b7130b27a2597d82bfe4b2b7bf41ac3')
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_batch_payload'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd7ab23835d0a758a9fac1b1c7f6dd0f2') then
    raise exception 'A B5.4b2 (20261116120000) não está no banco; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.email_test_sends') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('email_campaign_test_prepare', 'email_campaign_test_result', 'email_test_members')) then
    raise exception 'A B5.4d já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) uma linha por chamada de envio de teste
create table manywolf.email_test_sends (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  campaign_id uuid not null,
  requested_by uuid references auth.users(id) on delete set null,
  member_ids uuid[] not null,
  recipients int not null,
  state text not null default 'reserved',
  error_code text,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  constraint email_test_sends_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.email_campaigns (id, workspace_id) on delete cascade,
  constraint email_test_sends_recipients_check check (recipients between 1 and 5 and cardinality(member_ids) = recipients),
  constraint email_test_sends_state_check check (state in ('reserved', 'sent', 'failed')),
  constraint email_test_sends_finished_check check ((state = 'reserved') = (finished_at is null)),
  constraint email_test_sends_error_check check (error_code is null or error_code ~ '^[a-z0-9_]{1,40}$')
);
create index email_test_sends_window_idx on manywolf.email_test_sends (workspace_id, created_at);
alter table manywolf.email_test_sends enable row level security;
revoke all on table manywolf.email_test_sends from public, anon, authenticated, service_role;

-- c) conferir, reservar e devolver o conteúdo do envio de teste
create function manywolf.email_campaign_test_prepare(p_user_id uuid, p_campaign_id uuid, p_member_ids uuid[])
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
    'workspace_name', v_ws_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'recipients', (select jsonb_agg(jsonb_build_object('user_id', x.id, 'email', lower(btrim(u.email)))
                                    order by x.ordinality)
                   from unnest(p_member_ids) with ordinality as x(id, ordinality)
                   join auth.users u on u.id = x.id));
end
$$;

-- d) resultado do envio de teste: reserved → sent ou failed, uma vez
create function manywolf.email_campaign_test_result(p_test_id uuid, p_outcome text, p_error_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_state text;
begin
  if p_test_id is null or p_outcome is null or p_outcome not in ('sent', 'failed')
     or (p_outcome = 'sent' and p_error_code is not null)
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,40}$') then
    raise exception 'email_campaign_test_result: entrada inválida' using errcode = '22023';
  end if;
  update manywolf.email_test_sends t
  set state = p_outcome, error_code = p_error_code, finished_at = now()
  where t.id = p_test_id and t.state = 'reserved';
  if found then
    return jsonb_build_object('applied', true, 'state', p_outcome);
  end if;
  select t.state into v_state from manywolf.email_test_sends t where t.id = p_test_id;
  if v_state is null then
    raise exception 'email_campaign_test_result: envio de teste não encontrado' using errcode = 'P0002';
  end if;
  return jsonb_build_object('applied', false, 'state', v_state);
end
$$;

-- e) membros do workspace para a tela escolher quem recebe (admin e editor)
create function manywolf.email_test_members(p_workspace_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', lower(btrim(u.email))) order by lower(u.email))
    from manywolf.memberships m
    join auth.users u on u.id = m.user_id
    where m.workspace_id = p_workspace_id and u.email is not null and btrim(u.email) <> ''), '[]'::jsonb);
end
$$;

revoke execute on function manywolf.email_campaign_test_prepare(uuid, uuid, uuid[]),
  manywolf.email_campaign_test_result(uuid, text, text) from public, anon, authenticated;
grant execute on function manywolf.email_campaign_test_prepare(uuid, uuid, uuid[]),
  manywolf.email_campaign_test_result(uuid, text, text) to service_role;
revoke execute on function manywolf.email_test_members(uuid) from public, anon, service_role;
grant execute on function manywolf.email_test_members(uuid) to authenticated;

commit;
