begin;

-- B9: campanha de grupo e enquete (06-PLANO B9; 01-PRD R8a, R8b e R9; 03-FLUXO §8; 05-BACKEND "Novo na v1"; plano da
-- B9 de 21/10 com as decisões da dona).
-- - Enquete no disparo: wa_group_broadcasts ganha poll_question, poll_options e poll_multi; parte nova poll em
--   wa_group_broadcast_sends; o claim devolve a enquete (poll: question, options, multi) e o mw-wa-worker a envia pelo
--   sendPoll da Evolution 2.3.7 (2 a 10 opções, o limite dela). Com "Marcar todos", a enquete ganha a parte text
--   "@all" logo depois (a mesma regra do áudio sem texto). A enquete no disparo avulso fica para a B9b.
-- - wa_group_campaigns e wa_group_campaign_steps (RLS de leitura para o membro; escrita só pelas RPCs):
--   wa_group_campaign_save, _schedule, _control e _report. Status da campanha: draft, scheduled, running, paused, done e
--   canceled; da etapa: pending, sent, partial, failed e skipped. Etapa com disparo criado fica travada.
-- - Cron mw-wa-campaigns (1 min, só SQL): cria UM disparo por etapa com send_at até agora + 2 min, com scheduled_at =
--   send_at, sem a regra "2 min a 60 dias" da create e sem contar no limite de 20 vivos; etapa vencida há mais de 60
--   min sem disparo vira skipped; etapa com disparo terminado ganha o status pelos grupos; campanha sem etapa pendente
--   vai a done. O envio segue o mw-wa-worker de hoje (mesmo ritmo e as mesmas garantias contra duplicata).
-- - Disparo de campanha fora do avulso: list_wa_group_broadcasts não mostra; update, pause, resume e cancel avulsos
--   recusam com 22023.
-- - Votos da enquete: não lidos na v1 (decisão da dona); o relatório devolve votos null e leitura "nao_suportada".
-- Ordem única de travas: campanha (trava 0) → workspace (advisory) → conta → disparo → envios → grupos. Nenhum caminho
-- do worker trava a campanha.

-- a) guarda: as 6 funções alteradas numa versão só, com o corpo de antes (md5 de pg_get_functiondef com CRLF em LF);
-- nada da B9 existe; publicação como a B4.2e3 espera
do $$
declare
  v_all boolean;
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('claim_wa_group_send', 'list_wa_group_broadcasts', 'update_wa_group_broadcast',
          'pause_wa_group_broadcast', 'resume_wa_group_broadcast', 'cancel_wa_group_broadcast')) <> 6
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and (p.proname, md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))) not in (
                    ('claim_wa_group_send', '68313580e01db0927c616f324f394234'),
                    ('list_wa_group_broadcasts', 'b44e705acd8be1c03362db1ee55ea3e0'),
                    ('update_wa_group_broadcast', 'ffea93b054d0f5b82be7b840f26bd488'),
                    ('pause_wa_group_broadcast', '4136904371a70ffc27827513b4eba1d6'),
                    ('resume_wa_group_broadcast', '8d2097af1e1cb5e9b3c379a60a3b117b'),
                    ('cancel_wa_group_broadcast', '3ef2234fe765caca93c5d97b2006027a'))
                  and p.proname in ('claim_wa_group_send', 'list_wa_group_broadcasts', 'update_wa_group_broadcast',
                    'pause_wa_group_broadcast', 'resume_wa_group_broadcast', 'cancel_wa_group_broadcast'))
     or exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
                where n.nspname = 'manywolf' and c.relname in ('wa_group_campaigns', 'wa_group_campaign_steps'))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_schedule', 'wa_group_campaign_control',
                    'wa_group_campaign_report', 'run_wa_group_campaigns', 'wa_group_step_parts',
                    'wa_group_poll_problem', 'is_wa_group_campaign_broadcast'))
     or exists (select 1 from information_schema.columns c
                where c.table_schema = 'manywolf' and c.table_name = 'wa_group_broadcasts'
                  and c.column_name in ('poll_question', 'poll_options', 'poll_multi'))
     or exists (select 1 from cron.job j where j.jobname = 'mw-wa-campaigns') then
    raise exception 'A B9 já foi aplicada, ou as funções do disparo em grupo não estão como a B2 deixou; nada foi aplicado.';
  end if;
  select p.puballtables into v_all from pg_catalog.pg_publication p where p.pubname = 'supabase_realtime';
  if not found or v_all then
    raise exception 'A publicação supabase_realtime não existe ou é FOR ALL TABLES; nada foi aplicado.';
  end if;
end
$$;

-- b) enquete no disparo: pergunta e opções juntas, sem texto nem mídia; parte poll
alter table manywolf.wa_group_broadcasts
  add column poll_question text,
  add column poll_options text[],
  add column poll_multi boolean not null default false,
  drop constraint wa_group_broadcasts_content_check,
  add constraint wa_group_broadcasts_content_check
    check (text is not null or media_asset_id is not null or poll_question is not null),
  add constraint wa_group_broadcasts_poll_check check (
    (poll_question is null) = (poll_options is null)
    and (poll_question is null or (char_length(poll_question) between 1 and 255
      and cardinality(poll_options) between 2 and 10 and text is null and media_asset_id is null)));
grant select (poll_question, poll_options, poll_multi) on manywolf.wa_group_broadcasts to authenticated;
alter table manywolf.wa_group_broadcast_sends
  drop constraint wa_group_broadcast_sends_part_check,
  add constraint wa_group_broadcast_sends_part_check check (part in ('text', 'media', 'poll'));

