begin;

-- B42b · seguimento da auditoria da B38, B39 e B40 (pedido da dona, 23/11; vai junto com a B42 no apply).
-- W093) com a trava em 'test', o grupo pulado pela trava grava skipped_test_gate (antes out_of_filter), que a tela
--       distingue do grupo que saiu do número (not_member). As RPCs da tela (wa_group_campaign_report e
--       get_wa_group_broadcast) já devolvem o error_code de cada envio: passam a devolver esse. A trava não muda.
-- Verificação da equipe vale 90 dias: is_wolf_staff e wolf_staff_user_ok (has_role, actor_has_role,
--       current_workspace_ids, workspace_archived_guard e actor_workspace_access); o código volta a ser pedido depois
--       dos 90 dias. Nas 5 da B40 (workspace_delete_request, workspace_deletions_list, workspaces_list,
--       workspace_restore e workspace_rename) a equipe vencida recebe o 42501 "Acesso só para a equipe Wolf.".
-- workspaces_list: para quem não é equipe, a membership da equipe que não vale mais (bloqueio, e-mail trocado ou
--       verificação vencida) some, com a mesma regra do has_role.
-- W096) empresa apagada (B40): o endereço atual e os antigos vão para workspace_slug_tombstones (sem FK, para
--       sempre). Os links dela, que só abrem pelo endereço, dão não encontrado; nenhuma outra empresa pega o endereço
--       (workspace_slug pula, workspace_slug_set responde "Este endereço já é de outra empresa.").
-- W097) staff_unblock(pessoa, motivo) e staff_list() (equipe verificada); o histórico de bloqueio e desbloqueio em
--       wolf_staff_events (staff_block passa a gravar nele também).
-- W084) no 3º código travado desde o último acerto ou desbloqueio, wolf_staff_code_confirm grava blocked_at (status
--       blocked), no lugar da espera de 24 h da B42 (que sai da wolf_staff_code_issue); o desbloqueio é pelo
--       staff_unblock. wolf_staff_code_void (service_role): a mw-staff-verify anula na hora o código cujo e-mail falhou.
-- Guarda: nada da B42b; a B42 no banco; as 10 funções que mudam numa versão cada, com o md5 (LF) de depois da B40 e da
-- B42.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if to_regclass('manywolf.workspace_slug_tombstones') is not null or to_regclass('manywolf.wolf_staff_events') is not null then
    raise exception 'A B42b já está no banco; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.workspace_deletions') is null or to_regclass('manywolf.public_name_changes') is null then
    raise exception 'A B40 e a B42 precisam estar no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('claim_wa_group_send', '98b8170c52e00df6a1d5b2b582ef3b70'),
      ('is_wolf_staff', '684d26ee6a7627bbc29e0edcd8498f58'),
      ('wolf_staff_user_ok', 'fd6883741c8fa89b01f7b40931da381f'),
      ('wolf_staff_code_issue', 'b1b1cbe78bb075936185e9e275e184e9'),
      ('wolf_staff_code_confirm', 'ab752d64ed762faba972df9c8942fc4f'),
      ('workspaces_list', 'f800ed09f7ad2b317ef4472415f28cb1'),
      ('workspace_deletion_finish', 'd4e33432af87e25c06763a3932646043'),
      ('workspace_slug', 'a0e7a138a35337ec1641068ab6c500d7'),
      ('workspace_slug_set', '9cf471c581cf272616d75758949b4596'),
      ('staff_block', '9647ab63a96a7440985e9cd60b685530') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) W093: o motivo novo do envio pulado
alter table manywolf.wa_group_broadcast_sends
  drop constraint wa_group_broadcast_sends_error_check,
  add constraint wa_group_broadcast_sends_error_check check (error_code is null or error_code in ('not_member',
    'not_admin', 'out_of_filter', 'media_invalid', 'account_disconnected', 'provider_error', 'not_confirmed', 'canceled',
    'skipped_test_gate'));

