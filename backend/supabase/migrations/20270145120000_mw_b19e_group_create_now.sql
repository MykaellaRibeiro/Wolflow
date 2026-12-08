begin;

-- B19e: criar grupo avulso (ok do tech lead e da dona, 09/11). Um botão "Criar grupo" cria 1 grupo agora pelo número
-- conectado, com nome exato, descrição, foto, regras e o número de apoio obrigatório (como na B19d), pelo mesmo job
-- wa_group_create e pela mesma claim, apply e etapas do grupo automático (o mw-wa-worker não muda: sem deploy).
-- 1) wa_rotations.kind: 'rotation' (o grupo automático, como hoje) ou 'avulso' (1 linha em wa_rotation_groups, posição 1,
--    o nome sem numeração, status active para a claim criar).
-- 2) wa_group_create_now (admin e editor) e wa_group_create_get (todo papel; estado, grupo_id e convite_ok, nunca o
--    jid nem o convite).
-- 3) A mesma trava wa_group_create_gate (closed recusa; test só "MW teste..."). Por número, somando automáticos e
--    avulsos: uma criação por vez, 60 min entre tentativas e até 5 em 24 h (decisão de 09/11; o automático já conta
--    todas as tentativas do número contra o daily_max dele, de 1 a 5).
-- 4) O avulso fica fora de wa_rotation_list, wa_rotation_get, wa_rotation_save, wa_rotation_pause, do link de entrada
--    (open_wa_entry_link), da campanha (wa_group_campaign_save_as) e do lançamento (request_ai_wa_launch): P0002 "Grupo
--    automático não encontrado." ou not_found, como um id que não existe. wa_rotation_advance sai na hora para o
--    avulso (sem virada, grupo da vez nem pré-criação). run_wa_rotations: o avulso passa só pela adoção do unknown e
--    pelas etapas que faltam; convite de 30 min, contagem e virada são do grupo automático.
-- create or replace das 9 funções com o corpo de hoje (md5 com CRLF trocado por LF) e só os trechos marcados B19e;
-- mesmas assinaturas, respostas, atributos e grants.

-- a) guarda: B19e já no banco recusa; as 9 funções numa versão cada, com o md5 (LF) de hoje
do $$
begin
  if exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
             and c.table_name = 'wa_rotations' and c.column_name = 'kind')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('wa_group_create_now', 'wa_group_create_get')) then
    raise exception 'A B19e já está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('wa_rotation_list', 'wa_rotation_get', 'wa_rotation_save', 'wa_rotation_pause', 'wa_rotation_advance', 'run_wa_rotations', 'open_wa_entry_link', 'wa_group_campaign_save_as', 'request_ai_wa_launch')
             group by p.proname having count(*) <> 1)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_rotation_list'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'bc0913457b631786890e467565dae032')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_rotation_get'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '9adebeee369a7b057bfd18fe20dc2316')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_rotation_save'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '192bc2c3eed2417c2851a9d55aa6cf30')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_rotation_pause'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '523e49c95f03dc79b16ea9048ea93248')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_rotation_advance'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c74a7d148c6ee9e4983556e5699800fb')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'run_wa_rotations'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'bbb04207db30a1b8a1f3ab279d0e718c')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'open_wa_entry_link'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '0edb16cccf866de60582c01b2ef0a792')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_save_as'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'f2778d2502a0325c51e4b6e7a4dd974f')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'request_ai_wa_launch'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c5a3ccf264cc2f494f939e454c4a905f') then
    raise exception 'Funções do grupo automático diferentes do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) o tipo da linha
alter table manywolf.wa_rotations
  add column kind text not null default 'rotation',
  add constraint wa_rotations_kind_check check (kind in ('rotation', 'avulso'));
comment on column manywolf.wa_rotations.kind is
  'B19e: rotation (grupo automático) ou avulso (1 grupo criado agora pelo botão "Criar grupo"; fora das listas, do link de entrada, das campanhas e do lançamento).';

-- c) as 9 funções de hoje com o avulso de fora
-- wa_rotation_list: a de 20270125120000, com o trecho B19e
create or replace function manywolf.wa_rotation_list(p_workspace_id uuid)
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
    from manywolf.wa_rotations r where r.workspace_id = p_workspace_id and r.kind = 'rotation'), '[]'::jsonb));
