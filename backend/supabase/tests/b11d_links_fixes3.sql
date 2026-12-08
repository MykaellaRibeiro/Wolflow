-- Correções do Codex na B11c (B11d, 20270114120000). Antes dela: PENDENTE. Depois:
-- a) sync inicial, promote de desconhecido em T5, add de T4 processado por último (perde pelo changed_at e grava a
--    entrada pelo fallback): 1 entrada e is_base = false, sem mudar left_at, joined_at nem changed_at;
-- b) add A e remove R com o mesmo received_at (T10), ids A < R; processamento R, sincronização com a volta (T12), A:
--    histórico add, remove, add;
-- c) empate entre webhook e sincronização no mesmo instante: a sincronização fica depois de todos os webhooks desse
--    instante. c1) sincronização vê q entrar em T20, remove de T22, o add de T20 chega por último: 1 entrada só (a
--    sincronização de T20 é a mesma transição); c2) s é base, sincronização em T30 não vê s, a de T36 vê de volta, o
--    add de T30 chega por último: add, remove, add (a saída da sincronização de T30 fica no meio);
-- d) versões, atributos e grants da ingest_wa_event.
-- Histórico na ordem (occurred_at, webhook_event_id), com a sincronização (id nulo) depois dos webhooks do instante.
-- Tudo como postgres (dono) numa transação desfeita no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_wa1 uuid; v_inst text := 'mw-' || gen_random_uuid();
  v_pa text;
  v_g3 uuid; v_gj3 text;
  v_s timestamptz := now() - interval '50 minutes';
  v_a bigint; v_r bigint;
  v_events text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosrc like '%B11d%') then
    raise exception 'PENDENTE: is_base no fallback e ordem total das transições ainda não aplicados (antes da 20270114120000)';
  end if;

  -- 0) montagem: conta conectada; G3 já sincronizado com a, s e o próprio número
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', v_inst, 'connected', v_pa, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa1;
  v_gj3 := v_tag || '3@g.us';
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj3, 'G3', true) returning id into v_g3;
  perform manywolf.apply_wa_group_members(v_g3, v_s, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 's@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);

  -- a) u desconhecido: promote de T5 processado; o add de T4 chega por último
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':upro', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'promote',
      'participants', jsonb_build_array(v_tag || 'u@s.whatsapp.net'))), v_s + interval '5 minutes')
  returning id into v_a;
  perform manywolf.ingest_wa_event(v_a);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':uadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'u@s.whatsapp.net'))), v_s + interval '4 minutes')
  returning id into v_a;
  perform manywolf.ingest_wa_event(v_a);
  if (select count(*) from manywolf.wa_group_events e
      where e.group_id = v_g3 and e.participant_jid = v_tag || 'u@s.whatsapp.net' and e.action = 'add') <> 1
     or (select count(*) from manywolf.wa_group_participants p
         where p.group_id = v_g3 and p.participant_jid = v_tag || 'u@s.whatsapp.net'
           and p.is_base is false and p.left_at is null and p.joined_at is null
           and p.changed_at = v_s + interval '5 minutes') <> 1 then
    raise exception 'FALHOU a: add pelo fallback depois do promote (is_base de u %)',
      (select p.is_base from manywolf.wa_group_participants p
       where p.group_id = v_g3 and p.participant_jid = v_tag || 'u@s.whatsapp.net');
  end if;

  -- b) r: add A e remove R no mesmo instante (T10), A gravado antes (id menor); R processado, sincronização de T12
  -- vê r, A chega por último
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':radd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'r@s.whatsapp.net'))), v_s + interval '10 minutes')
  returning id into v_a;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':rrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'r@s.whatsapp.net'))), v_s + interval '10 minutes')
  returning id into v_r;
  perform manywolf.ingest_wa_event(v_r);
  perform manywolf.apply_wa_group_members(v_g3, v_s + interval '12 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 's@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'u@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  perform manywolf.ingest_wa_event(v_a);
  select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                    order by e.occurred_at, coalesce(e.webhook_event_id, 9223372036854775807))
  into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g3 and e.participant_jid = v_tag || 'r@s.whatsapp.net';
  if v_events is distinct from 'add@10,remove@10,add@12' then
    raise exception 'FALHOU b: histórico de r % (esperado add@10,remove@10,add@12)', v_events;
  end if;

  -- c1) q: a sincronização de T20 vê q entrar; remove de T22 processado; o add de T20 chega por último
  perform manywolf.apply_wa_group_members(v_g3, v_s + interval '20 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 's@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'u@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'q@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':qrem', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'remove',
      'participants', jsonb_build_array(v_tag || 'q@s.whatsapp.net'))), v_s + interval '22 minutes')
  returning id into v_r;
  perform manywolf.ingest_wa_event(v_r);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':qadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 'q@s.whatsapp.net'))), v_s + interval '20 minutes')
  returning id into v_a;
  perform manywolf.ingest_wa_event(v_a);
  select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                    order by e.occurred_at, coalesce(e.webhook_event_id, 9223372036854775807))
  into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g3 and e.participant_jid = v_tag || 'q@s.whatsapp.net';
  if v_events is distinct from 'add@20,remove@22' then
    raise exception 'FALHOU c1: histórico de q % (esperado add@20,remove@22)', v_events;
  end if;

  -- c2) s é base: a sincronização de T30 não vê s, a de T36 vê de volta; o add de T30 chega por último
  perform manywolf.apply_wa_group_members(v_g3, v_s + interval '30 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'u@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  perform manywolf.apply_wa_group_members(v_g3, v_s + interval '36 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'a@s.whatsapp.net'), jsonb_build_object('id', v_tag || 's@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'u@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':sadd', jsonb_build_object('event', 'group-participants.update', 'instance', v_inst,
    'data', jsonb_build_object('id', v_gj3, 'action', 'add',
      'participants', jsonb_build_array(v_tag || 's@s.whatsapp.net'))), v_s + interval '30 minutes')
  returning id into v_a;
  perform manywolf.ingest_wa_event(v_a);
  select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                    order by e.occurred_at, coalesce(e.webhook_event_id, 9223372036854775807))
  into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g3 and e.participant_jid = v_tag || 's@s.whatsapp.net';
  if v_events is distinct from 'add@30,remove@30,add@36' then
    raise exception 'FALHOU c2: histórico de s % (esperado add@30,remove@30,add@36)', v_events;
  end if;

  -- d) versões, atributos e grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.ingest_wa_event(bigint)', 'execute') then
    raise exception 'FALHOU d: versões, atributos ou grants';
  end if;

  raise exception 'OK: B11d: add pelo fallback depois do promote tira da base sem mudar o estado; add e remove no mesmo instante com a sincronização depois fica add, remove, add; sincronização no mesmo instante do webhook fica depois dele (1 entrada em c1; add, remove, add em c2); versões e grants (rollback proposital)';
end
$$;
