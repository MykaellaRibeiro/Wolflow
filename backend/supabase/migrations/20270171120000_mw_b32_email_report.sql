begin;

-- B32 (ok do tech lead e da dona, 15/11): relatório do e-mail igual ao do WhatsApp.
-- 1) email_campaign_stats(p_campaign_id) (interna, sem grant): enviados, entregues (taxa_entrega = entregues/enviados),
--    abertos (únicos; taxa_abertura = abertos/entregues), cliques (contatos que clicaram; taxa_clique = cliques/
--    entregues), descadastros, devolucoes e spam, das colunas do destinatário (as mesmas do email_campaign_report);
--    taxas em % com 1 casa, null sem denominador; links: os cliques por link (domínio sem caixa e caminho; o webhook
--    já guarda o link sem query nem fragmento, email_events_link_check) dos eventos clicked que a retenção guarda (90
--    dias, email_events_retention). Sem contato nenhum.
--    email_campaign_summary(p_workspace_id, p_campaign_id) (todo membro; P0002) devolve isso para o painel.
-- 2) Link para o cliente no modelo da B22b, na mesma tabela e na mesma Edge (mw-results-link, sem mudança): kind 'email'
--    com email_campaign_id; token de 32 bytes mostrado uma vez e só o sha256 guardado; prazo de 1 a 90 dias; desligar
--    pela wa_results_link_revoke de hoje; 60 aberturas por minuto (o contador de hoje). email_campaign_link_create
--    (admin e editor; só campanha que já começou a sair) e email_campaign_links_list (todo membro; nunca o token nem o
--    hash). wa_results_link_open ganha o ramo 'email': { tipo 'email', fuso, campanha { nome (redact_contact),
--    enviada_em }, os números da email_campaign_stats, links com o link pela redact_contact, vence_em }. Nunca nome,
--    e-mail ou id de contato, assunto ou HTML.
-- wa_results_link_open: create or replace com o corpo de hoje (md5 com CRLF trocado por LF) e só o trecho "B32"; mesma
-- assinatura, atributos e grants.

-- a) guarda: a B32 já no banco recusa; wa_results_link_open e redact_contact numa versão, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'wa_results_links'
             and column_name = 'email_campaign_id')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_campaign_stats', 'email_campaign_summary',
                  'email_campaign_link_create', 'email_campaign_links_list', 'email_client_report_view')) then
    raise exception 'A B32 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('wa_results_link_open', '2cdb737214d6124ebf18117cf2afe952'),
      ('redact_contact', '607bcc973404ec5d19c151a58fafb528') loop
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

-- b) o link 'email' (os 2 de antes ficam iguais e passam a exigir email_campaign_id nulo)
alter table manywolf.wa_results_links
  add column email_campaign_id uuid,
  add constraint wa_results_links_email_campaign_fkey foreign key (email_campaign_id, workspace_id)
    references manywolf.email_campaigns (id, workspace_id) on delete cascade,
  drop constraint wa_results_links_kind_check,
  add constraint wa_results_links_kind_check check (
    (kind = 'campaign' and campaign_id is not null and email_campaign_id is null and report_group_ids is null
      and report_campaign_ids is null and report_from is null and report_to is null)
    or (kind = 'report' and campaign_id is null and email_campaign_id is null and report_group_ids is not null
      and report_campaign_ids is not null and cardinality(report_group_ids) <= 50
      and cardinality(report_campaign_ids) <= 20
      and cardinality(report_group_ids) + cardinality(report_campaign_ids) >= 1
      and report_from is not null and report_to is not null and report_to >= report_from
      and report_to - report_from < 92)
    or (kind = 'email' and email_campaign_id is not null and campaign_id is null and report_group_ids is null
      and report_campaign_ids is null and report_from is null and report_to is null));
create index wa_results_links_email_idx on manywolf.wa_results_links (email_campaign_id, created_at desc)
  where kind = 'email';

-- c) os números da campanha (sem contato)
create function manywolf.email_campaign_stats(p_campaign_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
      'enviados', x.enviados, 'entregues', x.entregues,
      'taxa_entrega', case when x.enviados > 0 then round(100.0 * x.entregues / x.enviados, 1) end,
      'abertos', x.abertos,
      'taxa_abertura', case when x.entregues > 0 then round(100.0 * x.abertos / x.entregues, 1) end,
      'cliques', x.cliques,
      'taxa_clique', case when x.entregues > 0 then round(100.0 * x.cliques / x.entregues, 1) end,
      'descadastros', x.descadastros, 'devolucoes', x.devolucoes, 'spam', x.spam,
      'links', coalesce((
        select jsonb_agg(jsonb_build_object('link', l.link, 'cliques', l.n) order by l.n desc, l.link)
        from (select d.link, count(*)::int as n
              from manywolf.email_events e
              cross join lateral (
                select lower(substring(e.link_url from '^[Hh][Tt][Tt][Pp][Ss]?://(?:[^/?#@]*@)?([^/?#:]+)'))
                       || coalesce(substring(e.link_url from '^[A-Za-z]+://[^/?#]+(/[^?#]*)'), '') as link) d
              where e.campaign_id = p_campaign_id and e.type = 'clicked' and d.link is not null
              group by d.link) l), '[]'::jsonb))
  from (select count(*) filter (where r.sent_at is not null)::int as enviados,
               count(*) filter (where r.delivered_at is not null)::int as entregues,
               count(*) filter (where r.opened_at is not null)::int as abertos,
               count(*) filter (where r.clicked_at is not null)::int as cliques,
               count(*) filter (where r.unsubscribed_at is not null)::int as descadastros,
               count(*) filter (where r.status = 'bounced')::int as devolucoes,
               count(*) filter (where r.status = 'complained')::int as spam
        from manywolf.email_campaign_recipients r where r.campaign_id = p_campaign_id) x