end
$$;

-- wa_rotation_get: a de 20270135120000, com o trecho B19e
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
  -- B19e: o grupo avulso não é grupo automático
  select * into v_r from manywolf.wa_rotations r
  where r.id = p_id and r.workspace_id = p_workspace_id and r.kind = 'rotation';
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

-- wa_rotation_save: a de 20270135120000, com o trecho B19e
create or replace function manywolf.wa_rotation_save(p_workspace_id uuid, p_id uuid, p_wa_account_id uuid,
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
    -- B19e: o grupo avulso não é grupo automático
    select * into v_r from manywolf.wa_rotations r
    where r.id = p_id and r.workspace_id = p_workspace_id and r.kind = 'rotation' for update;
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

-- wa_rotation_pause: a de 20270125120000, com o trecho B19e
create or replace function manywolf.wa_rotation_pause(p_workspace_id uuid, p_id uuid, p_paused boolean)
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
  -- B19e: o grupo avulso não é grupo automático
  select * into v_r from manywolf.wa_rotations r
  where r.id = p_id and r.workspace_id = p_workspace_id and r.kind = 'rotation' for update;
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

-- wa_rotation_advance: a de 20270125120000, com o trecho B19e
create or replace function manywolf.wa_rotation_advance(p_rotation_id uuid)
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
  -- B19e: o grupo avulso não tem virada, grupo da vez nem pré-criação
  if not found or v_r.kind = 'avulso' then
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

-- run_wa_rotations: a de 20270125120000, com o trecho B19e
create or replace function manywolf.run_wa_rotations()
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
    -- B19e: o grupo avulso só passa pela adoção do unknown e pelas etapas que faltam (acima); convite de 30 min,
    -- contagem e virada são do grupo automático
    if v_r.kind = 'rotation' then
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
    end if;
  end loop;
  return v_n;
end
$$;

-- open_wa_entry_link: a de 20270125120000, com o trecho B19e
create or replace function manywolf.open_wa_entry_link(p_code text, p_bot boolean)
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
  -- B19e: o grupo avulso não tem link de entrada
  select * into v_r from manywolf.wa_rotations r where r.entry_code = p_code and r.kind = 'rotation' for update;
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

-- wa_group_campaign_save_as: a de 20270134120000, com o trecho B19e
create or replace function manywolf.wa_group_campaign_save_as(p_actor uuid, p_campaign_id uuid, p_payload jsonb, p_draft_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- B9b: até 80 etapas (eram 30)
  c_max_steps constant int := 80;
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
  v_archived timestamptz;
  -- B19c: grupo automático vinculado (opcional)
  v_rot uuid;
  v_rot_acc uuid;
begin
  -- B9a2 (SECURITY do Codex na B9a): com p_campaign_id, a campanha e o membro antes de tudo; quem não é membro do
  -- workspace dela recebe o mesmo P0002 para arquivada, não arquivada e inexistente, com qualquer payload. Depois: a
  -- arquivada (P0002), o papel (42501) e o payload (22023). Criar (p_campaign_id nulo) fica como antes.
  if p_campaign_id is not null then
    select c.workspace_id, c.archived_at into v_ws, v_archived from manywolf.wa_group_campaigns c
    where c.id = p_campaign_id;
    if v_ws is null or not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if v_archived is not null then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if p_campaign_id is null then
    begin
      v_ws := (p_payload->>'workspace_id')::uuid;
    exception when others then
      v_ws := null;
    end;
    if v_ws is null or not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
  else
    -- trava 0: campanha (a arquivada entre a 1ª leitura e a trava também dá P0002)
    select c.status, c.draft_revision, c.wa_account_id into v_status, v_rev, v_old_acc
    from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws
      and c.archived_at is null for update;
    if not found then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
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
  -- B19c: rotation_id opcional (nulo ou ausente: sem vínculo); do workspace (senão P0002) e do mesmo número da campanha
  -- (senão 22023). Os grupos novos dele entram nas próximas mensagens pelo run_wa_group_campaigns
  if p_payload->>'rotation_id' is not null then
    begin
      v_rot := (p_payload->>'rotation_id')::uuid;
    exception when others then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end;
    -- B19e: o grupo avulso não entra na campanha
    select r.wa_account_id into v_rot_acc from manywolf.wa_rotations r
    where r.id = v_rot and r.workspace_id = v_ws and r.kind = 'rotation';
    if not found then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end if;
    if v_rot_acc is distinct from v_acc then
      raise exception 'O grupo automático precisa ser do mesmo número da campanha.' using errcode = '22023';
    end if;
  end if;
  if jsonb_typeof(coalesce(p_payload->'steps', '[]'::jsonb)) <> 'array' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_payload->'steps', '[]'::jsonb)) > c_max_steps then
    raise exception 'A campanha pode ter até 80 mensagens.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x
             where x->>'id' is not null group by x->>'id' having count(*) > 1) then
    raise exception 'Mensagem repetida na campanha.' using errcode = '22023';
  end if;

  if p_campaign_id is null then
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, rotation_id, created_by)
    values (v_ws, v_acc, v_name, v_groups, v_rot, p_actor)
    returning id, draft_revision into v_id, v_rev;
  else
    v_id := p_campaign_id;
    update manywolf.wa_group_campaigns c
    set wa_account_id = v_acc, name = v_name, group_ids = v_groups, rotation_id = v_rot,
        draft_revision = c.draft_revision + 1,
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

