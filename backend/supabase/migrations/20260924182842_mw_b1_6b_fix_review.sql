begin;

-- conversations: conta validada por FK composta, por canal
alter table manywolf.conversations drop constraint conversations_account_contact_key;
alter table manywolf.conversations drop column account_id;
alter table manywolf.conversations add column ig_account_id uuid;
alter table manywolf.conversations add constraint conversations_ig_account_fkey
  foreign key (ig_account_id, workspace_id)
  references manywolf.ig_accounts (id, workspace_id) on delete cascade;
-- whatsapp entra no B4.1 com wa_account_id e esta check é substituída
alter table manywolf.conversations add constraint conversations_account_by_channel_check
  check (channel = 'instagram' and ig_account_id is not null);
create unique index conversations_ig_account_contact_key
  on manywolf.conversations (ig_account_id, contact_id) where ig_account_id is not null;

-- messages: provider obrigatório quando há provider_message_id
alter table manywolf.messages add constraint messages_provider_required_check
  check (provider_message_id is null or provider is not null);

-- índices nas FKs para auth.users
create index conversations_assigned_to_idx on manywolf.conversations (assigned_to);
create index messages_sent_by_idx on manywolf.messages (sent_by);
create index notifications_user_id_idx on manywolf.notifications (user_id);

commit;
