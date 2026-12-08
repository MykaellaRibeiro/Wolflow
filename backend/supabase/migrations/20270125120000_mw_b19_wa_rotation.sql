begin;

-- B19a: grupos automáticos do WhatsApp (decisões da dona e do tech lead, 04/11; levantamento de 04/11).
-- 1) Um grupo automático (wa_rotations) tem um link de entrada único (código de 12 caracteres no mw-link; os links
--    rastreados dos envios seguem com 10 e o open_wa_link não muda) que leva ao grupo da vez (wa_rotation_groups,
--    estado current). A virada vai pela estimativa: membros contados + cliques de pessoa desde a contagem >= limite,
--    para o próximo grupo pronto (ready). Sem próximo pronto, o link fica no atual até 1.024 pela mesma estimativa e
--    depois responde "cheio" (o mw-link mostra o texto) e avisa o admin. Robô é redirecionado e fica fora da estimativa.
-- 2) O próximo grupo é pedido aos precreate_pct % do limite (padrão 80), pelo mw-wa-worker (job wa_group_create):
--    a reserva (posição única por grupo automático, nunca 2 "Turma 2") é gravada antes da chamada; a claim marca a
--    tentativa (attempt_at) antes do create; a claim que acha uma tentativa sem resultado gravado vira unknown e nunca
--    cria de novo. Unknown: a sincronização adota o grupo pelo nome exato; depois de 2 sincronizações sem ele, failed
--    (a posição volta a ser tentada depois do intervalo). Regras (só admins enviam / editam), convite e foto são
--    etapas gravadas uma a uma; o grupo fica ready com as 2 regras e o convite; a foto não segura (até 3 tentativas).
-- 3) Por número: uma criação por vez, 60 min entre tentativas e no máximo daily_max (1 a 5, padrão 3) em 24 h; o teto
--    de 500 grupos ativos vale também aqui. Trava própria wa_group_create_gate (closed, test, open), nascendo closed;
--    em test só cria grupo com o nome começando em "MW teste". A trava de envio não entra.
-- 4) Convite (o código do grupo da vez) só nas tabelas sem grant e na resposta do open_wa_entry_link (service_role);
--    nunca em log nem nas RPCs do front (convite_ok). Renovado a cada 30 min pelo cron mw-wa-rotation (5 min), que
--    também pede a contagem do grupo da vez, adota os unknown e roda a virada.
-- 5) Conta fora de connected: paused_account com aviso (volta a active quando reconecta). Grupo apagado, número fora
--    ou sem admin: broken, com aviso; o link passa ao próximo.
-- 6) Nenhum dado pessoal novo: só contagens; o telefone do número de apoio é o de wa_accounts, lido na hora do create.

-- a) guarda: nada da B19; a B17 já no banco
do $$
begin
  if exists (select 1 from information_schema.tables
             where table_schema = 'manywolf'
               and table_name in ('wa_rotations', 'wa_rotation_groups', 'wa_entry_link_clicks', 'wa_group_create_gate')) then
    raise exception 'A B19 já está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from information_schema.tables
                 where table_schema = 'manywolf' and table_name = 'wa_group_activity') then
    raise exception 'A B17 precisa estar no banco antes da B19; nada foi aplicado.';
  end if;
end
$$;

-- b) trava da criação de grupos (uma linha; nasce closed); muda só pela Management API
create table manywolf.wa_group_create_gate (
  id boolean primary key default true,
  mode text not null default 'closed',
  updated_at timestamptz not null default now(),
  constraint wa_group_create_gate_single check (id),
  constraint wa_group_create_gate_mode_check check (mode in ('closed', 'test', 'open'))
);
insert into manywolf.wa_group_create_gate (id, mode) values (true, 'closed');
alter table manywolf.wa_group_create_gate enable row level security;
revoke all on manywolf.wa_group_create_gate from public, anon, authenticated, service_role;