-- request_ai_wa_launch: a de 20270138120000, com o trecho B19e
create or replace function manywolf.request_ai_wa_launch(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_briefing text, p_group_created_on date, p_live_at timestamp, p_live_url text, p_tone text,
  p_rotation_id uuid default null, p_transcript text default null, p_pdf_asset_id uuid default null,
  p_media jsonb default null, p_offer_url text default null, p_offer_ends_at timestamp default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_manual uuid;
  v_manual_version int;
  v_tz text;
  v_today date;
  v_text text := btrim(coalesce(p_briefing, ''));
  v_transcript text;
  v_media jsonb := coalesce(p_media, '[]'::jsonb);
  v_out jsonb := '[]'::jsonb;
  v_x jsonb;
  v_asset uuid;
  v_desc text;
  v_type text;
  v_problem text;
  v_rot_acc uuid;
  v_ends timestamp;
  v_a record;
  v_id uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite gerar rascunho por IA.' using errcode = '42501';
  end if;
  select m.id, m.version into v_manual, v_manual_version from manywolf.wa_launch_manuals m where m.is_active;
  if v_manual is null then
    raise exception 'Cadastre o manual de disparos antes de gerar a campanha.' using errcode = '22023';
  end if;
  -- número, grupos e grupo automático: as regras da B18 e da B19c
  if p_wa_account_id is null or not exists (select 1 from manywolf.wa_accounts a
                                            where a.id = p_wa_account_id and a.workspace_id = p_workspace_id
                                              and a.provider = 'evolution' and a.removed_at is null) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(coalesce(p_group_ids, '{}')) gid
             where gid is null or not exists (select 1 from manywolf.wa_groups g
               where g.id = gid and g.wa_account_id = p_wa_account_id and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_rotation_id is not null then
    select r.wa_account_id into v_rot_acc from manywolf.wa_rotations r
    where r.id = p_rotation_id and r.workspace_id = p_workspace_id and r.kind = 'rotation';
    if not found then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end if;
    if v_rot_acc is distinct from p_wa_account_id then
      raise exception 'O grupo automático precisa ser do mesmo número da campanha.' using errcode = '22023';
    end if;
  end if;
  if coalesce(cardinality(p_group_ids), 0) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(p_group_ids) gid) <> cardinality(p_group_ids) then
    raise exception 'Grupo repetido na campanha.' using errcode = '22023';
  end if;
  -- material
  if v_text = '' or char_length(v_text) > 8000 then
    raise exception 'O briefing precisa ter de 1 a 8.000 caracteres.' using errcode = '22023';
  end if;
  if char_length(p_transcript) > 1000000 then
    raise exception 'A transcrição pode ter até 60.000 caracteres.' using errcode = '22023';
  end if;
  v_transcript := manywolf.launch_transcript_clean(p_transcript);
  if char_length(v_transcript) > 60000 then
    raise exception 'A transcrição pode ter até 60.000 caracteres.' using errcode = '22023';
  end if;
  if p_pdf_asset_id is not null then
    select a.kind, a.mime, a.size_bytes, a.uploaded_at into v_a
    from manywolf.flow_assets a where a.id = p_pdf_asset_id and a.workspace_id = p_workspace_id;
    if not found then
      raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
    end if;
    if v_a.uploaded_at is null then
      raise exception 'O arquivo ainda não terminou de enviar.' using errcode = '22023';
    end if;
    if v_a.kind <> 'file' or v_a.mime <> 'application/pdf' then
      raise exception 'O material precisa ser um PDF.' using errcode = '22023';
    end if;
    if v_a.size_bytes > 10000000 then
      raise exception 'O PDF pode ter até 10 MB.' using errcode = '22023';
    end if;
  end if;
  -- mídias já enviadas: imagem, vídeo ou áudio que podem sair no WhatsApp, cada uma com a descrição
  if jsonb_typeof(v_media) <> 'array' then
    raise exception 'Mídias fora do formato.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_media) > 20 then
    raise exception 'Escolha até 20 mídias.' using errcode = '22023';
  end if;
  for v_x in select e from jsonb_array_elements(v_media) e loop
    if jsonb_typeof(v_x) <> 'object' or jsonb_typeof(v_x->'asset_id') <> 'string'
       or jsonb_typeof(v_x->'description') <> 'string'
       or v_x->>'asset_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'Mídias fora do formato.' using errcode = '22023';
    end if;
    v_asset := (v_x->>'asset_id')::uuid;
    v_desc := btrim(v_x->>'description');
    if v_desc = '' or char_length(v_desc) > 200 then
      raise exception 'Cada mídia precisa de uma descrição de 1 a 200 caracteres.' using errcode = '22023';
    end if;
    v_problem := manywolf.wa_group_media_problem(p_workspace_id, v_asset);
    if v_problem = 'missing' then
      raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
    end if;
    if v_problem = 'not_uploaded' then
      raise exception 'O arquivo ainda não terminou de enviar.' using errcode = '22023';
    end if;
    select manywolf.wa_group_media_type(a.kind, a.mime) into v_type
    from manywolf.flow_assets a where a.id = v_asset and a.workspace_id = p_workspace_id;
    if v_problem = 'type' or v_type is null or v_type not in ('image', 'video', 'audio') then
      raise exception 'As mídias precisam ser imagem, vídeo ou áudio.' using errcode = '22023';
    end if;
    if v_problem = 'size' then
      raise exception 'A imagem pode ter até 5 MB; vídeo, áudio e PDF, até 16 MB.' using errcode = '22023';
    end if;
    if exists (select 1 from jsonb_array_elements(v_out) o where o->>'asset_id' = v_asset::text) then
      raise exception 'Mídia repetida.' using errcode = '22023';
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('asset_id', v_asset, 'kind', v_type, 'description', v_desc));
  end loop;
  -- datas no fuso do workspace; o fim da oferta padrão: o dia seguinte ao da live, às 21:00
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_today := (now() at time zone v_tz)::date;
  if p_live_at is null or p_live_at::date not between v_today + 1 and v_today + 60 then
    raise exception 'Escolha a live entre amanhã e daqui a 60 dias.' using errcode = '22023';
  end if;
  if p_group_created_on is null or p_group_created_on > p_live_at::date then
    raise exception 'O grupo precisa ser criado até o dia da live.' using errcode = '22023';
  end if;
  v_ends := coalesce(date_trunc('minute', p_offer_ends_at), (p_live_at::date + 1) + time '21:00');
  if v_ends <= p_live_at then
    raise exception 'O fim da oferta precisa ser depois do início da live.' using errcode = '22023';
  end if;
  if v_ends::date - greatest(p_group_created_on, v_today) + 1 > 30 then
    raise exception 'Do início da campanha ao fim da oferta, o período pode ter até 30 dias.' using errcode = '22023';
  end if;
  -- links
  if p_live_url is null or char_length(p_live_url) > 2048 or p_live_url !~* '^https://[^[:space:]/?#]+'
     or p_live_url ~ '[[:space:][:cntrl:]]' then
    raise exception 'O link da live precisa começar com https:// e ter até 2048 caracteres.' using errcode = '22023';
  end if;
  if p_offer_url is not null and (char_length(p_offer_url) > 2048 or p_offer_url !~* '^https://[^[:space:]/?#]+'
                                  or p_offer_url ~ '[[:space:][:cntrl:]]') then
    raise exception 'O link da oferta precisa começar com https:// e ter até 2048 caracteres.' using errcode = '22023';
  end if;
  if p_tone is null or p_tone not in ('direto', 'animado', 'formal') then
    raise exception 'Escolha o tom: direto, animado ou formal.' using errcode = '22023';
  end if;
  -- B18: 10 por hora e 30 por dia por workspace, somando todos os rascunhos por IA
  perform manywolf.ai_draft_quota_check(p_workspace_id);

  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, created_by)
  values (p_workspace_id, 'wa_launch', v_text, jsonb_build_object('wa_account_id', p_wa_account_id,
    'group_ids', to_jsonb(p_group_ids), 'rotation_id', p_rotation_id, 'transcript', v_transcript,
    'pdf_asset_id', p_pdf_asset_id, 'media', v_out, 'group_created_on', to_char(p_group_created_on, 'YYYY-MM-DD'),
    'live_at', to_char(p_live_at, 'YYYY-MM-DD"T"HH24:MI'), 'live_url', p_live_url, 'offer_url', p_offer_url,
    'offer_ends_at', to_char(v_ends, 'YYYY-MM-DD"T"HH24:MI'), 'tone', p_tone, 'timezone', v_tz,
    'manual_id', v_manual, 'manual_version', v_manual_version), auth.uid())
  returning id into v_id;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'ai_flow_draft', jsonb_build_object('draft_id', v_id), 'ai_flow_draft:' || v_id);
  return v_id;
