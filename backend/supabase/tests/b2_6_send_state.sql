do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_acc uuid;
  v_contact uuid;
  v_conv uuid;
  v_m1 uuid;
  v_m2 uuid;
  v_m3 uuid;
  v_m4 uuid;
  v_m5 uuid;
  v_m6 uuid;
  v_window timestamptz;
  v_r timestamptz;
  v_s text;
  v_n int;
  v_now timestamptz := now();
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;
  v_contact := manywolf.upsert_ig_contact(v_w1, v_tag || '_contato', null);
  v_conv := manywolf.upsert_ig_conversation(v_w1, v_acc, v_contact);

  -- 1. 750 reservas na mesma hora passam e a 751ª devolve null
  for i in 1..750 loop
    v_r := manywolf.reserve_private_reply_slot(v_acc);
    if v_r is null then raise exception 'FALHOU 1: reserva % devolveu null', i; end if;
    v_window := v_r;
  end loop;
  if v_window is distinct from date_trunc('hour', now()) then raise exception 'FALHOU 1: janela %', v_window; end if;
  if manywolf.reserve_private_reply_slot(v_acc) is not null then raise exception 'FALHOU 1: reserva 751 passou'; end if;

  -- 2. release devolve a vaga e nunca fica negativo
  perform manywolf.release_private_reply_slot(v_acc, v_window);
  if manywolf.reserve_private_reply_slot(v_acc) is null then raise exception 'FALHOU 2: vaga não voltou'; end if;
  if manywolf.reserve_private_reply_slot(v_acc) is not null then raise exception 'FALHOU 2: passou de 750'; end if;
  insert into manywolf.ig_rate_counters (ig_account_id, window_start, count) values (v_acc, v_window - interval '1 hour', 0);
  perform manywolf.release_private_reply_slot(v_acc, v_window - interval '1 hour');
  select r.count into v_n from manywolf.ig_rate_counters r
  where r.ig_account_id = v_acc and r.window_start = v_window - interval '1 hour';
  if v_n <> 0 then raise exception 'FALHOU 2: contador ficou %', v_n; end if;

  -- mensagens outbound gravadas antes do envio
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_conv, 'outbound', 'm1', 'sending') returning id into v_m1;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_conv, 'outbound', 'm2', 'sending') returning id into v_m2;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_conv, 'outbound', 'm3', 'sending') returning id into v_m3;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_conv, 'outbound', 'm4', 'sending') returning id into v_m4;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_conv, 'outbound', 'm5', 'sending') returning id into v_m5;
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
  values (v_w1, v_conv, 'outbound', 'm6', 'sent') returning id into v_m6;

  -- 3. deleted e read pendentes antes do mid: deleted vence e os pendentes somem
  insert into manywolf.pending_message_states (workspace_id, provider, provider_message_id, state)
  values (v_w1, 'instagram', v_tag || '_mid1', 'deleted'), (v_w1, 'instagram', v_tag || '_mid1', 'read');
  v_s := manywolf.mark_message_sent(v_m1, v_tag || '_mid1', v_now - interval '10 minutes');
  if v_s is distinct from 'deleted' then raise exception 'FALHOU 3: status %', v_s; end if;

  -- 4. read pendente: nasce read
  insert into manywolf.pending_message_states (workspace_id, provider, provider_message_id, state)
  values (v_w1, 'instagram', v_tag || '_mid2', 'read');
  v_s := manywolf.mark_message_sent(v_m2, v_tag || '_mid2', v_now - interval '9 minutes');
  if v_s is distinct from 'read' then raise exception 'FALHOU 4: status %', v_s; end if;
  select count(*) into v_n from manywolf.pending_message_states p where p.provider_message_id like v_tag || '%';
  if v_n <> 0 then raise exception 'FALHOU 3/4: % pendentes sobraram', v_n; end if;

  -- 5. watermark: enviada até o horário nasce read, depois nasce sent
  update manywolf.conversations c set last_read_watermark = v_now - interval '5 minutes' where c.id = v_conv;
  v_s := manywolf.mark_message_sent(v_m3, v_tag || '_mid3', v_now - interval '6 minutes');
  if v_s is distinct from 'read' then raise exception 'FALHOU 5: antes do watermark %', v_s; end if;
  v_s := manywolf.mark_message_sent(v_m4, v_tag || '_mid4', v_now - interval '4 minutes');
  if v_s is distinct from 'sent' then raise exception 'FALHOU 5: depois do watermark %', v_s; end if;
  if (select m.provider || ':' || m.provider_message_id || ':' || m.sent_at::text from manywolf.messages m where m.id = v_m4)
     is distinct from 'instagram:' || v_tag || '_mid4:' || (v_now - interval '4 minutes')::text then
    raise exception 'FALHOU 5: provider, mid ou sent_at não gravados';
  end if;

  -- 6. repetir a chamada devolve o status atual; mensagem já enviada com outro mid é recusada
  v_s := manywolf.mark_message_sent(v_m4, v_tag || '_mid4', v_now - interval '4 minutes');
  if v_s is distinct from 'sent' then raise exception 'FALHOU 6: repetição devolveu %', v_s; end if;
  begin
    perform manywolf.mark_message_sent(v_m6, v_tag || '_mid6', v_now);
    raise exception 'FALHOU 6: marcou mensagem que não aguardava envio';
  exception when sqlstate '22023' then null;
  end;

  -- 7. conversa: last_message_at e preview da mais recente
  if (select c.last_message_at from manywolf.conversations c where c.id = v_conv) is distinct from v_now - interval '4 minutes'
     or (select c.last_message_preview from manywolf.conversations c where c.id = v_conv) is distinct from 'm4' then
    raise exception 'FALHOU 7: conversa não atualizada';
  end if;

  -- 8. mark_message_failed grava o erro; mensagem já enviada não muda
  perform manywolf.mark_message_failed(v_m5, '368', 'O Instagram bloqueou os envios da conta temporariamente.');
  select m.status || '|' || m.error_code || '|' || m.error_message into v_s from manywolf.messages m where m.id = v_m5;
  if v_s is distinct from 'failed|368|O Instagram bloqueou os envios da conta temporariamente.' then
    raise exception 'FALHOU 8: %', v_s;
  end if;
  perform manywolf.mark_message_failed(v_m4, '100', 'x');
  if (select m.status from manywolf.messages m where m.id = v_m4) is distinct from 'sent' then
    raise exception 'FALHOU 8: failed sobrescreveu mensagem enviada';
  end if;

  -- 9. authenticated não executa nenhuma das quatro
  set local role authenticated;
  begin
    perform manywolf.reserve_private_reply_slot(v_acc);
    raise exception 'FALHOU 9: authenticated reservou';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.release_private_reply_slot(v_acc, v_window);
    raise exception 'FALHOU 9: authenticated liberou';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_message_sent(v_m5, v_tag || '_mid5', v_now);
    raise exception 'FALHOU 9: authenticated marcou enviada';
  exception when insufficient_privilege then null;
  end;
  begin
    perform manywolf.mark_message_failed(v_m5, 'x', 'x');
    raise exception 'FALHOU 9: authenticated marcou falha';
  exception when insufficient_privilege then null;
  end;
  reset role;

  raise exception 'OK: reserva 750/h, release, pendentes, watermark, conversa, falha e permissões passaram (rollback proposital)';
end
$$;
