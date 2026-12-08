begin;

-- Correções da auditoria de 14/11 no WhatsApp (revisor no lugar do Codex; tech lead e dona). create or replace das
-- 11 funções com o corpo de hoje (pg_get_functiondef do banco de construção, md5 com CRLF trocado por LF) e só
-- os trechos marcados "auditoria 14/11"; mesmas assinaturas, atributos e grants.
-- (3) B19: as tentativas de criação de grupo numa tabela só de inserção (wa_group_create_attempts), gravada pela
--     claim_wa_group_create; o intervalo de 60 min e o teto por dia (grupo automático e avulso, até 5) contam dela (a
--     posição repetida apagava a tentativa anterior). wa_rotation_request_create pega o lock do número sem esperar
--     ('busy'). O avulso com o grupo criado e sem convite falha (sem_convite) quando a sincronização viu o número fora
--     do admin ou 24 h depois da tentativa. O telefone de apoio digitado do avulso sai no created e no failed.
-- (4) B17a: wa_group_forget_person apaga também os webhook_events da Evolution das contas do workspace que citam o
--     número ou os jids da pessoa (devolve 'webhooks'); wa_group_retention leva também os failed com mais de 30 dias.
-- (5) "@all" só como palavra solta, (^|\s)@all(\s|$), na create e na update do disparo e no save da campanha (o
--     mw-wa-worker usa o mesmo teste); o id da mensagem da campanha pelo uuid; wa_link_ranking pelo índice novo
--     (workspace_id, md5(target_url), created_at desc).
-- Edges que mudam junto: mw-wa-worker (404 da instância, @all, prazo do Storage) e mw-flow-ai (contato depois da
-- correção do formato). Nenhuma resposta de RPC usada por Edge muda (forget_person ganha uma chave, só o front lê).

-- a) guarda: a correção já no banco recusa; as 11 funções numa versão cada, com o md5 (LF) de hoje
do $$
declare
  v_bad text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'wa_group_forget_person'
               and p.prosrc like '%WA auditoria 14/11%') then
    raise exception 'As correções WA da auditoria de 14/11 já estão no banco; nada foi aplicado.';
  end if;
  select string_agg(e.fn, ', ' order by e.fn) into v_bad
  from (values
    ('wa_rotation_request_create', 'a58c5645beedcb2bd92fa0bad3d68af9'),
    ('claim_wa_group_create', 'b23adc391a972e14589b9cc1141199ed'),
    ('wa_group_create_now', 'b4d9ee4904ea288512dc5b3b230e06e5'),
    ('run_wa_rotations', '514008d5f1d1adfc9f814a864c4c8518'),
    ('apply_wa_group_created', '2d2defc81b5c502589e4737dc0b7076e'),
    ('wa_group_forget_person', 'f65895bd2439aced4a6a9eda6cef5c5d'),
    ('wa_group_retention', 'a11889d62e7935b645553e07d096b8ae'),
    ('create_wa_group_broadcast', '51dbcf9f06495124726cde25541e550a'),
    ('update_wa_group_broadcast', '188c8dae00ff2f7a556c59d98a654fbf'),
    ('wa_group_campaign_save_as', '625d7a852f8849f4e78bc8cacf48207b'),
    ('wa_link_ranking', '779b920167bbecf513a6e7edae621fb7')
  ) e(fn, md5)
  where (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = e.fn) <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = e.fn
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = e.md5);
  if v_bad is not null then
    raise exception 'Função diferente do esperado (%); nada foi aplicado.', v_bad;
  end if;
  if to_regclass('manywolf.wa_group_create_attempts') is not null then
    raise exception 'manywolf.wa_group_create_attempts já existe; nada foi aplicado.';
  end if;
end
$$;

