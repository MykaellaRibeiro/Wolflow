begin;

-- B22b: relatório para o cliente por grupo e/ou campanha e período (decisão da dona, 11/11). Sem vendas (10/11).
-- 1) wa_results_links passa a guardar 2 tipos de link: 'campaign' (a B22, como está) e 'report' (novo: grupos de 0 a
--    50, campanhas do WhatsApp de 0 a 20, pelo menos 1 dos 2, e o período de/até em dias do fuso do workspace, até 92).
--    Mesmo token (32 bytes, mostrado uma vez, só o sha256 guardado), mesmo vencimento (1 a 90 dias), mesmo desligar
--    (wa_results_link_revoke, sem mudança), mesmo contador de aberturas (60 por minuto) e a mesma Edge mw-results-link,
--    que só repassa o resultado (sem mudança). Os links já gerados continuam valendo, com a mesma resposta.
-- 2) RPCs do front: wa_client_report_create (admin e editor) e wa_client_reports_list (todo papel; nunca o token nem o
--    hash). Erros na ordem P0002 → 42501 → 22023.
-- 3) wa_results_link_open: o link 'campaign' devolve o mesmo de hoje (o corpo da campanha foi para a
--    wa_results_campaign_view, interna, sem mudar a conta); o 'report' devolve { tipo: 'relatorio', fuso, periodo { de,
--    ate }, vence_em, grupos [{ nome, entradas, saidas, tempo_medio_segundos, ainda_no_grupo, ja_estavam, votos }],
--    total (o mesmo, somado pelos grupos; null sem grupo), campanhas [a resposta da B22 de cada uma, sem vence_em e sem
--    vendas] }. Grupos pela wa_group_results_core (o núcleo da B17, o mesmo da wa_group_results_summary). Grupo que
--    saiu do workspace e campanha arquivada ou apagada ficam de fora na abertura. Nunca: nome, telefone, e-mail, jid,
--    convite, id interno, número usado, created_by, vendas.
-- Guarda: nada da B22b; a B22 no banco; wa_results_link_open (B21), wa_group_results_core (B22), campaign_revenue_core
-- (B21) e wa_results_link_display (B22) numa versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'wa_results_links'
             and column_name = 'kind')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_client_report_create', 'wa_client_reports_list',
                  'wa_results_campaign_view', 'wa_client_report_view')) then
    raise exception 'A B22b já está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from information_schema.tables where table_schema = 'manywolf'
                 and table_name = 'wa_results_links') then
    raise exception 'Falta a B22 (link de resultados); nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('wa_results_link_open', 'b80d2e490c9996a5bda144bf0d1b510c'),
      ('wa_group_results_core', 'ccc74ff9480bb78447a1d88e22803f80'),
      ('campaign_revenue_core', '4fe237fc843823d39dd7c6aa3d62fb32'),
      ('wa_results_link_display', '720b7233297f4d7404c38c8f4cd7abab') loop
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

-- b) o tipo do link e a configuração do relatório (o link 'campaign' de antes fica igual; a coluna nova vem com ele)
alter table manywolf.wa_results_links
  alter column campaign_id drop not null,
  add column kind text not null default 'campaign',
  add column report_group_ids uuid[],
  add column report_campaign_ids uuid[],
  add column report_from date,
  add column report_to date,
  add constraint wa_results_links_kind_check check (
    (kind = 'campaign' and campaign_id is not null and report_group_ids is null and report_campaign_ids is null
      and report_from is null and report_to is null)
    or (kind = 'report' and campaign_id is null and report_group_ids is not null and report_campaign_ids is not null
      and cardinality(report_group_ids) <= 50 and cardinality(report_campaign_ids) <= 20
      and cardinality(report_group_ids) + cardinality(report_campaign_ids) >= 1
      and report_from is not null and report_to is not null and report_to >= report_from
      and report_to - report_from < 92));
create index wa_results_links_report_idx on manywolf.wa_results_links (workspace_id, created_at desc)
  where kind = 'report';

