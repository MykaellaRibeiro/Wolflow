begin;

-- B19b: número de apoio obrigatório no grupo automático (prova real de 04/11: o WhatsApp recusou criar o grupo sem
-- participante, http_400; decisão do levantamento de 04/11).
-- 1) wa_rotation_save: sem apoio, apoio igual ao principal, de outro workspace, removido, sem número ou não conectado:
--    22023 "Escolha um 2º número conectado para entrar nos grupos novos como admin.".
-- 2) wa_rotation_request_create: sem apoio conectado (grupo automático salvo antes da B19b ou apoio desconectado
--    depois), não reserva, devolve 'support' e avisa o admin (wa_rotation_support); o link continua no grupo da vez.
-- 3) claim_wa_group_create: o create sempre leva o telefone do apoio (de wa_accounts, lido na hora; nunca em log nem nas
--    RPCs do front) e promoteParticipants true; sem apoio conectado, não grava a tentativa, devolve idle 'support' e
--    avisa. O mw-wa-worker já monta o create com o que a claim devolve (sem mudança de Edge).
-- create or replace com as mesmas assinaturas, atributos e grants (corpos da 20270125120000 mais os trechos B19b).

-- a) guarda: as 3 funções da B19 numa versão cada, com o md5 (LF) de antes; nada da B19b
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_create' and p.prosrc like '%B19b%') then
    raise exception 'A B19b já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_rotation_save', 'wa_rotation_request_create', 'claim_wa_group_create')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and (p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) in (
           ('wa_rotation_save', 'b822913ef704283cd4247b81e73c1345'),
           ('wa_rotation_request_create', 'bfee00200ae684f577df31d66d6aa47c'),
           ('claim_wa_group_create', '8122552baa580b3dfa9e90efcd3c5a0a'))) <> 3 then
    raise exception 'wa_rotation_save, wa_rotation_request_create ou claim_wa_group_create diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) save
create or replace function manywolf.wa_rotation_save(p_workspace_id uuid, p_id uuid, p_wa_account_id uuid,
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
  -- B19b: o apoio é obrigatório (o WhatsApp não cria grupo sem participante): outro número conectado do workspace
  if p_support_account_id is null or p_support_account_id = v_acc or not exists (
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

-- c) reserva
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
  -- B19b: sem número de apoio conectado (grupo automático de antes da B19b ou apoio desconectado): não reserva e avisa
  if not exists (select 1 from manywolf.wa_accounts a where a.id = v_r.support_account_id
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

-- d) claim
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
    select a.phone into v_support from manywolf.wa_accounts a
    where a.id = v_r.support_account_id and a.workspace_id = v_r.workspace_id and a.status = 'connected'
      and a.removed_at is null and a.phone is not null;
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

commit;
