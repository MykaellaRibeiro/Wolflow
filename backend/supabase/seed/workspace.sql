with ws as (
  insert into manywolf.workspaces (name) values ('Wolf Gestão') returning id
)
insert into manywolf.memberships (workspace_id, user_id, role)
select ws.id, u.id, 'admin'
from ws join auth.users u on lower(u.email) = 'conta-teste-b@example.com';