-- b) B19 (item 3): as tentativas de criação de grupo, uma linha por tentativa, só inserção (a claim grava antes de
-- chamar a Evolution); o intervalo de 60 min e o teto por dia contam daqui. Sem chave para o grupo automático: apagar o
-- grupo ou o avulso não zera a conta do número. Sem privilégio para ninguém (só as funções security definer)
create table manywolf.wa_group_create_attempts (
  id bigserial primary key,
  workspace_id uuid not null,
  wa_account_id uuid not null,
  rotation_group_id uuid,
  attempted_at timestamptz not null default now(),
  constraint wa_group_create_attempts_account_fkey foreign key (wa_account_id, workspace_id)
    references manywolf.wa_accounts (id, workspace_id) on delete cascade
);
create index wa_group_create_attempts_account_idx on manywolf.wa_group_create_attempts (wa_account_id, attempted_at);
alter table manywolf.wa_group_create_attempts enable row level security;
revoke all on table manywolf.wa_group_create_attempts from public, anon, authenticated, service_role;
revoke all on sequence manywolf.wa_group_create_attempts_id_seq from public, anon, authenticated, service_role;

create function manywolf.wa_group_create_attempts_insert_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'wa_group_create_attempts: só inserção' using errcode = '42501';
end
$$;
revoke execute on function manywolf.wa_group_create_attempts_insert_only() from public, anon, authenticated, service_role;
create trigger wa_group_create_attempts_insert_only before update on manywolf.wa_group_create_attempts
  for each row execute function manywolf.wa_group_create_attempts_insert_only();

-- as tentativas de antes (uma por posição: a repetida já tinha apagado a anterior)
insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
select rg.workspace_id, rg.wa_account_id, rg.id, rg.attempt_at from manywolf.wa_rotation_groups rg
where rg.attempt_at is not null;

-- c) item 5: o índice do ranking pelo md5 do destino (o destino tem até 2.048 caracteres; com acento ou emoji passa do
-- teto da linha do btree e o envio falharia ao gravar o link)
drop index manywolf.wa_tracked_links_workspace_url_idx;
create index wa_tracked_links_workspace_url_md5_idx
  on manywolf.wa_tracked_links (workspace_id, md5(target_url), created_at desc);

-- d) as funções de hoje com os trechos da auditoria
CREATE OR REPLACE FUNCTION manywolf.wa_rotation_request_create(p_rotation_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
  -- auditoria 14/11: sem esperar o lock do número (quem chama já segura o grupo automático; o avulso pega o lock do
  -- número primeiro): com outra criação no número, 'busy' e o próximo ciclo tenta de novo
  if not pg_try_advisory_xact_lock(hashtextextended('mw_wa_group_create:' || v_r.wa_account_id::text, 0)) then
    return 'busy';
  end if;
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = v_r.wa_account_id and rg.group_id is null
               and rg.state in ('creating', 'unknown')) then
    return 'busy';
  end if;
  -- auditoria 14/11: intervalo e teto pelas tentativas gravadas (a posição repetida não apaga a anterior)
  if exists (select 1 from manywolf.wa_group_create_attempts t
             where t.wa_account_id = v_r.wa_account_id and t.attempted_at > now() - interval '60 minutes') then
    return 'interval';
  end if;
  if (select count(*) from manywolf.wa_group_create_attempts t
      where t.wa_account_id = v_r.wa_account_id and t.attempted_at > now() - interval '24 hours') >= v_r.daily_max then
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
$function$;

CREATE OR REPLACE FUNCTION manywolf.claim_wa_group_create(p_rotation_group_id uuid, p_workspace_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    -- auditoria 14/11: cada tentativa vira uma linha (o intervalo e o teto por dia contam daqui)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id)
    values (v_rg.workspace_id, v_rg.wa_account_id, v_rg.id);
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
$function$;

