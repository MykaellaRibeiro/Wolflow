begin;

create table manywolf.ig_accounts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  ig_user_id text not null,
  username text,
  name text,
  profile_picture_url text,
  account_type text,
  vault_secret_id uuid,
  token_expires_at timestamptz,
  status text not null default 'connected',
  webhook_subscribed boolean not null default false,
  connected_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint ig_accounts_ig_user_id_key unique (ig_user_id),
  constraint ig_accounts_id_workspace_key unique (id, workspace_id),
  constraint ig_accounts_status_check check (status in ('connected','needs_reconnect','disconnected'))
);
create index ig_accounts_workspace_id_idx on manywolf.ig_accounts (workspace_id);

create table manywolf.ig_media (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  ig_account_id uuid not null,
  media_id text not null,
  media_type text,
  caption text,
  media_url text,
  thumbnail_url text,
  permalink text,
  posted_at timestamptz,
  synced_at timestamptz not null default now(),
  constraint ig_media_media_id_key unique (media_id),
  constraint ig_media_account_fkey foreign key (ig_account_id, workspace_id)
    references manywolf.ig_accounts (id, workspace_id) on delete cascade
);
create index ig_media_account_idx on manywolf.ig_media (ig_account_id, posted_at desc);
create index ig_media_workspace_id_idx on manywolf.ig_media (workspace_id);

alter table manywolf.ig_accounts enable row level security;
alter table manywolf.ig_media enable row level security;

create policy ig_accounts_select_member on manywolf.ig_accounts for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy ig_media_select_member on manywolf.ig_media for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));

grant select (id, workspace_id, username, name, profile_picture_url, account_type, status,
  webhook_subscribed, token_expires_at, connected_at) on manywolf.ig_accounts to authenticated;
grant select on manywolf.ig_media to authenticated;
grant all on manywolf.ig_accounts, manywolf.ig_media to service_role;

commit;
