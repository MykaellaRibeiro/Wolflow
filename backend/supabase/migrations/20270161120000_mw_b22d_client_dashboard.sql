begin;

-- B22d: o relatório para o cliente vira painel (ok do tech lead e da dona, 13/11). Pedido da dona: a resposta pública
-- do relatório (link 'report' da B22b) NÃO mostra as mensagens enviadas. Mostra só, por grupo e somado:
-- (1) entradas e saídas no período e a série por dia (dias no fuso do workspace; sem nome, telefone ou jid);
-- (2) o tempo médio de permanência (núcleo da B17) e quantas pessoas estão no grupo hoje (ainda_no_grupo + ja_estavam);
-- (3) o nome (redact_contact da B22c) e a foto do grupo (foto_path: o nome do objeto no bucket privado
--     mw-group-pictures; a Edge mw-results-link troca por uma URL assinada de 15 min e nunca devolve o caminho);
-- (4) os cliques (decisão da dona, 13/11): os cliques sem robô no período (o mesmo modelo de hoje, que a B11h mantém),
--     o total e um item por link (domínio e caminho, sem query, sem contato); com link direto (B11g, sem contagem), a
--     nota "links diretos, sem contagem";
-- (5) as enquetes: a pergunta e as opções (redact_contact), os votantes únicos e os votos por opção, sem identidade.
-- Campanha (ou os 2): os mesmos blocos somados pelos grupos da campanha, com o nome e a foto de cada grupo numa lista;
-- as enquetes são as da campanha. O token, o prazo, a revogação e o limite de aberturas não mudam
-- (wa_results_link_open, sem mudança). O link da B22 por campanha (wa_results_campaign_view) não muda.
-- A foto: a sincronização (mw-wa-worker) guarda o link da Evolution em wa_groups.picture_url (expira); depois da
-- apply_wa_group_sync, enqueue_wa_group_pictures põe um job wa_group_picture por grupo cuja foto mudou (a chave é o link
-- sem a query); o job baixa a foto, sobe no bucket com um nome opaco (gp-<32 hex>) e grava pela set_wa_group_picture.
-- Guarda: B22d no banco recusa; a B22c no banco; a wa_client_report_view numa versão, com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'manywolf' and table_name = 'wa_groups'
             and column_name = 'picture_path')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_group_picture_key', 'enqueue_wa_group_pictures',
                  'set_wa_group_picture', 'wa_client_report_series', 'wa_client_report_polls', 'wa_client_report_block',
                  'wa_client_report_clicks')) then
    raise exception 'A B22d já está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'redact_contact') then
    raise exception 'Falta a B22c (redact_contact); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_client_report_view') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_client_report_view' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '94fdaff73deb210e6ab09229cddc599d') then
    raise exception 'wa_client_report_view diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) a foto do grupo: o objeto no nosso Storage e a chave da foto que ele copia
alter table manywolf.wa_groups
  add column picture_path text,
  add column picture_key text,
  add constraint wa_groups_picture_path_check check (picture_path is null or picture_path ~ '^gp-[0-9a-f]{32}\.(jpg|png|webp)$');

-- c) bucket privado só de fotos de grupo (sem policy em storage.objects: ler e gravar só o service_role, como o
-- mw-flow-assets); a página pública recebe só a URL assinada de curta duração
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mw-group-pictures', 'mw-group-pictures', false, 1048576, array['image/jpeg', 'image/png', 'image/webp']);