-- c) W096: os endereços das empresas apagadas (sem FK: sobrevivem à exclusão)
create table manywolf.workspace_slug_tombstones (
  slug text primary key,
  deleted_at timestamptz not null default now(),
  constraint workspace_slug_tombstones_slug_check check (char_length(slug) <= 40 and slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$')
);
alter table manywolf.workspace_slug_tombstones enable row level security;
revoke all on manywolf.workspace_slug_tombstones from public, anon, authenticated;
grant all on manywolf.workspace_slug_tombstones to service_role;

-- d) W097: o histórico de bloqueio e desbloqueio da equipe (sem FK: fica mesmo se o login sair)
create table manywolf.wolf_staff_events (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  actor_id uuid,
  action text not null,
  reason text not null,
  created_at timestamptz not null default now(),
  constraint wolf_staff_events_action_check check (action in ('block', 'unblock')),
  constraint wolf_staff_events_reason_check check (char_length(reason) between 1 and 200)
);
create index wolf_staff_events_user_idx on manywolf.wolf_staff_events (user_id, created_at desc);
alter table manywolf.wolf_staff_events enable row level security;
revoke all on manywolf.wolf_staff_events from public, anon, authenticated;
grant all on manywolf.wolf_staff_events to service_role;

-- d2) W084: o código cujo e-mail não saiu é anulado na hora (só service_role, pela mw-staff-verify): o mais novo ainda
-- válido da pessoa vence agora; devolve se anulou
create function manywolf.wolf_staff_code_void(p_user_id uuid)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_n int;
begin
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || coalesce(p_user_id::text, ''), 0));
  update manywolf.wolf_staff_codes c set expires_at = now()
  where c.id = (select k.id from manywolf.wolf_staff_codes k
                where k.user_id = p_user_id and k.used_at is null and k.expires_at > now()
                order by k.created_at desc, k.id limit 1);
  get diagnostics v_n = row_count;
  return v_n > 0;
end
$$;

