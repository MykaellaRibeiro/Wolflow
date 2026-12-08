begin;

-- B19d: o número de apoio do grupo automático pode ser o telefone de alguém da equipe, sem conectar (05/11: o workspace
-- só terá 1 número conectado; o WhatsApp exige 1 participante para criar o grupo, e ele não precisa estar no WolFlow).
-- 1) wa_rotations.support_phone (só dígitos, 55 + DDD + número): sem privilégio para authenticated (a tabela inteira é
--    só pelas RPCs); só a claim_wa_group_create (service_role) o lê; apagar o grupo automático apaga o telefone junto.
-- 2) wa_rotation_save ganha p_support_phone (+55, com ou sem espaço, parêntese, ponto e hífen; default null, então o
--    front de hoje segue igual): conta e telefone juntos, formato inválido ou telefone igual ao do número principal:
--    22023; nenhum dos dois: 22023 da B19b; editar sem mandar apoio mantém o telefone salvo. drop e create (parâmetro
--    novo) com os mesmos atributos e grants; 1 versão.
-- 3) wa_rotation_request_create e claim_wa_group_create: com o telefone, reserva e cria com ele como participante,
--    promovido a admin (o mw-wa-worker já monta o create com o que a claim devolve: sem deploy).
-- 4) apply_wa_group_created: recusa http_400 com o telefone de apoio: failed com o código e aviso
--    wa_rotation_support_phone "O número de apoio não tem WhatsApp ou recusou o grupo.".
-- 5) wa_rotation_get: apoio_tipo (conta | telefone) e apoio_final (4 últimos dígitos).
-- Grupos automáticos já salvos não mudam.

-- a) guarda: B19d já no banco recusa; as 5 funções numa versão cada, com o md5 (LF) de hoje
do $$
begin
  if exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
             and c.table_name = 'wa_rotations' and c.column_name = 'support_phone')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_create' and p.prosrc like '%B19d%') then
    raise exception 'A B19d já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_rotation_save', 'wa_rotation_request_create', 'claim_wa_group_create',
                          'apply_wa_group_created', 'wa_rotation_get')) <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and (p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) in (
           ('wa_rotation_save', '0f3cc63ed5b97cc7712a17f6b519b43d'),
           ('wa_rotation_request_create', 'ea6fdddaaaa981b610f0724cf4b75344'),
           ('claim_wa_group_create', '6369a41c0e4d7b369140c3e5b7339f94'),
           ('apply_wa_group_created', 'cd6d04d5f6fa3bbcf4281a6f9fd30c72'),
           ('wa_rotation_get', '66fd3f4b09e6bddce700c2c9e2e1f6b9'))) <> 5 then
    raise exception 'wa_rotation_save, wa_rotation_request_create, claim_wa_group_create, apply_wa_group_created ou wa_rotation_get diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) o telefone de apoio
alter table manywolf.wa_rotations
  add column support_phone text,
  add constraint wa_rotations_support_phone_check check (support_phone is null or support_phone ~ '^55[1-9]{2}9?[0-9]{8}$'),
  add constraint wa_rotations_support_one_check check (num_nonnulls(support_account_id, support_phone) <= 1);

-- c) save (parâmetro novo: drop e create)
drop function manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int, int, int, uuid);
create function manywolf.wa_rotation_save(p_workspace_id uuid, p_id uuid, p_wa_account_id uuid,
  p_support_account_id uuid, p_name_base text, p_description text, p_picture_asset_id uuid,
  p_only_admins_send boolean, p_only_admins_edit boolean, p_member_limit int, p_precreate_pct int, p_daily_max int,
  p_first_group_id uuid, p_support_phone text default null)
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
  v_tel text := nullif(regexp_replace(coalesce(p_support_phone, ''), '[[:space:]().-]', '', 'g'), '');
  v_phone text;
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
  -- B19b: o apoio é obrigatório (o WhatsApp não cria grupo sem participante). B19d: um número conectado do workspace
  -- ou o telefone de alguém da equipe (+55), nunca os dois; o telefone nunca volta ao front, então editar sem mandar
  -- apoio mantém o telefone salvo
  if p_support_account_id is not null and v_tel is not null then
    raise exception 'Escolha só um número de apoio: um número conectado ou um telefone.' using errcode = '22023';
  end if;
  if v_tel is not null then
    if v_tel !~ '^\+55[1-9]{2}9?[0-9]{8}$' then
      raise exception 'Digite o telefone de apoio com +55, DDD e número, por exemplo +55 11 91234-5678.' using errcode = '22023';
    end if;
    v_phone := substr(v_tel, 2);
    if exists (select 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = p_workspace_id
               and regexp_replace(coalesce(a.phone, ''), '[^0-9]', '', 'g') = v_phone) then
      raise exception 'O telefone de apoio precisa ser diferente do número do grupo automático.' using errcode = '22023';
    end if;
  elsif p_support_account_id is null and v_r.support_phone is not null then
    v_phone := v_r.support_phone;
  elsif p_support_account_id is null or p_support_account_id = v_acc or not exists (
      select 1 from manywolf.wa_accounts a where a.id = p_support_account_id and a.workspace_id = p_workspace_id
        and a.status = 'connected' and a.removed_at is null and a.phone is not null) then
    raise exception 'Escolha um 2º número conectado para entrar nos grupos novos como admin.' using errcode = '22023';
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
        insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, support_phone, name_base,
          description, picture_asset_id, only_admins_send, only_admins_edit, member_limit, precreate_pct, daily_max,
          entry_code, created_by)
        values (p_workspace_id, v_acc, p_support_account_id, v_phone, v_name, v_desc, p_picture_asset_id,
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
    set support_account_id = p_support_account_id, support_phone = v_phone, name_base = v_name, description = v_desc,
        picture_asset_id = p_picture_asset_id, only_admins_send = coalesce(p_only_admins_send, true),
        only_admins_edit = coalesce(p_only_admins_edit, true), member_limit = coalesce(p_member_limit, 1000),
        precreate_pct = coalesce(p_precreate_pct, 80), daily_max = coalesce(p_daily_max, 3), updated_at = now()
    where r.id = p_id;
  end if;
  perform manywolf.wa_rotation_advance(v_id);
  return jsonb_build_object('id', v_id, 'entry_code', v_code);
end
$$;

revoke execute on function manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int,
  int, int, uuid, text) from public, anon, service_role;