-- d) a chave da foto: o link da Evolution sem a query (a mesma foto só muda os parâmetros de assinatura do link)
create function manywolf.wa_group_picture_key(p_url text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when p_url ~ '^https://' then split_part(p_url, '?', 1) end
$$;

-- e) um job wa_group_picture por grupo da conta cuja foto mudou (ou saiu); chamada pelo mw-wa-worker depois da
-- apply_wa_group_sync. Devolve quantos jobs entraram
create function manywolf.enqueue_wa_group_pictures(p_wa_account_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_g record;
  v_n int := 0;
begin
  for v_g in
    select g.id, g.workspace_id from manywolf.wa_groups g
    join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
    where g.wa_account_id = p_wa_account_id and g.self_is_member
      and manywolf.wa_group_picture_key(g.picture_url) is distinct from g.picture_key
  loop
    if manywolf.enqueue_wa_job(v_g.workspace_id, 'wa_group_picture', v_g.id,
         jsonb_build_object('wa_account_id', p_wa_account_id, 'group_id', v_g.id), interval '1 day') then
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end
$$;

-- f) grava a foto copiada (ou limpa, com p_path e p_key nulos); devolve o objeto anterior para o worker apagar
create function manywolf.set_wa_group_picture(p_group_id uuid, p_workspace_id uuid, p_path text, p_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old text;
begin
  if (p_path is null) <> (p_key is null) then
    raise exception 'Foto e chave vão juntas.' using errcode = '22023';
  end if;
  select g.picture_path into v_old from manywolf.wa_groups g
  where g.id = p_group_id and g.workspace_id = p_workspace_id
  for update;
  if not found then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  update manywolf.wa_groups g set picture_path = p_path, picture_key = p_key, updated_at = now()
  where g.id = p_group_id and g.workspace_id = p_workspace_id;
  return jsonb_build_object('result', 'applied', 'old_path', v_old);
end
$$;

-- g) entradas e saídas por dia (no fuso do workspace), todos os dias do período, com o mesmo recorte do núcleo da B17
-- (os eventos dos grupos do workspace, fora o número da própria conta, no período): a soma é igual ao total
create function manywolf.wa_client_report_series(p_workspace_id uuid, p_group_ids uuid[], p_from date, p_to date)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with tz as (select w.timezone as v from manywolf.workspaces w where w.id = p_workspace_id),
  grp as (
    select g.id, a.phone as self_phone
    from manywolf.wa_groups g
    join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
    where g.workspace_id = p_workspace_id and g.id = any (p_group_ids)
  ),
  per as (
    select (e.occurred_at at time zone (select v from tz))::date as dia, e.action
    from manywolf.wa_group_events e
    join grp on grp.id = e.group_id
    where e.workspace_id = p_workspace_id and e.phone is distinct from grp.self_phone
      and e.occurred_at >= p_from::timestamp at time zone (select v from tz)
      and e.occurred_at < (p_to + 1)::timestamp at time zone (select v from tz)
  )
  select coalesce(jsonb_agg(jsonb_build_object('dia', to_char(d.dia, 'YYYY-MM-DD'),
      'entradas', (select count(*) from per where per.dia = d.dia and per.action = 'add'),
      'saidas', (select count(*) from per where per.dia = d.dia and per.action = 'remove')) order by d.dia), '[]'::jsonb)
  from (select generate_series(p_from, p_to, interval '1 day')::date as dia) d
$$;

-- h) as enquetes: com p_broadcast_ids (a campanha), as dela; sem, as enviadas aos grupos no período. Por enquete: a
-- pergunta e as opções sem contato, os votantes únicos (o hash da pessoa, com alguma opção) e os votos de cada opção,
-- só nos grupos pedidos. Nada de quem votou
create function manywolf.wa_client_report_polls(p_workspace_id uuid, p_group_ids uuid[], p_broadcast_ids uuid[],
  p_start timestamptz, p_end timestamptz)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with snd as (
    select s.id, s.broadcast_id, s.sent_at
    from manywolf.wa_group_broadcast_sends s
    where s.workspace_id = p_workspace_id and s.part = 'poll' and s.status = 'sent' and s.group_id = any (p_group_ids)
      and (case when p_broadcast_ids is null then s.sent_at >= p_start and s.sent_at < p_end
                else s.broadcast_id = any (p_broadcast_ids) end)
  ),
  pol as (
    select b.id, b.poll_question, b.poll_options, min(snd.sent_at) as first_at
    from snd
    join manywolf.wa_group_broadcasts b on b.id = snd.broadcast_id and b.workspace_id = p_workspace_id
    where b.poll_question is not null
    group by b.id, b.poll_question, b.poll_options
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'pergunta', manywolf.redact_contact(pol.poll_question),
      'votantes', (select count(distinct v.voter_hash) from manywolf.wa_group_poll_votes v
                   where v.workspace_id = p_workspace_id and v.send_id in (select snd.id from snd where snd.broadcast_id = pol.id)
                     and cardinality(v.options) > 0)::int,
      'opcoes', (select coalesce(jsonb_agg(jsonb_build_object('opcao', manywolf.redact_contact(o.opt),
          'votos', (select count(*) from manywolf.wa_group_poll_votes v
                    where v.workspace_id = p_workspace_id
                      and v.send_id in (select snd.id from snd where snd.broadcast_id = pol.id)
                      and o.opt = any (v.options))::int) order by o.ord), '[]'::jsonb)
                 from unnest(pol.poll_options) with ordinality o(opt, ord)))
    order by pol.first_at, pol.id), '[]'::jsonb)
  from pol
