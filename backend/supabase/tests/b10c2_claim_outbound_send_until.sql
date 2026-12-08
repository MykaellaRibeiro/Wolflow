-- Claim com prazo (B10c2, 20261218120000). Antes dela: PENDENTE. Depois: claim_outbound_send_until confere o prazo,
-- reserva a vaga de 750/h quando pedida e marca sending numa transação só. Prazo vencido: nada muda (mensagem pending,
-- nenhuma vaga). Hora cheia: nada muda. No prazo: sending e 1 vaga, com a janela da vaga no retorno. 2ª chamada: não
-- reserva outra vaga (not_claimed, a reserva volta). Sem vaga pedida (DM e manual): só o claim. A claim_outbound_send
-- antiga continua existindo. 1 versão, SECURITY DEFINER com search_path vazio, só service_role executa. Tudo como
-- postgres (dono); o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_a1 uuid; v_a2 uuid;
  v_c uuid;
  v_conv uuid;
  v_m1 uuid; v_m2 uuid; v_m3 uuid; v_m4 uuid;
  v_r jsonb;
  v_n int;
  v_hour timestamptz := date_trunc('hour', now());
begin
  if to_regprocedure('manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)') is null then
    raise exception 'PENDENTE: claim com prazo ainda não aplicado (antes da 20261218120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a1') returning id into v_a1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a2') returning id into v_a2;
  v_c := manywolf.upsert_ig_contact(v_w, v_tag || '_c', null);
  v_conv := manywolf.upsert_ig_conversation(v_w, v_a1, v_c);
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm1', 'pending') returning id into v_m1;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm2', 'pending') returning id into v_m2;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm3', 'pending') returning id into v_m3;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w, v_conv, 'outbound', 'm4', 'pending') returning id into v_m4;

  -- 1) prazo vencido, com vaga pedida: nada muda
  v_r := manywolf.claim_outbound_send_until(v_m1, now() - interval '1 second', v_a1, null, null);
  if v_r is distinct from jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null)
     or (select m.status from manywolf.messages m where m.id = v_m1) <> 'pending'
     or exists (select 1 from manywolf.ig_rate_counters r where r.ig_account_id = v_a1) then
    raise exception 'FALHOU 1: prazo vencido mudou algo (%)', v_r;
  end if;

  -- 2) hora cheia: nada muda (mensagem pending, contador em 750)
  insert into manywolf.ig_rate_counters (ig_account_id, window_start, count) values (v_a2, v_hour, 750);
  v_r := manywolf.claim_outbound_send_until(v_m2, now() + interval '1 hour', v_a2, null, null);
  if v_r is distinct from jsonb_build_object('claimed', false, 'reason', 'slots_full', 'slot_window_start', null)
     or (select m.status from manywolf.messages m where m.id = v_m2) <> 'pending'
     or (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_a2 and r.window_start = v_hour) <> 750 then
    raise exception 'FALHOU 2: hora cheia mudou algo (%)', v_r;
  end if;

  -- 3) no prazo, com vaga: sending e 1 vaga, com a janela no retorno
  v_r := manywolf.claim_outbound_send_until(v_m3, now() + interval '1 hour', v_a1, null, null);
  if v_r is distinct from jsonb_build_object('claimed', true, 'reason', null, 'slot_window_start', v_hour)
     or (select m.status from manywolf.messages m where m.id = v_m3) <> 'sending'
     or (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_a1 and r.window_start = v_hour) <> 1 then
    raise exception 'FALHOU 3: claim no prazo (%)', v_r;
  end if;

  -- 4) 2ª chamada na mesma mensagem: not_claimed e a vaga não é reservada de novo
  v_r := manywolf.claim_outbound_send_until(v_m3, now() + interval '1 hour', v_a1, null, null);
  if v_r is distinct from jsonb_build_object('claimed', false, 'reason', 'not_claimed', 'slot_window_start', null)
     or (select r.count from manywolf.ig_rate_counters r where r.ig_account_id = v_a1 and r.window_start = v_hour) <> 1 then
    raise exception 'FALHOU 4: 2ª chamada reservou outra vaga (%)', v_r;
  end if;

  -- 5) sem vaga pedida (DM e manual): só o claim, nenhum contador
  v_r := manywolf.claim_outbound_send_until(v_m4, now() + interval '1 hour', null, null, null);
  select count(*) into v_n from manywolf.ig_rate_counters r where r.ig_account_id in (v_a1, v_a2);
  if v_r is distinct from jsonb_build_object('claimed', true, 'reason', null, 'slot_window_start', null)
     or (select m.status from manywolf.messages m where m.id = v_m4) <> 'sending' or v_n <> 2 then
    raise exception 'FALHOU 5: claim sem vaga (%; % contadores)', v_r, v_n;
  end if;

  -- 6) 1 versão, SECURITY DEFINER com search_path vazio, só service_role; a claim antiga continua
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until') <> 1
     or to_regprocedure('manywolf.claim_outbound_send(uuid, bigint, uuid)') is null
     or has_function_privilege('authenticated',
          'manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)',
          'execute')
     or not has_function_privilege('service_role',
          'manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)', 'execute') then
    raise exception 'FALHOU 6: versões ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B10c2: prazo vencido e hora cheia não mudam nada; no prazo marca sending e reserva 1 vaga com a janela no retorno; 2ª chamada não reserva outra; sem vaga pedida só o claim; a claim antiga continua; 1 versão, SECURITY DEFINER, search_path vazio e só service_role passaram (rollback proposital)';
end
$$;
