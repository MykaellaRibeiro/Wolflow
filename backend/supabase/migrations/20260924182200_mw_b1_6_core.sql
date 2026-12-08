begin;

create table manywolf.contacts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text,
  first_name text,
  username text,
  phone text,
  email text,
  avatar_url text,
  last_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint contacts_id_workspace_key unique (id, workspace_id)
);
create index contacts_workspace_id_idx on manywolf.contacts (workspace_id);

create table manywolf.contact_channels (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  contact_id uuid not null,
  channel text not null,
  external_id text not null,
  created_at timestamptz not null default now(),
  constraint contact_channels_channel_check check (channel in ('instagram','whatsapp')),
  constraint contact_channels_external_key unique (workspace_id, channel, external_id),
  constraint contact_channels_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade
);
create index contact_channels_contact_idx on manywolf.contact_channels (contact_id);

create table manywolf.tags (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text not null,
  created_at timestamptz not null default now(),
  constraint tags_workspace_name_key unique (workspace_id, name),
  constraint tags_id_workspace_key unique (id, workspace_id)
);

create table manywolf.contact_tags (
  workspace_id uuid not null,
  contact_id uuid not null,
  tag_id uuid not null,
  created_at timestamptz not null default now(),
  constraint contact_tags_pkey primary key (contact_id, tag_id),
  constraint contact_tags_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade,
  constraint contact_tags_tag_fkey foreign key (tag_id, workspace_id)
    references manywolf.tags (id, workspace_id) on delete cascade
);
create index contact_tags_tag_idx on manywolf.contact_tags (tag_id);
create index contact_tags_workspace_idx on manywolf.contact_tags (workspace_id);

create table manywolf.custom_fields (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  key text not null,
  label text not null,
  field_type text not null default 'text',
  created_at timestamptz not null default now(),
  constraint custom_fields_type_check check (field_type in ('text','number','date','boolean')),
  constraint custom_fields_workspace_key_key unique (workspace_id, key),
  constraint custom_fields_id_workspace_key unique (id, workspace_id)
);

create table manywolf.contact_field_values (
  workspace_id uuid not null,
  contact_id uuid not null,
  field_id uuid not null,
  value jsonb,
  updated_at timestamptz not null default now(),
  constraint contact_field_values_pkey primary key (contact_id, field_id),
  constraint contact_field_values_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade,
  constraint contact_field_values_field_fkey foreign key (field_id, workspace_id)
    references manywolf.custom_fields (id, workspace_id) on delete cascade
);
create index contact_field_values_field_idx on manywolf.contact_field_values (field_id);
create index contact_field_values_workspace_idx on manywolf.contact_field_values (workspace_id);

create table manywolf.conversations (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  contact_id uuid not null,
  channel text not null,
  account_id uuid not null,
  last_inbound_at timestamptz,
  last_message_at timestamptz,
  last_message_preview text,
  unread_count int not null default 0,
  assigned_to uuid references auth.users(id) on delete set null,
  automation_paused boolean not null default false,
  status text not null default 'open',
  created_at timestamptz not null default now(),
  constraint conversations_channel_check check (channel in ('instagram','whatsapp')),
  constraint conversations_status_check check (status in ('open','closed')),
  constraint conversations_account_contact_key unique (account_id, contact_id),
  constraint conversations_id_workspace_key unique (id, workspace_id),
  constraint conversations_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade
);
create index conversations_workspace_last_idx on manywolf.conversations (workspace_id, last_message_at desc);
create index conversations_contact_idx on manywolf.conversations (contact_id);

create table manywolf.messages (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  conversation_id uuid not null,
  direction text not null,
  body text,
  attachments jsonb not null default '[]'::jsonb,
  status text not null,
  provider text,
  provider_message_id text,
  error_code text,
  error_message text,
  run_id uuid,
  broadcast_id uuid,
  sent_by uuid references auth.users(id) on delete set null,
  raw_payload jsonb,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  constraint messages_direction_check check (direction in ('inbound','outbound')),
  constraint messages_status_check check (status in ('pending','sending','sent','delivered','read','failed','received','deleted')),
  constraint messages_conversation_fkey foreign key (conversation_id, workspace_id)
    references manywolf.conversations (id, workspace_id) on delete cascade
);
create unique index messages_provider_message_key on manywolf.messages (provider, provider_message_id)
  where provider_message_id is not null;
