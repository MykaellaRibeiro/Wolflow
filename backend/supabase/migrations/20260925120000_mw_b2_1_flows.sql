begin;

create table manywolf.flows (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text not null,
  status text not null default 'draft',
  active_version_id uuid,
  draft_graph jsonb not null default '{"nodes":[],"edges":[]}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  archived_at timestamptz,
  constraint flows_status_check check (status in ('draft','active','paused','archived')),
  constraint flows_id_workspace_key unique (id, workspace_id)
);
create index flows_workspace_idx on manywolf.flows (workspace_id, updated_at desc);
create index flows_created_by_idx on manywolf.flows (created_by);

-- versão publicada: imutável
create table manywolf.flow_versions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  flow_id uuid not null,
  version int not null,
  graph jsonb not null,
  published_by uuid references auth.users(id) on delete set null,
  published_at timestamptz not null default now(),
  constraint flow_versions_flow_version_key unique (flow_id, version),
  constraint flow_versions_id_workspace_key unique (id, workspace_id),
  constraint flow_versions_flow_fkey foreign key (flow_id, workspace_id)
    references manywolf.flows (id, workspace_id) on delete cascade
);
create index flow_versions_workspace_idx on manywolf.flow_versions (workspace_id);
create index flow_versions_published_by_idx on manywolf.flow_versions (published_by);

alter table manywolf.flows add constraint flows_active_version_fkey
  foreign key (active_version_id, workspace_id)
  references manywolf.flow_versions (id, workspace_id);
create index flows_active_version_idx on manywolf.flows (active_version_id);

create function manywolf.flow_versions_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'flow_versions é imutável: publique uma versão nova';
end
$$;

create trigger flow_versions_no_update
  before update on manywolf.flow_versions
  for each row execute function manywolf.flow_versions_immutable();

-- gatilhos da versão; no publish os antigos viram active = false (nunca apagados)
create table manywolf.flow_triggers (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  flow_id uuid not null,
  flow_version_id uuid not null,
  kind text not null,
  ig_account_id uuid not null,
  media_id text,
  keywords text[] not null default '{}',
  match_mode text not null default 'any',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint flow_triggers_kind_check check (kind in ('ig_comment','ig_dm_keyword','ig_story_reply','ig_story_mention','ig_ref_link')),
  constraint flow_triggers_match_mode_check check (match_mode in ('contains','exact','any')),
  constraint flow_triggers_id_workspace_key unique (id, workspace_id),
  constraint flow_triggers_flow_fkey foreign key (flow_id, workspace_id)
    references manywolf.flows (id, workspace_id) on delete cascade,
  constraint flow_triggers_version_fkey foreign key (flow_version_id, workspace_id)
    references manywolf.flow_versions (id, workspace_id) on delete cascade,
  constraint flow_triggers_account_fkey foreign key (ig_account_id, workspace_id)
    references manywolf.ig_accounts (id, workspace_id) on delete cascade
);
create index flow_triggers_active_idx on manywolf.flow_triggers (ig_account_id, kind) where active;
create index flow_triggers_flow_idx on manywolf.flow_triggers (flow_id);
create index flow_triggers_version_idx on manywolf.flow_triggers (flow_version_id);
create index flow_triggers_workspace_idx on manywolf.flow_triggers (workspace_id);

-- execução por contato: unique (trigger_id, source_ref) impede DM duplicada
create table manywolf.flow_runs (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  flow_version_id uuid not null,
  trigger_id uuid not null,
  contact_id uuid not null,
  source_ref text not null,
  status text not null default 'running',
  current_node_id text,
  next_run_at timestamptz,
  waiting_until timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  finished_at timestamptz,
  constraint flow_runs_status_check check (status in ('running','waiting_input','waiting_delay','completed',
    'failed','ended_window_closed','skipped_paused','expired')),
  constraint flow_runs_trigger_source_key unique (trigger_id, source_ref),
  constraint flow_runs_id_workspace_key unique (id, workspace_id),
  constraint flow_runs_version_fkey foreign key (flow_version_id, workspace_id)
    references manywolf.flow_versions (id, workspace_id) on delete cascade,
  constraint flow_runs_trigger_fkey foreign key (trigger_id, workspace_id)
    references manywolf.flow_triggers (id, workspace_id) on delete cascade,
  constraint flow_runs_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade
);
create index flow_runs_waiting_contact_idx on manywolf.flow_runs (workspace_id, contact_id)
  where status in ('waiting_input','waiting_delay');
create index flow_runs_next_run_idx on manywolf.flow_runs (next_run_at) where status = 'waiting_delay';
create index flow_runs_version_idx on manywolf.flow_runs (flow_version_id);
create index flow_runs_contact_idx on manywolf.flow_runs (contact_id);

create table manywolf.flow_run_steps (
  id bigserial primary key,
  workspace_id uuid not null,
  run_id uuid not null,
  node_id text not null,
  status text not null,
  error_message text,
  created_at timestamptz not null default now(),
  constraint flow_run_steps_status_check check (status in ('entered','completed','failed','skipped')),
  constraint flow_run_steps_run_fkey foreign key (run_id, workspace_id)
    references manywolf.flow_runs (id, workspace_id) on delete cascade
);
create index flow_run_steps_run_idx on manywolf.flow_run_steps (run_id, created_at);
create index flow_run_steps_workspace_idx on manywolf.flow_run_steps (workspace_id);

alter table manywolf.flows enable row level security;
alter table manywolf.flow_versions enable row level security;
alter table manywolf.flow_triggers enable row level security;
alter table manywolf.flow_runs enable row level security;
alter table manywolf.flow_run_steps enable row level security;

create policy flows_select_member on manywolf.flows for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy flow_versions_select_member on manywolf.flow_versions for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy flow_triggers_select_member on manywolf.flow_triggers for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy flow_runs_select_member on manywolf.flow_runs for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy flow_run_steps_select_member on manywolf.flow_run_steps for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

grant select on manywolf.flows, manywolf.flow_versions, manywolf.flow_triggers,
  manywolf.flow_runs, manywolf.flow_run_steps to authenticated;
grant all on manywolf.flows, manywolf.flow_versions, manywolf.flow_triggers,
  manywolf.flow_runs, manywolf.flow_run_steps to service_role;
grant usage, select on all sequences in schema manywolf to service_role;

commit;
