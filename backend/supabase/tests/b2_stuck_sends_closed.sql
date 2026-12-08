-- Varredura de partes presas em disparo pausado ou cancelado (B2, 20261224120000). Sem a migration: FALHOU (a
-- varredura do enqueue_wa_group_sends só olha disparos em sending). Depois: parte em sending há 3 min num disparo
-- canceled ou paused vira unknown (not_confirmed) no enqueue, sem mudar o status do disparo; parte em sending há só
-- 1 min não muda; a pending do pausado continua pending. Uma versão da enqueue_wa_group_sends, security definer,
-- search_path vazio e só service_role. O usuário é um que já existe em auth.users. Nada chama a Evolution; a
-- transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_g1 uuid; v_g2 uuid;
  v_bc uuid; v_bp uuid;
  v_res jsonb;
  v_txt text;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, true, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true, true, false) returning id into v_g2;

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_bc := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a,
    p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi',
    p_mention_all => false);
  v_bp := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a,
    p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi',
    p_mention_all => false);
  reset role;

  -- 0) os dois em envio com o grupo 1 saindo (reserva com token, como o claim deixa) e o grupo 2 ainda pending
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() - interval '5 minutes'
  where b.id in (v_bc, v_bp);
  update manywolf.wa_group_broadcast_sends s
  set status = 'sending', attempt_token = gen_random_uuid(), sending_at = now() - interval '1 minute'
  where s.broadcast_id in (v_bc, v_bp) and s.group_id = v_g1;

  -- 1) cancelado e pausado no meio: o grupo 1 continua sending (termina com o resultado real)
  set local role authenticated;
  v_txt := manywolf.cancel_wa_group_broadcast(v_bc);
  v_txt := v_txt || ',' || manywolf.pause_wa_group_broadcast(v_bp);
  reset role;
  if v_txt <> 'canceled,paused' then raise exception 'FALHOU 1: cancel e pause %', v_txt; end if;

  -- 2) parte em sending há só 1 min: o enqueue não muda nada
  v_res := manywolf.enqueue_wa_group_sends();
  if (select string_agg(s.status, ',' order by s.broadcast_id = v_bp, s.position)
      from manywolf.wa_group_broadcast_sends s where s.broadcast_id in (v_bc, v_bp)) <> 'sending,canceled,sending,pending'
  then
    raise exception 'FALHOU 2: parte de 1 min mudou %', v_res;
  end if;

  -- 3) há 3 min: unknown (not_confirmed) no cancelado e no pausado; disparos sem mudar; a pending do pausado fica
  update manywolf.wa_group_broadcast_sends s set sending_at = now() - interval '3 minutes'
  where s.broadcast_id in (v_bc, v_bp) and s.status = 'sending';
  v_res := manywolf.enqueue_wa_group_sends();
  if (select string_agg(s.status || ':' || coalesce(s.error_code, '-'), ',' order by s.broadcast_id = v_bp, s.position)
      from manywolf.wa_group_broadcast_sends s where s.broadcast_id in (v_bc, v_bp))
       <> 'unknown:not_confirmed,canceled:canceled,unknown:not_confirmed,pending:-'
     or (select string_agg(b.status || ':' || coalesce(b.pause_reason, '-'), ',' order by b.id = v_bp)
         from manywolf.wa_group_broadcasts b where b.id in (v_bc, v_bp)) <> 'canceled:-,paused:user'
     or coalesce((v_res->>'unknown')::int, 0) < 2 then
    raise exception 'FALHOU 3: parte presa de disparo cancelado ou pausado %', v_res;
  end if;

  -- 4) uma versão, security definer, search_path vazio, só service_role
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'enqueue_wa_group_sends') <> 1
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'enqueue_wa_group_sends'
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('service_role', 'manywolf.enqueue_wa_group_sends()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.enqueue_wa_group_sends()', 'execute')
     or has_function_privilege('anon', 'manywolf.enqueue_wa_group_sends()', 'execute') then
    raise exception 'FALHOU 4: versões, definer, search_path ou grants';
  end if;

  raise exception 'OK: B2: parte em sending há 3 min em disparo cancelado ou pausado vira unknown (not_confirmed) no enqueue, sem mudar o disparo; há 1 min não muda; a pending do pausado fica; uma versão, security definer, search_path vazio e só service_role (rollback proposital)';
end
$$;