create function manywolf.set_wa_group_create_gate(p_mode text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_mode is null or p_mode not in ('closed', 'test', 'open') then
    raise exception 'set_wa_group_create_gate: modo closed, test ou open' using errcode = '22023';
  end if;
  update manywolf.wa_group_create_gate g set mode = p_mode, updated_at = now() where g.id;
  return p_mode;
end
$$;

-- c) tabelas (internas: só pelas RPCs)
create table manywolf.wa_rotations (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  wa_account_id uuid not null,
  support_account_id uuid,
  name_base text not null,
  description text,
  picture_asset_id uuid references manywolf.flow_assets (id) on delete set null,
  only_admins_send boolean not null default true,
  only_admins_edit boolean not null default true,
  member_limit int not null default 1000,
  precreate_pct int not null default 80,
  daily_max int not null default 3,
  status text not null default 'active',
  entry_code text not null,
  current_position int,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_rotations_account_fkey foreign key (wa_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete cascade,
  constraint wa_rotations_support_fkey foreign key (support_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete set null (support_account_id),
  constraint wa_rotations_id_workspace_key unique (id, workspace_id),
  constraint wa_rotations_entry_code_key unique (entry_code),
  constraint wa_rotations_entry_code_check check (entry_code ~ '^[A-Za-z0-9]{12}$'),
  constraint wa_rotations_name_check check (char_length(name_base) between 1 and 90 and btrim(name_base) = name_base),
  constraint wa_rotations_description_check check (description is null or char_length(description) <= 2048),
  constraint wa_rotations_limit_check check (member_limit between 50 and 1024),
  constraint wa_rotations_precreate_check check (precreate_pct between 50 and 95),
  constraint wa_rotations_daily_check check (daily_max between 1 and 5),
  constraint wa_rotations_status_check check (status in ('active', 'paused', 'paused_account', 'full')),
  constraint wa_rotations_support_check check (support_account_id is distinct from wa_account_id)
);
create index wa_rotations_workspace_idx on manywolf.wa_rotations (workspace_id, created_at desc);

create table manywolf.wa_rotation_groups (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  rotation_id uuid not null,
  wa_account_id uuid not null,
  position int not null,
  subject text not null,
  group_id uuid,
  state text not null default 'creating',
  adopted boolean not null default false,
  create_token uuid,
  reserved_at timestamptz not null default now(),
  attempt_at timestamptz,
  send_rule_done_at timestamptz,
  edit_rule_done_at timestamptz,
  picture_done_at timestamptz,
  picture_tries int not null default 0,
  invite_code text,
  invite_checked_at timestamptz,
  ready_at timestamptz,
  members int,
  counted_at timestamptz,
  human_clicks int not null default 0,
  unknown_syncs int not null default 0,
  sync_seen_at timestamptz,
  error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wa_rotation_groups_rotation_fkey foreign key (rotation_id, workspace_id)
    references manywolf.wa_rotations (id, workspace_id) on delete cascade,
  constraint wa_rotation_groups_account_fkey foreign key (wa_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete cascade,
  constraint wa_rotation_groups_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete set null (group_id),
  constraint wa_rotation_groups_position_key unique (rotation_id, position),
  constraint wa_rotation_groups_group_key unique (group_id),
  constraint wa_rotation_groups_position_check check (position between 1 and 999),
  constraint wa_rotation_groups_state_check
    check (state in ('creating', 'unknown', 'failed', 'ready', 'current', 'full', 'broken')),
  constraint wa_rotation_groups_invite_check check (invite_code is null or invite_code ~ '^[A-Za-z0-9]{16,32}$'),
  constraint wa_rotation_groups_members_check check (members is null or members >= 0),
  constraint wa_rotation_groups_clicks_check check (human_clicks >= 0)
);
create index wa_rotation_groups_account_idx on manywolf.wa_rotation_groups (wa_account_id, attempt_at);
create index wa_rotation_groups_workspace_idx on manywolf.wa_rotation_groups (workspace_id);

-- cliques no link de entrada: 1 linha por grupo, bloco de 15 min (wa_link_bucket) e tipo, até 250 (molde da B11c)
create table manywolf.wa_entry_link_clicks (
  id bigserial primary key,
  workspace_id uuid not null,
  rotation_id uuid not null,
  group_id uuid not null,
  is_bot boolean not null,
  clicked_at timestamptz not null,
  clicks int not null default 1,
  constraint wa_entry_link_clicks_rotation_fkey foreign key (rotation_id, workspace_id)
    references manywolf.wa_rotations (id, workspace_id) on delete cascade,
  constraint wa_entry_link_clicks_group_fkey foreign key (group_id, workspace_id)
    references manywolf.wa_groups (id, workspace_id) on delete cascade,
  constraint wa_entry_link_clicks_bucket_key unique (rotation_id, group_id, clicked_at, is_bot),
  constraint wa_entry_link_clicks_clicks_check check (clicks between 1 and 250)
);
create index wa_entry_link_clicks_workspace_idx on manywolf.wa_entry_link_clicks (workspace_id, clicked_at);

alter table manywolf.wa_rotations enable row level security;
alter table manywolf.wa_rotation_groups enable row level security;
alter table manywolf.wa_entry_link_clicks enable row level security;
revoke all on table manywolf.wa_rotations, manywolf.wa_rotation_groups, manywolf.wa_entry_link_clicks
  from public, anon, authenticated, service_role;
revoke all on sequence manywolf.wa_entry_link_clicks_id_seq from public, anon, authenticated, service_role;

-- d) internas
-- código de 12 caracteres (12 de 14 bytes aleatórios do uuid, sem os 2 de versão e variante)
create function manywolf.wa_rotation_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  c_alpha constant text := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  v_bytes bytea := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
  v_code text;
begin
  select string_agg(substr(c_alpha, 1 + (pg_catalog.get_byte(v_bytes, k) % 62), 1), '' order by k) into v_code
  from unnest(array[0, 1, 2, 3, 4, 5, 7, 9, 10, 11, 12, 13]) k;
  return v_code;
end
$$;

-- tentativa sem resultado conhecido: unknown, com a última sincronização vista e uma sincronização pedida
create function manywolf.wa_rotation_mark_unknown(p_rotation_group_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
begin
  update manywolf.wa_rotation_groups rg
  set state = 'unknown', unknown_syncs = 0,
      sync_seen_at = (select max(g.synced_at) from manywolf.wa_groups g where g.wa_account_id = rg.wa_account_id),
      updated_at = now()
  where rg.id = p_rotation_group_id
  returning rg.workspace_id, rg.wa_account_id into v_ws, v_acc;
  if v_ws is not null then
    perform manywolf.enqueue_wa_job(v_ws, 'wa_group_sync', v_acc, jsonb_build_object('wa_account_id', v_acc),
      interval '30 minutes');
  end if;
end
$$;

-- reserva da próxima posição, com o grupo automático já travado por quem chama. 'reserved' ou o motivo de não reservar
create function manywolf.wa_rotation_request_create(p_rotation_id uuid)
returns text
language plpgsql
set search_path = ''
as $$
declare
  c_max_groups constant int := 500;
  v_r manywolf.wa_rotations%rowtype;
  v_gate text;
  v_status text;
  v_rg uuid;
  v_pos int;
  v_subject text;
begin
  select * into v_r from manywolf.wa_rotations r where r.id = p_rotation_id;
  if not found or v_r.status not in ('active', 'full') then
    return 'paused';
  end if;
  select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
  if coalesce(v_gate, 'closed') = 'closed' then
    return 'gate_closed';
  end if;
  select a.status into v_status from manywolf.wa_accounts a
  where a.id = v_r.wa_account_id and a.workspace_id = v_r.workspace_id;
  if v_status is distinct from 'connected' then
    return 'account';
  end if;
  -- por número: uma criação por vez, 60 min entre tentativas, teto em 24 h
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_group_create:' || v_r.wa_account_id::text, 0));
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = v_r.wa_account_id and rg.group_id is null
               and rg.state in ('creating', 'unknown')) then
    return 'busy';
  end if;
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = v_r.wa_account_id and rg.attempt_at > now() - interval '60 minutes') then
    return 'interval';
  end if;
  if (select count(*) from manywolf.wa_rotation_groups rg
      where rg.wa_account_id = v_r.wa_account_id and rg.attempt_at > now() - interval '24 hours') >= v_r.daily_max then
    return 'daily';
  end if;
  if (select count(*) from manywolf.wa_groups g
      where g.wa_account_id = v_r.wa_account_id and g.self_is_member) >= c_max_groups then
    perform manywolf.notify_workspace(v_r.workspace_id, 'wa_rotation_limit',
      'Este número chegou a 500 grupos ativos: o grupo automático não cria mais grupos.');
    return 'groups_limit';
  end if;
  -- a posição que falhou é tentada de novo; senão a próxima
  select rg.id, rg.position into v_rg, v_pos from manywolf.wa_rotation_groups rg
  where rg.rotation_id = v_r.id and rg.state = 'failed' order by rg.position limit 1;
  if v_rg is null then
    select coalesce(max(rg.position), 0) + 1 into v_pos from manywolf.wa_rotation_groups rg
    where rg.rotation_id = v_r.id;
  end if;
  if v_pos > 999 then
    return 'positions';
  end if;
  v_subject := v_r.name_base || ' ' || v_pos;
  if v_gate = 'test' and left(v_subject, 8) <> 'MW teste' then
    return 'gate_test';
  end if;
  if v_rg is null then
    insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state,
      create_token)
    values (v_r.workspace_id, v_r.id, v_r.wa_account_id, v_pos, v_subject, 'creating', gen_random_uuid())
    returning id into v_rg;
  else
    update manywolf.wa_rotation_groups rg
    set state = 'creating', subject = v_subject, create_token = gen_random_uuid(), attempt_at = null,
        error_code = null, unknown_syncs = 0, sync_seen_at = null, reserved_at = now(), updated_at = now()
    where rg.id = v_rg;
  end if;
  perform manywolf.enqueue_wa_job(v_r.workspace_id, 'wa_group_create', v_rg,
    jsonb_build_object('wa_account_id', v_r.wa_account_id, 'rotation_group_id', v_rg), interval '1 minute');
  return 'reserved';
