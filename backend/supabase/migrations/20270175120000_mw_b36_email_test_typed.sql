begin;

-- B36 (dona, 16/11): teste de e-mail para endereços digitados (modelo e campanha). Hoje o teste vai só para o login de
-- quem clica (B3t, email_test_template_prepare) ou para membros (B5.4d, email_campaign_test_prepare); as duas ficam
-- como estão (sem endereços digitados, igual a hoje). Nova, só service_role (a mw-email-send-test chama):
-- email_test_prepare_to(usuário, modelo ou campanha (um dos dois), endereços), na ordem:
--   P0002 (não achado, apagado (B33) ou fora do workspace, o texto de hoje) → 42501 (só admin e editor, o texto de
--   hoje) → trava: a regra e os textos dos testes de hoje (auditoria de 15/11: released com o workspace liberado e sem
--   pausa por reputação; na trava test, só mw-prova-email-, e aqui só @resend.dev) → endereços: de 1 a 5 (22023 "Escolha de 1 a 5
--   e-mails."); cada um em minúsculas e sem espaço nas pontas, válido pela email_is_valid e sem repetir; inválido ou
--   repetido devolve {invalid: n} ou {repeated: n} (a posição, 1 a 5) SEM raise: o endereço não vai para o log do banco
--   (a Edge monta "E-mail inválido: <endereço>." com o que recebeu) → conteúdo (modelo: o salvo; campanha: o mesmo da
--   email_campaign_test_prepare, rascunho com o atual e agendada com o congelado) → domínio verificado → pulados: o
--   endereço em email_suppressions do workspace (descadastrado, devolução ou reclamação) não recebe e volta em skipped
--   com o motivo → teto: cada endereço que vai sair conta 1 nos 20 por hora do workspace (o mesmo advisory lock e a
--   mesma soma de email_test_sends) → reserva a linha de email_test_sends como hoje (member_ids com quem clicou, uma
--   vez por destinatário; recipients = quantos saem). Todos pulados: sem reserva, test_id nulo.
-- Assunto "[Teste] ...", sem resposta-para no modelo (a da campanha, como hoje), rodapé e endereço como hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_test_prepare_to') then
    raise exception 'A B36 já está no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) teste para endereços digitados
create function manywolf.email_test_prepare_to(p_user_id uuid, p_template_id uuid, p_campaign_id uuid, p_emails text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tpl manywolf.email_templates;
  v_row manywolf.email_campaigns;
  v_snap manywolf.email_campaign_snapshots;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_ws uuid;
  v_role text;
  v_gate text;
  v_allowed text;
  v_ws_name text;
  v_emails text[] := '{}';
  v_email text;
  v_send text[] := '{}';
  v_skipped jsonb := '[]'::jsonb;
  v_reason text;
  v_html text;
  v_text text;
  v_subject text;
  v_preheader text;
  v_from_name text;
  v_from_local text;
  v_reply text;
  v_address text;
  v_footer text;
  v_name text;
  v_used int;
  v_id uuid;
  i int;
begin
  if (p_template_id is null) = (p_campaign_id is null) then
    raise exception 'email_test_prepare_to: um modelo ou uma campanha' using errcode = '22023';
  end if;

  -- o modelo ou a campanha e o papel, com os textos de hoje
  if p_template_id is not null then
    select * into v_tpl from manywolf.email_templates t where t.id = p_template_id and t.deleted_at is null;
    v_ws := v_tpl.workspace_id;
  else
    select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id and c.deleted_at is null;
    v_ws := v_row.workspace_id;
  end if;
  select m.role into v_role from manywolf.memberships m where m.workspace_id = v_ws and m.user_id = p_user_id;
  if v_ws is null or v_role is null then
    if p_template_id is not null then
      raise exception 'Modelo não encontrado.' using errcode = 'P0002';
    end if;
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    if p_template_id is not null then
      raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
    end if;
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;

  -- trava: a regra e os textos dos testes de hoje
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_ws;
  v_allowed := manywolf.email_send_allowed(v_ws, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- endereços: de 1 a 5, válidos e sem repetir; o inválido ou repetido volta pela posição, sem raise
  if p_emails is null or cardinality(p_emails) not between 1 and 5 then
    raise exception 'Escolha de 1 a 5 e-mails.' using errcode = '22023';
  end if;
  for i in 1 .. cardinality(p_emails) loop
    v_email := lower(btrim(coalesce(p_emails[i], '')));
    if not manywolf.email_is_valid(v_email) then
      return jsonb_build_object('invalid', i);
    end if;
    if v_email = any (v_emails) then
      return jsonb_build_object('repeated', i);
    end if;
    v_emails := v_emails || v_email;
  end loop;
  if v_gate = 'test' and exists (select 1 from unnest(v_emails) e(x) where e.x not like '%@resend.dev') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- conteúdo
  if p_template_id is not null then
    select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_ws;
    if not found then
      raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
    end if;
    v_html := v_tpl.html;
    v_text := v_tpl.text;
    v_subject := v_tpl.name;
    v_preheader := null;
    v_from_name := v_sender.from_name;
    v_from_local := 'contato';
    v_reply := null;
    v_address := v_sender.company_address;
    v_footer := v_sender.footer_reason;
    v_name := v_ws_name;
    select * into v_domain from manywolf.email_domains d where d.workspace_id = v_ws;
  else
    if v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
      raise exception 'Esta campanha não aceita mais envio de teste.' using errcode = '22023';
    end if;
    if v_row.status = 'draft' then
      select * into v_tpl from manywolf.email_templates t
      where t.id = v_row.template_id and t.workspace_id = v_ws and t.deleted_at is null;
      if not found then
        raise exception 'Escolha um modelo salvo.' using errcode = '22023';
      end if;
      if v_row.subject is null then
        raise exception 'Dados da campanha inválidos.' using errcode = '22023';
      end if;
      select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_ws;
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
      v_footer := v_sender.footer_reason;
      v_name := v_ws_name;
      select * into v_domain from manywolf.email_domains d where d.workspace_id = v_ws;
    else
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
      v_footer := v_snap.footer_reason;
      v_name := coalesce(v_snap.workspace_name, v_ws_name);
      select * into v_domain from manywolf.email_domains d
      where d.id = v_snap.email_domain_id and d.workspace_id = v_ws;
    end if;
  end if;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- pulados: descadastrado, devolução ou reclamação no workspace
  foreach v_email in array v_emails loop
    select s.reason into v_reason from manywolf.email_suppressions s where s.workspace_id = v_ws and s.email = v_email;
    if v_reason is null then
      v_send := v_send || v_email;
    else
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('email', v_email, 'motivo',
        case v_reason when 'unsubscribed' then 'Descadastrou e não recebe envios deste workspace.'
                      else 'Está na lista de bloqueio deste workspace (devolução ou reclamação).' end));
    end if;
  end loop;
  if cardinality(v_send) = 0 then
    return jsonb_build_object('test_id', null, 'recipients', '[]'::jsonb, 'skipped', v_skipped);
  end if;

  -- teto por workspace, o mesmo dos testes de hoje: cada endereço que sai conta 1
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_ws::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_ws and t.created_at > now() - interval '1 hour';
  if v_used + cardinality(v_send) > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  -- a linha como hoje: quem clicou em member_ids (uma vez por destinatário), sem o endereço digitado
  insert into manywolf.email_test_sends (workspace_id, template_id, campaign_id, requested_by, member_ids, recipients)
  values (v_ws, p_template_id, p_campaign_id, p_user_id, array_fill(p_user_id, array[cardinality(v_send)]),
          cardinality(v_send))
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'template_id', p_template_id,
    'campaign_id', p_campaign_id,
    'workspace_name', v_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'footer_reason', v_footer,
    'recipients', (select jsonb_agg(jsonb_build_object('email', e.x) order by e.n)
                   from unnest(v_send) with ordinality e(x, n)),
    'skipped', v_skipped);
end
$$;

revoke execute on function manywolf.email_test_prepare_to(uuid, uuid, uuid, text[]) from public, anon, authenticated;
grant execute on function manywolf.email_test_prepare_to(uuid, uuid, uuid, text[]) to service_role;

commit;