-- c) a campanha como o cliente vê (o corpo da wa_results_link_open da B21, sem o vencimento do link e sem as vendas);
-- null para campanha inexistente
create function manywolf.wa_results_campaign_view(p_workspace_id uuid, p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c manywolf.wa_group_campaigns;
  v_tz text;
  v_first timestamptz;
  v_last timestamptz;
  v_end timestamptz;
  v_mov jsonb;
  c_fmt constant text := 'YYYY-MM-DD"T"HH24:MI';
begin
  select * into v_c from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id;
  if not found then
    return null;
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_c.workspace_id;
  -- o período: do 1º envio da campanha até agora, ou até o último envio + 7 dias, o que vier antes
  select min(s.sent_at), max(s.sent_at) into v_first, v_last
  from manywolf.wa_group_campaign_steps st
  join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.workspace_id = st.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and s.status = 'sent' and s.sent_at is not null;
  v_end := least(now(), v_last + interval '7 days');
  if v_first is not null and v_end > v_first then
    v_mov := manywolf.wa_group_results_core(v_c.workspace_id, v_c.group_ids, v_first, v_end);
  end if;

  return jsonb_build_object(
    'campanha', jsonb_build_object('nome', v_c.name, 'fuso', v_tz),
    'periodo', case when v_first is null then null else jsonb_build_object(
      'de', to_char(v_first at time zone v_tz, c_fmt), 'ate', to_char(v_end at time zone v_tz, c_fmt)) end,
    'grupos', coalesce((select jsonb_agg(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome') order by g.subject)
                        from manywolf.wa_groups g
                        where g.id = any (v_c.group_ids) and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
    'etapas', coalesce((
      select jsonb_agg(jsonb_build_object(
          'quando', to_char(st.send_at at time zone v_tz, c_fmt),
          'tipo', case st.kind when 'text' then 'texto' when 'image' then 'imagem' when 'video' then 'vídeo'
                    when 'audio' then 'áudio' when 'poll' then 'enquete' else 'documento' end,
          'texto', case when st.kind = 'poll' then null else st.body end,
          'enquete', case when st.kind = 'poll' then jsonb_build_object(
            'pergunta', st.poll_question,
            'opcoes', (select coalesce(jsonb_agg(jsonb_build_object('opcao', o.opt, 'votos', (
                  select count(*) from manywolf.wa_group_poll_votes v
                  where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and o.opt = any (v.options))::int)
                order by o.ord), '[]'::jsonb)
              from unnest(st.poll_options) with ordinality o(opt, ord)),
            'votantes', (select count(*) from manywolf.wa_group_poll_votes v
              where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id
                and cardinality(v.options) > 0)::int) end)
        order by st.send_at, st.id)
      from manywolf.wa_group_campaign_steps st
      where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and st.status in ('sent', 'partial')),
      '[]'::jsonb),
    'cliques', coalesce((
      select jsonb_agg(jsonb_build_object('link', x.link, 'cliques', x.n) order by x.n desc, x.link)
      from (
        select manywolf.wa_results_link_display(l.target_url) as link,
          coalesce(sum(k.clicks) filter (where not k.is_bot), 0)::int as n
        from manywolf.wa_group_campaign_steps st
        join manywolf.wa_tracked_links l on l.broadcast_id = st.broadcast_id and l.workspace_id = st.workspace_id
        left join manywolf.wa_link_clicks k on k.code = l.code and k.workspace_id = l.workspace_id
        where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id
        group by 1) x
      where x.link is not null), '[]'::jsonb),
    'grupos_movimento', case when v_mov is null then null else jsonb_build_object(
      'entradas', v_mov->'entradas', 'saidas', v_mov->'saidas', 'tempo_medio_segundos', v_mov->'tempo_medio_segundos') end);
end
$$;

-- d) o relatório como o cliente vê: os grupos pelo núcleo da B17 no período (dias no fuso do workspace), um por um e
-- somados; as campanhas pela wa_results_campaign_view. Só os números aprovados de cada grupo.
create function manywolf.wa_client_report_view(p_workspace_id uuid, p_group_ids uuid[], p_campaign_ids uuid[],
  p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_groups uuid[];
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;
  select array_agg(g.id) into v_groups
  from manywolf.wa_groups g where g.workspace_id = p_workspace_id and g.id = any (p_group_ids);

  return jsonb_build_object(
    'tipo', 'relatorio',
    'fuso', v_tz,
    'periodo', jsonb_build_object('de', to_char(p_from, 'YYYY-MM-DD'), 'ate', to_char(p_to, 'YYYY-MM-DD')),
    'grupos', coalesce((
      select jsonb_agg(jsonb_build_object('nome', x.nome) || manywolf.wa_client_report_numbers(x.n)
        order by x.nome, x.id)
      from (select g.id, coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome') as nome,
              manywolf.wa_group_results_core(p_workspace_id, array[g.id], v_start, v_end) as n
            from manywolf.wa_groups g where g.id = any (v_groups)) x), '[]'::jsonb),
    'total', case when v_groups is null then null else manywolf.wa_client_report_numbers(
      manywolf.wa_group_results_core(p_workspace_id, v_groups, v_start, v_end)) end,
    'campanhas', coalesce((
      select jsonb_agg(manywolf.wa_results_campaign_view(p_workspace_id, c.id) order by c.name, c.id)
      from manywolf.wa_group_campaigns c
      where c.workspace_id = p_workspace_id and c.id = any (p_campaign_ids) and c.archived_at is null), '[]'::jsonb));
end
$$;

-- os 6 números aprovados do resumo da B17 (mensagens, pessoas e estadias fechadas ficam fora)
create function manywolf.wa_client_report_numbers(p_core jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object('entradas', p_core->'entradas', 'saidas', p_core->'saidas',
    'tempo_medio_segundos', p_core->'tempo_medio_segundos', 'ainda_no_grupo', p_core->'ainda_no_grupo',
    'ja_estavam', p_core->'ja_estavam', 'votos', p_core->'votos')
$$;

-- e) a abertura pela Edge: o link 'campaign' igual à B21 (a campanha pela view, mais o vencimento e as vendas); o
-- 'report' pelo wa_client_report_view, mais o vencimento
create or replace function manywolf.wa_results_link_open(p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_limit constant int := 60;
  v_l manywolf.wa_results_links;
  v_c manywolf.wa_group_campaigns;
  v_tz text;
  v_hits int;
  v_vendas jsonb;
  c_fmt constant text := 'YYYY-MM-DD"T"HH24:MI';
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return null;
  end if;
  select * into v_l from manywolf.wa_results_links l where l.token_hash = p_token_hash;
  if not found or v_l.revoked_at is not null or v_l.expires_at <= now() then
    return null;
  end if;
  if v_l.kind = 'campaign' then
    select * into v_c from manywolf.wa_group_campaigns c where c.id = v_l.campaign_id and c.workspace_id = v_l.workspace_id;
    if not found or v_c.archived_at is not null then
      return null;
    end if;
  end if;
  insert into manywolf.wa_results_link_hits as h (link_id, minute, hits)
  values (v_l.id, date_trunc('minute', now()), 1)
  on conflict (link_id, minute) do update set hits = h.hits + 1
  returning h.hits into v_hits;
  delete from manywolf.wa_results_link_hits h where h.link_id = v_l.id and h.minute < date_trunc('minute', now()) - interval '5 minutes';
  if v_hits > c_limit then
    return '{"status": "limite"}'::jsonb;
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_l.workspace_id;

  if v_l.kind = 'report' then
    return jsonb_build_object('status', 'ok', 'resultado',
      manywolf.wa_client_report_view(v_l.workspace_id, v_l.report_group_ids, v_l.report_campaign_ids, v_l.report_from,
        v_l.report_to)
      || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt)));
  end if;

  -- B21: as vendas da campanha, só números (a última venda no fuso, como as outras datas)
  v_vendas := manywolf.campaign_revenue_core(v_c.workspace_id, 'wa_campaign', v_c.id);
  v_vendas := v_vendas || jsonb_build_object('ultima_venda_em',
    to_char((v_vendas->>'ultima_venda_em')::timestamptz at time zone v_tz, c_fmt));
  return jsonb_build_object('status', 'ok', 'resultado',
    manywolf.wa_results_campaign_view(v_c.workspace_id, v_c.id)
    || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt), 'vendas', v_vendas));
end
$$;

-- f) RPCs do front
-- p_group_ids: 0 a 50 grupos; p_campaign_ids: 0 a 20 campanhas do WhatsApp, só concluídas ou canceladas depois de
-- algum envio; pelo menos 1 dos 2; p_from e p_to: dias no fuso do workspace, de 1 a 92; p_days: validade de 1 a 90
-- (padrão 30). Devolve o token UMA vez; só o sha256 fica. Repetidos contam uma vez.
create function manywolf.wa_client_report_create(p_workspace_id uuid, p_group_ids uuid[], p_campaign_ids uuid[],
  p_from date, p_to date, p_days integer default 30)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_g uuid[] := coalesce((select array_agg(distinct x) from unnest(p_group_ids) x), '{}');
  v_cp uuid[] := coalesce((select array_agg(distinct x) from unnest(p_campaign_ids) x), '{}');
  v_token text;
  v_bytes bytea := ''::bytea;
  v_u bytea;
  v_id uuid;
  v_expires timestamptz;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(v_g) x
             where x is null or not exists (select 1 from manywolf.wa_groups g
                                            where g.id = x and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(v_cp) x
             where x is null or not exists (select 1 from manywolf.wa_group_campaigns c
                                            where c.id = x and c.workspace_id = p_workspace_id
                                              and c.archived_at is null)) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerar o link para o cliente.' using errcode = '42501';
  end if;
  if cardinality(v_g) + cardinality(v_cp) = 0 then
    raise exception 'Escolha pelo menos um grupo ou uma campanha.' using errcode = '22023';
  end if;
  if cardinality(v_g) > 50 then
    raise exception 'Escolha até 50 grupos.' using errcode = '22023';
  end if;
  if cardinality(v_cp) > 20 then
    raise exception 'Escolha até 20 campanhas.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_group_campaigns c
             where c.id = any (v_cp) and c.workspace_id = p_workspace_id
               and (c.status not in ('done', 'canceled') or not exists (
                 select 1 from manywolf.wa_group_campaign_steps st
                 join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id
                   and s.workspace_id = st.workspace_id
                 where st.campaign_id = c.id and st.workspace_id = c.workspace_id and s.status = 'sent'))) then
    raise exception 'Só entram campanhas concluídas, ou canceladas depois de enviar alguma mensagem.' using errcode = '22023';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Escolha de 1 a 90 dias.' using errcode = '22023';
  end if;
  -- o token como o da B22: 32 bytes aleatórios em base64url sem "=" (43 caracteres), dos 14 bytes aleatórios de 3
  -- gen_random_uuid
  for i in 1 .. 3 loop
    v_u := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
    v_bytes := v_bytes || substring(v_u from 1 for 6) || substring(v_u from 8 for 1) || substring(v_u from 10 for 7);
  end loop;
  v_token := rtrim(translate(encode(substring(v_bytes from 1 for 32), 'base64'), '+/', '-_'), '=');
  v_expires := now() + make_interval(days => p_days);
  insert into manywolf.wa_results_links (workspace_id, kind, report_group_ids, report_campaign_ids, report_from,
    report_to, token_hash, expires_at, created_by)
  values (p_workspace_id, 'report', v_g, v_cp, p_from, p_to, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'),
    v_expires, auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires);