end
$$;

-- conta, grupos quebrados, grupo da vez, virada, cheio e pré-criação. Quem chama já travou o grupo automático (ou o
-- trava aqui: a ordem é sempre o grupo automático antes das linhas dos grupos)
create function manywolf.wa_rotation_advance(p_rotation_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  c_whatsapp_max constant int := 1024;
  v_r manywolf.wa_rotations%rowtype;
  v_acc text;
  v_cur manywolf.wa_rotation_groups%rowtype;
  v_next manywolf.wa_rotation_groups%rowtype;
  v_has_cur boolean;
  v_est int;
  v_broken int;
begin
  select * into v_r from manywolf.wa_rotations r where r.id = p_rotation_id for update;
  if not found then
    return;
  end if;

  select a.status into v_acc from manywolf.wa_accounts a
  where a.id = v_r.wa_account_id and a.workspace_id = v_r.workspace_id;
  if v_acc is distinct from 'connected' and v_r.status in ('active', 'full') then
    update manywolf.wa_rotations r set status = 'paused_account', updated_at = now() where r.id = v_r.id;
    v_r.status := 'paused_account';
    perform manywolf.notify_workspace(v_r.workspace_id, 'wa_rotation_account',
      'Um grupo automático parou de criar grupos: o número dele está desconectado.');
  elsif v_acc = 'connected' and v_r.status = 'paused_account' then
    update manywolf.wa_rotations r set status = 'active', updated_at = now() where r.id = v_r.id;
    v_r.status := 'active';
  end if;

  -- grupo apagado, número fora do grupo ou sem admin (pela sincronização e pelo webhook; o 404 da Evolution no
  -- convite não serve: ela devolve 404 para qualquer erro do WhatsApp)
  with b as (
    update manywolf.wa_rotation_groups rg set state = 'broken', updated_at = now()
    where rg.rotation_id = v_r.id
      and ((rg.state in ('ready', 'current') and rg.group_id is null)
        or (rg.state in ('creating', 'ready', 'current') and exists (select 1 from manywolf.wa_groups g
              where g.id = rg.group_id and (g.self_is_member is false or g.self_is_admin is false))))
    returning 1)
  select count(*) into v_broken from b;
  if v_broken > 0 then
    perform manywolf.notify_workspace(v_r.workspace_id, 'wa_rotation_broken',
      'Um grupo de um grupo automático foi apagado ou o número deixou de ser admin dele. O link passou para o próximo grupo.');
  end if;

  select * into v_cur from manywolf.wa_rotation_groups rg where rg.rotation_id = v_r.id and rg.state = 'current';
  v_has_cur := found;
  v_est := case when v_has_cur then coalesce(v_cur.members, 0) + v_cur.human_clicks else 0 end;
  if not v_has_cur or v_est >= v_r.member_limit then
    select * into v_next from manywolf.wa_rotation_groups rg
    where rg.rotation_id = v_r.id and rg.state = 'ready' order by rg.position limit 1;
    if found then
      if v_has_cur then
        update manywolf.wa_rotation_groups rg set state = 'full', updated_at = now() where rg.id = v_cur.id;
      end if;
      update manywolf.wa_rotation_groups rg set state = 'current', updated_at = now() where rg.id = v_next.id;
      update manywolf.wa_rotations r set current_position = v_next.position, updated_at = now() where r.id = v_r.id;
      v_cur := v_next;
      v_has_cur := true;
      v_est := coalesce(v_cur.members, 0) + v_cur.human_clicks;
    end if;
  end if;

  -- cheio sem próximo pronto (a mesma estimativa, no máximo do WhatsApp)
  if v_has_cur and v_est >= c_whatsapp_max then
    if v_r.status = 'active' then
      update manywolf.wa_rotations r set status = 'full', updated_at = now() where r.id = v_r.id;
      v_r.status := 'full';
      perform manywolf.notify_workspace(v_r.workspace_id, 'wa_rotation_full',
        'Um grupo automático está cheio e o próximo grupo ainda não ficou pronto. Quem abre o link vê "Este grupo está cheio. Tente de novo em alguns minutos."');
    end if;
  elsif v_r.status = 'full' then
    update manywolf.wa_rotations r set status = 'active', updated_at = now() where r.id = v_r.id;
    v_r.status := 'active';
  end if;

  -- pré-criação: sem grupo da vez, ou aos precreate_pct % do limite, e nenhum já reservado ou pronto
  if v_r.status in ('active', 'full')
     and not exists (select 1 from manywolf.wa_rotation_groups rg
                     where rg.rotation_id = v_r.id and rg.state in ('creating', 'unknown', 'ready'))
     and (not v_has_cur or v_est * 100 >= v_r.member_limit * v_r.precreate_pct) then
    perform manywolf.wa_rotation_request_create(v_r.id);
  end if;
end
$$;

-- e) worker (service_role): o que fazer com uma posição. 'create' (nome, descrição, participantes e o token, com a
-- tentativa já gravada), 'steps' (o jid e as etapas que faltam) ou 'idle' com o motivo
create function manywolf.claim_wa_group_create(p_rotation_group_id uuid, p_workspace_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_groups constant int := 500;
  v_rot uuid;
  v_r manywolf.wa_rotations%rowtype;
  v_rg manywolf.wa_rotation_groups%rowtype;
  v_status text;
  v_gate text;
  v_token uuid;
  v_support text;
  v_jid text;
  v_path text;
  v_picture jsonb;
begin
  select rg.rotation_id into v_rot from manywolf.wa_rotation_groups rg
  where rg.id = p_rotation_group_id and rg.workspace_id = p_workspace_id;
  if v_rot is null then
    return jsonb_build_object('result', 'idle', 'reason', 'not_found');
  end if;
  select * into v_r from manywolf.wa_rotations r where r.id = v_rot for update;
  select * into v_rg from manywolf.wa_rotation_groups rg where rg.id = p_rotation_group_id for update;
  select a.status into v_status from manywolf.wa_accounts a
  where a.id = v_rg.wa_account_id and a.workspace_id = v_rg.workspace_id;
  if v_status is distinct from 'connected' then
    return jsonb_build_object('result', 'idle', 'reason', 'account');
  end if;

  if v_rg.group_id is null then
    if v_rg.state <> 'creating' then
      return jsonb_build_object('result', 'idle', 'reason', v_rg.state);
    end if;
    -- tentativa anterior sem resultado gravado: nunca cria de novo
    if v_rg.attempt_at is not null then
      perform manywolf.wa_rotation_mark_unknown(v_rg.id);
      return jsonb_build_object('result', 'idle', 'reason', 'unknown');
    end if;
    if v_r.status not in ('active', 'full') then
      return jsonb_build_object('result', 'idle', 'reason', 'paused');
    end if;
    select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
    if coalesce(v_gate, 'closed') = 'closed' then
      return jsonb_build_object('result', 'idle', 'reason', 'gate_closed');
    end if;
    if v_gate = 'test' and left(v_rg.subject, 8) <> 'MW teste' then
      return jsonb_build_object('result', 'idle', 'reason', 'gate_test');
    end if;
    if (select count(*) from manywolf.wa_groups g
        where g.wa_account_id = v_rg.wa_account_id and g.self_is_member) >= c_max_groups then
      return jsonb_build_object('result', 'idle', 'reason', 'groups_limit');
    end if;
    -- grava antes de chamar a Evolution
    update manywolf.wa_rotation_groups rg
    set attempt_at = now(), create_token = gen_random_uuid(), updated_at = now()
    where rg.id = v_rg.id
    returning rg.create_token into v_token;
    select a.phone into v_support from manywolf.wa_accounts a
    where a.id = v_r.support_account_id and a.workspace_id = v_r.workspace_id and a.status = 'connected';
    return jsonb_build_object('result', 'create', 'token', v_token, 'subject', v_rg.subject,
      'description', v_r.description,
      'participants', case when v_support is null then '[]'::jsonb else jsonb_build_array(v_support) end,
      'promote', v_support is not null);
  end if;

  if v_rg.state not in ('creating', 'ready', 'current') then
    return jsonb_build_object('result', 'idle', 'reason', v_rg.state);
  end if;
  select g.group_jid into v_jid from manywolf.wa_groups g where g.id = v_rg.group_id;
  if v_r.picture_asset_id is not null and v_rg.picture_done_at is null and v_rg.picture_tries < 3 then
    select a.path into v_path from manywolf.flow_assets a
    where a.id = v_r.picture_asset_id and a.workspace_id = v_r.workspace_id and a.kind = 'image'
      and a.uploaded_at is not null;
    if v_path is not null then
      v_picture := jsonb_build_object('bucket', 'mw-flow-assets', 'path', v_path);
    end if;
  end if;
  if v_rg.state = 'creating' or v_picture is not null or v_rg.invite_checked_at is null
     or v_rg.invite_checked_at < now() - interval '30 minutes' then
    return jsonb_strip_nulls(jsonb_build_object('result', 'steps', 'group_jid', v_jid,
      'send_rule', case when v_rg.send_rule_done_at is null
        then case when v_r.only_admins_send then 'announcement' else 'not_announcement' end end,
      'edit_rule', case when v_rg.edit_rule_done_at is null
        then case when v_r.only_admins_edit then 'locked' else 'unlocked' end end,
      'invite', v_rg.invite_code is null or v_rg.invite_checked_at is null
        or v_rg.invite_checked_at < now() - interval '30 minutes',
      'picture', v_picture));
  end if;
  return jsonb_build_object('result', 'idle', 'reason', 'nothing');
end
$$;

-- resultado do create: 'created' grava o grupo (ativo, com o número admin); 'failed' (a Evolution recusou) e 'unknown'
-- (sem resposta). Só com o token da tentativa
create function manywolf.apply_wa_group_created(p_rotation_group_id uuid, p_workspace_id uuid, p_token uuid,
  p_outcome text, p_group_jid text, p_code text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rot uuid;
  v_rg manywolf.wa_rotation_groups%rowtype;
  v_g uuid;
begin
  if p_outcome is null or p_outcome not in ('created', 'failed', 'unknown') then
    raise exception 'apply_wa_group_created: resultado created, failed ou unknown' using errcode = '22023';
  end if;
  if p_outcome = 'created' and (p_group_jid is null or p_group_jid !~ '^[0-9]+(-[0-9]+)?@g\.us$') then
    raise exception 'apply_wa_group_created: grupo fora do formato' using errcode = '22023';
  end if;
  select rg.rotation_id into v_rot from manywolf.wa_rotation_groups rg
  where rg.id = p_rotation_group_id and rg.workspace_id = p_workspace_id;
  if v_rot is null then
    return 'not_owner';
  end if;
  perform 1 from manywolf.wa_rotations r where r.id = v_rot for update;
  select * into v_rg from manywolf.wa_rotation_groups rg where rg.id = p_rotation_group_id for update;
  if v_rg.state <> 'creating' or v_rg.group_id is not null or v_rg.attempt_at is null
     or v_rg.create_token is distinct from p_token then
    return 'not_owner';
  end if;
  if p_outcome = 'created' then
    insert into manywolf.wa_groups as g (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
    values (v_rg.workspace_id, v_rg.wa_account_id, p_group_jid, v_rg.subject, true, true)
    on conflict on constraint wa_groups_account_jid_key do update
      set subject = excluded.subject, self_is_member = true, self_is_admin = true, updated_at = now()
    returning g.id into v_g;
    update manywolf.wa_rotation_groups rg set group_id = v_g, error_code = null, updated_at = now()
    where rg.id = v_rg.id;
    return 'created';
  end if;
  if p_outcome = 'failed' then
    update manywolf.wa_rotation_groups rg
    set state = 'failed', error_code = left(coalesce(p_code, 'recusado'), 40), updated_at = now()
    where rg.id = v_rg.id;
    perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_rotation_create_failed',
      'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
    return 'failed';
  end if;
  perform manywolf.wa_rotation_mark_unknown(v_rg.id);
  return 'unknown';
end
$$;

-- uma etapa feita: send_rule, edit_rule, picture, picture_failed ou invite (com o código). Com as 2 regras e o
-- convite, a posição fica ready; depois roda a virada
create function manywolf.apply_wa_rotation_step(p_rotation_group_id uuid, p_workspace_id uuid, p_step text,
  p_invite_code text default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rot uuid;
  v_rg manywolf.wa_rotation_groups%rowtype;
begin
  if p_step is null
     or p_step not in ('send_rule', 'edit_rule', 'picture', 'picture_failed', 'invite') then
    raise exception 'apply_wa_rotation_step: etapa fora da lista' using errcode = '22023';
  end if;
  if p_step = 'invite' and (p_invite_code is null or p_invite_code !~ '^[A-Za-z0-9]{16,32}$') then
    raise exception 'apply_wa_rotation_step: convite fora do formato' using errcode = '22023';
  end if;
  select rg.rotation_id into v_rot from manywolf.wa_rotation_groups rg
  where rg.id = p_rotation_group_id and rg.workspace_id = p_workspace_id;
  if v_rot is null then
    return 'not_found';
  end if;
  perform 1 from manywolf.wa_rotations r where r.id = v_rot for update;
  select * into v_rg from manywolf.wa_rotation_groups rg where rg.id = p_rotation_group_id for update;
  if v_rg.group_id is null or v_rg.state not in ('creating', 'ready', 'current') then
    return 'ignored';
  end if;
  if p_step = 'send_rule' then
    update manywolf.wa_rotation_groups rg set send_rule_done_at = now(), updated_at = now() where rg.id = v_rg.id;
  elsif p_step = 'edit_rule' then
    update manywolf.wa_rotation_groups rg set edit_rule_done_at = now(), updated_at = now() where rg.id = v_rg.id;
  elsif p_step = 'picture' then
    update manywolf.wa_rotation_groups rg set picture_done_at = now(), updated_at = now() where rg.id = v_rg.id;
  elsif p_step = 'picture_failed' then
    update manywolf.wa_rotation_groups rg set picture_tries = rg.picture_tries + 1, updated_at = now()
    where rg.id = v_rg.id;
  else
    update manywolf.wa_rotation_groups rg set invite_code = p_invite_code, invite_checked_at = now(), updated_at = now()
    where rg.id = v_rg.id;
  end if;
  update manywolf.wa_rotation_groups rg set state = 'ready', ready_at = now(), updated_at = now()
  where rg.id = v_rg.id and rg.state = 'creating' and rg.send_rule_done_at is not null
    and rg.edit_rule_done_at is not null and rg.invite_code is not null;
  perform manywolf.wa_rotation_advance(v_rot);
  return 'applied';
end
$$;

-- contagem do grupo (mw-wa-worker, depois da apply_wa_group_members): membros, cliques zerados e a virada
create function manywolf.wa_rotation_after_count(p_group_id uuid, p_workspace_id uuid, p_members int)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rot uuid;
begin
  if p_members is null or p_members < 0 then
    raise exception 'wa_rotation_after_count: membros fora do formato' using errcode = '22023';
  end if;
  select rg.rotation_id into v_rot from manywolf.wa_rotation_groups rg
  where rg.group_id = p_group_id and rg.workspace_id = p_workspace_id;
  if v_rot is null then
    return 'not_rotation';
  end if;
  perform 1 from manywolf.wa_rotations r where r.id = v_rot for update;
  update manywolf.wa_rotation_groups rg
  set members = p_members, counted_at = now(), human_clicks = 0, updated_at = now()
  where rg.group_id = p_group_id;
  perform manywolf.wa_rotation_advance(v_rot);
  return 'counted';
end
$$;

-- f) link de entrada (mw-link, service_role): grava o clique, roda a virada e devolve o destino
create function manywolf.open_wa_entry_link(p_code text, p_bot boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_whatsapp_max constant int := 1024;
  v_r manywolf.wa_rotations%rowtype;
  v_cur manywolf.wa_rotation_groups%rowtype;
begin
  if p_code is null or p_bot is null or p_code !~ '^[A-Za-z0-9]{12}$' then
    return jsonb_build_object('result', 'not_found');
  end if;
  select * into v_r from manywolf.wa_rotations r where r.entry_code = p_code for update;
  if not found then
    return jsonb_build_object('result', 'not_found');
  end if;
  select * into v_cur from manywolf.wa_rotation_groups rg where rg.rotation_id = v_r.id and rg.state = 'current';
  if found then
    insert into manywolf.wa_entry_link_clicks as k (workspace_id, rotation_id, group_id, is_bot, clicked_at, clicks)
    values (v_r.workspace_id, v_r.id, v_cur.group_id, p_bot, manywolf.wa_link_bucket(now()), 1)
    on conflict on constraint wa_entry_link_clicks_bucket_key do update set clicks = k.clicks + 1
      where k.clicks < 250;
    -- robô é redirecionado e fica fora da estimativa
    if not p_bot then
      update manywolf.wa_rotation_groups rg set human_clicks = rg.human_clicks + 1 where rg.id = v_cur.id;
    end if;
  end if;
  perform manywolf.wa_rotation_advance(v_r.id);
  select * into v_cur from manywolf.wa_rotation_groups rg where rg.rotation_id = v_r.id and rg.state = 'current';
  if not found or v_cur.invite_code is null then
    return jsonb_build_object('result', 'unavailable');
  end if;
  if coalesce(v_cur.members, 0) + v_cur.human_clicks >= c_whatsapp_max then
    return jsonb_build_object('result', 'full');
  end if;
  return jsonb_build_object('result', 'redirect', 'url', 'https://chat.whatsapp.com/' || v_cur.invite_code);
end
$$;

-- g) cron mw-wa-rotation (5 min): apaga os cliques do link de entrada com mais de 12 meses; adota ou desiste dos
-- unknown, enfileira criação, etapas, convite e contagem, e roda a virada de cada grupo automático
create function manywolf.run_wa_rotations()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_r manywolf.wa_rotations%rowtype;
  v_u manywolf.wa_rotation_groups%rowtype;
  v_g uuid;
  v_seen timestamptz;
  v_gate text;
  v_n int := 0;
begin
  -- retenção dos cliques do link de entrada: 12 meses (decisão do tech lead, 04/11)
  delete from manywolf.wa_entry_link_clicks k where k.clicked_at < now() - interval '12 months';
  select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
  for v_id in select r.id from manywolf.wa_rotations r order by r.id loop
    select * into v_r from manywolf.wa_rotations r where r.id = v_id for update;
    for v_u in select * from manywolf.wa_rotation_groups rg where rg.rotation_id = v_id and rg.state = 'unknown'
      order by rg.position for update loop
      -- adoção pelo nome exato, grupo visto depois da tentativa e fora de outro grupo automático
      select g.id into v_g from manywolf.wa_groups g
      where g.wa_account_id = v_u.wa_account_id and g.workspace_id = v_u.workspace_id and g.subject = v_u.subject
        and g.created_at >= v_u.attempt_at - interval '5 minutes'
        and not exists (select 1 from manywolf.wa_rotation_groups x where x.group_id = g.id)
      order by g.created_at limit 1;
      if v_g is not null then
        update manywolf.wa_rotation_groups rg
        set group_id = v_g, state = 'creating', unknown_syncs = 0, updated_at = now()
        where rg.id = v_u.id;
      else
        select max(g.synced_at) into v_seen from manywolf.wa_groups g where g.wa_account_id = v_u.wa_account_id;
        if v_seen is not null and v_seen > coalesce(v_u.sync_seen_at, v_u.attempt_at) then
          if v_u.unknown_syncs + 1 >= 2 then
            update manywolf.wa_rotation_groups rg
            set state = 'failed', unknown_syncs = rg.unknown_syncs + 1, sync_seen_at = v_seen,
                error_code = 'sem_grupo', updated_at = now()
            where rg.id = v_u.id;
            perform manywolf.notify_workspace(v_u.workspace_id, 'wa_rotation_create_failed',
              'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
          else
            update manywolf.wa_rotation_groups rg
            set unknown_syncs = rg.unknown_syncs + 1, sync_seen_at = v_seen, updated_at = now()
            where rg.id = v_u.id;
          end if;
        end if;
        perform manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_sync', v_u.wa_account_id,
          jsonb_build_object('wa_account_id', v_u.wa_account_id), interval '30 minutes');
      end if;
      v_g := null;
    end loop;

    -- criação (só com a trava aberta e o grupo automático ativo) e etapas que faltam
    for v_u in select * from manywolf.wa_rotation_groups rg
      where rg.rotation_id = v_id and rg.state = 'creating'
        and (rg.group_id is not null or (coalesce(v_gate, 'closed') <> 'closed' and v_r.status in ('active', 'full')))
    loop
      v_n := v_n + manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_create', v_u.id,
        jsonb_build_object('wa_account_id', v_u.wa_account_id, 'rotation_group_id', v_u.id), interval '5 minutes')::int;
    end loop;
    -- convite de 30 min e foto que falta, nos grupos prontos e no da vez
    for v_u in select * from manywolf.wa_rotation_groups rg
      where rg.rotation_id = v_id and rg.state in ('ready', 'current') and rg.group_id is not null
        and (rg.invite_checked_at is null or rg.invite_checked_at < now() - interval '30 minutes'
             or (v_r.picture_asset_id is not null and rg.picture_done_at is null and rg.picture_tries < 3))
    loop
      v_n := v_n + manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_create', v_u.id,
        jsonb_build_object('wa_account_id', v_u.wa_account_id, 'rotation_group_id', v_u.id), interval '30 minutes')::int;
    end loop;
    -- contagem do grupo da vez e do que está sendo montado (o mesmo job de membros da sincronização; ela atualiza o
    -- número no grupo e como admin, de onde sai o broken)
    for v_u in select * from manywolf.wa_rotation_groups rg
      where rg.rotation_id = v_id and rg.state in ('current', 'creating') and rg.group_id is not null
    loop
      v_n := v_n + manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_members', v_u.group_id,
        jsonb_build_object('wa_account_id', v_u.wa_account_id, 'group_id', v_u.group_id), interval '5 minutes')::int;
    end loop;
    perform manywolf.wa_rotation_advance(v_id);
  end loop;
  return v_n;
