begin;

-- B7: Painel dos 3 canais (06-PLANO B7, 01-PRD R16, 03-FLUXO §2). kpis_overview(p_workspace_id, p_days) com p_days 7, 30
-- ou 90: do início do dia local de p_days - 1 dias atrás até agora, no fuso do workspace (workspaces.timezone). Um
-- bloco por canal, cada um com conectado (o front mostra "Conecte [canal] para ver números aqui"); os números saem
-- mesmo com o canal desconectado.
-- - instagram: o próprio dashboard_kpis do mesmo período (20261008120000:112-234), sem copiar regra: gatilhos =
--   flows_started, dms = automation_dms_sent, cliques = button_clicks (só postback), conversas = leads_engaged;
--   conectado = alguma ig_accounts fora de disconnected (needs_reconnect conta).
-- - whatsapp: contas com removed_at nulo (como o wa_group_report, 20261114120000:67-91); grupos = só os ativos
--   (self_is_member); participantes = presentes (left_at nulo) nesses grupos, sem o número da própria conta (agora,
--   não pelo período); entradas e saídas = wa_group_events add e remove no período nesses grupos, sem o número da conta
--   (ficam em 0 até a L.38); enviados = partes sent pelo sent_at; falhas = failed e unknown pelo updated_at (a tabela
--   não tem failed_at); conectado = conta connected com removed_at nulo; links_rastreados = null até a B11.
-- - email: os destinatários enviados no período (sent_at) e o que aconteceu com eles (o bounce não tem data própria, o
--   updated_at muda na limpeza de variáveis e o email_events só guarda 90 dias), com as regras do
--   email_campaign_report (20261210120000:188-193); aberturas_aproximadas sempre true (rótulo do front); conectado =
--   domínio verified sem remoção em andamento (removing_at nulo ou de mais de 10 min, como no agendamento).
-- Decisões da dona de 20/10. Membro lê (admin, editor, agent, viewer). Erros: P0002 'Workspace não encontrado.' antes
-- de 22023 'Escolha 7, 30 ou 90 dias.'. Sem tabela de agregação: 3 índices parciais para os 90 dias. O dashboard_kpis
-- convive até a F8 e depois sai (pendência). Nenhuma função existente muda.

-- guarda: nada da B7 existe; o dashboard_kpis é o da B3.10, uma versão, assinatura e md5 do prosrc com CRLF em LF
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'kpis_overview')
     or exists (select 1 from pg_catalog.pg_indexes i where i.schemaname = 'manywolf' and i.indexname in (
                  'email_campaign_recipients_workspace_sent_idx', 'wa_group_broadcast_sends_workspace_sent_idx',
                  'wa_group_broadcast_sends_workspace_failed_idx')) then
    raise exception 'A B7 já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'dashboard_kpis') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'dashboard_kpis'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_workspace_id uuid, p_from timestamp with time zone, p_to timestamp with time zone, p_account_id uuid, p_tz text'
         and pg_catalog.pg_get_function_result(p.oid) = 'jsonb'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '77f9a8bfbbdcaf0e5a42ca20a09f722f') then
    raise exception 'O dashboard_kpis do banco não é o da B3.10 (20261008120000); nada foi aplicado.';
  end if;
end
$$;

-- índices dos 90 dias (as outras leituras usam os do dashboard_kpis, do wa_group_events e as chaves)
create index email_campaign_recipients_workspace_sent_idx on manywolf.email_campaign_recipients (workspace_id, sent_at)
  where sent_at is not null;
create index wa_group_broadcast_sends_workspace_sent_idx on manywolf.wa_group_broadcast_sends (workspace_id, sent_at)
  where status = 'sent';
create index wa_group_broadcast_sends_workspace_failed_idx on manywolf.wa_group_broadcast_sends (workspace_id, updated_at)
  where status in ('failed', 'unknown');

