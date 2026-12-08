begin;

-- B25b: vendas e receita no painel principal (diagnóstico de 09/11; proposta aceita). RPC nova, ao lado da
-- kpis_overview (que não muda): sales_overview(p_workspace_id, p_days) com o mesmo período, o mesmo fuso, os mesmos
-- papéis (todo membro) e os mesmos erros (P0002 → 22023).
-- Período: da meia-noite local de p_days - 1 dias atrás até agora, no fuso do workspace (como a kpis_overview).
-- Contas, pelas regras da B21 (campaign_revenue_core): compras = vendas com paid_at no período (mesmo reembolsadas
-- depois); reembolsos = dessas, as com status refunded, chargeback ou canceled; líquida = receita menos reembolso; tudo
-- por moeda, nunca somando moedas. Por origem: email (campanha de e-mail), whatsapp (campanha ou disparo avulso) e sem
-- (nenhuma campanha). pelo_link e estimadas como na B21; pendentes = status pending com occurred_at no período;
-- ultima_venda_em = o último paid_at do workspace (fora do período também). Só números: nenhum e-mail, telefone,
-- pedido ou contato.
-- Índice novo: sales (workspace_id, paid_at) só das pagas.
-- Guarda: nada da B25b; a B21 no banco (colunas attribution e attributed_kind em sales).

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'sales_overview') then
    raise exception 'A B25b já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from information_schema.columns where table_schema = 'manywolf' and table_name = 'sales'
      and column_name in ('attribution', 'attributed_kind', 'paid_at')) <> 3 then
    raise exception 'Falta a B21 (atribuição das vendas); nada foi aplicado.';
  end if;
end
$$;

-- b) índice das pagas por workspace e data do pagamento
create index sales_workspace_paid_idx on manywolf.sales (workspace_id, paid_at desc) where paid_at is not null;

-- c) a leitura do painel (todo membro)
create function manywolf.sales_overview(p_workspace_id uuid, p_days int)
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
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_days is null or p_days not in (7, 30, 90) then
    raise exception 'Escolha 7, 30 ou 90 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_from := ((v_to at time zone v_tz)::date - (p_days - 1))::timestamp at time zone v_tz;

  return (
    with v as (
      select s.currency, s.amount_minor, s.status, s.attribution,
             case when s.attributed_kind = 'email_campaign' then 'email'
                  when s.attributed_kind in ('wa_campaign', 'wa_broadcast') then 'whatsapp'
                  else 'sem' end as origem,
             (s.status in ('refunded', 'chargeback', 'canceled')) as reembolsada
      from manywolf.sales s
      where s.workspace_id = p_workspace_id and s.paid_at is not null
        and s.paid_at >= v_from and s.paid_at <= v_to)
    select jsonb_build_object(
      'periodo', jsonb_build_object('dias', p_days, 'de', v_from, 'ate', v_to, 'fuso', v_tz),
      'por_moeda', coalesce((
        select jsonb_agg(jsonb_build_object('moeda', m.currency, 'compras', m.compras, 'receita_minor', m.receita,
            'reembolsos', m.reembolsos, 'reembolso_minor', m.reembolso, 'liquida_minor', m.receita - m.reembolso)
          order by m.currency)
        from (select v.currency, count(*)::int as compras, sum(v.amount_minor)::bigint as receita,
                (count(*) filter (where v.reembolsada))::int as reembolsos,
                coalesce(sum(v.amount_minor) filter (where v.reembolsada), 0)::bigint as reembolso
              from v group by v.currency) m), '[]'::jsonb),
      'por_origem', coalesce((
        select jsonb_agg(jsonb_build_object('origem', o.origem, 'moeda', o.currency, 'compras', o.compras,
            'liquida_minor', o.liquida) order by o.origem, o.currency)
        from (select v.origem, v.currency, count(*)::int as compras,
                (sum(v.amount_minor) - coalesce(sum(v.amount_minor) filter (where v.reembolsada), 0))::bigint
                  as liquida
              from v group by v.origem, v.currency) o), '[]'::jsonb),
      'pelo_link', (select count(*) from v where v.attribution = 'link')::int,
      'estimadas', (select count(*) from v where v.attribution in ('clique_email', 'utm_campaign'))::int,
      'pendentes', (select count(*) from manywolf.sales s
                    where s.workspace_id = p_workspace_id and s.status = 'pending'
                      and s.occurred_at >= v_from and s.occurred_at <= v_to)::int,
      'ultima_venda_em', (select max(s.paid_at) from manywolf.sales s where s.workspace_id = p_workspace_id))
  );
end
$$;

revoke execute on function manywolf.sales_overview(uuid, int) from public, anon, service_role;
grant execute on function manywolf.sales_overview(uuid, int) to authenticated;

commit;