CREATE OR REPLACE FUNCTION manywolf.wa_group_create_now(p_workspace_id uuid, p_wa_account_id uuid, p_name text, p_description text, p_picture_asset_id uuid, p_only_admins_send boolean, p_only_admins_edit boolean, p_support_account_id uuid, p_support_phone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  -- B19f: o lock do número vem antes de conferir conta, apoio e trava (Codex da B19e): com outra criação
  -- segurando o lock, quem espera confere tudo depois, com o que ela gravou
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_group_create:' || coalesce(p_wa_account_id::text, ''), 0));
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
  -- por número, somando automáticos e avulsos (sob o lock do número, pego acima): uma criação por vez, 60 min entre
  -- tentativas e até 5 em 24 h
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = p_wa_account_id and rg.group_id is null
               and rg.state in ('creating', 'unknown')) then
    raise exception 'Este número já está criando um grupo. Espere ele ficar pronto.' using errcode = '22023';
  end if;
  -- auditoria 14/11: intervalo e teto de 5 pelas tentativas gravadas (a posição repetida não apaga a anterior)
  if exists (select 1 from manywolf.wa_group_create_attempts t
             where t.wa_account_id = p_wa_account_id and t.attempted_at > now() - interval '60 minutes') then
    raise exception 'Espere 60 minutos entre um grupo novo e outro neste número.' using errcode = '22023';
  end if;
  if (select count(*) from manywolf.wa_group_create_attempts t
      where t.wa_account_id = p_wa_account_id and t.attempted_at > now() - interval '24 hours') >= c_daily_max then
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
$function$;

