begin;

-- B4.2e4: relatório dos grupos (só banco; desenho em docs/design/B4.2-grupos-whatsapp.md seção 7, linha
-- wa_group_report, e o parágrafo logo abaixo da tabela). Por período e por grupo, não por disparo:
-- - entradas e saídas por grupo e por dia, contadas só em wa_group_events (add = entrada, remove = saída); membro base
--   (sincronização ou groups.upsert, is_base) nunca conta como entrada; o número da própria conta (wa_accounts.phone
--   do grupo) fica fora das contagens e dos membros;
-- - por grupo: members_now (participantes presentes, left_at nulo) e base_members (presentes que são base);
-- - dia no fuso do workspace (workspaces.timezone; o desenho dizia America/Sao_Paulo, e o teto diário da B4.2e1 já
--   passou a usar o fuso do workspace, decisão de 13/10); período de 1 a 92 dias; grupos de conta não removida;
-- - todo membro lê (admin, editor, agent, viewer); só contagens: nenhum telefone, jid, contato ou id de evento sai.
-- Erros: P0002 → 22023. Nenhuma função existente é trocada.

-- a) guarda: as tabelas e colunas que o relatório lê existem; a função ainda não
do $$
begin
  if (select count(*) from information_schema.columns c
      where c.table_schema = 'manywolf'
        and ((c.table_name = 'wa_group_participants' and c.column_name in ('is_base', 'left_at', 'phone'))
          or (c.table_name = 'wa_group_events' and c.column_name in ('action', 'occurred_at', 'phone'))
          or (c.table_name = 'wa_accounts' and c.column_name = 'removed_at'))) <> 7
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'wa_group_report') then
    raise exception 'A B4.2e4 já está no banco, ou faltam as colunas da B4.1, B4.2b ou B4.2j; nada foi aplicado.';
  end if;
end
$$;

-- b) relatório. p_group_ids nulo = todos os grupos das contas não removidas do workspace; senão de 1 a 500 desses.
-- Devolve { from, to, timezone, groups: [{ group_id, wa_account_id, subject, members_now, base_members, joins, leaves,
-- days: [{ day, joins, leaves }] }] }; days só com os dias que tiveram entrada ou saída, em ordem
create function manywolf.wa_group_report(p_workspace_id uuid, p_from date, p_to date, p_group_ids uuid[] default null)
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
  v_groups jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_ids is not null and exists (
       select 1 from unnest(p_group_ids) gid
       where gid is null or not exists (
         select 1 from manywolf.wa_groups g
         join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
         where g.id = gid and g.workspace_id = p_workspace_id and a.removed_at is null)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if p_group_ids is not null and cardinality(p_group_ids) not between 1 and 500 then
    raise exception 'Escolha de 1 a 500 grupos.' using errcode = '22023';
  end if;

  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  with grp as (
    select g.id, g.wa_account_id, g.subject, a.phone as self_phone
    from manywolf.wa_groups g
    join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
    where g.workspace_id = p_workspace_id and a.removed_at is null
      and (p_group_ids is null or g.id = any (p_group_ids))
  ),
  ev as (
    select e.group_id, (e.occurred_at at time zone v_tz)::date as day,
      count(*) filter (where e.action = 'add')::int as joins,
      count(*) filter (where e.action = 'remove')::int as leaves
    from manywolf.wa_group_events e
    join grp on grp.id = e.group_id
    where e.workspace_id = p_workspace_id and e.occurred_at >= v_start and e.occurred_at < v_end
      and (grp.self_phone is null or e.phone is distinct from grp.self_phone)
    group by e.group_id, (e.occurred_at at time zone v_tz)::date
  ),
  mem as (
    select p.group_id, count(*)::int as members_now, count(*) filter (where p.is_base)::int as base_members
    from manywolf.wa_group_participants p
    join grp on grp.id = p.group_id
    where p.workspace_id = p_workspace_id and p.left_at is null
      and (grp.self_phone is null or p.phone is distinct from grp.self_phone)
    group by p.group_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('group_id', grp.id, 'wa_account_id', grp.wa_account_id,
      'subject', grp.subject, 'members_now', coalesce(mem.members_now, 0),
      'base_members', coalesce(mem.base_members, 0),
      'joins', coalesce((select sum(ev.joins) from ev where ev.group_id = grp.id), 0),
      'leaves', coalesce((select sum(ev.leaves) from ev where ev.group_id = grp.id), 0),
      'days', coalesce((select jsonb_agg(jsonb_build_object('day', ev.day, 'joins', ev.joins, 'leaves', ev.leaves)
                                         order by ev.day)
                        from ev where ev.group_id = grp.id), '[]'::jsonb))
      order by grp.subject, grp.id), '[]'::jsonb)
  into v_groups
  from grp
  left join mem on mem.group_id = grp.id;

  return jsonb_build_object('from', p_from, 'to', p_to, 'timezone', v_tz, 'groups', v_groups);
end
$$;

-- c) permissões: todo membro pelo authenticated (o papel é conferido dentro)
revoke execute on function manywolf.wa_group_report(uuid, date, date, uuid[]) from public, anon;
grant execute on function manywolf.wa_group_report(uuid, date, date, uuid[]) to authenticated;

commit;
