begin;

-- B33 (pedido do front, 15/11): apagar campanha de e-mail em rascunho.
-- manywolf.email_campaign_delete(p_id uuid, p_revision int) returns boolean: só admin e editor, só rascunho, com a
-- revisão de agora. A campanha fica APAGADA (deleted_at), não sai da tabela:
-- - por quê: o teto de 20 e-mails de teste por hora soma email_test_sends.recipients do workspace
--   (email_campaign_test_prepare, 20270172120000:233-238). O DELETE em cascata levaria as linhas de teste da
--   campanha e devolveria o teto (mandar 20 testes, apagar o rascunho, criar outro, mandar mais 20). Os testes ficam.
-- - o gatilho email_campaigns_transition é before update e só olha mudança de status: não vê DELETE, e marcar
--   deleted_at sem mudar o status passa por ele.
-- - some da lista e do detalhe: a policy de leitura (o front lê a tabela) passa a esconder a apagada; a
--   email_campaign_for_user (porta de toda RPC da campanha: salvar, agendar, cancelar, pausar, retomar, tirados)
--   trata a apagada como "não encontrada"; a email_campaign_test_prepare também (não manda teste de apagada).
-- - os tirados (email_campaign_exclusions) saem junto e a UTM (coluna utm) fica nula. Rascunho ainda não tem
--   destinatários, snapshot, lotes nem link de resultados (nascem no agendamento e no envio).
-- email_campaign_for_user e email_campaign_test_prepare: create or replace com o corpo de hoje (md5 com CRLF trocado
-- por LF) e só os trechos "B33"; mesma assinatura, atributos e grants.

-- a) guarda: a B33 já no banco recusa; as 2 funções numa versão, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_campaign_delete')
     or exists (select 1 from pg_catalog.pg_attribute a
                where a.attrelid = 'manywolf.email_campaigns'::regclass and a.attname = 'deleted_at' and not a.attisdropped) then
    raise exception 'A B33 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('email_campaign_for_user', '1f513d50dd7c4a0bfc96b7142ac8efe3'),
      ('email_campaign_test_prepare', '1ec4ab878e09cd7ac51c47dea461b17a') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) a marca de apagada: só rascunho fica apagado
alter table manywolf.email_campaigns
  add column deleted_at timestamptz,
  add constraint email_campaigns_deleted_check check (deleted_at is null or status = 'draft');

-- c) lista e detalhe (o front lê a tabela): a apagada não aparece
drop policy email_campaigns_select_member on manywolf.email_campaigns;
create policy email_campaigns_select_member on manywolf.email_campaigns for select to authenticated
  using (deleted_at is null and workspace_id in (select manywolf.current_workspace_ids()));

-- d) porta das RPCs da campanha: a apagada é "não encontrada"
create or replace function manywolf.email_campaign_for_user(p_id uuid, p_write boolean)
returns manywolf.email_campaigns
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_id for update;
  -- B33: a campanha apagada (deleted_at) é "não encontrada" para toda RPC da campanha
  if not found or v_row.deleted_at is not null
     or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if p_write and not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;
  return v_row;
end
$$;

-- e) envio de teste: a apagada é "não encontrada"
CREATE OR REPLACE FUNCTION manywolf.email_campaign_test_prepare(p_user_id uuid, p_campaign_id uuid, p_member_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_role text;
  v_gate text;
  v_allowed text;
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
  -- B33: campanha apagada não manda e-mail de teste
  if not found or v_row.deleted_at is not null then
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
  -- auditoria 15/11 (B23): o teste exige o workspace liberado e sem pausa por reputação, em qualquer modo da trava
  v_allowed := manywolf.email_send_allowed(v_row.workspace_id, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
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
$function$;

-- f) apagar a campanha em rascunho
create function manywolf.email_campaign_delete(p_id uuid, p_revision int)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  -- acha, confere o papel (P0002 / 42501, as frases das outras RPCs da campanha) e trava a linha (for update)
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if v_row.status <> 'draft' then
    raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = 'PT409';
  end if;
  if p_revision is distinct from v_row.revision then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  delete from manywolf.email_campaign_exclusions x
  where x.campaign_id = v_row.id and x.workspace_id = v_row.workspace_id;
  update manywolf.email_campaigns c
  set deleted_at = now(), utm = null, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = v_row.id and c.workspace_id = v_row.workspace_id;
  return true;
end
$$;

revoke all on function manywolf.email_campaign_delete(uuid, int) from public, anon, authenticated, service_role;
grant execute on function manywolf.email_campaign_delete(uuid, int) to authenticated;

commit;