-- c) campanha e etapas
create table manywolf.wa_group_campaigns (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  wa_account_id uuid not null,
  name text not null,
  group_ids uuid[] not null,
  status text not null default 'draft',
  draft_revision int not null default 1,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_group_campaigns_account_fkey foreign key (wa_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete cascade,
  constraint wa_group_campaigns_id_workspace_key unique (id, workspace_id),
  constraint wa_group_campaigns_status_check
    check (status in ('draft', 'scheduled', 'running', 'paused', 'done', 'canceled')),
  constraint wa_group_campaigns_name_check check (char_length(name) between 1 and 120 and btrim(name) <> ''),
  constraint wa_group_campaigns_groups_check check (cardinality(group_ids) between 1 and 50),
  constraint wa_group_campaigns_revision_check check (draft_revision >= 1)
);
create index wa_group_campaigns_workspace_idx on manywolf.wa_group_campaigns (workspace_id, created_at desc);
create index wa_group_campaigns_status_idx on manywolf.wa_group_campaigns (status);

create table manywolf.wa_group_campaign_steps (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  campaign_id uuid not null,
  send_at timestamptz not null,
  kind text not null,
  body text,
  media_asset_id uuid,
  poll_question text,
  poll_options text[],
  poll_multi boolean not null default false,
  mention_all boolean not null default false,
  broadcast_id uuid references manywolf.wa_group_broadcasts (id) on delete set null,
  status text not null default 'pending',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_group_campaign_steps_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.wa_group_campaigns (id, workspace_id) on delete cascade,
  constraint wa_group_campaign_steps_broadcast_key unique (broadcast_id),
  constraint wa_group_campaign_steps_kind_check check (kind in ('text', 'image', 'video', 'audio', 'poll')),
  constraint wa_group_campaign_steps_status_check check (status in ('pending', 'sent', 'partial', 'failed', 'skipped')),
  constraint wa_group_campaign_steps_content_check check (
    case kind
      when 'text' then body is not null and char_length(body) between 1 and 4096 and media_asset_id is null
        and poll_question is null and poll_options is null
      when 'poll' then poll_question is not null and char_length(poll_question) between 1 and 255
        and cardinality(poll_options) between 2 and 10 and body is null and media_asset_id is null
      when 'audio' then media_asset_id is not null and (body is null or char_length(body) <= 4096)
        and poll_question is null and poll_options is null
      else media_asset_id is not null and (body is null or char_length(body) <= 1024) and poll_question is null
        and poll_options is null
    end)
);
create index wa_group_campaign_steps_due_idx on manywolf.wa_group_campaign_steps (send_at)
  where status = 'pending' and broadcast_id is null;
create index wa_group_campaign_steps_campaign_idx on manywolf.wa_group_campaign_steps (campaign_id, send_at);

-- d) leitura pelo membro; escrita só pelas RPCs (nenhuma coluna oculta: o Realtime leva todas)
alter table manywolf.wa_group_campaigns enable row level security;
alter table manywolf.wa_group_campaign_steps enable row level security;
create policy wa_group_campaigns_select_member on manywolf.wa_group_campaigns for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
create policy wa_group_campaign_steps_select_member on manywolf.wa_group_campaign_steps for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
revoke all on manywolf.wa_group_campaigns, manywolf.wa_group_campaign_steps from public, anon, authenticated,
  service_role;
grant select on manywolf.wa_group_campaigns, manywolf.wa_group_campaign_steps to authenticated;

-- e) internas: disparo de campanha; partes de uma etapa (a mesma regra da create, mais a enquete); problema da enquete
create function manywolf.is_wa_group_campaign_broadcast(p_broadcast_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from manywolf.wa_group_campaign_steps st where st.broadcast_id = p_broadcast_id)
$$;

create function manywolf.wa_group_step_parts(p_kind text, p_has_text boolean, p_mention_all boolean)
returns text[]
language sql
immutable
set search_path = ''
as $$
  select case p_kind
    when 'text' then array['text']
    when 'audio' then case when p_has_text or p_mention_all then array['media', 'text'] else array['media'] end
    when 'poll' then case when p_mention_all then array['poll', 'text'] else array['poll'] end
    else array['media']
  end
$$;

-- nulo quando a enquete serve: pergunta de 1 a 255; de 2 a 10 opções (o limite da Evolution 2.3.7), cada uma de 1 a
-- 100 caracteres e sem repetir
create function manywolf.wa_group_poll_problem(p_question text, p_options text[])
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_question is null or btrim(p_question) = '' or char_length(p_question) > 255 then 'question'
    when p_options is null or cardinality(p_options) not between 2 and 10 then 'options'
    when exists (select 1 from unnest(p_options) o where o is null or btrim(o) = '' or char_length(o) > 100) then 'option'
    when (select count(distinct btrim(o)) from unnest(p_options) o) <> cardinality(p_options) then 'repeated'
  end
$$;