end
$$;

-- h) RPCs do front
-- criar (p_id nulo) ou mudar um grupo automático: admin e editor. Devolve {id, entry_code}; o link é
-- <SUPABASE_URL>/functions/v1/mw-link/<entry_code>
create function manywolf.wa_rotation_save(p_workspace_id uuid, p_id uuid, p_wa_account_id uuid,
  p_support_account_id uuid, p_name_base text, p_description text, p_picture_asset_id uuid,
  p_only_admins_send boolean, p_only_admins_edit boolean, p_member_limit int, p_precreate_pct int, p_daily_max int,
  p_first_group_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r manywolf.wa_rotations%rowtype;
  v_name text := btrim(coalesce(p_name_base, ''));
  v_desc text := nullif(btrim(coalesce(p_description, '')), '');
  v_acc uuid;
  v_g manywolf.wa_groups%rowtype;
  v_id uuid;
  v_code text;
  v_rg uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_id is not null then
    select * into v_r from manywolf.wa_rotations r where r.id = p_id and r.workspace_id = p_workspace_id for update;
    if not found then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end if;
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor configuram grupos automáticos.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 1 and 90 then
    raise exception 'O nome tem de 1 a 90 caracteres.' using errcode = '22023';
  end if;
  if v_desc is not null and char_length(v_desc) > 2048 then
    raise exception 'A descrição tem até 2048 caracteres.' using errcode = '22023';
  end if;
  if coalesce(p_member_limit, 1000) not between 50 and 1024 then
    raise exception 'O limite vai de 50 a 1.024 pessoas.' using errcode = '22023';
  end if;
  if coalesce(p_precreate_pct, 80) not between 50 and 95 then
    raise exception 'O próximo grupo é criado entre 50%% e 95%% do limite.' using errcode = '22023';
  end if;
  if coalesce(p_daily_max, 3) not between 1 and 5 then
    raise exception 'Escolha de 1 a 5 grupos novos por dia.' using errcode = '22023';
  end if;
  v_acc := coalesce(v_r.wa_account_id, p_wa_account_id);
  if p_id is not null and p_wa_account_id is distinct from v_r.wa_account_id then
    raise exception 'O número de um grupo automático não muda.' using errcode = '22023';
  end if;
  if p_id is not null and p_first_group_id is not null then
    raise exception 'O primeiro grupo só é escolhido na criação.' using errcode = '22023';
  end if;
  if p_id is null and not exists (select 1 from manywolf.wa_accounts a where a.id = v_acc
      and a.workspace_id = p_workspace_id and a.status = 'connected') then
    raise exception 'O número precisa estar conectado.' using errcode = '22023';
  end if;
  if p_support_account_id is not null and (p_support_account_id = v_acc or not exists (
      select 1 from manywolf.wa_accounts a where a.id = p_support_account_id and a.workspace_id = p_workspace_id
        and a.status = 'connected' and a.phone is not null)) then
    raise exception 'O número de apoio precisa ser outro número conectado deste workspace.' using errcode = '22023';
  end if;
  if p_picture_asset_id is not null and not exists (
      select 1 from manywolf.flow_assets a where a.id = p_picture_asset_id and a.workspace_id = p_workspace_id
        and a.kind = 'image' and a.mime in ('image/png', 'image/jpeg') and a.uploaded_at is not null) then
    raise exception 'Use uma imagem PNG ou JPG já enviada.' using errcode = '22023';
  end if;
  if p_first_group_id is not null then
    select * into v_g from manywolf.wa_groups g where g.id = p_first_group_id and g.workspace_id = p_workspace_id;
    if not found or v_g.wa_account_id <> v_acc or v_g.self_is_member is not true or v_g.self_is_admin is not true then
      raise exception 'O primeiro grupo precisa ser do número escolhido, com o número como admin.' using errcode = '22023';
    end if;
    if exists (select 1 from manywolf.wa_rotation_groups rg where rg.group_id = p_first_group_id) then
      raise exception 'Este grupo já faz parte de outro grupo automático.' using errcode = '22023';
    end if;
  end if;

  if p_id is null then
    loop
      v_code := manywolf.wa_rotation_code();
      begin
        insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, description,
          picture_asset_id, only_admins_send, only_admins_edit, member_limit, precreate_pct, daily_max, entry_code,
          created_by)
        values (p_workspace_id, v_acc, p_support_account_id, v_name, v_desc, p_picture_asset_id,
          coalesce(p_only_admins_send, true), coalesce(p_only_admins_edit, true), coalesce(p_member_limit, 1000),
          coalesce(p_precreate_pct, 80), coalesce(p_daily_max, 3), v_code, auth.uid())
        returning id into v_id;
        exit;
      exception when unique_violation then
        -- código repetido (raríssimo): sorteia outro
        null;
      end;
    end loop;
    -- o grupo que já existe entra como o 1º, sem mexer nas regras nem na foto dele: só falta o convite
    if p_first_group_id is not null then
      insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, group_id,
        state, adopted, send_rule_done_at, edit_rule_done_at, picture_done_at)
      values (p_workspace_id, v_id, v_acc, 1, coalesce(v_g.subject, v_name || ' 1'), p_first_group_id, 'creating',
        true, now(), now(), now())
      returning id into v_rg;
      perform manywolf.enqueue_wa_job(p_workspace_id, 'wa_group_create', v_rg,
        jsonb_build_object('wa_account_id', v_acc, 'rotation_group_id', v_rg), interval '1 minute');
    end if;
  else
    v_id := p_id;
    v_code := v_r.entry_code;
    update manywolf.wa_rotations r
    set support_account_id = p_support_account_id, name_base = v_name, description = v_desc,
        picture_asset_id = p_picture_asset_id, only_admins_send = coalesce(p_only_admins_send, true),
        only_admins_edit = coalesce(p_only_admins_edit, true), member_limit = coalesce(p_member_limit, 1000),
        precreate_pct = coalesce(p_precreate_pct, 80), daily_max = coalesce(p_daily_max, 3), updated_at = now()
    where r.id = p_id;
  end if;
  perform manywolf.wa_rotation_advance(v_id);
  return jsonb_build_object('id', v_id, 'entry_code', v_code);