end
$$;

-- d) grupo avulso: cria 1 grupo agora pelo número conectado (admin e editor), pelo mesmo job e pela mesma claim do
-- grupo automático. Erros na ordem P0002 (workspace) → 42501 → P0002 (número) → 22023
create function manywolf.wa_group_create_now(p_workspace_id uuid, p_wa_account_id uuid, p_name text,
  p_description text, p_picture_asset_id uuid, p_only_admins_send boolean, p_only_admins_edit boolean,
  p_support_account_id uuid, p_support_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_groups constant int := 500;
  c_daily_max constant int := 5;
  v_name text := btrim(coalesce(p_name, ''));
  v_desc text := nullif(btrim(coalesce(p_description, '')), '');
  v_tel text := nullif(regexp_replace(coalesce(p_support_phone, ''), '[[:space:]().-]', '', 'g'), '');
  v_phone text;
  v_status text;
  v_gate text;
  v_code text;
  v_id uuid;
  v_rg uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor criam grupos.' using errcode = '42501';
  end if;
  select a.status into v_status from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null;
  if not found then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if char_length(v_name) not between 1 and 90 then
    raise exception 'O nome tem de 1 a 90 caracteres.' using errcode = '22023';
  end if;
  if v_desc is not null and char_length(v_desc) > 2048 then
    raise exception 'A descrição tem até 2048 caracteres.' using errcode = '22023';
  end if;
  if v_status is distinct from 'connected' then
    raise exception 'O número precisa estar conectado.' using errcode = '22023';
  end if;
  -- o apoio, como na B19b e na B19d: um número conectado do workspace ou o telefone de alguém da equipe, nunca os dois
  if p_support_account_id is not null and v_tel is not null then
    raise exception 'Escolha só um número de apoio: um número conectado ou um telefone.' using errcode = '22023';
  end if;
  if v_tel is not null then
    if v_tel !~ '^\+55[1-9]{2}9?[0-9]{8}$' then
      raise exception 'Digite o telefone de apoio com +55, DDD e número, por exemplo +55 11 91234-5678.' using errcode = '22023';
    end if;
    v_phone := substr(v_tel, 2);
    if exists (select 1 from manywolf.wa_accounts a where a.id = p_wa_account_id
               and regexp_replace(coalesce(a.phone, ''), '[^0-9]', '', 'g') = v_phone) then
      raise exception 'O telefone de apoio precisa ser diferente do número que cria o grupo.' using errcode = '22023';
    end if;
  elsif p_support_account_id is null or p_support_account_id = p_wa_account_id or not exists (
      select 1 from manywolf.wa_accounts a where a.id = p_support_account_id and a.workspace_id = p_workspace_id
        and a.status = 'connected' and a.removed_at is null and a.phone is not null) then
    raise exception 'Escolha um 2º número conectado para entrar nos grupos novos como admin.' using errcode = '22023';
  end if;
  if p_picture_asset_id is not null and not exists (
      select 1 from manywolf.flow_assets a where a.id = p_picture_asset_id and a.workspace_id = p_workspace_id
        and a.kind = 'image' and a.mime in ('image/png', 'image/jpeg') and a.uploaded_at is not null) then
    raise exception 'Use uma imagem PNG ou JPG já enviada.' using errcode = '22023';
  end if;
  -- a mesma trava do grupo automático (closed, test, open)
  select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
  if coalesce(v_gate, 'closed') = 'closed' then
    raise exception 'A criação de grupos pelo WolFlow está desligada pela Wolf.' using errcode = '22023';
  end if;
  if v_gate = 'test' and left(v_name, 8) <> 'MW teste' then
    raise exception 'Com a criação em teste, o nome do grupo precisa começar com "MW teste".' using errcode = '22023';
  end if;
  -- por número, somando automáticos e avulsos: uma criação por vez, 60 min entre tentativas e até 5 em 24 h
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_group_create:' || p_wa_account_id::text, 0));
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = p_wa_account_id and rg.group_id is null
               and rg.state in ('creating', 'unknown')) then
    raise exception 'Este número já está criando um grupo. Espere ele ficar pronto.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = p_wa_account_id and rg.attempt_at > now() - interval '60 minutes') then
    raise exception 'Espere 60 minutos entre um grupo novo e outro neste número.' using errcode = '22023';
  end if;
  if (select count(*) from manywolf.wa_rotation_groups rg
      where rg.wa_account_id = p_wa_account_id and rg.attempt_at > now() - interval '24 hours') >= c_daily_max then
    raise exception 'Este número já criou 5 grupos nas últimas 24 horas. Tente de novo amanhã.' using errcode = '22023';
  end if;
  if (select count(*) from manywolf.wa_groups g
      where g.wa_account_id = p_wa_account_id and g.self_is_member) >= c_max_groups then
    raise exception 'Este número chegou a 500 grupos ativos.' using errcode = '22023';
  end if;

  loop
    v_code := manywolf.wa_rotation_code();
    begin
      insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, support_phone, name_base,
        description, picture_asset_id, only_admins_send, only_admins_edit, entry_code, created_by, kind)
      values (p_workspace_id, p_wa_account_id, case when v_phone is null then p_support_account_id end, v_phone, v_name,
        v_desc, p_picture_asset_id, coalesce(p_only_admins_send, true), coalesce(p_only_admins_edit, true), v_code,
        auth.uid(), 'avulso')
      returning id into v_id;
      exit;
    exception when unique_violation then
      -- código repetido (raríssimo): sorteia outro
      null;
    end;
  end loop;
  -- o nome exato, sem numeração
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state,
    create_token)
  values (p_workspace_id, v_id, p_wa_account_id, 1, v_name, 'creating', gen_random_uuid())
  returning id into v_rg;
  perform manywolf.enqueue_wa_job(p_workspace_id, 'wa_group_create', v_rg,
    jsonb_build_object('wa_account_id', p_wa_account_id, 'rotation_group_id', v_rg), interval '1 minute');
  return jsonb_build_object('id', v_id);
end
$$;

-- e) estado do grupo avulso (todo papel): nunca o jid nem o convite
create function manywolf.wa_group_create_get(p_workspace_id uuid, p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rg manywolf.wa_rotation_groups%rowtype;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select rg.* into v_rg from manywolf.wa_rotations r
  join manywolf.wa_rotation_groups rg on rg.rotation_id = r.id
  where r.id = p_id and r.workspace_id = p_workspace_id and r.kind = 'avulso';
  if not found then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  return jsonb_build_object('estado', v_rg.state, 'grupo_id', v_rg.group_id, 'convite_ok', v_rg.invite_code is not null);
end
$$;

revoke execute on function manywolf.wa_group_create_now(uuid, uuid, text, text, uuid, boolean, boolean, uuid, text)
  from public, anon, service_role;
revoke execute on function manywolf.wa_group_create_get(uuid, uuid) from public, anon, service_role;
grant execute on function manywolf.wa_group_create_now(uuid, uuid, text, text, uuid, boolean, boolean, uuid, text)
  to authenticated;
grant execute on function manywolf.wa_group_create_get(uuid, uuid) to authenticated;

commit;