-- e) W097: desbloquear e listar a equipe (equipe verificada)
-- desbloquear tira o bloqueio e a verificação: a pessoa confirma um código novo; as empresas que ela perdeu no bloqueio
-- não voltam (entra de novo pelo seletor)
create function manywolf.staff_unblock(p_user_id uuid, p_motivo text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_motivo text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_blocked timestamptz;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  if p_user_id is null or not exists (select 1 from auth.users u where u.id = p_user_id) then
    raise exception 'Pessoa não encontrada.' using errcode = 'P0002';
  end if;
  if v_motivo is null or char_length(v_motivo) > 200 or v_motivo ~ '[[:cntrl:]]' then
    raise exception 'Escreva o motivo do desbloqueio (até 200 caracteres).' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  select s.blocked_at into v_blocked from manywolf.wolf_staff s where s.user_id = p_user_id for update;
  if v_blocked is null then
    raise exception 'Esta pessoa não está bloqueada.' using errcode = '22023';
  end if;
  update manywolf.wolf_staff s
  set blocked_at = null, blocked_reason = null, blocked_by = null, verified_at = null, updated_at = now()
  where s.user_id = p_user_id;
  insert into manywolf.wolf_staff_events (user_id, actor_id, action, reason)
  values (p_user_id, auth.uid(), 'unblock', v_motivo);
  return jsonb_build_object('user_id', p_user_id, 'desbloqueado', true);
end
$$;

-- a equipe: todo login @wolfgestao.com, com o nome (do cadastro), o e-mail e o estado: verificado, vencido (mais de 90
-- dias), pendente (nunca verificou, ou o e-mail do login mudou) ou bloqueado. Nada além disso
create function manywolf.staff_list()
returns table (user_id uuid, nome text, email text, estado text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  return query
  select u.id,
    nullif(btrim(coalesce(u.raw_user_meta_data ->> 'full_name', u.raw_user_meta_data ->> 'name', '')), ''),
    lower(btrim(u.email)),
    case when s.blocked_at is not null then 'bloqueado'
         when s.verified_at is not null and s.email = lower(btrim(u.email))
              and s.verified_at > now() - interval '90 days' then 'verificado'
         when s.verified_at is not null and s.email = lower(btrim(u.email)) then 'vencido'
         else 'pendente' end
  from auth.users u
  left join manywolf.wolf_staff s on s.user_id = u.id
  where manywolf.wolf_staff_email_ok(u.email)
  order by lower(btrim(u.email)), u.id;
end
$$;

-- f) as funções de hoje com os trechos B42b (mesma assinatura, atributos e grants)
create or replace function manywolf.claim_wa_group_send(p_wa_account_id uuid, p_job_id bigint, p_claim_token uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    -- trava 5: grupo. B42b (W093): o grupo pulado pela trava de teste grava skipped_test_gate (antes out_of_filter), que
    -- a tela distingue do grupo que saiu do número (not_member); a trava não muda
    select g.group_jid, g.subject, g.self_is_member, g.self_is_admin, g.announce into v_group
    from manywolf.wa_groups g where g.id = v_send.group_id and g.workspace_id = v_ws for share;
    if v_gate = 'test' and (v_group.subject is null or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix)
       or v_group.self_is_member is not true
       or (v_group.announce is true and v_group.self_is_admin is not true) then
      update manywolf.wa_group_broadcast_sends s
      set status = 'skipped', updated_at = now(),
          error_code = case
            when v_gate = 'test' and (v_group.subject is null
              or left(v_group.subject, length(c_test_prefix)) <> c_test_prefix) then 'skipped_test_gate'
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
$function$;

create or replace function manywolf.is_wolf_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from auth.users u
    join manywolf.wolf_staff s on s.user_id = u.id
    where u.id = auth.uid() and manywolf.wolf_staff_email_ok(u.email)
      and s.email = lower(btrim(u.email)) and s.verified_at is not null and s.blocked_at is null
      -- B42b: a verificação vale 90 dias
      and s.verified_at > now() - interval '90 days')
$function$;

create or replace function manywolf.wolf_staff_user_ok(p_user_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from auth.users u
    join manywolf.wolf_staff s on s.user_id = u.id
    where u.id = p_user_id and manywolf.wolf_staff_email_ok(u.email)
      and s.email = lower(btrim(u.email)) and s.verified_at is not null and s.blocked_at is null
      -- B42b: a verificação vale 90 dias
      and s.verified_at > now() - interval '90 days')
$function$;

create or replace function manywolf.wolf_staff_code_issue(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_code text;
  v_exp timestamptz;
  v_last_lock timestamptz;
  v_domain text;
  v_hash text;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or v_email is null or not manywolf.wolf_staff_email_ok(v_email) then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  select * into v_staff from manywolf.wolf_staff s where s.user_id = p_user_id for update;
  if found and v_staff.blocked_at is not null then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- B42b: verificado há mais de 90 dias pede um código novo
  if found and v_staff.verified_at > now() - interval '90 days' and v_staff.email = v_email then
    return jsonb_build_object('status', 'verified');
  end if;
  -- B42b (W084): a espera de 24 h depois de 3 códigos travados saiu; no 3º travado a confirmação bloqueia a pessoa
  -- (blocked_at, acima) e o desbloqueio é pelo staff_unblock
  if (select count(*) from manywolf.wolf_staff_codes c
      where c.user_id = p_user_id and c.created_at > now() - interval '1 hour') >= 3 then
    raise exception 'Limite de 3 códigos por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;
  -- B42: no máximo 30 códigos por hora no projeto todo; acima, recusa e registra o alerta (só o domínio e o hash do
  -- e-mail, nunca o endereço)
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code_global', 0));
  if (select count(*) from manywolf.wolf_staff_codes c where c.created_at > now() - interval '1 hour') >= 30 then
    v_domain := split_part(v_email, '@', 2);
    v_hash := left(encode(sha256(convert_to(v_email, 'UTF8')), 'hex'), 16);
    insert into manywolf.wolf_staff_alerts (kind, email_domain, email_hash) values ('global_limit', v_domain, v_hash);
    return jsonb_build_object('status', 'global_limit', 'email_domain', v_domain, 'email_hash', v_hash);
  end if;
  -- e-mail trocado no login: a verificação antiga não vale
  insert into manywolf.wolf_staff as s (user_id, email) values (p_user_id, v_email)
  on conflict (user_id) do update
    set email = excluded.email,
        verified_at = case when s.email = excluded.email then s.verified_at else null end,
        updated_at = now();
  -- o código anterior deixa de valer
  update manywolf.wolf_staff_codes c set expires_at = now()
  where c.user_id = p_user_id and c.used_at is null and c.expires_at > now();
  -- B42: 40 bits aleatórios do gen_random_uuid (gerador forte do Postgres) em 8 dígitos
  v_code := lpad((('x' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))::bit(40)::bigint % 100000000)::text,
    8, '0');
  v_exp := now() + interval '10 minutes';
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, created_at)
  values (p_user_id, manywolf.wolf_staff_code_hash(p_user_id, v_code), v_exp, clock_timestamp());
  return jsonb_build_object('status', 'sent', 'code', v_code, 'email', v_email, 'expires_at', v_exp);
end
$function$;