create function manywolf.kpis_overview(p_workspace_id uuid, p_days int)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_to timestamptz := now();
  v_from timestamptz;
  v_ig jsonb;
  v_wa jsonb;
  v_email jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_days is null or p_days not in (7, 30, 90) then
    raise exception 'Escolha 7, 30 ou 90 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_from := ((v_to at time zone v_tz)::date - (p_days - 1))::timestamp at time zone v_tz;

  -- Instagram: as regras do dashboard_kpis, chamado com o mesmo usuário (auth.uid) e o mesmo período
  v_ig := manywolf.dashboard_kpis(p_workspace_id, v_from, v_to, null, v_tz);

  with acc as (
    select a.id, a.phone, a.status
    from manywolf.wa_accounts a
    where a.workspace_id = p_workspace_id and a.removed_at is null
  ),
  grp as (
    select g.id, acc.phone as self_phone
    from manywolf.wa_groups g
    join acc on acc.id = g.wa_account_id
    where g.workspace_id = p_workspace_id and g.self_is_member is true
  )
  select jsonb_build_object(
    'conectado', exists (select 1 from acc where acc.status = 'connected'),
    'grupos', (select count(*) from grp)::int,
    'participantes', (select count(*) from manywolf.wa_group_participants p join grp on grp.id = p.group_id
                      where p.workspace_id = p_workspace_id and p.left_at is null
                        and (grp.self_phone is null or p.phone is distinct from grp.self_phone))::int,
    'enviados', (select count(*) from manywolf.wa_group_broadcast_sends s
                 where s.workspace_id = p_workspace_id and s.status = 'sent'
                   and s.sent_at >= v_from and s.sent_at < v_to)::int,
    'falhas', (select count(*) from manywolf.wa_group_broadcast_sends s
               where s.workspace_id = p_workspace_id and s.status in ('failed', 'unknown')
                 and s.updated_at >= v_from and s.updated_at < v_to)::int,
    'entradas', (select count(*) from manywolf.wa_group_events e join grp on grp.id = e.group_id
                 where e.workspace_id = p_workspace_id and e.action = 'add'
                   and e.occurred_at >= v_from and e.occurred_at < v_to
                   and (grp.self_phone is null or e.phone is distinct from grp.self_phone))::int,
    'saidas', (select count(*) from manywolf.wa_group_events e join grp on grp.id = e.group_id
               where e.workspace_id = p_workspace_id and e.action = 'remove'
                 and e.occurred_at >= v_from and e.occurred_at < v_to
                 and (grp.self_phone is null or e.phone is distinct from grp.self_phone))::int,
    'links_rastreados', null)
  into v_wa;

  select jsonb_build_object(
    'conectado', exists (select 1 from manywolf.email_domains d
                         where d.workspace_id = p_workspace_id and d.status = 'verified'
                           and (d.removing_at is null or d.removing_at <= now() - interval '10 minutes')),
    'enviados', count(*)::int,
    'entregues', (count(*) filter (where r.delivered_at is not null))::int,
    'aberturas', (count(*) filter (where r.opened_at is not null))::int,
    'aberturas_aproximadas', true,
    'cliques', (count(*) filter (where r.clicked_at is not null))::int,
    'bounces', (count(*) filter (where r.status = 'bounced'))::int,
    'descadastros', (count(*) filter (where r.unsubscribed_at is not null))::int)
  into v_email
  from manywolf.email_campaign_recipients r
  where r.workspace_id = p_workspace_id and r.sent_at >= v_from and r.sent_at < v_to;

  return jsonb_build_object(
    'periodo', jsonb_build_object('dias', p_days, 'de', v_from, 'ate', v_to, 'fuso', v_tz),
    'instagram', jsonb_build_object(
      'conectado', exists (select 1 from manywolf.ig_accounts a
                           where a.workspace_id = p_workspace_id and a.status <> 'disconnected'),
      'gatilhos', (v_ig ->> 'flows_started')::int,
      'dms', (v_ig ->> 'automation_dms_sent')::int,
      'cliques', (v_ig ->> 'button_clicks')::int,
      'conversas', (v_ig ->> 'leads_engaged')::int),
    'whatsapp', v_wa,
    'email', v_email);
end
$$;

-- permissões: só authenticated (depende do auth.uid); o papel é conferido dentro
revoke execute on function manywolf.kpis_overview(uuid, int) from public, anon, service_role;
grant execute on function manywolf.kpis_overview(uuid, int) to authenticated;

commit;
