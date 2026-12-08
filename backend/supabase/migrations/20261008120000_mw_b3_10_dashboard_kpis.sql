begin;

-- Números do painel do Instagram (B3.10): dashboard_kpis(p_workspace_id, p_from, p_to, p_account_id?, p_tz?) no período
-- [p_from, p_to), de uma conta ou do workspace. Qualquer membro lê (viewer incluso). Security definer porque
-- authenticated não lê messages.run_id nem raw_payload (grant por coluna, 20260924182200_mw_b1_6_core.sql:251-252);
-- por isso o papel é conferido antes de tudo e toda consulta filtra o workspace à mão.
-- Não havia data de resolução: conversations.resolved_at, gravada pela set_conversation_resolved (now() ao fechar, nula
-- ao reabrir). Reabrir pelo ingest (mensagem do contato) volta status para open e já tira a conversa da conta das
-- resolvidas; sem backfill: as fechadas antes desta migration não têm data e ficam fora.
-- a) guardas: set_conversation_resolved é a da B3.5c (20261001140000_mw_b3_5c_inbound_seq.sql:344-381), corpo pelo md5
--    do prosrc com CRLF convertido em LF e recusado se sobrar \r (md5 calculado do arquivo, sem consultar o banco),
--    assinatura e atributos por igualdade; coluna, índices e dashboard_kpis ainda não existem;
-- b) conversations.resolved_at (o grant de select de conversations para authenticated é da tabela inteira,
--    20260924182200_mw_b1_6_core.sql:248-250);
-- c) set_conversation_resolved gravando resolved_at; resto igual (create or replace mantém só authenticated);
-- d) índices: mensagens por workspace e sent_at (DMs da automação e cliques no período) e parciais de conversas
--    engajadas e resolvidas. Sem CONCURRENTLY (dentro da transação): o create index trava a escrita em messages
--    enquanto constrói; na construção são segundos; com tabela grande, criar com CONCURRENTLY fora da migration;
-- e) dashboard_kpis;
-- f) grants: só authenticated.

-- a) guardas
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_conversation_id uuid, p_resolved boolean'
         and p.prorettype = 'boolean'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '15c912bab7b24a5ba3291e129f4dd1c6') then
    raise exception 'A set_conversation_resolved do banco não é a da B3.5c (20261001140000); nada foi aplicado.';
  end if;
  if exists (select 1 from information_schema.columns c
             where c.table_schema = 'manywolf' and c.table_name = 'conversations' and c.column_name = 'resolved_at')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'dashboard_kpis')
     or to_regclass('manywolf.messages_workspace_sent_idx') is not null
     or to_regclass('manywolf.conversations_workspace_engaged_idx') is not null
     or to_regclass('manywolf.conversations_workspace_resolved_idx') is not null then
    raise exception 'resolved_at, dashboard_kpis ou os índices da B3.10 já existem; nada foi aplicado.';
  end if;
end
$$;

-- b) quando a conversa foi resolvida; nula = aberta, reaberta pela RPC ou fechada antes desta migration
alter table manywolf.conversations add column resolved_at timestamptz;

-- c) B3.5c com resolved_at no mesmo UPDATE do status: now() ao fechar, nula ao reabrir
create or replace function manywolf.set_conversation_resolved(p_conversation_id uuid, p_resolved boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_inbound_seq bigint;
  v_status text;
begin
  select c.workspace_id, c.inbound_seq into v_workspace_id, v_inbound_seq
  from manywolf.conversations c
  where c.id = p_conversation_id;
  -- conversa de outro workspace ou de quem não é membro: a mesma resposta de conversa inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite resolver ou reabrir a conversa.' using errcode = '42501';
  end if;
  if p_resolved is null then
    raise exception 'Informe se a conversa fica resolvida ou não.' using errcode = '22023';
  end if;

  if p_resolved then
    v_status := 'closed';
  else
    v_status := 'open';
  end if;

  -- fechar: mensagem do contato gravada depois da leitura sobe inbound_seq e o UPDATE não acha a linha (false)
  update manywolf.conversations c
  set status = v_status, resolved_at = case when p_resolved then now() end
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id and c.status <> v_status
    and (not p_resolved or c.inbound_seq = v_inbound_seq);
  return found;
end
$$;

-- d) índices
create index messages_workspace_sent_idx on manywolf.messages (workspace_id, sent_at);
create index conversations_workspace_engaged_idx on manywolf.conversations (workspace_id, lead_engaged_at)
  where lead_engaged_at is not null;
create index conversations_workspace_resolved_idx on manywolf.conversations (workspace_id, resolved_at)
  where resolved_at is not null;