grant execute on function manywolf.wa_rotation_save(uuid, uuid, uuid, uuid, text, text, uuid, boolean, boolean, int,
  int, int, uuid, text) to authenticated;

-- d) reserva
create or replace function manywolf.wa_rotation_request_create(p_rotation_id uuid)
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
  -- B19b: sem número de apoio conectado (grupo automático de antes da B19b ou apoio desconectado): não reserva e avisa.
  -- B19d: com o telefone de apoio, reserva
  if v_r.support_phone is null and not exists (select 1 from manywolf.wa_accounts a where a.id = v_r.support_account_id
                 and a.workspace_id = v_r.workspace_id and a.status = 'connected' and a.removed_at is null
                 and a.phone is not null) then
    perform manywolf.notify_workspace(v_r.workspace_id, 'wa_rotation_support',
      'Um grupo automático não cria grupos novos: falta um 2º número conectado (número de apoio). Escolha um número de apoio conectado.');
    return 'support';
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

-- e) claim
create or replace function manywolf.claim_wa_group_create(p_rotation_group_id uuid, p_workspace_id uuid)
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
    -- B19b: o create sempre leva o número de apoio conectado (promovido a admin); sem ele, não cria e avisa
    -- B19d: ou o telefone de apoio digitado (só esta claim, do service_role, o lê)
    v_support := v_r.support_phone;
    if v_support is null then
      select a.phone into v_support from manywolf.wa_accounts a
      where a.id = v_r.support_account_id and a.workspace_id = v_r.workspace_id and a.status = 'connected'
        and a.removed_at is null and a.phone is not null;
    end if;
    if v_support is null then
      perform manywolf.notify_workspace(v_r.workspace_id, 'wa_rotation_support',
      'Um grupo automático não cria grupos novos: falta um 2º número conectado (número de apoio). Escolha um número de apoio conectado.');
      return jsonb_build_object('result', 'idle', 'reason', 'support');
    end if;
    -- grava antes de chamar a Evolution
    update manywolf.wa_rotation_groups rg
    set attempt_at = now(), create_token = gen_random_uuid(), updated_at = now()
    where rg.id = v_rg.id
    returning rg.create_token into v_token;
    return jsonb_build_object('result', 'create', 'token', v_token, 'subject', v_rg.subject,
      'description', v_r.description, 'participants', jsonb_build_array(v_support), 'promote', true);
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

-- f) resultado do create
create or replace function manywolf.apply_wa_group_created(p_rotation_group_id uuid, p_workspace_id uuid, p_token uuid,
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
    -- B19d: com o telefone de apoio, a recusa do WhatsApp (http_400: a Evolution descarta número sem WhatsApp e o grupo
    -- fica sem participante) vira um aviso claro; o telefone nunca entra no aviso
    if p_code = 'http_400' and exists (select 1 from manywolf.wa_rotations r where r.id = v_rot
                                       and r.support_phone is not null) then
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_rotation_support_phone',
        'O número de apoio não tem WhatsApp ou recusou o grupo.');
    else
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_rotation_create_failed',
        'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
    end if;
    return 'failed';
  end if;
  perform manywolf.wa_rotation_mark_unknown(v_rg.id);
  return 'unknown';
end
$$;

-- g) detalhe
create or replace function manywolf.wa_rotation_get(p_workspace_id uuid, p_id uuid)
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
    -- B19d: do apoio, só o tipo e os 4 últimos dígitos (o telefone nunca sai)
    'apoio_tipo', case when v_r.support_phone is not null then 'telefone'
      when v_r.support_account_id is not null then 'conta' end,
    'apoio_final', case when v_r.support_phone is not null then right(v_r.support_phone, 4)
      else (select right(a.phone, 4) from manywolf.wa_accounts a
            where a.id = v_r.support_account_id and a.workspace_id = v_r.workspace_id) end,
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

commit;
