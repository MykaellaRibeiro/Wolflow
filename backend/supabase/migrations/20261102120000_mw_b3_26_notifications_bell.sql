begin;

-- B3.26: sino de avisos do front. Regra do lançamento: marcar como lido vale para a equipe toda (read_at único na
-- linha); leitura individual por pessoa fica para depois do lançamento. O que muda:
-- a) notifications entra na publicação supabase_realtime (postgres_changes), autorizada pela RLS de SELECT que já
--    existe (membro do workspace; aviso do workspace, user_id nulo, ou o pessoal dele). REPLICA IDENTITY fica DEFAULT,
--    como conversations e messages na B3.2: a RLS não vale para DELETE, e com FULL o DELETE levaria a linha antiga a
--    assinante de outro workspace. Limitação conhecida (a mesma da B3.2): um DELETE em notifications chega a qualquer
--    autenticado que assine DELETE, só com o uuid do aviso, e só acontece em cascata, quando um workspace ou um
--    usuário é apagado. O front assina só INSERT e UPDATE, com o filtro workspace_id=eq.<id>;
-- b) mark_notifications_read(p_workspace_id, p_ids) e mark_all_notifications_read(p_workspace_id): qualquer membro
--    (admin, editor, agent, viewer) marca como lidos os avisos que ele pode ler no workspace; devolvem quantos passaram
--    a lidos (read_at nulo → now()). Nenhum grant de UPDATE na tabela: só estas RPCs (security definer) gravam, e só
--    authenticated executa.
-- A notify_workspace não muda: ela não cria outro aviso do mesmo kind enquanto houver um não lido de até 24 h; marcar
-- como lido libera o próximo.

-- guarda: a tabela e a RLS de SELECT da B1.6 (20260924182200), REPLICA IDENTITY DEFAULT, nenhum UPDATE (de tabela ou
-- de coluna) para authenticated nem anon, a publicação existe e não é FOR ALL TABLES, e as 2 RPCs ainda não existem
do $$
declare
  v_all boolean;
begin
  if has_any_column_privilege('authenticated', 'manywolf.notifications', 'UPDATE')
     or has_any_column_privilege('anon', 'manywolf.notifications', 'UPDATE') then
    raise exception 'authenticated ou anon tem UPDATE em notifications; nada foi aplicado.';
  end if;
  if (select c.relreplident from pg_catalog.pg_class c where c.oid = 'manywolf.notifications'::regclass) <> 'd'
     or not exists (select 1 from pg_catalog.pg_policies p
                    where p.schemaname = 'manywolf' and p.tablename = 'notifications'
                      and p.policyname = 'notifications_select_member' and p.cmd = 'SELECT')
     or (select count(*) from pg_catalog.pg_policies p where p.schemaname = 'manywolf' and p.tablename = 'notifications')
        <> 1
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('mark_notifications_read', 'mark_all_notifications_read')) then
    raise exception 'notifications não está como a B1.6 deixou (REPLICA IDENTITY DEFAULT e só a policy de SELECT) ou as RPCs da B3.26 já existem; nada foi aplicado.';
  end if;
  select p.puballtables into v_all from pg_catalog.pg_publication p where p.pubname = 'supabase_realtime';
  if not found then
    raise exception 'A publicação supabase_realtime não existe; nada foi aplicado.';
  end if;
  if v_all then
    raise exception 'A publicação supabase_realtime é FOR ALL TABLES; nada foi aplicado.';
  end if;
end
$$;

-- a) publicação do Realtime: só acrescenta se ainda não estiver nela
do $$
begin
  if not exists (select 1 from pg_catalog.pg_publication_tables t
                 where t.pubname = 'supabase_realtime' and t.schemaname = 'manywolf' and t.tablename = 'notifications') then
    alter publication supabase_realtime add table manywolf.notifications;
  end if;
end
$$;

-- b) marca como lidos os avisos escolhidos que o usuário pode ler no workspace (do workspace ou dele); ids de outro
-- workspace, pessoais de outro usuário, inexistentes ou já lidos são ignorados, sem erro. Devolve quantos passaram a
-- lidos (repetir devolve 0). Erros: P0002 → 22023
create function manywolf.mark_notifications_read(p_workspace_id uuid, p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_ids is null or cardinality(p_ids) not between 1 and 100 then
    raise exception 'Escolha de 1 a 100 avisos.' using errcode = '22023';
  end if;
  update manywolf.notifications n
  set read_at = now()
  where n.workspace_id = p_workspace_id and n.id = any (p_ids) and n.read_at is null
    and (n.user_id is null or n.user_id = auth.uid());
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- todos os não lidos que o usuário pode ler no workspace. Erros: P0002
create function manywolf.mark_all_notifications_read(p_workspace_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  update manywolf.notifications n
  set read_at = now()
  where n.workspace_id = p_workspace_id and n.read_at is null
    and (n.user_id is null or n.user_id = auth.uid());
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

revoke execute on function manywolf.mark_notifications_read(uuid, uuid[]) from public, anon, service_role;
revoke execute on function manywolf.mark_all_notifications_read(uuid) from public, anon, service_role;
grant execute on function manywolf.mark_notifications_read(uuid, uuid[]) to authenticated;
grant execute on function manywolf.mark_all_notifications_read(uuid) to authenticated;

commit;