create index messages_conversation_created_idx on manywolf.messages (conversation_id, created_at);
create index messages_workspace_idx on manywolf.messages (workspace_id);

create table manywolf.ig_comments (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  ig_account_id uuid not null,
  comment_id text not null,
  media_id text,
  parent_comment_id text,
  ad_id text,
  ad_title text,
  contact_id uuid,
  text text,
  commented_at timestamptz,
  private_reply_sent_at timestamptz,
  created_at timestamptz not null default now(),
  constraint ig_comments_comment_id_key unique (comment_id),
  constraint ig_comments_account_fkey foreign key (ig_account_id, workspace_id)
    references manywolf.ig_accounts (id, workspace_id) on delete cascade,
  constraint ig_comments_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete set null (contact_id)
);
create index ig_comments_workspace_idx on manywolf.ig_comments (workspace_id, commented_at desc);
create index ig_comments_account_media_idx on manywolf.ig_comments (ig_account_id, media_id);
create index ig_comments_contact_idx on manywolf.ig_comments (contact_id);

create table manywolf.webhook_events (
  id bigserial primary key,
  provider text not null,
  event_id text not null,
  payload jsonb not null,
  status text not null default 'pending',
  reason text,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  constraint webhook_events_status_check check (status in ('pending','processing','processed','failed','ignored')),
  constraint webhook_events_provider_event_key unique (provider, event_id)
);
create index webhook_events_status_idx on manywolf.webhook_events (status, received_at);

create table manywolf.jobs (
  id bigserial primary key,
  workspace_id uuid references manywolf.workspaces(id) on delete cascade,
  kind text not null,
  payload jsonb not null default '{}'::jsonb,
  dedupe_key text,
  status text not null default 'pending',
  attempts int not null default 0,
  max_attempts int not null default 5,
  next_run_at timestamptz not null default now(),
  locked_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint jobs_status_check check (status in ('pending','running','done','failed','dead')),
  constraint jobs_dedupe_key_key unique (dedupe_key)
);
create index jobs_pending_idx on manywolf.jobs (next_run_at) where status = 'pending';
create index jobs_workspace_idx on manywolf.jobs (workspace_id);

create table manywolf.notifications (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  kind text not null,
  body text not null,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index notifications_workspace_idx on manywolf.notifications (workspace_id, created_at desc);

create table manywolf.ig_rate_counters (
  ig_account_id uuid not null references manywolf.ig_accounts(id) on delete cascade,
  window_start timestamptz not null,
  count int not null default 0,
  constraint ig_rate_counters_pkey primary key (ig_account_id, window_start),
  constraint ig_rate_counters_count_check check (count >= 0)
);

alter table manywolf.contacts enable row level security;
alter table manywolf.contact_channels enable row level security;
alter table manywolf.tags enable row level security;
alter table manywolf.contact_tags enable row level security;
alter table manywolf.custom_fields enable row level security;
alter table manywolf.contact_field_values enable row level security;
alter table manywolf.conversations enable row level security;
alter table manywolf.messages enable row level security;
alter table manywolf.ig_comments enable row level security;
alter table manywolf.webhook_events enable row level security;
alter table manywolf.jobs enable row level security;
alter table manywolf.notifications enable row level security;
alter table manywolf.ig_rate_counters enable row level security;

create policy contacts_select_member on manywolf.contacts for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy contact_channels_select_member on manywolf.contact_channels for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy tags_select_member on manywolf.tags for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy contact_tags_select_member on manywolf.contact_tags for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy custom_fields_select_member on manywolf.custom_fields for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy contact_field_values_select_member on manywolf.contact_field_values for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy conversations_select_member on manywolf.conversations for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy messages_select_member on manywolf.messages for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy ig_comments_select_member on manywolf.ig_comments for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy notifications_select_member on manywolf.notifications for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids())
         and (user_id is null or user_id = auth.uid()));

grant select on manywolf.contacts, manywolf.contact_channels, manywolf.tags, manywolf.contact_tags,
  manywolf.custom_fields, manywolf.contact_field_values, manywolf.conversations,
  manywolf.ig_comments, manywolf.notifications to authenticated;
grant select (id, workspace_id, conversation_id, direction, body, attachments, status,
  error_message, sent_at, created_at, sent_by) on manywolf.messages to authenticated;

grant all on all tables in schema manywolf to service_role;
grant usage, select on all sequences in schema manywolf to service_role;

commit;