$$;

-- h2) os cliques sem robô no período (clicked_at), nos links rastreados dos grupos pedidos (com p_broadcast_ids, só os
-- da campanha): o total e um item por link (o domínio e o caminho, sem query, pela wa_results_link_display da B22; o
-- link do WhatsApp fica de fora; sem contato), do mais clicado. A nota quando algum envio com link saiu como link direto
-- (B11g: sem linha em wa_tracked_links, sem contagem)
create function manywolf.wa_client_report_clicks(p_workspace_id uuid, p_group_ids uuid[], p_broadcast_ids uuid[],
  p_start timestamptz, p_end timestamptz)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with lk as (
    select l.code, manywolf.redact_contact(manywolf.wa_results_link_display(l.target_url)) as link
    from manywolf.wa_tracked_links l
    where l.workspace_id = p_workspace_id and l.group_id = any (p_group_ids)
      and (p_broadcast_ids is null or l.broadcast_id = any (p_broadcast_ids))
  ),
  ck as (
    select lk.link, sum(k.clicks)::int as n
    from lk
    join manywolf.wa_link_clicks k on k.code = lk.code and k.workspace_id = p_workspace_id
    where lk.link is not null and not k.is_bot and k.clicked_at >= p_start and k.clicked_at < p_end
    group by lk.link
  ),
  direto as (
    select 1
    from manywolf.wa_group_broadcast_sends s
    join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id and b.workspace_id = s.workspace_id
    where s.workspace_id = p_workspace_id and s.group_id = any (p_group_ids) and s.status = 'sent'
      and s.part in ('text', 'media') and b.text ~* 'https?://'
      and (case when p_broadcast_ids is null then s.sent_at >= p_start and s.sent_at < p_end
                else s.broadcast_id = any (p_broadcast_ids) end)
      and not exists (select 1 from manywolf.wa_tracked_links l where l.send_id = s.id)
    limit 1
  )
  select jsonb_build_object(
    'total', coalesce((select sum(ck.n) from ck), 0)::int,
    'links', coalesce((select jsonb_agg(jsonb_build_object('link', ck.link, 'cliques', ck.n) order by ck.n desc, ck.link)
                       from ck), '[]'::jsonb),
    'nota', case when exists (select 1 from direto) then 'links diretos, sem contagem' end)
$$;

-- i) um bloco do painel (um grupo, o total ou uma campanha): entradas, saídas, a série por dia, o tempo médio e quem está
-- no grupo hoje pelo núcleo da B17 no período; as enquetes; os cliques. Grupo de fora do workspace não entra
create function manywolf.wa_client_report_block(p_workspace_id uuid, p_group_ids uuid[], p_from date, p_to date,
  p_broadcast_ids uuid[])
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
  v_core jsonb;
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;
  select coalesce(array_agg(g.id), '{}') into v_groups
  from manywolf.wa_groups g where g.workspace_id = p_workspace_id and g.id = any (p_group_ids);
  v_core := manywolf.wa_group_results_core(p_workspace_id, v_groups, v_start, v_end);
  return jsonb_build_object(
    'entradas', v_core->'entradas',
    'saidas', v_core->'saidas',
    'por_dia', manywolf.wa_client_report_series(p_workspace_id, v_groups, p_from, p_to),
    'tempo_medio_segundos', v_core->'tempo_medio_segundos',
    'no_grupo_hoje', (v_core->>'ainda_no_grupo')::int + (v_core->>'ja_estavam')::int,
    'enquetes', manywolf.wa_client_report_polls(p_workspace_id, v_groups, p_broadcast_ids, v_start, v_end),
    'cliques', manywolf.wa_client_report_clicks(p_workspace_id, v_groups, p_broadcast_ids, v_start, v_end));