-- f) salvar (admin e editor). p_campaign_id nulo cria (workspace_id no payload). Payload: name, wa_account_id,
-- group_ids e steps [{id?, send_at, kind, body, media_asset_id, poll_question, poll_options, poll_multi,
-- mention_all}]. A lista de etapas é a lista inteira: etapa travada (com disparo ou fora de pending) tem de vir igual;
-- as outras são refeitas com o id dado (de uma etapa desta campanha) ou um novo. Em campanha agendada, rodando ou
-- pausada, etapa nova ou editável precisa de send_at a partir de agora + 2 min; o número só muda em rascunho.
-- Erros: P0002 → 42501 → PT409 → 22023. Devolve {campaign_id, draft_revision}
create function manywolf.wa_group_campaign_save(p_campaign_id uuid, p_payload jsonb, p_draft_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_steps constant int := 30;
  v_ws uuid;
  v_status text := 'draft';
  v_rev int;
  v_acc uuid;
  v_old_acc uuid;
  v_name text;
  v_groups uuid[];
  v_id uuid;
  v_x jsonb;
  v_step record;
  v_send_at timestamptz;
  v_kind text;
  v_body text;
  v_asset uuid;
  v_question text;
  v_options text[];
  v_multi boolean;
  v_mention boolean;
  v_type text;
  v_keep uuid[] := '{}';
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if p_campaign_id is null then
    begin
      v_ws := (p_payload->>'workspace_id')::uuid;
    exception when others then
      v_ws := null;
    end;
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if not manywolf.has_role(v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
  else
    select c.workspace_id into v_ws from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if not manywolf.has_role(v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
    -- trava 0: campanha
    select c.status, c.draft_revision, c.wa_account_id into v_status, v_rev, v_old_acc
    from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws for update;
    if v_rev is distinct from p_draft_revision then
      raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
    end if;
    if v_status in ('done', 'canceled') then
      raise exception 'A campanha já terminou e não pode ser editada.' using errcode = '22023';
    end if;
  end if;

  begin
    v_acc := (p_payload->>'wa_account_id')::uuid;
  exception when others then
    v_acc := null;
  end;
  if v_acc is null or not exists (select 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws
                                    and a.provider = 'evolution' and a.removed_at is null) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if v_status <> 'draft' and v_acc is distinct from v_old_acc then
    raise exception 'O número só pode ser trocado em rascunho.' using errcode = '22023';
  end if;
  v_name := p_payload->>'name';
  if v_name is null or btrim(v_name) = '' or char_length(v_name) > 120 then
    raise exception 'O nome precisa ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_payload->'group_ids') is distinct from 'array' then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  begin
    select coalesce(array_agg(x::uuid order by o), '{}') into v_groups
    from jsonb_array_elements_text(p_payload->'group_ids') with ordinality g(x, o);
  exception when others then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end;
  if exists (select 1 from unnest(v_groups) gid
             where gid is null or not exists (select 1 from manywolf.wa_groups g
               where g.id = gid and g.wa_account_id = v_acc and g.workspace_id = v_ws)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if cardinality(v_groups) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(v_groups) gid) <> cardinality(v_groups) then
    raise exception 'Grupo repetido na campanha.' using errcode = '22023';
  end if;
  if jsonb_typeof(coalesce(p_payload->'steps', '[]'::jsonb)) <> 'array' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_payload->'steps', '[]'::jsonb)) > c_max_steps then
    raise exception 'A campanha pode ter até 30 mensagens.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x
             where x->>'id' is not null group by x->>'id' having count(*) > 1) then
    raise exception 'Mensagem repetida na campanha.' using errcode = '22023';
  end if;

  if p_campaign_id is null then
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, created_by)
    values (v_ws, v_acc, v_name, v_groups, auth.uid())
    returning id, draft_revision into v_id, v_rev;
  else
    v_id := p_campaign_id;
    update manywolf.wa_group_campaigns c
    set wa_account_id = v_acc, name = v_name, group_ids = v_groups, draft_revision = c.draft_revision + 1,
        updated_at = now()
    where c.id = v_id and c.workspace_id = v_ws
    returning c.draft_revision into v_rev;
  end if;

  -- etapas travadas: têm de vir iguais
  for v_step in
    select st.* from manywolf.wa_group_campaign_steps st
    where st.campaign_id = v_id and st.workspace_id = v_ws and (st.broadcast_id is not null or st.status <> 'pending')
    for update
  loop
    select x into v_x from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x
    where x->>'id' = v_step.id::text;
    if v_x is null
       or (v_x->>'send_at')::timestamptz is distinct from v_step.send_at
       or v_x->>'kind' is distinct from v_step.kind
       or nullif(v_x->>'body', '') is distinct from v_step.body
       or (v_x->>'media_asset_id')::uuid is distinct from v_step.media_asset_id
       or v_x->>'poll_question' is distinct from v_step.poll_question
       or (case when jsonb_typeof(v_x->'poll_options') = 'array'
             then array(select jsonb_array_elements_text(v_x->'poll_options')) end) is distinct from v_step.poll_options
       or coalesce((v_x->>'poll_multi')::boolean, false) is distinct from v_step.poll_multi
       or coalesce((v_x->>'mention_all')::boolean, false) is distinct from v_step.mention_all then
      raise exception 'Mensagem já enviada não pode ser editada.' using errcode = '22023';
    end if;
    v_keep := v_keep || v_step.id;
  end loop;
  -- as outras são refeitas
  delete from manywolf.wa_group_campaign_steps st
  where st.campaign_id = v_id and st.workspace_id = v_ws and st.broadcast_id is null and st.status = 'pending'
    and not (st.id = any (v_keep));
  for v_x in select x from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x loop
    if jsonb_typeof(v_x) <> 'object' then
      raise exception 'Campanha fora do formato.' using errcode = '22023';
    end if;
    continue when v_x->>'id' is not null and v_x->>'id' = any (v_keep::text[]);
    begin
      v_send_at := (v_x->>'send_at')::timestamptz;
      v_asset := (v_x->>'media_asset_id')::uuid;
    exception when others then
      raise exception 'Informe o dia e o horário de cada mensagem.' using errcode = '22023';
    end;
    if v_send_at is null then
      raise exception 'Informe o dia e o horário de cada mensagem.' using errcode = '22023';
    end if;
    if v_status <> 'draft' and v_send_at < now() + interval '2 minutes' then
      raise exception 'Horário já passou.' using errcode = '22023';
    end if;
    v_kind := v_x->>'kind';
    if v_kind is null or v_kind not in ('text', 'image', 'video', 'audio', 'poll') then
      raise exception 'Tipo de mensagem inválido.' using errcode = '22023';
    end if;
    v_body := case when btrim(coalesce(v_x->>'body', '')) = '' then null else v_x->>'body' end;
    v_mention := coalesce((v_x->>'mention_all')::boolean, false);
    v_multi := coalesce((v_x->>'poll_multi')::boolean, false);
    v_question := null;
    v_options := null;
    if v_kind = 'text' then
      if v_body is null or char_length(v_body) > 4096 then
        raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
      end if;
      if v_mention and strpos(v_body, '@all') = 0 and char_length(v_body) > 4091 then
        raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
          using errcode = '22023';
      end if;
      v_asset := null;
    elsif v_kind = 'poll' then
      v_question := v_x->>'poll_question';
      if jsonb_typeof(v_x->'poll_options') = 'array' then
        v_options := array(select jsonb_array_elements_text(v_x->'poll_options'));
      end if;
      if manywolf.wa_group_poll_problem(v_question, v_options) is not null then
        raise exception 'A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.'
          using errcode = '22023';
      end if;
      v_body := null;
      v_asset := null;
    else
      if v_asset is null then
        raise exception 'Escolha o arquivo da mensagem.' using errcode = '22023';
      end if;
      if not exists (select 1 from manywolf.flow_assets a where a.id = v_asset and a.workspace_id = v_ws) then
        raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
      end if;
      v_type := manywolf.wa_group_media_check(v_ws, v_asset, v_body);
      if v_type is distinct from v_kind then
        raise exception 'O arquivo não combina com o tipo da mensagem.' using errcode = '22023';
      end if;
      if v_mention and v_body is not null and strpos(v_body, '@all') = 0 and v_kind <> 'audio'
         and char_length(v_body) > 1019 then
        raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
          'acrescenta " @all" no fim).' using errcode = '22023';
      end if;
      if v_kind = 'audio' and v_body is not null and v_mention and strpos(v_body, '@all') = 0
         and char_length(v_body) > 4091 then
        raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
          using errcode = '22023';
      end if;
    end if;
    if v_x->>'id' is not null and exists (select 1 from manywolf.wa_group_campaign_steps st
                                          where st.id::text = v_x->>'id') then
      raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
    end if;
    begin
      insert into manywolf.wa_group_campaign_steps (id, workspace_id, campaign_id, send_at, kind, body, media_asset_id,
        poll_question, poll_options, poll_multi, mention_all)
      values (coalesce((v_x->>'id')::uuid, gen_random_uuid()), v_ws, v_id, v_send_at, v_kind, v_body, v_asset,
        v_question, v_options, v_multi, v_mention);
    exception when invalid_text_representation then
      raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
    end;
  end loop;
  return jsonb_build_object('campaign_id', v_id, 'draft_revision', v_rev);
end
$$;

