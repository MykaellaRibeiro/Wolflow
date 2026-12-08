begin;

-- B3t: envio de teste de um modelo, sem campanha (03-FLUXO §9; 01-PRD R11 e R12; decisões da dona de 21/10). A Edge
-- mw-email-send-test, com o corpo {template_id}, confere o login e chama com service_role
-- email_test_template_prepare(p_user_id, p_template_id) com o usuário do JWT; o banco decide tudo e reserva; a Edge
-- envia pelo Resend e grava o resultado pela email_campaign_test_result (sem mudança).
-- 1) email_test_sends: template_id (FK com o workspace, apagado junto com o modelo); campaign_id passa a aceitar nulo;
--    exatamente um dos dois. O teto continua o mesmo: 20 destinatários de teste por hora por workspace, somando
--    campanha e modelo, sob o mesmo advisory lock.
-- 2) email_test_template_prepare (só service_role), nesta ordem:
--    P0002 "Modelo não encontrado." (inexistente, apagado, ou o usuário não é membro do workspace dele);
--    42501 "Só admin e editor podem editar modelos de e-mail.";
--    gate (22023 "O envio de e-mails está desligado no momento."): closed recusa; test só em workspace
--    mw-prova-email-… (o destino é sempre o login de quem clicou); open libera;
--    22023 "Cadastre o endereço da empresa antes de enviar o teste." (sem email_sender_settings);
--    22023 "O domínio de envio precisa estar verificado." (sem domínio, não verified, ou com marca de remoção de até
--    10 minutos);
--    53400 "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.";
--    só então reserva a linha e devolve: assunto "[Teste] <nome do modelo>", remetente com o nome do workspace e
--    contato@<domínio>, sem resposta-para e sem pré-cabeçalho, o html e o text salvos do modelo, o endereço e a frase
--    do rodapé atuais e um destinatário só: o e-mail de login de quem clicou (lido do auth.users, nada do corpo).
-- Nenhuma função existente é trocada (o nome fica fora de email_template%, que o b5_3b conta).

-- a) guarda: o preparo de teste de campanha é o da B5.4h (md5 do prosrc com CRLF em LF, uma versão); email_test_sends
-- sem template_id; nada da B3t existe
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_test_prepare') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_campaign_test_prepare'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '1f1be9d0fc3cced8d8a23767bfe3a260') then
    raise exception 'O preparo do teste de campanha não é o da B5.4h (20261122120000); nada foi aplicado.';
  end if;
  if to_regclass('manywolf.email_test_sends') is null
     or exists (select 1 from pg_catalog.pg_attribute a
                where a.attrelid = 'manywolf.email_test_sends'::regclass and a.attname = 'template_id' and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_test_template_prepare') then
    raise exception 'A B3t já está (em parte) no banco, ou falta a email_test_sends; nada foi aplicado.';
  end if;
end
$$;

-- b) uma linha por teste, de campanha ou de modelo
alter table manywolf.email_test_sends
  alter column campaign_id drop not null,
  add column template_id uuid,
  add constraint email_test_sends_template_fkey foreign key (template_id, workspace_id)
    references manywolf.email_templates (id, workspace_id) on delete cascade,
  add constraint email_test_sends_target_check check (num_nonnulls(campaign_id, template_id) = 1);
create index email_test_sends_template_idx on manywolf.email_test_sends (template_id) where template_id is not null;

-- c) conferir, reservar e devolver o conteúdo do teste de modelo
create function manywolf.email_test_template_prepare(p_user_id uuid, p_template_id uuid)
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

  -- gate: chave única de "nada sai"; no test, só o workspace de prova (o destino é o próprio login)
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_tpl.workspace_id;
  if v_gate is distinct from 'open' and not (v_gate = 'test' and v_ws_name like 'mw-prova-email-%') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_tpl.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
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

-- d) permissões: só service_role (a Edge)
revoke execute on function manywolf.email_test_template_prepare(uuid, uuid) from public, anon, authenticated;
grant execute on function manywolf.email_test_template_prepare(uuid, uuid) to service_role;

commit;