end
$$;

-- j) o relatório como o cliente vê, agora painel: grupos (nome, foto e o bloco de cada um), o total dos grupos e as
-- campanhas (nome, a lista dos grupos com nome e foto e o bloco somado pelos grupos dela, com as enquetes e os cliques
-- dela). Nenhuma mensagem enviada
create or replace function manywolf.wa_client_report_view(p_workspace_id uuid, p_group_ids uuid[], p_campaign_ids uuid[],
  p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_groups uuid[];
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  select array_agg(g.id) into v_groups
  from manywolf.wa_groups g where g.workspace_id = p_workspace_id and g.id = any (p_group_ids);

  return jsonb_build_object(
    'tipo', 'relatorio',
    'fuso', v_tz,
    'periodo', jsonb_build_object('de', to_char(p_from, 'YYYY-MM-DD'), 'ate', to_char(p_to, 'YYYY-MM-DD')),
    'grupos', coalesce((
      select jsonb_agg(jsonb_build_object('nome', x.nome, 'foto_path', x.picture_path)
          || manywolf.wa_client_report_block(p_workspace_id, array[x.id], p_from, p_to, null)
        order by x.nome, x.id)
      from (select g.id, g.picture_path,
              manywolf.redact_contact(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome')) as nome
            from manywolf.wa_groups g where g.id = any (v_groups)) x), '[]'::jsonb),
    'total', case when v_groups is null then null
                  else manywolf.wa_client_report_block(p_workspace_id, v_groups, p_from, p_to, null) end,
    'campanhas', coalesce((
      select jsonb_agg(jsonb_build_object(
          'nome', manywolf.redact_contact(c.name),
          'grupos', coalesce((
            select jsonb_agg(jsonb_build_object(
                'nome', manywolf.redact_contact(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome')),
                'foto_path', g.picture_path) order by g.subject, g.id)
            from manywolf.wa_groups g where g.workspace_id = p_workspace_id and g.id = any (c.group_ids)), '[]'::jsonb))
          || manywolf.wa_client_report_block(p_workspace_id, c.group_ids, p_from, p_to, coalesce((
            select array_agg(st.broadcast_id) from manywolf.wa_group_campaign_steps st
            where st.campaign_id = c.id and st.workspace_id = c.workspace_id
              and st.status in ('sent', 'partial') and st.broadcast_id is not null), '{}'))
        order by c.name, c.id)
      from manywolf.wa_group_campaigns c
      where c.workspace_id = p_workspace_id and c.id = any (p_campaign_ids) and c.archived_at is null), '[]'::jsonb));
end
$$;

-- k) privilégios: as internas sem ninguém; as do worker só para o service_role
revoke execute on function manywolf.wa_group_picture_key(text),
  manywolf.wa_client_report_series(uuid, uuid[], date, date),
  manywolf.wa_client_report_polls(uuid, uuid[], uuid[], timestamptz, timestamptz),
  manywolf.wa_client_report_block(uuid, uuid[], date, date, uuid[]),
  manywolf.wa_client_report_clicks(uuid, uuid[], uuid[], timestamptz, timestamptz)
  from public, anon, authenticated, service_role;
revoke execute on function manywolf.enqueue_wa_group_pictures(uuid), manywolf.set_wa_group_picture(uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function manywolf.enqueue_wa_group_pictures(uuid), manywolf.set_wa_group_picture(uuid, uuid, text, text)
  to service_role;

commit;