-- e) números do painel no período [p_from, p_to), só do Instagram; com p_account_id, só dessa conta.
-- comments_received: ig_comments.commented_at; flows_started: execuções criadas no período, fora skipped_paused (conta
-- pelo gatilho); flows_completed: completed com finished_at no período; automation_dms_sent: mensagens nossas com run_id
-- e sent_at no período (private reply incluída; resposta pública não é DM); button_clicks: mensagens do contato vindas
-- de postback (quick reply não conta); leads_engaged: lead_engaged_at no período; conversations_resolved: closed com
-- resolved_at no período; top_flows: os 5 fluxos não apagados com mais iniciadas; daily: um item por dia do fuso p_tz,
-- do dia de p_from ao dia do último instante antes de p_to, com zeros.
-- Erros nesta ordem: workspace nulo, inexistente ou de quem não é membro e conta de outro workspace (P0002); período e
-- fuso (22023). Não há 42501: qualquer membro lê
create function manywolf.dashboard_kpis(p_workspace_id uuid, p_from timestamptz, p_to timestamptz,
  p_account_id uuid default null, p_tz text default 'America/Sao_Paulo')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_first date;
  v_last date;
  v_result jsonb;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_account_id is not null and not exists (
      select 1 from manywolf.ig_accounts a where a.id = p_account_id and a.workspace_id = p_workspace_id) then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_from >= p_to then
    raise exception 'O início do período precisa ser antes do fim.' using errcode = '22023';
  end if;
  if p_to - p_from > interval '366 days' then
    raise exception 'O período pode ter até 366 dias.' using errcode = '22023';
  end if;
  if p_tz is null or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = p_tz) then
    raise exception 'Fuso horário inválido.' using errcode = '22023';
  end if;
  v_first := (p_from at time zone p_tz)::date;
  v_last := ((p_to - interval '1 microsecond') at time zone p_tz)::date;

  with comments as (
    select c.commented_at as ts
    from manywolf.ig_comments c
    where c.workspace_id = p_workspace_id and c.commented_at >= p_from and c.commented_at < p_to
      and (p_account_id is null or c.ig_account_id = p_account_id)
  ),
  started as (
    select r.created_at as ts, v.flow_id
    from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
    where r.workspace_id = p_workspace_id and r.created_at >= p_from and r.created_at < p_to
      and r.status <> 'skipped_paused'
      and (p_account_id is null or t.ig_account_id = p_account_id)
  ),
  completed as (
    select v.flow_id
    from manywolf.flow_runs r
    join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
    where r.workspace_id = p_workspace_id and r.status = 'completed'
      and r.finished_at >= p_from and r.finished_at < p_to
      and (p_account_id is null or t.ig_account_id = p_account_id)
  ),
  msgs as (
    select count(*) filter (where m.direction = 'outbound' and m.run_id is not null) as dms,
      count(*) filter (where m.direction = 'inbound' and m.raw_payload ? 'postback') as clicks
    from manywolf.messages m
    join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
    where m.workspace_id = p_workspace_id and m.sent_at >= p_from and m.sent_at < p_to
      and c.channel = 'instagram'
      and (p_account_id is null or c.ig_account_id = p_account_id)
  ),
  engaged as (
    select c.lead_engaged_at as ts
    from manywolf.conversations c
    where c.workspace_id = p_workspace_id and c.lead_engaged_at >= p_from and c.lead_engaged_at < p_to
      and c.channel = 'instagram'
      and (p_account_id is null or c.ig_account_id = p_account_id)
  ),
  resolved as (
    select count(*) as n
    from manywolf.conversations c
    where c.workspace_id = p_workspace_id and c.resolved_at >= p_from and c.resolved_at < p_to
      and c.status = 'closed' and c.channel = 'instagram'
      and (p_account_id is null or c.ig_account_id = p_account_id)
  ),
  top as (
    select f.id, f.name, s.started, (select count(*) from completed k where k.flow_id = f.id) as completed
    from (select x.flow_id, count(*) as started from started x group by x.flow_id) s
    join manywolf.flows f on f.id = s.flow_id and f.workspace_id = p_workspace_id and f.deleted_at is null
    order by s.started desc, f.name, f.id
    limit 5
  ),
  -- um item por dia do fuso, com zero nos dias sem evento
  daily as (
    select d::date as day, coalesce(c.n, 0) as comments_received, coalesce(s.n, 0) as flows_started,
      coalesce(e.n, 0) as leads_engaged
    from generate_series(v_first::timestamp, v_last::timestamp, interval '1 day') d
    left join (select (x.ts at time zone p_tz)::date as day, count(*) as n from comments x group by 1) c
      on c.day = d::date
    left join (select (x.ts at time zone p_tz)::date as day, count(*) as n from started x group by 1) s
      on s.day = d::date
    left join (select (x.ts at time zone p_tz)::date as day, count(*) as n from engaged x group by 1) e
      on e.day = d::date
  )
  select jsonb_build_object(
      'comments_received', (select count(*) from comments),
      'flows_started', (select count(*) from started),
      'flows_completed', (select count(*) from completed),
      'automation_dms_sent', (select m.dms from msgs m),
      'button_clicks', (select m.clicks from msgs m),
      'leads_engaged', (select count(*) from engaged),
      'conversations_resolved', (select r.n from resolved r),
      'top_flows', (select coalesce(jsonb_agg(jsonb_build_object('flow_id', t.id, 'name', t.name,
                      'started', t.started, 'completed', t.completed) order by t.started desc, t.name, t.id), '[]'::jsonb)
                    from top t),
      'daily', (select jsonb_agg(jsonb_build_object('date', to_char(d.day, 'YYYY-MM-DD'),
                  'comments_received', d.comments_received, 'flows_started', d.flows_started,
                  'leads_engaged', d.leads_engaged) order by d.day)
                from daily d))
    into v_result;
  return v_result;
end
$$;

-- f) grants: a lista de execução da set_conversation_resolved não muda (create or replace); dashboard_kpis só para
-- authenticated (depende do auth.uid())
revoke execute on function manywolf.dashboard_kpis(uuid, timestamptz, timestamptz, uuid, text)
  from public, anon, service_role;
grant execute on function manywolf.dashboard_kpis(uuid, timestamptz, timestamptz, uuid, text) to authenticated;

commit;