-- g) agendar (admin e editor): rascunho → scheduled. Agendada repetida devolve scheduled. Número conectado; pelo menos
-- 1 grupo e 1 mensagem; nenhuma etapa antes de agora + 2 min. Devolve {status, draft_revision}
create function manywolf.wa_group_campaign_schedule(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_status text;
  v_rev int;
  v_acc uuid;
  v_groups uuid[];
begin
  select c.workspace_id into v_ws from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 0: campanha
  select c.status, c.draft_revision, c.wa_account_id, c.group_ids into v_status, v_rev, v_acc, v_groups
  from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws for update;
  if v_status = 'scheduled' then
    return jsonb_build_object('status', 'scheduled', 'draft_revision', v_rev);
  end if;
  if v_status <> 'draft' then
    raise exception 'Só dá para agendar campanha em rascunho.' using errcode = '22023';
  end if;
  if not exists (select 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws
                   and a.status = 'connected' and a.phone is not null and a.removed_at is null) then
    raise exception 'Conecte o número antes de agendar o disparo.' using errcode = '22023';
  end if;
  if cardinality(v_groups) = 0 or not exists (select 1 from manywolf.wa_group_campaign_steps st
                                              where st.campaign_id = p_campaign_id and st.workspace_id = v_ws) then
    raise exception 'Escolha pelo menos um grupo e uma mensagem.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_group_campaign_steps st
             where st.campaign_id = p_campaign_id and st.workspace_id = v_ws
               and st.send_at < now() + interval '2 minutes') then
    raise exception 'Horário já passou.' using errcode = '22023';
  end if;
  update manywolf.wa_group_campaigns c
  set status = 'scheduled', draft_revision = c.draft_revision + 1, updated_at = now()
  where c.id = p_campaign_id and c.workspace_id = v_ws
  returning c.draft_revision into v_rev;
  return jsonb_build_object('status', 'scheduled', 'draft_revision', v_rev);
end
$$;

-- h) pausar, retomar e cancelar a campanha inteira (admin e editor). pause: scheduled ou running → paused, e os
-- disparos vivos dela (scheduled ou sending) → paused (user); repetido devolve paused. resume: com a campanha pausada,
-- ou com algum disparo dela pausado pelo sistema, os disparos pausados voltam pelas regras do resume avulso (número
-- conectado e o mesmo) e a campanha volta a running (alguma etapa já executada) ou scheduled. cancel: etapas sem
-- disparo viram skipped e os disparos vivos dela, canceled (os grupos pending, canceled; o que está saindo termina);
-- repetido devolve canceled. Terminada (done): 22023. Devolve {status, draft_revision}
create function manywolf.wa_group_campaign_control(p_campaign_id uuid, p_action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
  v_rev int;
  v_acc_status text;
  v_phone text;
  v_new text;
  v_b record;
begin
  select c.workspace_id, c.wa_account_id into v_ws, v_acc from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if p_action is null or p_action not in ('pause', 'resume', 'cancel') then
    raise exception 'Ação inválida.' using errcode = '22023';
  end if;
  -- trava 0: campanha
  select c.status, c.draft_revision into v_status, v_rev
  from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws for update;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_acc_status, v_phone from manywolf.wa_accounts a
  where a.id = v_acc and a.workspace_id = v_ws and a.removed_at is null for update;

  if p_action = 'pause' then
    if v_status = 'paused' then
      return jsonb_build_object('status', 'paused', 'draft_revision', v_rev);
    end if;
    if v_status not in ('scheduled', 'running') then
      raise exception 'Só dá para pausar campanha agendada ou rodando.' using errcode = '22023';
    end if;
    -- trava 3: disparos da campanha
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'user', updated_at = now()
    where b.workspace_id = v_ws and b.status in ('scheduled', 'sending')
      and b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st
                   where st.campaign_id = p_campaign_id and st.workspace_id = v_ws);
    v_new := 'paused';
  elsif p_action = 'resume' then
    if v_status not in ('paused', 'scheduled', 'running')
       or (v_status <> 'paused' and not exists (
             select 1 from manywolf.wa_group_broadcasts b join manywolf.wa_group_campaign_steps st on st.broadcast_id = b.id
             where st.campaign_id = p_campaign_id and st.workspace_id = v_ws and b.status = 'paused')) then
      raise exception 'A campanha não está pausada.' using errcode = '22023';
    end if;
    -- trava 3: disparos da campanha (as regras do resume avulso)
    for v_b in
      select b.id, b.sender_phone, b.started_at, b.scheduled_at from manywolf.wa_group_broadcasts b
      where b.workspace_id = v_ws and b.status = 'paused'
        and b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st
                     where st.campaign_id = p_campaign_id and st.workspace_id = v_ws)
      order by b.id
      for update
    loop
      if v_acc_status is distinct from 'connected' then
        raise exception 'Conecte o número do disparo antes de retomar.' using errcode = '22023';
      end if;
      if v_phone is distinct from v_b.sender_phone then
        raise exception 'O número conectado não é o mesmo do disparo.' using errcode = '22023';
      end if;
      update manywolf.wa_group_broadcasts b
      set status = case when v_b.started_at is null and v_b.scheduled_at > now() then 'scheduled' else 'sending' end,
          pause_reason = null, updated_at = now()
      where b.id = v_b.id;
    end loop;
    v_new := case when v_status <> 'paused' then v_status
                  when exists (select 1 from manywolf.wa_group_campaign_steps st
                               where st.campaign_id = p_campaign_id and st.workspace_id = v_ws
                                 and (st.broadcast_id is not null or st.status <> 'pending')) then 'running'
                  else 'scheduled' end;
  else
    if v_status = 'canceled' then
      return jsonb_build_object('status', 'canceled', 'draft_revision', v_rev);
    end if;
    if v_status not in ('draft', 'scheduled', 'running', 'paused') then
      raise exception 'A campanha já terminou.' using errcode = '22023';
    end if;
    -- trava 3: disparos da campanha; trava 4: envios
    with b as (
      update manywolf.wa_group_broadcasts b
      set status = 'canceled', pause_reason = null, canceled_at = now(), finished_at = now(), updated_at = now()
      where b.workspace_id = v_ws and b.status in ('scheduled', 'sending', 'paused')
        and b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st
                     where st.campaign_id = p_campaign_id and st.workspace_id = v_ws)
      returning b.id
    )
    update manywolf.wa_group_broadcast_sends s
    set status = 'canceled', error_code = 'canceled', updated_at = now()
    where s.broadcast_id in (select b.id from b) and s.workspace_id = v_ws and s.status = 'pending';
    update manywolf.wa_group_campaign_steps st
    set status = 'skipped', updated_at = now()
    where st.campaign_id = p_campaign_id and st.workspace_id = v_ws and st.broadcast_id is null and st.status = 'pending';
    v_new := 'canceled';
  end if;
  update manywolf.wa_group_campaigns c
  set status = v_new, draft_revision = c.draft_revision + 1, updated_at = now()
  where c.id = p_campaign_id and c.workspace_id = v_ws
  returning c.draft_revision into v_rev;
  return jsonb_build_object('status', v_new, 'draft_revision', v_rev);
end
$$;

