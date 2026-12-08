begin;

create schema if not exists manywolf;
grant usage on schema manywolf to authenticated, service_role;

create table manywolf.workspaces (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  timezone text not null default 'America/Recife',
  created_at timestamptz not null default now()
);

create table manywolf.memberships (
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null,
  created_at timestamptz not null default now(),
  constraint memberships_role_check check (role in ('admin','editor','agent','viewer')),
  constraint memberships_workspace_user_key unique (workspace_id, user_id)
);
create index memberships_user_id_idx on manywolf.memberships (user_id);

create function manywolf.current_workspace_ids()
returns setof uuid language sql stable security definer set search_path = ''
as $$ select m.workspace_id from manywolf.memberships m where m.user_id = auth.uid() $$;

create function manywolf.has_role(p_workspace_id uuid, p_roles text[])
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from manywolf.memberships m
       where m.workspace_id = p_workspace_id and m.user_id = auth.uid() and m.role = any (p_roles)) $$;

revoke execute on function manywolf.current_workspace_ids() from public, anon;
revoke execute on function manywolf.has_role(uuid, text[]) from public, anon;
grant execute on function manywolf.current_workspace_ids() to authenticated, service_role;
grant execute on function manywolf.has_role(uuid, text[]) to authenticated, service_role;

alter table manywolf.workspaces enable row level security;
alter table manywolf.memberships enable row level security;

create policy workspaces_select_member on manywolf.workspaces for select to authenticated
  using (id in (select manywolf.current_workspace_ids()));
create policy memberships_select_member on manywolf.memberships for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

grant select on manywolf.workspaces, manywolf.memberships to authenticated;
grant all on manywolf.workspaces, manywolf.memberships to service_role;

commit;
