-- Perfil do contato (B3.1e): fila por janela de 10 min, lote de até 10, só conta connected, só contato com igsid e sem
-- username; job pending ou running segura a conta; save_ig_contact_profile nunca sobrescreve, marca toda tentativa,
-- negação em 7 dias, transitório em 1 h, e quem escreveu depois da tentativa volta à fila; outro workspace recusado;
-- versões e permissões. B3.1f (20261001150000): save só com conta connected e contato com conversa nessa conta; paused
-- pausa a conta 1 h e avisa sem marcar o contato; unavailable marca unreachable_at; permission avisa; enqueue pula a
-- conta pausada. enqueue_ig_profile_fetch olha todas as contas do projeto: as contagens são só das contas do teste, e
-- tudo volta no rollback do OK.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_key text;
  v_w1 uuid;
  v_w2 uuid;
  v_acc1 uuid;
  v_rc uuid;
  v_acc2 uuid;
  v_k uuid[] := '{}';
  v_c uuid;
  v_ku uuid;
  v_kn uuid;
  v_kr uuid;
  v_kb uuid;
  v_dc uuid;
  v_kdc uuid;
  v_acc3 uuid;
  v_kx uuid;
  v_batch jsonb;
  v_ids uuid[];
  v_n int;
  v_b boolean;
  i int;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  select s.ig_account_id into v_acc1
  from manywolf.save_ig_connection(v_w1, v_tag || '_ig1', null, null, null, null, 'token-1', now() + interval '60 days') s;
  select s.ig_account_id into v_rc
  from manywolf.save_ig_connection(v_w1, v_tag || '_igrc', null, null, null, null, 'token-rc', now() + interval '60 days') s;
  update manywolf.ig_accounts set status = 'needs_reconnect' where id = v_rc;
  select s.ig_account_id into v_acc2
  from manywolf.save_ig_connection(v_w2, v_tag || '_ig2', null, null, null, null, 'token-2', now() + interval '60 days') s;
  v_key := 'ig_profile_fetch:' || v_acc1 || ':'
    || to_char(date_bin('10 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI');

  -- 12 contatos sem username, com igsid e conversa em acc1
  for i in 1..12 loop
    insert into manywolf.contacts (workspace_id) values (v_w1) returning id into v_c;
    insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
    values (v_w1, v_c, 'instagram', v_tag || '_igsid' || i);
    insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id, last_message_at)
    values (v_w1, v_c, 'instagram', v_acc1, now());
    v_k := v_k || v_c;
  end loop;
  -- fora da fila de acc1: com username; sem igsid; conversa só na conta needs_reconnect
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || '_u') returning id into v_ku;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w1, v_ku, 'instagram', v_tag || '_igsidu');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id) values (v_w1, v_ku, 'instagram', v_acc1);
  insert into manywolf.contacts (workspace_id) values (v_w1) returning id into v_kn;
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id) values (v_w1, v_kn, 'instagram', v_acc1);
  insert into manywolf.contacts (workspace_id) values (v_w1) returning id into v_kr;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w1, v_kr, 'instagram', v_tag || '_igsidr');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id) values (v_w1, v_kr, 'instagram', v_rc);
  -- de w2, na conta de w2
  insert into manywolf.contacts (workspace_id) values (v_w2) returning id into v_kb;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w2, v_kb, 'instagram', v_tag || '_igsidb');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id) values (v_w2, v_kb, 'instagram', v_acc2);

  -- 1. fila: um job na janela para acc1, com 10 dos 12 elegíveis, sem repetir e cada um com o seu igsid
  perform manywolf.enqueue_ig_profile_fetch();
  select j.payload->'contacts' into v_batch
  from manywolf.jobs j
  where j.dedupe_key = v_key and j.kind = 'ig_profile_fetch' and j.workspace_id = v_w1 and j.status = 'pending'
    and j.payload->>'ig_account_id' = v_acc1::text;
  if jsonb_array_length(v_batch) is distinct from 10 then
    raise exception 'FALHOU 1: lote com % contatos', jsonb_array_length(v_batch);
  end if;
  select array_agg(distinct (x->>'contact_id')::uuid) into v_ids from jsonb_array_elements(v_batch) x;
  if cardinality(v_ids) <> 10 or not (v_ids <@ v_k) then
    raise exception 'FALHOU 1: contato repetido ou fora dos elegíveis';
  end if;
  if exists (select 1 from jsonb_array_elements(v_batch) x
             where x->>'igsid' is distinct from (select cc.external_id from manywolf.contact_channels cc
                                                 where cc.contact_id = (x->>'contact_id')::uuid)) then
    raise exception 'FALHOU 1: igsid do lote';
  end if;
  v_n := manywolf.enqueue_ig_profile_fetch();
  if v_n <> 0 or (select count(*) from manywolf.jobs j
                  where j.kind = 'ig_profile_fetch' and j.payload->>'ig_account_id' = v_acc1::text) <> 1 then
    raise exception 'FALHOU 1: 2ª chamada na mesma janela criou % jobs', v_n;
  end if;
  if exists (select 1 from manywolf.jobs j where j.kind = 'ig_profile_fetch' and j.payload->>'ig_account_id' = v_rc::text) then
    raise exception 'FALHOU 1: conta needs_reconnect na fila';
  end if;
  if exists (select 1 from manywolf.jobs j, jsonb_array_elements(j.payload->'contacts') x
             where j.kind = 'ig_profile_fetch' and x->>'contact_id' in (v_ku::text, v_kn::text, v_kr::text)) then
    raise exception 'FALHOU 1: contato com username, sem igsid ou só da conta needs_reconnect na fila';
  end if;
  if (select j.workspace_id::text || ':' || (j.payload->'contacts'->0->>'contact_id') || ':' || jsonb_array_length(j.payload->'contacts')
      from manywolf.jobs j where j.kind = 'ig_profile_fetch' and j.payload->>'ig_account_id' = v_acc2::text)
     is distinct from v_w2 || ':' || v_kb || ':1' then
    raise exception 'FALHOU 1: lote da conta de w2';
  end if;

  -- job pending ou running de janela anterior segura a conta; concluído, a janela cria o lote seguinte
  update manywolf.jobs j set dedupe_key = j.dedupe_key || ':anterior' where j.dedupe_key = v_key;
  perform manywolf.enqueue_ig_profile_fetch();
  if exists (select 1 from manywolf.jobs j where j.dedupe_key = v_key) then
    raise exception 'FALHOU 1: lote novo com job pending na conta';
  end if;
  update manywolf.jobs j set status = 'running' where j.dedupe_key = v_key || ':anterior';
  perform manywolf.enqueue_ig_profile_fetch();
  if exists (select 1 from manywolf.jobs j where j.dedupe_key = v_key) then
    raise exception 'FALHOU 1: lote novo com job running na conta';
  end if;
  update manywolf.jobs j set status = 'done' where j.dedupe_key = v_key || ':anterior';
  perform manywolf.enqueue_ig_profile_fetch();
  if (select jsonb_array_length(j.payload->'contacts') from manywolf.jobs j where j.dedupe_key = v_key and j.status = 'pending')
     is distinct from 10 then
    raise exception 'FALHOU 1: lote depois do job concluído';
  end if;

  -- 2. ok: username (aparado) e nome só onde estão vazios; toda tentativa marca; próxima em 7 dias
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[1], 'ok', ' ' || v_tag || '_novo ', 'Nome Teste');
  if v_b is distinct from true
     or (select ct.username || '|' || ct.name || '|' || (ct.profile_checked_at = now())::text
                || '|' || (ct.profile_retry_at = now() + interval '7 days')::text
         from manywolf.contacts ct where ct.id = v_k[1]) is distinct from v_tag || '_novo|Nome Teste|true|true' then
    raise exception 'FALHOU 2: ok não gravou username, nome e tentativa';
  end if;
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[1], 'ok', v_tag || '_outro', 'Outro Nome');
  if v_b is distinct from false
     or (select ct.username || '|' || ct.name from manywolf.contacts ct where ct.id = v_k[1])
        is distinct from v_tag || '_novo|Nome Teste' then
    raise exception 'FALHOU 2: sobrescreveu username ou nome';
  end if;
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_ku, 'ok', v_tag || '_x', 'Nome U');
  if v_b is distinct from false
     or (select ct.username || '|' || ct.name from manywolf.contacts ct where ct.id = v_ku) is distinct from v_tag || '_u|Nome U' then
    raise exception 'FALHOU 2: sobrescreveu o username que veio do comentário';
  end if;
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[2], 'ok', '   ', null);
  if v_b is distinct from false
     or (select ct.username is null and ct.name is null and ct.profile_retry_at = now() + interval '7 days'
         from manywolf.contacts ct where ct.id = v_k[2]) is distinct from true then
    raise exception 'FALHOU 2: ok sem username';
  end if;

  -- 3. negação: nada gravado, mesmo com username na chamada; próxima em 7 dias
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[3], 'denied', v_tag || '_ignorado', 'Ignorado');
  if v_b is distinct from false
     or (select ct.username is null and ct.name is null and ct.profile_checked_at = now()
                and ct.profile_retry_at = now() + interval '7 days'
         from manywolf.contacts ct where ct.id = v_k[3]) is distinct from true then
    raise exception 'FALHOU 3: negação';
  end if;

  -- 4. transitório: próxima em 1 h
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[4], 'transient', null, null);
  if v_b is distinct from false
     or (select ct.username is null and ct.profile_checked_at = now() and ct.profile_retry_at = now() + interval '1 hour'
         from manywolf.contacts ct where ct.id = v_k[4]) is distinct from true then
    raise exception 'FALHOU 4: transitório';
  end if;

  -- 5. lote seguinte sem os tentados: k5 a k12
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':' || gen_random_uuid() where j.dedupe_key = v_key;
  perform manywolf.enqueue_ig_profile_fetch();
  select array_agg((x->>'contact_id')::uuid) into v_ids
  from manywolf.jobs j, jsonb_array_elements(j.payload->'contacts') x
  where j.dedupe_key = v_key;
  if cardinality(v_ids) <> 8 or not (v_ids @> v_k[5:12] and v_ids <@ v_k[5:12]) then
    raise exception 'FALHOU 5: lote seguinte com % contatos', cardinality(v_ids);
  end if;
  -- k3 escreveu depois da tentativa e o retry de k4 venceu: voltam depois dos nunca tentados; k2 continua fora
  update manywolf.contacts set last_seen_at = now() + interval '1 second' where id = v_k[3];
  update manywolf.contacts set profile_retry_at = now() - interval '1 second' where id = v_k[4];
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':' || gen_random_uuid() where j.dedupe_key = v_key;
  perform manywolf.enqueue_ig_profile_fetch();
  select array_agg((x.value->>'contact_id')::uuid order by x.ordinality) into v_ids
  from manywolf.jobs j, jsonb_array_elements(j.payload->'contacts') with ordinality x
  where j.dedupe_key = v_key;
  if cardinality(v_ids) <> 10 or not (v_ids[1:8] @> v_k[5:12] and v_ids[1:8] <@ v_k[5:12])
     or not (v_ids[9:10] @> array[v_k[3], v_k[4]] and v_ids[9:10] <@ array[v_k[3], v_k[4]]) then
    raise exception 'FALHOU 5: quem escreveu depois ou teve o retry vencido não voltou no fim do lote';
  end if;

  -- 6. contato de outro workspace, contato e conta inexistentes e resultado inválido: recusados sem mudar nada
  begin
    perform manywolf.save_ig_contact_profile(v_acc1, v_kb, 'ok', v_tag || '_b', 'B');
    raise exception 'FALHOU 6: contato de outro workspace';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.save_ig_contact_profile(v_acc1, gen_random_uuid(), 'ok', v_tag || '_y', null);
    raise exception 'FALHOU 6: contato inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.save_ig_contact_profile(gen_random_uuid(), v_k[5], 'ok', v_tag || '_y', null);
    raise exception 'FALHOU 6: conta inexistente';
  exception when sqlstate 'P0002' then null;
  end;
  begin
    perform manywolf.save_ig_contact_profile(v_acc1, v_k[5], 'talvez', v_tag || '_y', null);
    raise exception 'FALHOU 6: resultado desconhecido';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform manywolf.save_ig_contact_profile(v_acc1, v_k[5], null, v_tag || '_y', null);
    raise exception 'FALHOU 6: resultado nulo';
  exception when sqlstate '22023' then null;
  end;
  if (select ct.username is null and ct.profile_checked_at is null from manywolf.contacts ct where ct.id = v_kb)
       is distinct from true
     or (select ct.username is null and ct.profile_checked_at is null from manywolf.contacts ct where ct.id = v_k[5])
       is distinct from true then
    raise exception 'FALHOU 6: recusa mudou o contato';
  end if;

  -- 7. só service_role executa
  if has_function_privilege('anon', 'manywolf.enqueue_ig_profile_fetch()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.enqueue_ig_profile_fetch()', 'execute')
     or has_function_privilege('anon', 'manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.enqueue_ig_profile_fetch()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)', 'execute') then
    raise exception 'FALHOU 7: permissões';
  end if;

  -- 8. uma versão de cada, security definer
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('enqueue_ig_profile_fetch', 'save_ig_contact_profile');
  if v_n is distinct from 2 or exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname in ('enqueue_ig_profile_fetch', 'save_ig_contact_profile') and not p.prosecdef
  ) then
    raise exception 'FALHOU 8: % versões ou sem security definer', v_n;
  end if;

  -- 9. conta needs_reconnect e disconnected: P0002 com o texto que o worker trata como parada do lote, sem mudança
  select s.ig_account_id into v_dc
  from manywolf.save_ig_connection(v_w1, v_tag || '_igdc', null, null, null, null, 'token-dc', now() + interval '60 days') s;
  update manywolf.ig_accounts set status = 'disconnected' where id = v_dc;
  insert into manywolf.contacts (workspace_id) values (v_w1) returning id into v_kdc;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w1, v_kdc, 'instagram', v_tag || '_igsiddc');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id) values (v_w1, v_kdc, 'instagram', v_dc);
  begin
    perform manywolf.save_ig_contact_profile(v_rc, v_kr, 'ok', v_tag || '_rc', 'RC');
    raise exception 'FALHOU 9: conta needs_reconnect aceita';
  exception when sqlstate 'P0002' then
    if sqlerrm <> 'Conta do Instagram não conectada.' then
      raise exception 'FALHOU 9: texto da recusa da conta needs_reconnect: %', sqlerrm;
    end if;
  end;
  begin
    perform manywolf.save_ig_contact_profile(v_dc, v_kdc, 'paused', null, null);
    raise exception 'FALHOU 9: conta disconnected aceita';
  exception when sqlstate 'P0002' then
    if sqlerrm <> 'Conta do Instagram não conectada.' then
      raise exception 'FALHOU 9: texto da recusa da conta disconnected: %', sqlerrm;
    end if;
  end;
  if (select ct.username is null and ct.name is null and ct.profile_checked_at is null
      from manywolf.contacts ct where ct.id = v_kr) is distinct from true
     or (select ct.profile_checked_at is null from manywolf.contacts ct where ct.id = v_kdc) is distinct from true
     or (select a.sends_paused_until is null from manywolf.ig_accounts a where a.id = v_dc) is distinct from true
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1) then
    raise exception 'FALHOU 9: recusa da conta fora de connected mudou contato, pausa ou aviso';
  end if;

  -- 10. contato de w1 ligado só a outra conta connected de w1: recusado pela conta errada, aceito pela sua
  select s.ig_account_id into v_acc3
  from manywolf.save_ig_connection(v_w1, v_tag || '_ig3', null, null, null, null, 'token-3', now() + interval '60 days') s;
  insert into manywolf.contacts (workspace_id) values (v_w1) returning id into v_kx;
  insert into manywolf.contact_channels (workspace_id, contact_id, channel, external_id)
  values (v_w1, v_kx, 'instagram', v_tag || '_igsidx');
  insert into manywolf.conversations (workspace_id, contact_id, channel, ig_account_id) values (v_w1, v_kx, 'instagram', v_acc3);
  begin
    perform manywolf.save_ig_contact_profile(v_acc1, v_kx, 'ok', v_tag || '_x3', 'X3');
    raise exception 'FALHOU 10: contato de outra conta aceito';
  exception when sqlstate 'P0002' then
    if sqlerrm <> 'Contato não encontrado.' then
      raise exception 'FALHOU 10: texto da recusa do contato de outra conta: %', sqlerrm;
    end if;
  end;
  if (select ct.username is null and ct.profile_checked_at is null from manywolf.contacts ct where ct.id = v_kx)
     is distinct from true then
    raise exception 'FALHOU 10: recusa mudou o contato de outra conta';
  end if;
  -- chamada e leitura em comandos separados: no mesmo comando, o select não vê o UPDATE da função
  v_b := manywolf.save_ig_contact_profile(v_acc3, v_kx, 'ok', v_tag || '_x3', 'X3');
  if v_b is distinct from true
     or (select ct.username from manywolf.contacts ct where ct.id = v_kx) is distinct from v_tag || '_x3' then
    raise exception 'FALHOU 10: contato recusado pela própria conta';
  end if;

  -- 11. paused (368): pausa de 1 h e um aviso, repetição sem 2º aviso, contato intacto; enqueue pula a conta pausada e
  -- volta quando a pausa vence
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[6], 'paused', v_tag || '_p', 'P');
  if v_b is distinct from false
     or (select a.sends_paused_until = now() + interval '1 hour' from manywolf.ig_accounts a where a.id = v_acc1)
       is distinct from true
     or (select ct.username is null and ct.name is null and ct.profile_checked_at is null and ct.profile_retry_at is null
         from manywolf.contacts ct where ct.id = v_k[6]) is distinct from true then
    raise exception 'FALHOU 11: paused não pausou a conta ou marcou o contato';
  end if;
  perform manywolf.save_ig_contact_profile(v_acc1, v_k[6], 'paused', null, null);
  if (select count(*) from manywolf.notifications n
      where n.workspace_id = v_w1 and n.kind = 'ig_account_paused' and n.user_id is null and n.read_at is null
        and n.body = manywolf.notification_text('ig_account_paused')) <> 1
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w1 and n.kind <> 'ig_account_paused')
     or exists (select 1 from manywolf.notifications n where n.workspace_id = v_w2) then
    raise exception 'FALHOU 11: aviso da pausa';
  end if;
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':' || gen_random_uuid() where j.dedupe_key = v_key;
  perform manywolf.enqueue_ig_profile_fetch();
  if exists (select 1 from manywolf.jobs j where j.dedupe_key = v_key) then
    raise exception 'FALHOU 11: conta pausada na fila';
  end if;
  update manywolf.ig_accounts set sends_paused_until = now() - interval '1 second' where id = v_acc1;
  perform manywolf.enqueue_ig_profile_fetch();
  if not exists (select 1 from manywolf.jobs j, jsonb_array_elements(j.payload->'contacts') x
                 where j.dedupe_key = v_key and j.status = 'pending' and x->>'contact_id' = v_k[6]::text) then
    raise exception 'FALHOU 11: conta não voltou à fila depois da pausa';
  end if;

  -- 12. unavailable (551/1545041): negação com unreachable_at; permission: negação com um aviso ig_permission_error
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[7], 'unavailable', v_tag || '_ignorado', 'Ignorado');
  if v_b is distinct from false
     or (select ct.username is null and ct.name is null and ct.profile_checked_at = now()
                and ct.profile_retry_at = now() + interval '7 days' and ct.unreachable_at = now()
         from manywolf.contacts ct where ct.id = v_k[7]) is distinct from true then
    raise exception 'FALHOU 12: unavailable';
  end if;
  v_b := manywolf.save_ig_contact_profile(v_acc1, v_k[8], 'permission', v_tag || '_ignorado', 'Ignorado');
  if v_b is distinct from false
     or (select ct.username is null and ct.name is null and ct.profile_checked_at = now()
                and ct.profile_retry_at = now() + interval '7 days' and ct.unreachable_at is null
         from manywolf.contacts ct where ct.id = v_k[8]) is distinct from true
     or (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w1 and n.kind = 'ig_permission_error' and n.user_id is null
           and n.body = manywolf.notification_text('ig_permission_error')) <> 1 then
    raise exception 'FALHOU 12: permission';
  end if;
  if exists (select 1 from manywolf.contacts ct where ct.workspace_id = v_w1 and ct.unreachable_at is not null
             and ct.id <> v_k[7]) then
    raise exception 'FALHOU 12: unreachable_at fora do unavailable';
  end if;

  raise exception 'OK: fila uma vez por janela e só conta connected, lote de 10 sem repetir com o igsid de cada um, com username, sem igsid e conta needs_reconnect fora, lote de w2 só com o seu contato, job pending e running seguram a conta, ok aparado sem sobrescrever username nem nome, ok vazio, negação e transitório marcados em 7 dias, 7 dias e 1 h, lote seguinte sem os tentados, quem escreveu depois e retry vencido de volta no fim do lote, outro workspace, inexistentes e resultado inválido recusados sem mudança, permissões e versões passaram; B3.1f: conta needs_reconnect e disconnected recusadas com "Conta do Instagram não conectada." sem mudança, contato de outra conta do mesmo workspace recusado e aceito pela sua, paused com pausa de 1 h, um aviso e contato intacto, conta pausada fora da fila e de volta no fim da pausa, unavailable com unreachable_at e permission com um aviso passaram (rollback proposital)';
end
$$;