CREATE OR REPLACE FUNCTION manywolf.run_wa_rotations()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  -- B19f: o avulso só entra com a criação pendente (creating ou unknown); o pronto e o que falhou não são lidos nem
  -- travados (Codex da B19e)
  for v_id in select r.id from manywolf.wa_rotations r
    where r.kind = 'rotation' or exists (select 1 from manywolf.wa_rotation_groups rg
      where rg.rotation_id = r.id and rg.state in ('creating', 'unknown'))
    order by r.id loop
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
        -- auditoria 14/11: o telefone de apoio digitado do avulso sai quando a criação termina
        update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_id and r.kind = 'avulso' and r.support_phone is not null;
      else
        select max(g.synced_at) into v_seen from manywolf.wa_groups g where g.wa_account_id = v_u.wa_account_id;
        if v_seen is not null and v_seen > coalesce(v_u.sync_seen_at, v_u.attempt_at) then
          if v_u.unknown_syncs + 1 >= 2 then
            update manywolf.wa_rotation_groups rg
            set state = 'failed', unknown_syncs = rg.unknown_syncs + 1, sync_seen_at = v_seen,
                error_code = 'sem_grupo', updated_at = now()
            where rg.id = v_u.id;
            -- B19f: o aviso do grupo avulso tem tipo e texto próprios
            if v_r.kind = 'avulso' then
              -- auditoria 14/11: o telefone de apoio digitado do avulso sai quando a criação termina
              update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_id and r.kind = 'avulso' and r.support_phone is not null;
              perform manywolf.notify_workspace(v_u.workspace_id, 'wa_group_create_failed',
                'Não foi possível criar o grupo "' || v_u.subject
                || '". Confira o número e o número de apoio e tente de novo.');
            else
              perform manywolf.notify_workspace(v_u.workspace_id, 'wa_rotation_create_failed',
                'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
            end if;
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

    -- auditoria 14/11: o avulso com o grupo criado e sem convite (o inviteCode dá 404 quando o número não é admin)
    -- falha quando a sincronização viu o número fora do admin ou 24 h depois da tentativa; não fica tentando
    if v_r.kind = 'avulso' then
      for v_u in select rg.* from manywolf.wa_rotation_groups rg
        join manywolf.wa_groups g on g.id = rg.group_id
        where rg.rotation_id = v_id and rg.state = 'creating' and rg.invite_code is null
          and (g.self_is_admin is false or rg.attempt_at < now() - interval '24 hours')
        order by rg.position for update of rg
      loop
        update manywolf.wa_rotation_groups rg set state = 'failed', error_code = 'sem_convite', updated_at = now()
        where rg.id = v_u.id;
        update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_id and r.kind = 'avulso' and r.support_phone is not null;
        perform manywolf.notify_workspace(v_u.workspace_id, 'wa_group_create_failed',
          'Não foi possível criar o grupo "' || v_u.subject
          || '". Confira o número e o número de apoio e tente de novo.');
      end loop;
    end if;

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
$function$;

CREATE OR REPLACE FUNCTION manywolf.apply_wa_group_created(p_rotation_group_id uuid, p_workspace_id uuid, p_token uuid, p_outcome text, p_group_jid text, p_code text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    -- auditoria 14/11: o telefone de apoio digitado do avulso sai quando a criação termina
    update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_rot and r.kind = 'avulso' and r.support_phone is not null;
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
    -- B19f: o aviso do grupo avulso tem tipo e texto próprios (Codex da B19e)
    elsif exists (select 1 from manywolf.wa_rotations r where r.id = v_rot and r.kind = 'avulso') then
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_group_create_failed',
        'Não foi possível criar o grupo "' || v_rg.subject
        || '". Confira o número e o número de apoio e tente de novo.');
    else
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_rotation_create_failed',
        'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
    end if;
    -- auditoria 14/11: o telefone de apoio digitado do avulso sai quando a criação termina (depois do aviso, que o lê)
    update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_rot and r.kind = 'avulso' and r.support_phone is not null;
    return 'failed';
  end if;
  perform manywolf.wa_rotation_mark_unknown(v_rg.id);
  return 'unknown';
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.wa_group_forget_person(p_workspace_id uuid, p_phone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_jids text[];
  v_part int;
  v_ev int;
  v_act int;
  v_votes int;
  v_hooks int;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só admin pode apagar os dados de uma pessoa.' using errcode = '42501';
  end if;
  if p_phone is null or p_phone !~ '^[0-9]{8,15}$' then
    raise exception 'Informe o número só com dígitos (de 8 a 15).' using errcode = '22023';
  end if;
  select coalesce(array_agg(distinct j), '{}') into v_jids
  from (
    select gp.participant_jid as j from manywolf.wa_group_participants gp
    where gp.workspace_id = p_workspace_id and gp.phone = p_phone
    union all
    select x.participant_jid from manywolf.wa_group_activity x
    where x.workspace_id = p_workspace_id and x.phone = p_phone
    union all
    select v.voter_jid from manywolf.wa_group_poll_votes v
    where v.workspace_id = p_workspace_id and v.voter_phone = p_phone and v.voter_jid is not null
  ) s;

  delete from manywolf.wa_group_events e
  where e.workspace_id = p_workspace_id and (e.phone = p_phone or e.participant_jid = any (v_jids));
  get diagnostics v_ev = row_count;
  delete from manywolf.wa_group_participants gp
  where gp.workspace_id = p_workspace_id and (gp.phone = p_phone or gp.participant_jid = any (v_jids));
  get diagnostics v_part = row_count;
  delete from manywolf.wa_group_activity x
  where x.workspace_id = p_workspace_id and (x.phone = p_phone or x.participant_jid = any (v_jids));
  get diagnostics v_act = row_count;
  update manywolf.wa_group_poll_votes v
  set voter_jid = null, voter_phone = null, voter_name = null, updated_at = now()
  where v.workspace_id = p_workspace_id and (v.voter_phone = p_phone or v.voter_jid = any (v_jids));
  get diagnostics v_votes = row_count;
  -- WA auditoria 14/11: os eventos crus da Evolution das contas do workspace que citam o número (como jid ou o texto
  -- exato) ou um dos jids da pessoa; o pendente e o em processamento ficam (o job ainda vai lê-los; a retenção de 30 dias os leva)
  delete from manywolf.webhook_events w
  where w.provider = 'evolution' and w.status in ('processed', 'ignored', 'failed')
    and w.payload ->> 'instance' in (select a.evolution_instance from manywolf.wa_accounts a
                                     where a.workspace_id = p_workspace_id and a.provider = 'evolution'
                                       and a.evolution_instance is not null)
    and (strpos(w.payload::text, '"' || p_phone || '@') > 0
         or strpos(w.payload::text, '"' || p_phone || '"') > 0
         or exists (select 1 from unnest(v_jids) j where strpos(w.payload::text, '"' || j || '"') > 0));
  get diagnostics v_hooks = row_count;
  return jsonb_build_object('participantes', v_part, 'eventos', v_ev, 'atividade', v_act, 'votos', v_votes,
    'webhooks', v_hooks);
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.wa_group_retention()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_act int;
  v_ev int;
  v_part int;
  v_votes int;
  v_hooks int;
begin
  delete from manywolf.wa_group_activity x where x.last_at < now() - interval '12 months';
  get diagnostics v_act = row_count;
  delete from manywolf.wa_group_events e where e.occurred_at < now() - interval '12 months';
  get diagnostics v_ev = row_count;
  delete from manywolf.wa_group_participants gp
  where gp.left_at is not null and gp.left_at < now() - interval '12 months';
  get diagnostics v_part = row_count;
  update manywolf.wa_group_poll_votes v
  set voter_jid = null, voter_phone = null, voter_name = null
  where v.voted_at < now() - interval '12 months'
    and (v.voter_jid is not null or v.voter_phone is not null or v.voter_name is not null);
  get diagnostics v_votes = row_count;
  delete from manywolf.webhook_events w
  where w.provider = 'evolution' and w.status in ('processed', 'ignored', 'failed') and w.received_at < now() - interval '30 days';
  get diagnostics v_hooks = row_count;
  return jsonb_build_object('atividade', v_act, 'eventos', v_ev, 'participantes', v_part, 'votos', v_votes,
    'webhooks', v_hooks);
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.create_wa_group_broadcast(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[], p_scheduled_at timestamp with time zone, p_text text, p_mention_all boolean, p_media_asset_id uuid DEFAULT NULL::uuid, p_poll_question text DEFAULT NULL::text, p_poll_options text[] DEFAULT NULL::text[], p_poll_multi boolean DEFAULT NULL::boolean)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c_max_live constant int := 20;
  v_status text;
  v_phone text;
  v_id uuid;
  v_n int;
  v_text text;
  v_type text;
  v_reserve boolean;
  v_poll boolean := p_poll_question is not null or p_poll_options is not null;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- trava 1: workspace (o limite de disparos vivos)
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || p_workspace_id::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_status, v_phone
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null
  for update;
  if not found then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_ids is not null and exists (
       select 1 from unnest(p_group_ids) gid
       where gid is null or not exists (select 1 from manywolf.wa_groups g
         where g.id = gid and g.wa_account_id = p_wa_account_id and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_media_asset_id is not null and not exists (select 1 from manywolf.flow_assets a
       where a.id = p_media_asset_id and a.workspace_id = p_workspace_id) then
    raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if v_status <> 'connected' or v_phone is null then
    raise exception 'Conecte o número antes de agendar o disparo.' using errcode = '22023';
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
  -- B9b: enquete com as regras da etapa de campanha, sem texto nem arquivo
  if v_poll and manywolf.wa_group_poll_problem(p_poll_question, p_poll_options) is not null then
    raise exception 'A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.'
      using errcode = '22023';
  end if;
  if v_poll and (p_media_asset_id is not null or btrim(coalesce(p_text, '')) <> '') then
    raise exception 'A enquete vai sem texto e sem arquivo.' using errcode = '22023';
  end if;
  if not v_poll and p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  -- B1: o envio acrescenta " @all" (5 caracteres) quando o texto ainda não tem "@all"; auditoria 14/11: "@all" só
  -- como palavra solta, o mesmo teste do mw-wa-worker (send.ts)
  v_reserve := p_mention_all and v_text is not null and v_text !~ '(^|\s)@all(\s|$)';
  if v_reserve and char_length(v_text) > 4091 then
    raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
      using errcode = '22023';
  end if;
  if p_media_asset_id is not null then
    v_type := manywolf.wa_group_media_check(p_workspace_id, p_media_asset_id, v_text);
    if v_reserve and v_type <> 'audio' and char_length(v_text) > 1019 then
      raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
        'acrescenta " @all" no fim).' using errcode = '22023';
    end if;
  end if;
  select count(*) into v_n from manywolf.wa_group_broadcasts b
  where b.workspace_id = p_workspace_id and b.status in ('scheduled', 'sending', 'paused');
  if v_n >= c_max_live then
    raise exception 'Este workspace já tem 20 disparos agendados, pausados ou em envio.' using errcode = '22023';
  end if;

  -- trava 3: disparo (novo)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, mention_all,
    media_asset_id, poll_question, poll_options, poll_multi, group_count, created_by, created_by_email)
  values (p_workspace_id, p_wa_account_id, v_phone, p_scheduled_at, v_text, p_mention_all,
    p_media_asset_id, case when v_poll then p_poll_question end, case when v_poll then p_poll_options end,
    v_poll and coalesce(p_poll_multi, false), cardinality(p_group_ids), auth.uid(),
    (select u.email from auth.users u where u.id = auth.uid()))
  returning id into v_id;
  -- trava 4: envios (a FK trava os grupos em key share: trava 5). Partes: sem mídia, text; imagem, vídeo e PDF, media;
  -- áudio, media e text (se houver texto ou "Marcar todos"); enquete, poll e text (se "Marcar todos")
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select p_workspace_id, v_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_poll then manywolf.wa_group_step_parts('poll', false, p_mention_all)
                         when v_type is null then array['text']
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_id;
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.update_wa_group_broadcast(p_broadcast_id uuid, p_expected_revision integer, p_group_ids uuid[], p_scheduled_at timestamp with time zone, p_text text, p_mention_all boolean, p_media_asset_id uuid DEFAULT NULL::uuid, p_poll_question text DEFAULT NULL::text, p_poll_options text[] DEFAULT NULL::text[], p_poll_multi boolean DEFAULT NULL::boolean)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
  v_rev int;
  v_text text;
  v_type text;
  v_reserve boolean;
  v_question text;
  v_options text[];
  v_multi boolean;
  v_poll boolean;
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
  select b.status, b.revision, b.poll_question, b.poll_options, b.poll_multi
  into v_status, v_rev, v_question, v_options, v_multi
  from manywolf.wa_group_broadcasts b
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
  -- B9b: sem os 3 campos da enquete (o chamador de antes), a enquete do disparo fica como está
  if p_poll_question is not null or p_poll_options is not null or p_poll_multi is not null then
    v_question := p_poll_question;
    v_options := p_poll_options;
    v_multi := coalesce(p_poll_multi, false);
  end if;
  v_poll := v_question is not null or v_options is not null;
  if v_poll and manywolf.wa_group_poll_problem(v_question, v_options) is not null then
    raise exception 'A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.'
      using errcode = '22023';
  end if;
  if v_poll and (p_media_asset_id is not null or btrim(coalesce(p_text, '')) <> '') then
    raise exception 'A enquete vai sem texto e sem arquivo.' using errcode = '22023';
  end if;
  if not v_poll and p_media_asset_id is null and (p_text is null or btrim(p_text) = '') or char_length(p_text) > 4096 then
    raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
  end if;
  v_text := case when btrim(coalesce(p_text, '')) = '' then null else p_text end;
  -- B1: o envio acrescenta " @all" (5 caracteres) quando o texto ainda não tem "@all"; auditoria 14/11: "@all" só
  -- como palavra solta, o mesmo teste do mw-wa-worker (send.ts)
  v_reserve := p_mention_all and v_text is not null and v_text !~ '(^|\s)@all(\s|$)';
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
      media_asset_id = p_media_asset_id, poll_question = case when v_poll then v_question end,
      poll_options = case when v_poll then v_options end, poll_multi = v_poll and coalesce(v_multi, false),
      group_count = cardinality(p_group_ids), started_at = null, revision = b.revision + 1, updated_at = now()
  where b.id = p_broadcast_id and b.workspace_id = v_ws
  returning b.revision into v_rev;
  -- trava 4: envios (nenhum saiu: as partes são refeitas; a FK trava os grupos em key share: trava 5)
  delete from manywolf.wa_group_broadcast_sends s where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  select v_ws, p_broadcast_id, g.gid, pt.part, g.pos
  from unnest(p_group_ids) with ordinality g(gid, pos)
  cross join unnest(case when v_poll then manywolf.wa_group_step_parts('poll', false, p_mention_all)
                         when v_type is null then array['text']
                         when v_type = 'audio' and (v_text is not null or p_mention_all) then array['media', 'text']
                         else array['media'] end) pt(part);
  return v_rev;
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.wa_group_campaign_save_as(p_actor uuid, p_campaign_id uuid, p_payload jsonb, p_draft_revision integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      -- auditoria 14/11: "@all" só como palavra solta, o mesmo teste do mw-wa-worker (send.ts)
      if v_mention and v_body !~ '(^|\s)@all(\s|$)' and char_length(v_body) > 4091 then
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
      if v_mention and v_body is not null and v_body !~ '(^|\s)@all(\s|$)' and v_kind <> 'audio'
         and char_length(v_body) > 1019 then
        raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
          'acrescenta " @all" no fim).' using errcode = '22023';
      end if;
      if v_kind = 'audio' and v_body is not null and v_mention and v_body !~ '(^|\s)@all(\s|$)'
         and char_length(v_body) > 4091 then
        raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
          using errcode = '22023';
      end if;
    end if;
    -- auditoria 14/11: o id pelo uuid (usa a chave e acha o mesmo id em maiúsculas); id fora do formato cai no
    -- invalid_text_representation abaixo
    begin
      if v_x->>'id' is not null and exists (select 1 from manywolf.wa_group_campaign_steps st
                                            where st.id = (v_x->>'id')::uuid) then
        raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
      end if;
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
$function$;

CREATE OR REPLACE FUNCTION manywolf.wa_link_ranking(p_workspace_id uuid, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_links jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  -- cliques de pessoa no período por destino (os blocos da kpis_overview), os 20 maiores; empate pela URL
  with top as (
    select l.target_url as url, sum(k.clicks)::int as cliques
    from manywolf.wa_link_clicks k
    join manywolf.wa_tracked_links l on l.code = k.code and l.workspace_id = k.workspace_id
    where k.workspace_id = p_workspace_id and not k.is_bot and k.clicked_at >= v_start and k.clicked_at < v_end
    group by l.target_url
    order by 2 desc, 1
    limit 20
  )
  select coalesce(jsonb_agg(jsonb_build_object('url', top.url, 'cliques', top.cliques, 'disparos', x.disparos,
             'ultimo_disparo', x.ultimo) order by top.cliques desc, top.url), '[]'::jsonb)
    into v_links
  from top
  cross join lateral (
    -- B14b: só o link cujo envio terminou sent antes do fim do período; o horário é o do envio
    select count(distinct l.broadcast_id)::int as disparos,
      (select jsonb_build_object('broadcast_id', u.broadcast_id, 'em', us.sent_at)
       from manywolf.wa_tracked_links u
       join manywolf.wa_group_broadcast_sends us on us.id = u.send_id and us.workspace_id = u.workspace_id
       -- auditoria 14/11: pelo md5 do destino (o índice novo), conferindo o texto
       where u.workspace_id = p_workspace_id and md5(u.target_url) = md5(top.url) and u.target_url = top.url
         and us.status = 'sent' and us.sent_at < v_end
       order by us.sent_at desc, u.broadcast_id desc
       limit 1) as ultimo
    from manywolf.wa_tracked_links l
    join manywolf.wa_group_broadcast_sends s on s.id = l.send_id and s.workspace_id = l.workspace_id
    where l.workspace_id = p_workspace_id and md5(l.target_url) = md5(top.url) and l.target_url = top.url
      and s.status = 'sent' and s.sent_at < v_end) x;

  return jsonb_build_object('periodo', jsonb_build_object('de', p_from, 'ate', p_to, 'fuso', v_tz),
    'cliques_aproximados', true, 'links', v_links);
end
$function$;

commit;