-- i) relatório (todo membro): a campanha e, por etapa, o disparo e os grupos (status e partes com o motivo), como o
-- get do avulso; votos da enquete não lidos na v1 (votos null, leitura "nao_suportada"). P0002 fora do workspace
create function manywolf.wa_group_campaign_report(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c manywolf.wa_group_campaigns;
  v_steps jsonb;
begin
  select * into v_c from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if not found or not manywolf.has_role(v_c.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'send_at', st.send_at, 'kind', st.kind, 'body', st.body,
      'media_asset_id', st.media_asset_id, 'poll_question', st.poll_question, 'poll_options', st.poll_options,
      'poll_multi', st.poll_multi, 'mention_all', st.mention_all, 'status', st.status, 'broadcast_id', st.broadcast_id,
      'broadcast', case when b.id is null then null else jsonb_build_object('status', b.status,
        'pause_reason', b.pause_reason, 'failed_reason', b.failed_reason, 'started_at', b.started_at,
        'finished_at', b.finished_at) end,
      'groups', coalesce((select jsonb_agg(jsonb_build_object('group_id', x.group_id, 'subject', g.subject,
          'status', x.st, 'parts', x.parts) order by x.pos)
        from (select s.group_id, min(s.position) as pos, manywolf.wa_group_send_rollup(array_agg(s.status)) as st,
                jsonb_agg(jsonb_build_object('part', s.part, 'status', s.status, 'error_code', s.error_code,
                  'sent_at', s.sent_at) order by s.part = 'text') as parts
              from manywolf.wa_group_broadcast_sends s
              where s.broadcast_id = st.broadcast_id and s.workspace_id = v_c.workspace_id
              group by s.group_id) x
        join manywolf.wa_groups g on g.id = x.group_id and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
      'votos', null, 'leitura', case when st.kind = 'poll' then 'nao_suportada' end)
      order by st.send_at, st.id), '[]'::jsonb)
  into v_steps
  from manywolf.wa_group_campaign_steps st
  left join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id and b.workspace_id = v_c.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id;
  return jsonb_build_object('id', v_c.id, 'workspace_id', v_c.workspace_id, 'wa_account_id', v_c.wa_account_id,
    'name', v_c.name, 'group_ids', v_c.group_ids, 'status', v_c.status, 'draft_revision', v_c.draft_revision,
    'created_by', v_c.created_by, 'created_at', v_c.created_at, 'updated_at', v_c.updated_at, 'steps', v_steps);
end
$$;

-- j) cron mw-wa-campaigns: uma campanha por vez (trava 0, skip locked: 2 voltas juntas não pegam a mesma). Etapa sem
-- disparo com send_at até agora + 2 min: vencida há mais de 60 min vira skipped; senão cria UM disparo (scheduled_at
-- = send_at, as partes pela regra da create, sem a regra "2 min a 60 dias" e sem o limite de 20 vivos) e grava o
-- broadcast_id (só se ainda nulo; unique). Número sem telefone ou removido: a etapa espera a próxima volta. Grupo que
-- saiu da conta fica de fora; sem nenhum, a etapa vira failed. Etapa com disparo terminado (done, failed ou canceled)
-- ganha o status pelos grupos: todos sent, sent; algum, partial; nenhum, skipped (disparo cancelado) ou failed.
-- Campanha agendada ou rodando sem etapa pendente vai a done. Devolve as contagens
create function manywolf.run_wa_group_campaigns()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c record;
  v_st record;
  v_phone text;
  v_groups uuid[];
  v_b uuid;
  v_created int := 0;
  v_late int := 0;
  v_failed int := 0;
  v_final int := 0;
  v_done int := 0;
  v_n int;
begin
  for v_c in
    select c.id, c.workspace_id, c.wa_account_id, c.group_ids, c.status, c.created_by
    from manywolf.wa_group_campaigns c
    where c.status in ('scheduled', 'running', 'paused', 'canceled')
      and exists (select 1 from manywolf.wa_group_campaign_steps st
                  where st.campaign_id = c.id and st.status = 'pending'
                    and (st.broadcast_id is not null or (c.status in ('scheduled', 'running')
                      and st.send_at <= now() + interval '2 minutes')))
    order by c.id
    for update of c skip locked
  loop
    if v_c.status in ('scheduled', 'running') then
      for v_st in
        select st.* from manywolf.wa_group_campaign_steps st
        where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and st.status = 'pending'
          and st.broadcast_id is null and st.send_at <= now() + interval '2 minutes'
        order by st.send_at, st.id
        for update of st
      loop
        if v_st.send_at < now() - interval '60 minutes' then
          update manywolf.wa_group_campaign_steps st set status = 'skipped', updated_at = now() where st.id = v_st.id;
          v_late := v_late + 1;
          continue;
        end if;
        select a.phone into v_phone from manywolf.wa_accounts a
        where a.id = v_c.wa_account_id and a.workspace_id = v_c.workspace_id and a.removed_at is null;
        continue when v_phone is null;
        select coalesce(array_agg(g.gid order by g.pos), '{}') into v_groups
        from unnest(v_c.group_ids) with ordinality g(gid, pos)
        where exists (select 1 from manywolf.wa_groups w
                      where w.id = g.gid and w.wa_account_id = v_c.wa_account_id and w.workspace_id = v_c.workspace_id);
        if cardinality(v_groups) = 0 then
          update manywolf.wa_group_campaign_steps st set status = 'failed', updated_at = now() where st.id = v_st.id;
          v_failed := v_failed + 1;
          continue;
        end if;
        insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text,
          mention_all, media_asset_id, poll_question, poll_options, poll_multi, group_count, created_by)
        values (v_c.workspace_id, v_c.wa_account_id, v_phone, v_st.send_at,
          case when v_st.kind = 'poll' then null else v_st.body end, v_st.mention_all, v_st.media_asset_id,
          v_st.poll_question, v_st.poll_options, v_st.poll_multi, cardinality(v_groups), v_c.created_by)
        returning id into v_b;
        insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
        select v_c.workspace_id, v_b, g.gid, pt.part, g.pos
        from unnest(v_groups) with ordinality g(gid, pos)
        cross join unnest(manywolf.wa_group_step_parts(v_st.kind, v_st.body is not null, v_st.mention_all)) pt(part);
        update manywolf.wa_group_campaign_steps st set broadcast_id = v_b, updated_at = now()
        where st.id = v_st.id and st.broadcast_id is null;
        get diagnostics v_n = row_count;
        if v_n <> 1 then
          raise exception 'run_wa_group_campaigns: etapa já tinha disparo';
        end if;
        v_created := v_created + 1;
      end loop;
      if v_c.status = 'scheduled' and exists (select 1 from manywolf.wa_group_campaign_steps st
          where st.campaign_id = v_c.id and (st.broadcast_id is not null or st.status <> 'pending')) then
        update manywolf.wa_group_campaigns c set status = 'running', updated_at = now() where c.id = v_c.id;
      end if;
    end if;
    -- etapas com disparo terminado
    with fin as (
      select st.id, b.status as bstatus,
        (select count(*) from (select manywolf.wa_group_send_rollup(array_agg(s.status)) as gs
                               from manywolf.wa_group_broadcast_sends s where s.broadcast_id = b.id
                               group by s.group_id) g where g.gs = 'sent')::int as sent,
        b.group_count
      from manywolf.wa_group_campaign_steps st
      join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id
      where st.campaign_id = v_c.id and st.status = 'pending' and b.status in ('done', 'failed', 'canceled')
        and not exists (select 1 from manywolf.wa_group_broadcast_sends s
                        where s.broadcast_id = b.id and s.status in ('pending', 'sending'))
    )
    update manywolf.wa_group_campaign_steps st
    set status = case when fin.sent = fin.group_count then 'sent' when fin.sent > 0 then 'partial'
                      when fin.bstatus = 'canceled' then 'skipped' else 'failed' end,
        updated_at = now()
    from fin where st.id = fin.id;
    get diagnostics v_n = row_count;
    v_final := v_final + v_n;
    update manywolf.wa_group_campaigns c set status = 'done', updated_at = now()
    where c.id = v_c.id and c.status in ('scheduled', 'running')
      and not exists (select 1 from manywolf.wa_group_campaign_steps st where st.campaign_id = c.id and st.status = 'pending');
    get diagnostics v_n = row_count;
    v_done := v_done + v_n;
  end loop;
  return jsonb_build_object('created', v_created, 'late', v_late, 'failed', v_failed, 'finished', v_final,
    'done', v_done);
