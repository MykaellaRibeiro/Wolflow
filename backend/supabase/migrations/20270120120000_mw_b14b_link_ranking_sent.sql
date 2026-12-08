begin;

-- B14b (30/10): BUG do Codex na B14 (6f7a53b). Na wa_link_ranking, "disparos" e "ultimo_disparo" contavam todo link
-- registrado antes do fim do período, mas a register_wa_links roda antes do envio: o link de envio que terminou
-- failed ou unknown, ou que só foi enviado depois do fim, contava como disparado. Decisão do tech lead: só contam os
-- links cujo envio (pelo send_id e workspace_id) terminou sent com sent_at antes do fim do período; ultimo_disparo.em
-- passa a ser o sent_at (o horário efetivo do envio). Os cliques não mudam: um destino com cliques no período e sem
-- envio válido (link de envio unknown, que pode ter chegado sem confirmação) fica com disparos 0 e ultimo_disparo
-- null. Mesma assinatura, resposta e grants; create or replace (sem overload).
-- SUGGESTION do Codex (desempenho), medida com scripts/b14b-links-medicao.ts (PGlite, 506 mil links, 5 contas, 200
-- destinos): sem índice, 12.952 ms na chamada de 92 dias (cada um dos 20 destinos varria os links do workspace: 525 mil
-- buffers e 521.200 linhas descartadas no filtro); com (workspace_id, target_url, created_at desc), 1.477 ms. Decisão
-- do tech lead: o índice só se o plano mostrasse varredura cara; mostrou, então ele entra aqui.

-- guarda: a wa_link_ranking é a da 20270119120000 (md5 com LF) numa versão só
do $$
declare
  v_n int;
  v_md5 text;
begin
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'wa_link_ranking';
  if v_n = 1 and exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'wa_link_ranking' and p.prosrc like '%B14b%'
  ) then
    raise exception 'A B14b já foi aplicada (wa_link_ranking pelo envio); nada foi aplicado.';
  end if;
  if v_n <> 1 or v_md5 is distinct from 'faa6af1391b3743b2fb85b39f93104bb' then
    raise exception 'A wa_link_ranking não é a versão esperada da 20270119120000 (% versões); nada foi aplicado.', v_n;
  end if;
end
$$;

-- os links de um destino no workspace, para os disparos e o último disparo do ranking
create index wa_tracked_links_workspace_url_idx on manywolf.wa_tracked_links (workspace_id, target_url, created_at desc);

-- 20270119120000 com disparos e último disparo pelo envio; resto igual
create or replace function manywolf.wa_link_ranking(p_workspace_id uuid, p_from date, p_to date)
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
  v_links jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  -- cliques de pessoa no período por destino (os blocos da kpis_overview), os 20 maiores; empate pela URL
  with top as (
    select l.target_url as url, sum(k.clicks)::int as cliques
    from manywolf.wa_link_clicks k
    join manywolf.wa_tracked_links l on l.code = k.code and l.workspace_id = k.workspace_id
    where k.workspace_id = p_workspace_id and not k.is_bot and k.clicked_at >= v_start and k.clicked_at < v_end
    group by l.target_url
    order by 2 desc, 1
    limit 20
  )
  select coalesce(jsonb_agg(jsonb_build_object('url', top.url, 'cliques', top.cliques, 'disparos', x.disparos,
             'ultimo_disparo', x.ultimo) order by top.cliques desc, top.url), '[]'::jsonb)
    into v_links
  from top
  cross join lateral (
    -- B14b: só o link cujo envio terminou sent antes do fim do período; o horário é o do envio
    select count(distinct l.broadcast_id)::int as disparos,
      (select jsonb_build_object('broadcast_id', u.broadcast_id, 'em', us.sent_at)
       from manywolf.wa_tracked_links u
       join manywolf.wa_group_broadcast_sends us on us.id = u.send_id and us.workspace_id = u.workspace_id
       where u.workspace_id = p_workspace_id and u.target_url = top.url
         and us.status = 'sent' and us.sent_at < v_end
       order by us.sent_at desc, u.broadcast_id desc
       limit 1) as ultimo
    from manywolf.wa_tracked_links l
    join manywolf.wa_group_broadcast_sends s on s.id = l.send_id and s.workspace_id = l.workspace_id
    where l.workspace_id = p_workspace_id and l.target_url = top.url
      and s.status = 'sent' and s.sent_at < v_end) x;

  return jsonb_build_object('periodo', jsonb_build_object('de', p_from, 'ate', p_to, 'fuso', v_tz),
    'cliques_aproximados', true, 'links', v_links);
end
$$;

revoke execute on function manywolf.wa_link_ranking(uuid, date, date) from public, anon, service_role;
grant execute on function manywolf.wa_link_ranking(uuid, date, date) to authenticated;

commit;