end
$$;

-- lista (todo papel): só contagens
create function manywolf.wa_rotation_list(p_workspace_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  return jsonb_build_object('items', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'name_base', r.name_base, 'status', r.status, 'entry_code', r.entry_code,
      'current_position', r.current_position,
      'grupos', (select count(*) from manywolf.wa_rotation_groups rg
                 where rg.rotation_id = r.id and rg.state in ('ready', 'current', 'full')),
      'pessoas', (select coalesce(sum(rg.members), 0) from manywolf.wa_rotation_groups rg
                  where rg.rotation_id = r.id and rg.state in ('ready', 'current', 'full')),
      'created_at', r.created_at) order by r.created_at desc, r.id)
    from manywolf.wa_rotations r where r.workspace_id = p_workspace_id), '[]'::jsonb));
end
$$;

-- detalhe (todo papel): configuração, trava de criação, grupos com estado e membros, convite_ok e cliques de 7 dias
create function manywolf.wa_rotation_get(p_workspace_id uuid, p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r manywolf.wa_rotations%rowtype;
  v_gate text;
  v_last timestamptz;
  v_day int;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select * into v_r from manywolf.wa_rotations r where r.id = p_id and r.workspace_id = p_workspace_id;
  if not found then
    raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
  end if;
  select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
  select max(rg.attempt_at), count(*) filter (where rg.attempt_at > now() - interval '24 hours')
  into v_last, v_day
  from manywolf.wa_rotation_groups rg where rg.wa_account_id = v_r.wa_account_id;
  return jsonb_build_object(
    'id', v_r.id, 'name_base', v_r.name_base, 'description', v_r.description,
    'picture_asset_id', v_r.picture_asset_id, 'only_admins_send', v_r.only_admins_send,
    'only_admins_edit', v_r.only_admins_edit, 'member_limit', v_r.member_limit, 'precreate_pct', v_r.precreate_pct,
    'daily_max', v_r.daily_max, 'wa_account_id', v_r.wa_account_id, 'support_account_id', v_r.support_account_id,
    'status', v_r.status, 'entry_code', v_r.entry_code, 'current_position', v_r.current_position,
    'criacao', case coalesce(v_gate, 'closed') when 'open' then 'ligada' when 'test' then 'teste' else 'desligada' end,
    'criados_24h', v_day,
    'proxima_criacao_depois_de', case when v_last > now() - interval '60 minutes' then v_last + interval '60 minutes' end,
    'grupos', coalesce((select jsonb_agg(jsonb_build_object(
        'posicao', rg.position, 'nome', rg.subject, 'estado', rg.state, 'membros', rg.members,
        'contado_em', rg.counted_at, 'convite_ok', rg.invite_code is not null, 'pronto_em', rg.ready_at)
        order by rg.position)
      from manywolf.wa_rotation_groups rg where rg.rotation_id = v_r.id), '[]'::jsonb),
    'cliques_pessoa_7d', (select coalesce(sum(k.clicks), 0) from manywolf.wa_entry_link_clicks k
      where k.rotation_id = v_r.id and not k.is_bot and k.clicked_at > now() - interval '7 days'),
    'cliques_robo_7d', (select coalesce(sum(k.clicks), 0) from manywolf.wa_entry_link_clicks k
      where k.rotation_id = v_r.id and k.is_bot and k.clicked_at > now() - interval '7 days'));
end
$$;

-- pausar (o link fica no grupo da vez e nada é criado) ou voltar: admin e editor
create function manywolf.wa_rotation_pause(p_workspace_id uuid, p_id uuid, p_paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r manywolf.wa_rotations%rowtype;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select * into v_r from manywolf.wa_rotations r where r.id = p_id and r.workspace_id = p_workspace_id for update;
  if not found then
    raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor configuram grupos automáticos.' using errcode = '42501';
  end if;
  if p_paused is null then
    raise exception 'Informe se o grupo automático fica pausado.' using errcode = '22023';
  end if;
  if p_paused then
    update manywolf.wa_rotations r set status = 'paused', updated_at = now() where r.id = p_id;
  elsif v_r.status = 'paused' then
    update manywolf.wa_rotations r set status = 'active', updated_at = now() where r.id = p_id;
    perform manywolf.wa_rotation_advance(p_id);
  end if;
  return jsonb_build_object('status', (select r.status from manywolf.wa_rotations r where r.id = p_id));
end
$$;

-- i) cron e permissões
select cron.schedule('mw-wa-rotation', '*/5 * * * *', $$select manywolf.run_wa_rotations()$$);

revoke execute on function manywolf.set_wa_group_create_gate(text) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_rotation_code() from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_rotation_mark_unknown(uuid) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_rotation_request_create(uuid) from public, anon, authenticated, service_role;
revoke execute on function manywolf.wa_rotation_advance(uuid) from public, anon, authenticated, service_role;
revoke execute on function manywolf.run_wa_rotations() from public, anon, authenticated, service_role;
revoke execute on function manywolf.claim_wa_group_create(uuid, uuid) from public, anon, authenticated;
revoke execute on function manywolf.apply_wa_group_created(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
revoke execute on function manywolf.apply_wa_rotation_step(uuid, uuid, text, text) from public, anon, authenticated;
revoke execute on function manywolf.wa_rotation_after_count(uuid, uuid, int) from public, anon, authenticated;
revoke execute on function manywolf.open_wa_entry_link(text, boolean) from public, anon, authenticated;
grant execute on function manywolf.claim_wa_group_create(uuid, uuid) to service_role;
grant execute on function manywolf.apply_wa_group_created(uuid, uuid, uuid, text, text, text) to service_role;
grant execute on function manywolf.apply_wa_rotation_step(uuid, uuid, text, text) to service_role;
grant execute on function manywolf.wa_rotation_after_count(uuid, uuid, int) to service_role;
grant execute on function manywolf.open_wa_entry_link(text, boolean) to service_role;
revoke execute on function manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int,
  int, int, uuid) from public, anon, service_role;
revoke execute on function manywolf.wa_rotation_list(uuid) from public, anon, service_role;
revoke execute on function manywolf.wa_rotation_get(uuid, uuid) from public, anon, service_role;
revoke execute on function manywolf.wa_rotation_pause(uuid, uuid, boolean) from public, anon, service_role;
grant execute on function manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int,
  int, int, uuid) to authenticated;
grant execute on function manywolf.wa_rotation_list(uuid) to authenticated;
grant execute on function manywolf.wa_rotation_get(uuid, uuid) to authenticated;
grant execute on function manywolf.wa_rotation_pause(uuid, uuid, boolean) to authenticated;

commit;