end
$$;

-- k) claim: o corpo da B4.2g2 com a enquete no retorno (poll: question, options, multi; null sem enquete)
create or replace function manywolf.claim_wa_group_send(p_wa_account_id uuid, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_test_prefix constant text := 'MW teste';
  c_daily_limit constant int := 200;
  v_gate text;
  v_mention text;
  v_audio text;
  v_ws uuid;
  v_status text;
  v_phone text;
  v_next timestamptz;
  v_day date;
  v_count int;
  v_tz text;
  v_today date;
  v_send record;
  v_group record;
  v_media jsonb;
  v_poll jsonb;
  v_token uuid;
  v_parts jsonb;
  v_n int;
begin
  if not exists (select 1 from manywolf.jobs j
                 where j.id = p_job_id and j.kind = 'wa_group_send' and j.status = 'running'
                   and j.claim_token = p_claim_token and j.payload->>'wa_account_id' = p_wa_account_id::text) then
    return jsonb_build_object('result', 'not_owner');
  end if;
  select g.mode, g.mention_mode, g.audio_mode into v_gate, v_mention, v_audio
  from manywolf.wa_group_send_gate g where g.id;
  if v_gate is distinct from 'test' and v_gate is distinct from 'open' then
    return jsonb_build_object('result', 'gate_closed');
  end if;

  -- trava 2: conta, for update
  select a.workspace_id, a.status, a.phone, a.group_send_next_at, a.group_send_day, a.group_send_count, w.timezone
  into v_ws, v_status, v_phone, v_next, v_day, v_count, v_tz
  from manywolf.wa_accounts a
  join manywolf.workspaces w on w.id = a.workspace_id
  where a.id = p_wa_account_id and a.removed_at is null
  for update of a;
  if v_ws is null then
    return jsonb_build_object('result', 'no_account');
  end if;
  if v_status <> 'connected' then
    -- trava 3: disparos
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'account_disconnected', updated_at = now()
    where b.wa_account_id = p_wa_account_id and b.workspace_id = v_ws and b.status = 'sending';
    return jsonb_build_object('result', 'account_disconnected');
  end if;
  if v_next is not null and v_next > now() then
    return jsonb_build_object('result', 'wait', 'next_at', v_next);
  end if;
  v_today := (now() at time zone v_tz)::date;
  if v_day is distinct from v_today then
    v_count := 0;
    update manywolf.wa_accounts a set group_send_day = v_today, group_send_count = 0
    where a.id = p_wa_account_id and a.workspace_id = v_ws;
  end if;
  if v_count >= c_daily_limit then
    v_next := (v_today + 1)::timestamp at time zone v_tz;
    update manywolf.wa_accounts a set group_send_next_at = v_next where a.id = p_wa_account_id and a.workspace_id = v_ws;
    return jsonb_build_object('result', 'daily_limit', 'next_at', v_next);
  end if;

  loop
    -- trava 3: disparo (o mais antigo com pending), depois trava 4: envios
    select s.broadcast_id, s.group_id, s.position, b.sender_phone, b.text, b.mention_all, b.media_asset_id,
      b.poll_question, b.poll_options, b.poll_multi into v_send
    from manywolf.wa_group_broadcasts b
    join manywolf.wa_group_broadcast_sends s on s.broadcast_id = b.id and s.status = 'pending'
    where b.wa_account_id = p_wa_account_id and b.workspace_id = v_ws and b.status = 'sending'
    order by b.scheduled_at, b.id, s.position, s.id
    limit 1;
    if not found then
      return jsonb_build_object('result', 'empty');
    end if;
    perform 1 from manywolf.wa_group_broadcasts b where b.id = v_send.broadcast_id and b.status = 'sending' for update;
    if not found then
      continue;
    end if;
    if v_send.sender_phone is distinct from v_phone then
      update manywolf.wa_group_broadcasts b
      set status = 'paused', pause_reason = 'number_changed', updated_at = now()
      where b.id = v_send.broadcast_id;
      continue;
    end if;
    v_media := null;
    if v_send.media_asset_id is not null then
      if manywolf.wa_group_media_problem(v_ws, v_send.media_asset_id) is not null then
        update manywolf.wa_group_broadcasts b
        set status = 'paused', pause_reason = 'media_invalid', updated_at = now()
        where b.id = v_send.broadcast_id;
        continue;
      end if;
      select jsonb_build_object('type', manywolf.wa_group_media_type(a.kind, a.mime), 'mime', a.mime,
        'file_name', a.original_name, 'bucket', 'mw-flow-assets', 'path', a.path) into v_media
      from manywolf.flow_assets a where a.id = v_send.media_asset_id and a.workspace_id = v_ws;
    end if;
    v_poll := case when v_send.poll_question is null then null
                   else jsonb_build_object('question', v_send.poll_question, 'options', to_jsonb(v_send.poll_options),
                     'multi', v_send.poll_multi) end;
    perform 1 from manywolf.wa_group_broadcast_sends s
    where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending' for update;
    -- trava 5: grupo
    select g.group_jid, g.subject, g.self_is_member, g.self_is_admin, g.announce into v_group
    from manywolf.wa_groups g where g.id = v_send.group_id and g.workspace_id = v_ws for share;
    if v_gate = 'test' and (v_group.subject is null or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix)
       or v_group.self_is_member is not true
       or (v_group.announce is true and v_group.self_is_admin is not true) then
      update manywolf.wa_group_broadcast_sends s
      set status = 'skipped', updated_at = now(),
          error_code = case
            when v_gate = 'test' and (v_group.subject is null
              or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix) then 'out_of_filter'
            when v_group.self_is_member is not true then 'not_member'
            else 'not_admin' end
      where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending';
      perform manywolf.finish_wa_group_broadcast_if_done(v_send.broadcast_id);
      continue;
    end if;

    -- B4.2g2: o teto vale com as partes que vão sair (todas as pending do grupo, já travadas acima): se não couberem
    -- TODAS, nenhuma é reservada e o grupo espera o dia seguinte (desenho, seção 4.3: no teto, a claim não pega e o
    -- próximo envio fica para 00:00 do dia seguinte no fuso do workspace)
    select count(*)::int into v_n from manywolf.wa_group_broadcast_sends s
    where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending';
    if v_count + v_n > c_daily_limit then
      v_next := (v_today + 1)::timestamp at time zone v_tz;
      update manywolf.wa_accounts a set group_send_next_at = v_next
      where a.id = p_wa_account_id and a.workspace_id = v_ws;
      return jsonb_build_object('result', 'daily_limit', 'next_at', v_next);
    end if;
    v_token := gen_random_uuid();
    with marked as (
      update manywolf.wa_group_broadcast_sends s
      set status = 'sending', attempt_token = v_token, sending_at = now(), updated_at = now()
      where s.broadcast_id = v_send.broadcast_id and s.group_id = v_send.group_id and s.status = 'pending'
      returning s.id, s.part
    )
    select jsonb_agg(jsonb_build_object('send_id', m.id, 'part', m.part) order by m.part = 'text'), count(*)::int
    into v_parts, v_n from marked m;
    v_next := now() + make_interval(secs => 60 + floor(random() * 121)::int);
    update manywolf.wa_accounts a
    set group_send_next_at = v_next, group_send_count = v_count + v_n
    where a.id = p_wa_account_id and a.workspace_id = v_ws;
    return jsonb_build_object('result', 'claimed', 'broadcast_id', v_send.broadcast_id, 'group_id', v_send.group_id,
      'group_jid', v_group.group_jid, 'text', v_send.text, 'mention_all', v_send.mention_all, 'media', v_media,
      'poll', v_poll, 'attempt_token', v_token, 'parts', v_parts, 'next_at', v_next, 'gate', v_gate,
      'mention_mode', v_mention, 'audio_mode', v_audio);
  end loop;
end
$$;

-- l) lista do avulso: o corpo da B4.2e3 sem os disparos de campanha
create or replace function manywolf.list_wa_group_broadcasts(p_workspace_id uuid, p_status text[] default null,
  p_limit int default 50, p_before_created_at timestamptz default null, p_before_id uuid default null)