create or replace function manywolf.wolf_staff_code_confirm(p_user_id uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_c manywolf.wolf_staff_codes;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or v_email is null or not manywolf.wolf_staff_email_ok(v_email) then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- B42: 8 dígitos
  if p_code is null or p_code !~ '^[0-9]{8}$' then
    raise exception 'Digite os 8 números do código.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  select * into v_staff from manywolf.wolf_staff s where s.user_id = p_user_id for update;
  if found and v_staff.blocked_at is not null then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- B42b: verificado há mais de 90 dias pede um código novo
  if found and v_staff.verified_at > now() - interval '90 days' and v_staff.email = v_email then
    return jsonb_build_object('status', 'verified');
  end if;
  select * into v_c from manywolf.wolf_staff_codes c
  where c.user_id = p_user_id and c.used_at is null
  order by c.created_at desc, c.id
  limit 1
  for update;
  if not found or v_staff.user_id is null then
    return jsonb_build_object('status', 'no_code');
  end if;
  if v_c.attempts >= 5 then
    return jsonb_build_object('status', 'locked');
  end if;
  if v_c.expires_at <= now() then
    return jsonb_build_object('status', 'expired');
  end if;
  -- B42: comparação em tempo constante
  if not manywolf.ct_equal(v_c.code_hash, manywolf.wolf_staff_code_hash(p_user_id, p_code)) then
    update manywolf.wolf_staff_codes c set attempts = c.attempts + 1 where c.id = v_c.id;
    -- B42b (W084): no 3º código travado desde o último acerto ou desbloqueio, a pessoa fica bloqueada (sai pelo
    -- staff_unblock)
    if v_c.attempts + 1 >= 5 and (
        select count(*) from manywolf.wolf_staff_codes c
        where c.user_id = p_user_id and c.attempts >= 5
          and c.created_at > coalesce(greatest(
            (select max(e.created_at) from manywolf.wolf_staff_events e where e.user_id = p_user_id and e.action = 'unblock'),
            (select max(k.used_at) from manywolf.wolf_staff_codes k where k.user_id = p_user_id)), '-infinity')) >= 3 then
      update manywolf.wolf_staff s
      set blocked_at = now(), blocked_reason = 'Bloqueado: 3 códigos travados por erro.', blocked_by = null, updated_at = now()
      where s.user_id = p_user_id;
      insert into manywolf.wolf_staff_events (user_id, actor_id, action, reason)
      values (p_user_id, null, 'block', '3 códigos travados por erro');
      return jsonb_build_object('status', 'blocked', 'restantes', 0);
    end if;
    return jsonb_build_object('status', case when v_c.attempts + 1 >= 5 then 'locked' else 'wrong' end,
      'restantes', 5 - (v_c.attempts + 1));
  end if;
  update manywolf.wolf_staff_codes c set used_at = now() where c.id = v_c.id;
  update manywolf.wolf_staff s set email = v_email, verified_at = now(), updated_at = now() where s.user_id = p_user_id;
  return jsonb_build_object('status', 'verified');
end
$function$;

create or replace function manywolf.workspaces_list(p_search text DEFAULT NULL::text, p_archived boolean DEFAULT false)
 RETURNS TABLE(id uuid, name text, label text, archived_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_q text := nullif(btrim(coalesce(p_search, '')), '');
  v_arch boolean := coalesce(p_archived, false);
begin
  if char_length(v_q) > 100 then
    raise exception 'A busca aceita até 100 caracteres.' using errcode = '22023';
  end if;
  -- B40: a marcada para apagar não aparece (nem nas arquivadas); ela vem pela workspace_deletions_list
  if manywolf.is_wolf_staff() then
    return query
    select w.id, w.name, case when w.created_by = auth.uid() then 'DONO' else 'EQUIPE WOLF' end, w.archived_at
    from manywolf.workspaces w
    where (w.archived_at is not null) = v_arch and w.delete_requested_at is null
      and (v_q is null or strpos(manywolf.search_fold(w.name), manywolf.search_fold(v_q)) > 0)
    order by manywolf.search_fold(w.name), w.id;
    return;
  end if;
  -- membro comum: só os workspaces dele, com o papel
  return query
  select w.id, w.name, m.role, w.archived_at
  from manywolf.memberships m
  join manywolf.workspaces w on w.id = m.workspace_id
  where m.user_id = auth.uid() and (w.archived_at is not null) = v_arch and w.delete_requested_at is null
    -- B42b: a membership da equipe só aparece se ainda vale (a mesma regra do has_role)
    and (m.source <> 'staff' or manywolf.wolf_staff_user_ok(m.user_id))
    and (v_q is null or strpos(manywolf.search_fold(w.name), manywolf.search_fold(v_q)) > 0)
  order by manywolf.search_fold(w.name), w.id;
end
$function$;

create or replace function manywolf.workspace_deletion_finish(p_id uuid, p_token uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_d manywolf.workspace_deletions;
  v_ws manywolf.workspaces;
  v_out jsonb := '{}'::jsonb;
  v_n int;
begin
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  if exists (select 1 from unnest(array['whatsapp', 'instagram', 'email', 'storage']) s(k)
             where (v_d.steps -> s.k ->> 'status') is distinct from 'ok') then
    raise exception 'workspace_deletion_finish: passo anterior sem ok' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = v_d.workspace_id for update;
  if found then
    if v_ws.archived_at is null or v_ws.delete_requested_at is null then
      raise exception 'workspace_deletion_finish: a empresa não está marcada para apagar' using errcode = '22023';
    end if;
    if manywolf.workspace_delete_protected(v_ws.id) then
      raise exception 'workspace_deletion_finish: empresa da Wolf' using errcode = '42501';
    end if;

    -- segredos do Vault que a cascata não leva
    with d as (delete from vault.secrets s where s.id in (
                 select a.vault_secret_id from manywolf.ig_accounts a
                 where a.workspace_id = v_ws.id and a.vault_secret_id is not null
                 union all
                 select m.token_vault_id from manywolf.meta_capi_settings m
                 where m.workspace_id = v_ws.id and m.token_vault_id is not null
                 union all
                 select s.secret_vault_id from manywolf.sales_sources s
                 where s.workspace_id = v_ws.id and s.secret_vault_id is not null)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('segredos', v_n);
    -- eventos crus dos webhooks sem workspace_id: Evolution pela instância, vendas pela fonte
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'evolution'
                 and e.payload ->> 'instance' in (select a.evolution_instance from manywolf.wa_accounts a
                                                  where a.workspace_id = v_ws.id and a.evolution_instance is not null)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('eventos_whatsapp', v_n);
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'sales'
                 and split_part(e.event_id, ':', 1) in (select s.id::text from manywolf.sales_sources s
                                                         where s.workspace_id = v_ws.id)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('eventos_vendas', v_n);
    delete from manywolf.contact_import_purge p where p.workspace_id = v_ws.id;
    -- os contatos antes (com os grupos, vendas e comentários ainda no banco, o SET NULL do contato nessas linhas não
    -- depende da ordem da cascata) e depois a empresa, com tudo em cascata
    -- B42b (W096): o endereço atual e os antigos ficam reservados para sempre (os links dela, que estão debaixo dele,
    -- dão não encontrado e nenhuma outra empresa os pega)
    insert into manywolf.workspace_slug_tombstones (slug)
    select s.slug from manywolf.workspace_slugs s where s.workspace_id = v_ws.id
    on conflict (slug) do nothing;
    delete from manywolf.contacts c where c.workspace_id = v_ws.id;
    delete from manywolf.workspaces w where w.id = v_ws.id;
    v_out := v_out || jsonb_build_object('workspace', 1);
  else
    v_out := v_out || jsonb_build_object('workspace', 0);
  end if;

  update manywolf.workspace_deletions d
  set status = 'done', claim_token = null, locked_at = null, last_error = null, finished_at = now(),
      steps = d.steps || jsonb_build_object('database', v_out || jsonb_build_object('status', 'ok', 'at', now())),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', 'database', 'status', 'ok') || v_out;
end
$function$;

create or replace function manywolf.workspace_slug(p_workspace_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_slug text;
  v_base text;
  n int := 1;
begin
  select s.slug into v_slug from manywolf.workspace_slugs s where s.workspace_id = p_workspace_id and s.is_current;
  if v_slug is not null then
    return v_slug;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_slugs', 0));
  select s.slug into v_slug from manywolf.workspace_slugs s where s.workspace_id = p_workspace_id and s.is_current;
  if v_slug is not null then
    return v_slug;
  end if;
  select coalesce(manywolf.public_name(w.name), 'loja') into v_base from manywolf.workspaces w where w.id = p_workspace_id;
  if not found then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  v_slug := v_base;
  -- B42b: o endereço de empresa apagada não volta a ser usado
  while exists (select 1 from manywolf.workspace_slugs s where s.slug = v_slug)
        or exists (select 1 from manywolf.workspace_slug_tombstones t where t.slug = v_slug) loop
    n := n + 1;
    v_slug := btrim(left(v_base, 40 - char_length(n::text) - 1), '-') || '-' || n;
  end loop;
  insert into manywolf.workspace_slugs (slug, workspace_id) values (v_slug, p_workspace_id);
  return v_slug;
end
$function$;

create or replace function manywolf.workspace_slug_set(p_workspace_id uuid, p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_new text := manywolf.public_name(p_slug);
  v_owner uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só admin pode mudar o endereço da empresa.' using errcode = '42501';
  end if;
  if v_new is null then
    raise exception 'Use letras, números e hífen, até 40 caracteres.' using errcode = '22023';
  end if;
  perform manywolf.workspace_slug(p_workspace_id);
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_slugs', 0));
  select s.workspace_id into v_owner from manywolf.workspace_slugs s where s.slug = v_new;
  -- B42b: o endereço de empresa apagada responde como o de outra empresa
  if (v_owner is not null and v_owner <> p_workspace_id)
     or exists (select 1 from manywolf.workspace_slug_tombstones t where t.slug = v_new) then
    raise exception 'Este endereço já é de outra empresa.' using errcode = '22023';
  end if;
  -- B42: no máximo 3 trocas do endereço em 30 dias (o mesmo de agora não conta)
  if not exists (select 1 from manywolf.workspace_slugs s
                 where s.workspace_id = p_workspace_id and s.is_current and s.slug = v_new) then
    if (select count(*) from manywolf.public_name_changes c
        where c.target = 'slug:' || p_workspace_id::text and c.created_at > now() - interval '30 days') >= 3 then
      raise exception 'Limite de 3 trocas do endereço em 30 dias. Tente de novo mais tarde.'
        using errcode = '53400', hint = 'limite_trocas';
    end if;
    insert into manywolf.public_name_changes (workspace_id, target) values (p_workspace_id, 'slug:' || p_workspace_id::text);
  end if;
  update manywolf.workspace_slugs s set is_current = false
  where s.workspace_id = p_workspace_id and s.is_current and s.slug <> v_new;
  insert into manywolf.workspace_slugs (slug, workspace_id) values (v_new, p_workspace_id)
  on conflict (slug) do update set is_current = true;
  return jsonb_build_object('slug', v_new);
end
$function$;

create or replace function manywolf.staff_block(p_user_id uuid, p_motivo text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
  v_motivo text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_n int;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or not found then
    raise exception 'Pessoa não encontrada.' using errcode = 'P0002';
  end if;
  if p_user_id = auth.uid() then
    raise exception 'Você não pode bloquear o próprio acesso.' using errcode = '22023';
  end if;
  if v_motivo is null or char_length(v_motivo) > 200 or v_motivo ~ '[[:cntrl:]]' then
    raise exception 'Escreva o motivo do bloqueio (até 200 caracteres).' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  -- quem tem login @wolfgestao.com fica bloqueado (também sem ter verificado: não verifica depois)
  if manywolf.wolf_staff_email_ok(v_email) then
    insert into manywolf.wolf_staff as s (user_id, email, blocked_at, blocked_reason, blocked_by)
    values (p_user_id, v_email, now(), v_motivo, auth.uid())
    on conflict (user_id) do update
      set blocked_at = coalesce(s.blocked_at, now()), blocked_reason = excluded.blocked_reason,
          blocked_by = excluded.blocked_by, updated_at = now();
  end if;
  with d as (delete from manywolf.memberships m where m.user_id = p_user_id and m.source = 'staff'
             returning m.workspace_id),
       l as (insert into manywolf.workspace_access_log (workspace_id, user_id, action, target_user_id)
             select d.workspace_id, auth.uid(), 'staff_block', p_user_id from d returning 1)
  select count(*) into v_n from l;
  -- B42b: o histórico do bloqueio (quem, quando, motivo)
  insert into manywolf.wolf_staff_events (user_id, actor_id, action, reason) values (p_user_id, auth.uid(), 'block', v_motivo);
  return jsonb_build_object('user_id', p_user_id, 'bloqueado', true, 'memberships_removidas', v_n);
end
$function$;


-- g) grants das novas: a tela da equipe chama as 2
revoke execute on function manywolf.staff_unblock(uuid, text), manywolf.staff_list() from public, anon, authenticated;
grant execute on function manywolf.staff_unblock(uuid, text), manywolf.staff_list() to authenticated, service_role;
revoke execute on function manywolf.wolf_staff_code_void(uuid) from public, anon, authenticated;
grant execute on function manywolf.wolf_staff_code_void(uuid) to service_role;

commit;
