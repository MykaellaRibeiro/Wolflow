-- Claim com prazo, ordem dos locks e relógio real (B10c3, 20261219120000). Antes dela: PENDENTE. Depois:
-- claim_outbound_send_until faz o claim (run e mensagem) antes da reserva da vaga, a mesma ordem da apply_send_outcome
-- (run, depois contador), e confere o prazo com clock_timestamp() depois dos locks, logo antes de confirmar.
-- O db.ts roda cada teste numa sessão só, então a espera por um lock de outra sessão é simulada por um gatilho de teste
-- que dorme 0,6 s no update do claim: o tempo passa entre o início e a confirmação, como numa espera real. Prazo que
-- vence nessa espera: reason deadline, mensagem pending e nenhuma vaga. A ordem é provada por um gatilho no contador
-- que registra o status da mensagem na hora da reserva (sending = o claim veio antes). Hora cheia desfaz o claim.
-- 1 versão, SECURITY DEFINER com search_path vazio, só service_role. Tudo como postgres (dono); o raise final desfaz.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_a1 uuid; v_a2 uuid; v_a3 uuid;
  v_c uuid;
  v_conv uuid;
  v_m1 uuid; v_m2 uuid; v_m3 uuid;
  v_r jsonb;
  v_n int;
  v_seen text;
  v_hour timestamptz := date_trunc('hour', now());
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until' and p.prosrc like '%clock_timestamp()%'
  ) then
    raise exception 'PENDENTE: claim com prazo no relógio real ainda não aplicado (antes da 20261219120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a1') returning id into v_a1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a2') returning id into v_a2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a3') returning id into v_a3;
  v_c := manywolf.upsert_ig_contact(v_w, v_tag || '_c', null);
  v_conv := manywolf.upsert_ig_conversation(v_w, v_a1, v_c);
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm1', 'pending') returning id into v_m1;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm2', 'pending') returning id into v_m2;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm3', 'pending') returning id into v_m3;

  -- 1) o prazo vence durante a espera pelo lock (0,6 s no claim): deadline, mensagem pending, nenhuma vaga
  create function manywolf.mwteste_b10c3_wait() returns trigger language plpgsql as $f$
  begin
    perform pg_catalog.pg_sleep(0.6);
    return new;
  end $f$;
  execute format('create trigger mwteste_b10c3_wait before update on manywolf.messages for each row when '
    || '(old.id = %L) execute function manywolf.mwteste_b10c3_wait()', v_m1);
  v_r := manywolf.claim_outbound_send_until(v_m1, clock_timestamp() + interval '300 milliseconds', v_a1, null, null);
  if v_r is distinct from jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null)
     or (select m.status from manywolf.messages m where m.id = v_m1) <> 'pending'
     or exists (select 1 from manywolf.ig_rate_counters r where r.ig_account_id = v_a1) then
    raise exception 'FALHOU 1: prazo vencido na espera do lock confirmou o claim (%)', v_r;
  end if;
  drop trigger mwteste_b10c3_wait on manywolf.messages;
  drop function manywolf.mwteste_b10c3_wait();

  -- 2) ordem: na hora da reserva da vaga a mensagem já está em sending (o claim, que trava o run, vem antes)
  create temp table mwteste_b10c3_seen (status text) on commit drop;
  create function manywolf.mwteste_b10c3_order() returns trigger language plpgsql as $f$
  begin
    insert into mwteste_b10c3_seen
    select m.status from manywolf.messages m where m.body = 'm2' and m.workspace_id = (
      select a.workspace_id from manywolf.ig_accounts a where a.id = new.ig_account_id);
    return new;
  end $f$;
  execute format('create trigger mwteste_b10c3_order before insert or update on manywolf.ig_rate_counters for each row '
    || 'when (new.ig_account_id = %L) execute function manywolf.mwteste_b10c3_order()', v_a2);
  v_r := manywolf.claim_outbound_send_until(v_m2, clock_timestamp() + interval '1 hour', v_a2, null, null);
  select string_agg(s.status, ',') into v_seen from mwteste_b10c3_seen s;
  if v_r is distinct from jsonb_build_object('claimed', true, 'reason', null, 'slot_window_start', v_hour)
     or v_seen is distinct from 'sending'
     or (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_a2 and r.window_start = v_hour) <> 1 then
    raise exception 'FALHOU 2: a reserva veio antes do claim (status na reserva %, retorno %)', v_seen, v_r;
  end if;
  drop trigger mwteste_b10c3_order on manywolf.ig_rate_counters;
  drop function manywolf.mwteste_b10c3_order();

  -- 3) hora cheia: o claim feito antes é desfeito (mensagem pending) e o contador fica em 750
  insert into manywolf.ig_rate_counters (ig_account_id, window_start, count) values (v_a3, v_hour, 750);
  v_r := manywolf.claim_outbound_send_until(v_m3, clock_timestamp() + interval '1 hour', v_a3, null, null);
  if v_r is distinct from jsonb_build_object('claimed', false, 'reason', 'slots_full', 'slot_window_start', null)
     or (select m.status from manywolf.messages m where m.id = v_m3) <> 'pending'
     or (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_a3 and r.window_start = v_hour) <> 750 then
    raise exception 'FALHOU 3: hora cheia deixou o claim ou mudou o contador (%)', v_r;
  end if;

  -- 4) 2ª chamada na mensagem já em sending: not_claimed e o contador não muda
  v_r := manywolf.claim_outbound_send_until(v_m2, clock_timestamp() + interval '1 hour', v_a2, null, null);
  if v_r is distinct from jsonb_build_object('claimed', false, 'reason', 'not_claimed', 'slot_window_start', null)
     or (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_a2 and r.window_start = v_hour) <> 1 then
    raise exception 'FALHOU 4: 2ª chamada mudou o contador (%)', v_r;
  end if;

  -- 5) 1 versão, SECURITY DEFINER com search_path vazio, só service_role; a claim antiga continua
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until') <> 1
     or to_regprocedure('manywolf.claim_outbound_send(uuid, bigint, uuid)') is null
     or has_function_privilege('authenticated',
          'manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role',
          'manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)', 'execute') then
    raise exception 'FALHOU 5: versões ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B10c3: prazo que vence na espera do lock dá deadline sem claim nem vaga; o claim vem antes da reserva; hora cheia desfaz o claim e mantém o contador; 2ª chamada não muda o contador; 1 versão, SECURITY DEFINER, search_path vazio e só service_role passaram (rollback proposital)';
end
$$;