returns table (id uuid, wa_account_id uuid, status text, pause_reason text, failed_reason text,
  scheduled_at timestamptz, started_at timestamptz, finished_at timestamptz, canceled_at timestamptz, text text,
  mention_all boolean, media_asset_id uuid, media_type text, media_name text, group_count int, groups_sent int,
  groups_failed int, groups_unknown int, groups_skipped int, groups_canceled int, groups_pending int,
  groups_sending int, revision int, created_by uuid, created_at timestamptz, updated_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Escolha de 1 a 100 disparos por página.' using errcode = '22023';
  end if;
  if p_status is not null and (cardinality(p_status) not between 1 and 6 or exists (
       select 1 from unnest(p_status) st
       where st is null or st not in ('scheduled', 'sending', 'paused', 'done', 'failed', 'canceled'))) then
    raise exception 'Filtro de status inválido.' using errcode = '22023';
  end if;
  if (p_before_created_at is null) <> (p_before_id is null) then
    raise exception 'Cursor da página inválido.' using errcode = '22023';
  end if;
  return query
  select b.id, b.wa_account_id, b.status, b.pause_reason, b.failed_reason, b.scheduled_at, b.started_at,
    b.finished_at, b.canceled_at, b.text, b.mention_all, b.media_asset_id, manywolf.wa_group_media_type(a.kind, a.mime),
    a.original_name, b.group_count, coalesce(c.sent, 0), coalesce(c.failed, 0), coalesce(c.unknown, 0),
    coalesce(c.skipped, 0), coalesce(c.canceled, 0), coalesce(c.pending, 0), coalesce(c.sending, 0), b.revision,
    b.created_by, b.created_at, b.updated_at
  from manywolf.wa_group_broadcasts b
  left join manywolf.flow_assets a on a.id = b.media_asset_id and a.workspace_id = b.workspace_id
  left join lateral (
    select count(*) filter (where g.st = 'sent')::int as sent, count(*) filter (where g.st = 'failed')::int as failed,
      count(*) filter (where g.st = 'unknown')::int as unknown, count(*) filter (where g.st = 'skipped')::int as skipped,
      count(*) filter (where g.st = 'canceled')::int as canceled, count(*) filter (where g.st = 'pending')::int as pending,
      count(*) filter (where g.st = 'sending')::int as sending
    from (select manywolf.wa_group_send_rollup(array_agg(s.status)) as st
          from manywolf.wa_group_broadcast_sends s
          where s.broadcast_id = b.id and s.workspace_id = b.workspace_id
          group by s.group_id) g
  ) c on true
  where b.workspace_id = p_workspace_id
    and (p_status is null or b.status = any (p_status))
    and (p_before_created_at is null or (b.created_at, b.id) < (p_before_created_at, p_before_id))
    and not exists (select 1 from manywolf.wa_group_campaign_steps st where st.broadcast_id = b.id)
  order by b.created_at desc, b.id desc
  limit p_limit;
end
$$;

-- m) editar, pausar, retomar e cancelar avulsos: os corpos de antes com a recusa do disparo de campanha (depois do
-- 42501, antes das travas)
create or replace function manywolf.update_wa_group_broadcast(p_broadcast_id uuid, p_expected_revision int,
  p_group_ids uuid[], p_scheduled_at timestamptz, p_text text, p_mention_all boolean, p_media_asset_id uuid default null)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
  v_rev int;
  v_text text;
  v_type text;
  v_reserve boolean;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_ids is not null and exists (
       select 1 from unnest(p_group_ids) gid
       where gid is null or not exists (select 1 from manywolf.wa_groups g
         where g.id = gid and g.wa_account_id = v_acc and g.workspace_id = v_ws)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_media_asset_id is not null and not exists (select 1 from manywolf.flow_assets a
       where a.id = p_media_asset_id and a.workspace_id = v_ws) then
    raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if manywolf.is_wa_group_campaign_broadcast(p_broadcast_id) then
    raise exception 'Este disparo é de uma campanha. Controle pela campanha.' using errcode = '22023';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status, b.revision into v_status, v_rev from manywolf.wa_group_broadcasts b
  where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status not in ('scheduled', 'paused') then
    raise exception 'Só dá para editar disparo agendado ou pausado.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_group_broadcast_sends s
             where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws
               and s.status in ('sending', 'sent', 'unknown')) then
    raise exception 'O disparo já começou a enviar e não pode mais ser editado.' using errcode = '22023';
  end if;
  if v_rev is distinct from p_expected_revision then
    raise exception 'O disparo foi alterado por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  if p_group_ids is null or cardinality(p_group_ids) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(p_group_ids) gid) <> cardinality(p_group_ids) then
    raise exception 'Grupo repetido no disparo.' using errcode = '22023';
  end if;
  if p_scheduled_at is null or p_scheduled_at < now() + interval '2 minutes'
     or p_scheduled_at > now() + interval '60 days' then
    raise exception 'O horário precisa ser de 2 minutos a 60 dias a partir de agora.' using errcode = '22023';
  end if;
  if p_mention_all is null then
    raise exception 'Informe se é para marcar todos.' using errcode = '22023';
  end if;
  if p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  -- B1: o envio acrescenta " @all" (5 caracteres) quando o texto ainda não tem "@all"
  v_reserve := p_mention_all and v_text is not null and strpos(v_text, '@all') = 0;
  if v_reserve and char_length(v_text) > 4091 then
    raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
      using errcode = '22023';
  end if;
  if p_media_asset_id is not null then
    v_type := manywolf.wa_group_media_check(v_ws, p_media_asset_id, v_text);
    if v_reserve and v_type <> 'audio' and char_length(v_text) > 1019 then
      raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
        'acrescenta " @all" no fim).' using errcode = '22023';
    end if;
  end if;

  update manywolf.wa_group_broadcasts b
  set scheduled_at = p_scheduled_at, text = v_text, mention_all = p_mention_all,
      media_asset_id = p_media_asset_id, group_count = cardinality(p_group_ids), started_at = null,
      revision = b.revision + 1, updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws
  returning b.revision into v_rev;
  -- trava 4: envios (nenhum saiu: as partes são refeitas; a FK trava os grupos em key share: trava 5)
  delete from manywolf.wa_group_broadcast_sends s where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select v_ws, p_broadcast_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_type is null then array['text']
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_rev;
end
$$;

