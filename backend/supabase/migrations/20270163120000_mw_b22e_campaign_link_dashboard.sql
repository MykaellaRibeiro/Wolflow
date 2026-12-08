begin;

-- B22e: o link de resultados da B22 por campanha também vira o painel da B22d (ok do tech lead e da dona, 13/11). A
-- resposta do link 'campaign' passa a ser a mesma do relatório (wa_client_report_view, tipo 'relatorio'), só com a
-- campanha do link: sem as mensagens enviadas; entradas e saídas com a série por dia, tempo médio, no grupo hoje, nome e
-- foto dos grupos, enquetes com votos por opção e cliques sem robô; os campos livres pela redact_contact (B22c). Sem
-- grupo avulso: grupos [] e total null. O período é o da B22 (do 1º envio até agora, ou até o último envio + 7 dias, o
-- que vier antes), em dias no fuso do workspace, como o do relatório; sem envio, só o dia de hoje. Sai o "vendas" (o
-- painel não tem vendas; a página pública já ignorava o campo, decisão de 10/11). A página pública já trata
-- tipo 'relatorio' como painel: o front não muda. O token, o prazo, a revogação, o limite de 60 por minuto e o 404 da
-- campanha arquivada não mudam (a mesma wa_results_link_open, só o ramo da campanha). A mw-results-link não muda.
-- Guarda: B22e no banco recusa; a B22d no banco; wa_results_link_open numa versão, com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'wa_results_link_open' and p.prosrc like '%B22e:%') then
    raise exception 'A B22e já está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_client_report_block') then
    raise exception 'Falta a B22d (wa_client_report_block); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_results_link_open') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_results_link_open' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '696ad7e91e9acda357fc34ec0326c065') then
    raise exception 'wa_results_link_open diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) a abertura pela Edge: o 'report' como na B22d; o 'campaign' agora pelo mesmo painel, só com a campanha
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

-- c) privilégios: create or replace mantém (só o service_role)

commit;