end
$$;

-- os relatórios do workspace, do mais novo ao mais velho (os 100 mais novos), com o que cada um cobre; status ativo,
-- vencido ou desligado; nunca o token nem o hash. Desligar: wa_results_link_revoke(p_link_id), a da B22.
create function manywolf.wa_client_reports_list(p_workspace_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', l.id, 'created_at', l.created_at, 'expires_at', l.expires_at,
        'revoked_at', l.revoked_at,
        'status', case when l.revoked_at is not null then 'desligado' when l.expires_at <= now() then 'vencido'
                       else 'ativo' end,
        'de', l.report_from, 'ate', l.report_to,
        'grupos', coalesce((select jsonb_agg(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome') order by g.subject)
                            from manywolf.wa_groups g
                            where g.id = any (l.report_group_ids) and g.workspace_id = l.workspace_id), '[]'::jsonb),
        'campanhas', coalesce((select jsonb_agg(c.name order by c.name)
                               from manywolf.wa_group_campaigns c
                               where c.id = any (l.report_campaign_ids) and c.workspace_id = l.workspace_id
                                 and c.archived_at is null), '[]'::jsonb))
      order by l.created_at desc, l.id)
    from (select * from manywolf.wa_results_links r
          where r.workspace_id = p_workspace_id and r.kind = 'report'
          order by r.created_at desc, r.id limit 100) l), '[]'::jsonb);
end
$$;

-- g) privilégios: as internas sem ninguém (a abertura chama como dona); a abertura segue só service_role (create or
-- replace mantém); as do front por authenticated
revoke execute on function manywolf.wa_results_campaign_view(uuid, uuid),
  manywolf.wa_client_report_view(uuid, uuid[], uuid[], date, date), manywolf.wa_client_report_numbers(jsonb)
  from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_client_report_create(uuid, uuid[], uuid[], date, date, integer),
  manywolf.wa_client_reports_list(uuid) from public, anon, service_role;
grant execute on function manywolf.wa_client_report_create(uuid, uuid[], uuid[], date, date, integer),
  manywolf.wa_client_reports_list(uuid) to authenticated;

commit;