$$;

-- d) o painel da campanha (todo membro)
create function manywolf.email_campaign_summary(p_workspace_id uuid, p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or p_campaign_id is null
     or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer'])
     or not exists (select 1 from manywolf.email_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  return manywolf.email_campaign_stats(p_campaign_id);
end
$$;

-- e) a campanha como o cliente vê
create function manywolf.email_client_report_view(p_workspace_id uuid, p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c manywolf.email_campaigns;
  v_tz text;
  v_s jsonb;
begin
  select * into v_c from manywolf.email_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_s := manywolf.email_campaign_stats(p_campaign_id);
  return jsonb_build_object(
    'tipo', 'email',
    'fuso', v_tz,
    'campanha', jsonb_build_object('nome', manywolf.redact_contact(v_c.name),
      'enviada_em', to_char(v_c.started_at at time zone v_tz, 'YYYY-MM-DD"T"HH24:MI')))
    || (v_s - 'links')
    || jsonb_build_object('links', coalesce((
      select jsonb_agg(jsonb_build_object('link', manywolf.redact_contact(l ->> 'link'), 'cliques', l -> 'cliques')
                       order by o)
      from jsonb_array_elements(v_s -> 'links') with ordinality x(l, o)), '[]'::jsonb));
end
$$;

-- f) gerar o link (admin e editor): { id, token (só aqui), expires_at }
create function manywolf.email_campaign_link_create(p_campaign_id uuid, p_days int default 30)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_token text;
  v_bytes bytea := ''::bytea;
  v_u bytea;
  v_id uuid;
  v_expires timestamptz;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerar o link para o cliente.' using errcode = '42501';
  end if;
  if v_row.started_at is null then
    raise exception 'O link fica disponível depois que a campanha começar a sair.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Escolha de 1 a 90 dias.' using errcode = '22023';
  end if;
  -- o token como o da B22b: 32 bytes aleatórios em base64url sem "=" (43 caracteres), dos 14 bytes aleatórios de 3
  -- gen_random_uuid
  for i in 1 .. 3 loop
    v_u := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
    v_bytes := v_bytes || substring(v_u from 1 for 6) || substring(v_u from 8 for 1) || substring(v_u from 10 for 7);
  end loop;
  v_token := rtrim(translate(encode(substring(v_bytes from 1 for 32), 'base64'), '+/', '-_'), '=');
  v_expires := now() + make_interval(days => p_days);
  insert into manywolf.wa_results_links (workspace_id, kind, email_campaign_id, token_hash, expires_at, created_by)
  values (v_row.workspace_id, 'email', v_row.id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), v_expires,
    auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires);
end
$$;

-- g) os links da campanha (todo membro; nunca o token nem o hash), os 50 mais novos
create function manywolf.email_campaign_links_list(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  select c.workspace_id into v_ws from manywolf.email_campaigns c where c.id = p_campaign_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', l.id, 'created_at', l.created_at, 'expires_at', l.expires_at,
        'revoked_at', l.revoked_at,
        'status', case when l.revoked_at is not null then 'desligado' when l.expires_at <= now() then 'vencido'
                       else 'ativo' end)
      order by l.created_at desc, l.id)
    from (select * from manywolf.wa_results_links r
          where r.workspace_id = v_ws and r.kind = 'email' and r.email_campaign_id = p_campaign_id
          order by r.created_at desc, r.id limit 50) l), '[]'::jsonb);
end
$$;

-- h) abrir: o ramo 'email'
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
  v_first timestamptz;
  v_last timestamptz;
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
  -- B32: a campanha de e-mail como o cliente vê
  if v_l.kind = 'email' then
    return jsonb_build_object('status', 'ok', 'resultado',
      manywolf.email_client_report_view(v_l.workspace_id, v_l.email_campaign_id)
      || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt)));
  end if;

  -- B22e: a campanha pelo painel do relatório, só com ela, no período da B22 em dias no fuso (sem envio: hoje)
  select min(s.sent_at), max(s.sent_at) into v_first, v_last
  from manywolf.wa_group_campaign_steps st
  join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.workspace_id = st.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and s.status = 'sent' and s.sent_at is not null;
  return jsonb_build_object('status', 'ok', 'resultado',
    manywolf.wa_client_report_view(v_c.workspace_id, '{}'::uuid[], array[v_c.id],
      (coalesce(v_first, now()) at time zone v_tz)::date,
      (least(now(), v_last + interval '7 days') at time zone v_tz)::date)
    || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt)));
end
$$;

-- i) permissões: as internas sem grant; o painel, gerar e listar só authenticated
revoke all on function manywolf.email_campaign_stats(uuid), manywolf.email_client_report_view(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function manywolf.email_campaign_summary(uuid, uuid), manywolf.email_campaign_link_create(uuid, int),
  manywolf.email_campaign_links_list(uuid)
  from public, anon, authenticated, service_role;
grant execute on function manywolf.email_campaign_summary(uuid, uuid), manywolf.email_campaign_link_create(uuid, int),
  manywolf.email_campaign_links_list(uuid)
  to authenticated;

commit;