create or replace function manywolf.pause_wa_group_broadcast(p_broadcast_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if manywolf.is_wa_group_campaign_broadcast(p_broadcast_id) then
    raise exception 'Este disparo é de uma campanha. Controle pela campanha.' using errcode = '22023';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status into v_status from manywolf.wa_group_broadcasts b
  where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status = 'paused' then
    return 'paused';
  end if;
  if v_status not in ('scheduled', 'sending') then
    raise exception 'O disparo já terminou.' using errcode = '22023';
  end if;
  update manywolf.wa_group_broadcasts b
  set status = 'paused', pause_reason = 'user', updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws;
  return 'paused';
end
$$;

create or replace function manywolf.resume_wa_group_broadcast(p_broadcast_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_acc_status text;
  v_phone text;
  v_status text;
  v_sender text;
  v_started timestamptz;
  v_scheduled timestamptz;
  v_new text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if manywolf.is_wa_group_campaign_broadcast(p_broadcast_id) then
    raise exception 'Este disparo é de uma campanha. Controle pela campanha.' using errcode = '22023';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_acc_status, v_phone from manywolf.wa_accounts a
  where a.id = v_acc and a.workspace_id = v_ws and a.removed_at is null for update;
  -- trava 3: disparo
  select b.status, b.sender_phone, b.started_at, b.scheduled_at into v_status, v_sender, v_started, v_scheduled
  from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status <> 'paused' then
    raise exception 'O disparo não está pausado.' using errcode = '22023';
  end if;
  if v_acc_status is distinct from 'connected' then
    raise exception 'Conecte o número do disparo antes de retomar.' using errcode = '22023';
  end if;
  if v_phone is distinct from v_sender then
    raise exception 'O número conectado não é o mesmo do disparo.' using errcode = '22023';
  end if;
  v_new := case when v_started is null and v_scheduled > now() then 'scheduled' else 'sending' end;
  update manywolf.wa_group_broadcasts b
  set status = v_new, pause_reason = null, updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws;
  return v_new;
end
$$;

create or replace function manywolf.cancel_wa_group_broadcast(p_broadcast_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
begin
  select b.workspace_id, b.wa_account_id into v_ws, v_acc from manywolf.wa_group_broadcasts b where b.id = p_broadcast_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Disparo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if manywolf.is_wa_group_campaign_broadcast(p_broadcast_id) then
    raise exception 'Este disparo é de uma campanha. Controle pela campanha.' using errcode = '22023';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  select b.status into v_status from manywolf.wa_group_broadcasts b
  where b.id = p_broadcast_id and b.workspace_id = v_ws for update;
  if v_status = 'canceled' then
    return 'canceled';
  end if;
  if v_status not in ('scheduled', 'paused', 'sending') then
    raise exception 'O disparo já terminou.' using errcode = '22023';
  end if;
  update manywolf.wa_group_broadcasts b
  set status = 'canceled', pause_reason = null, canceled_at = now(), finished_at = now(), updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws;
  -- trava 4: envios (os que já estão em sending terminam com o resultado real)
  update manywolf.wa_group_broadcast_sends s
  set status = 'canceled', error_code = 'canceled', updated_at = now()
  where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws and s.status = 'pending';
  return 'canceled';
end
$$;

-- n) Realtime das 2 tabelas novas (INSERT e UPDATE pela RLS de select; REPLICA IDENTITY DEFAULT)
alter publication supabase_realtime add table manywolf.wa_group_campaigns, manywolf.wa_group_campaign_steps;

-- o) cron de 1 min, só SQL
select cron.schedule('mw-wa-campaigns', '* * * * *', $$select manywolf.run_wa_group_campaigns()$$);

-- p) permissões: as 4 RPCs para authenticated; as internas e o cron para ninguém (create or replace mantém as das 6
-- alteradas)
revoke execute on function manywolf.wa_group_campaign_save(uuid, jsonb, int) from public, anon, service_role;
revoke execute on function manywolf.wa_group_campaign_schedule(uuid) from public, anon, service_role;
revoke execute on function manywolf.wa_group_campaign_control(uuid, text) from public, anon, service_role;
revoke execute on function manywolf.wa_group_campaign_report(uuid) from public, anon, service_role;
revoke execute on function manywolf.run_wa_group_campaigns() from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_group_step_parts(text, boolean, boolean) from public, anon, authenticated,
  service_role;
revoke execute on function manywolf.wa_group_poll_problem(text, text[]) from public, anon, authenticated, service_role;
revoke execute on function manywolf.is_wa_group_campaign_broadcast(uuid) from public, anon, authenticated, service_role;
grant execute on function manywolf.wa_group_campaign_save(uuid, jsonb, int) to authenticated;
grant execute on function manywolf.wa_group_campaign_schedule(uuid) to authenticated;
grant execute on function manywolf.wa_group_campaign_control(uuid, text) to authenticated;
grant execute on function manywolf.wa_group_campaign_report(uuid) to authenticated;

commit;
