begin;

-- 1. imutável, exceto desvincular quem publicou (exclusão de usuário)
create or replace function manywolf.flow_versions_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.published_by is null
     and old.published_by is not null
     and (to_jsonb(new) - 'published_by') = (to_jsonb(old) - 'published_by') then
    return new;
  end if;
  raise exception 'flow_versions é imutável: publique uma versão nova';
end
$$;

-- 2a. versão identificada também pelo fluxo
alter table manywolf.flow_versions
  add constraint flow_versions_id_flow_workspace_key unique (id, flow_id, workspace_id);

-- 2b. versão ativa pertence ao próprio fluxo
alter table manywolf.flows drop constraint flows_active_version_fkey;
alter table manywolf.flows add constraint flows_active_version_fkey
  foreign key (active_version_id, id, workspace_id)
  references manywolf.flow_versions (id, flow_id, workspace_id);

-- 2c. gatilho aponta para versão do mesmo fluxo
alter table manywolf.flow_triggers drop constraint flow_triggers_version_fkey;
alter table manywolf.flow_triggers add constraint flow_triggers_version_fkey
  foreign key (flow_version_id, flow_id, workspace_id)
  references manywolf.flow_versions (id, flow_id, workspace_id) on delete cascade;

-- 2d. run usa exatamente a versão do gatilho
alter table manywolf.flow_triggers
  add constraint flow_triggers_id_version_workspace_key unique (id, flow_version_id, workspace_id);
alter table manywolf.flow_runs drop constraint flow_runs_trigger_fkey;
alter table manywolf.flow_runs add constraint flow_runs_trigger_fkey
  foreign key (trigger_id, flow_version_id, workspace_id)
  references manywolf.flow_triggers (id, flow_version_id, workspace_id) on delete cascade;

-- 3 e 4. índices completos
create index flow_runs_workspace_created_idx on manywolf.flow_runs (workspace_id, created_at desc);
create index flow_triggers_account_idx on manywolf.flow_triggers (ig_account_id, workspace_id);

commit;
