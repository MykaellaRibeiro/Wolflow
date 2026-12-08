begin;

-- B4.2g2 (achado 2 do Codex na B4.2g, 516f1e3, BLOQUEADO): o teto diário de 200 conferia só a contagem anterior, sem
-- as partes que o claim ia reservar; com 199, áudio e texto passavam e o dia fechava em 201 (cálculo da B4.2e1, mantido
-- na B4.2g). Agora o grupo só é reservado se couberem TODAS as partes pending dele; se não couberem, nenhuma (o grupo
-- espera o dia seguinte, como no teto cheio). A conta é lida e gravada sob o for update da linha da conta (trava 2), o
-- que serializa dois claims do mesmo número. Corpo da claim da B4.2g (20261124120000) com 1 inserção; nada mais muda.

-- a) guarda: a claim do banco é a da B4.2g, uma versão, corpo pelo md5 do prosrc com CRLF em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_send') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'claim_wa_group_send'
                      and pg_catalog.pg_get_function_identity_arguments(p.oid)
                        = 'p_wa_account_id uuid, p_job_id bigint, p_claim_token uuid'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '3146908b592b0edcb7a31658af6cc42b') then
    raise exception 'A claim_wa_group_send no banco não é a da B4.2g; nada foi aplicado.';
  end if;
end
$$;

-- b) worker: a claim da B4.2g com o teto conferido com as partes que vão sair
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
    select s.broadcast_id, s.group_id, s.position, b.sender_phone, b.text, b.mention_all, b.media_asset_id into v_send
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
      'attempt_token', v_token, 'parts', v_parts, 'next_at', v_next, 'gate', v_gate, 'mention_mode', v_mention,
      'audio_mode', v_audio);
  end loop;
end
$$;

commit;
