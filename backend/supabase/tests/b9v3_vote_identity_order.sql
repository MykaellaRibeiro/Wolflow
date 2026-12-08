-- Votos da enquete: a ordem pela chegada real (B9v3, 20270111120000; achado 2 do Codex na B9v2). Antes dela: PENDENTE.
-- Depois: no mesmo at, vale o voto que chegou por último pela ordem de chegada gravada (received_at e, no empate, o id
-- do webhook_events), não o que o banco processou por último. Casos: (a) A recebido antes de B, mesmo at, processando
-- B primeiro e A depois → fica B, o A é stale; (b) o mesmo com received_at igual: o id decide; (c) at mais novo ainda
-- vence chegando antes; (d) voto gravado antes da B9v3 (sem received_at nem id) é substituído pelo novo no mesmo at;
-- (e) o mesmo voter_hash em 2 eventos é 1 linha e 1 votante; a linha guarda received_at e o id do evento, nada do
-- votante em claro; versões, atributos e grants da apply_wa_poll_vote e da ingest_wa_event. Nada chama a Evolution; a
-- transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_w uuid;
  v_a uuid;
  v_inst text;
  v_g uuid;
  v_b uuid;
  v_ea bigint;
  v_eb bigint;
  v_res jsonb;
  v_t timestamptz := now() - interval '1 hour';
  t bigint := 1761000000000;
begin
  if not exists (select 1 from information_schema.columns c
                 where c.table_schema = 'manywolf' and c.table_name = 'wa_group_poll_votes'
                   and c.column_name = 'webhook_event_id') then
    raise exception 'PENDENTE: ordem de chegada dos votos ainda não aplicada (antes da 20270111120000)';
  end if;

  -- grava o evento do voto (com o received_at dado) sem processar; devolve o id
  create function pg_temp.event(p_instance text, p_poll text, p_group text, p_hash text, p_opts jsonb, p_at bigint,
    p_received timestamptz) returns bigint language plpgsql as $f$
  declare
    v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', 'vote:' || p_instance || ':' || gen_random_uuid(), jsonb_build_object('event', 'poll.vote',
      'instance', p_instance, 'data', jsonb_build_object('poll_id', p_poll, 'group_jid', p_group, 'voter_hash', p_hash,
        'options', p_opts, 'at', p_at)), p_received)
    returning id into v_id;
    return v_id;
  end
  $f$;
  create function pg_temp.opts(p_b uuid, p_hash text) returns text language sql as $f$
    select coalesce((select array_to_string(v.options, '|') from manywolf.wa_group_poll_votes v
                     where v.broadcast_id = p_b and v.voter_hash = p_hash), 'sem linha')
  $f$;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  v_inst := 'mw-' || gen_random_uuid();
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', v_inst, 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true) returning id into v_g;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, v_phone, 'done', now(), 'Qual?', array['Opção A', 'Opção B'], 1) returning id into v_b;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_b, v_g, 'poll', 1, 'sent', now(), v_tag || 'POLL');

  -- (a) A recebido antes de B, mesmo at; o banco processa B primeiro e A depois → fica B; o A é stale
  v_ea := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('a', 64), '["Opção A"]', t, v_t);
  v_eb := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('a', 64), '["Opção B"]', t,
    v_t + interval '1 millisecond');
  perform manywolf.ingest_wa_event(v_eb);
  v_res := manywolf.ingest_wa_event(v_ea);
  if v_res->>'reason' is distinct from 'stale' or pg_temp.opts(v_b, repeat('a', 64)) <> 'Opção B' then
    raise exception 'FALHOU a: A recebido antes e processado depois ficou % (%)', pg_temp.opts(v_b, repeat('a', 64)),
      v_res->>'reason';
  end if;

  -- (b) o mesmo, com received_at igual: o id do evento (a ordem de gravação) decide
  v_ea := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('b', 64), '["Opção A"]', t + 1000, v_t);
  v_eb := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('b', 64), '["Opção B"]', t + 1000, v_t);
  perform manywolf.ingest_wa_event(v_eb);
  v_res := manywolf.ingest_wa_event(v_ea);
  if v_res->>'reason' is distinct from 'stale' or pg_temp.opts(v_b, repeat('b', 64)) <> 'Opção B' then
    raise exception 'FALHOU b: received_at igual, o id menor processado depois ficou % (%)',
      pg_temp.opts(v_b, repeat('b', 64)), v_res->>'reason';
  end if;

  -- (c) o at manda antes da chegada: B com at mais novo, recebido antes, não é desfeito pelo A mais velho recebido depois
  v_eb := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('c', 64), '["Opção B"]', t + 2700, v_t);
  v_ea := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('c', 64), '["Opção A"]', t + 2200,
    v_t + interval '1 second');
  perform manywolf.ingest_wa_event(v_eb);
  v_res := manywolf.ingest_wa_event(v_ea);
  if v_res->>'reason' is distinct from 'stale' or pg_temp.opts(v_b, repeat('c', 64)) <> 'Opção B' then
    raise exception 'FALHOU c: o A mais velho recebido depois ficou % (%)', pg_temp.opts(v_b, repeat('c', 64)),
      v_res->>'reason';
  end if;

  -- (d) voto gravado antes da B9v3 (sem received_at nem id): o novo no mesmo at substitui
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at)
  select v_w, s.id, v_b, v_g, repeat('d', 64), array['Opção A'], to_timestamp((t + 3000)::numeric / 1000)
  from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b;
  v_res := manywolf.ingest_wa_event(pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('d', 64),
    '["Opção B"]', t + 3000, v_t));
  if v_res->>'reason' is distinct from 'counted' or pg_temp.opts(v_b, repeat('d', 64)) <> 'Opção B' then
    raise exception 'FALHOU d: voto antigo no mesmo at ficou % (%)', pg_temp.opts(v_b, repeat('d', 64)), v_res->>'reason';
  end if;

  -- (e) o mesmo voter_hash em 2 eventos (a mesma pessoa pelo número): 1 linha e 1 votante; a linha guarda a chegada
  v_ea := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('e', 64), '["Opção A"]', t + 4000, v_t);
  v_eb := pg_temp.event(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('e', 64), '["Opção A"]', t + 4500,
    v_t + interval '1 second');
  perform manywolf.ingest_wa_event(v_ea);
  perform manywolf.ingest_wa_event(v_eb);
  if (select count(*) from manywolf.wa_group_poll_votes v where v.broadcast_id = v_b and v.voter_hash = repeat('e', 64)) <> 1
     or (select v.received_at = v_t + interval '1 second' and v.webhook_event_id = v_eb
         from manywolf.wa_group_poll_votes v where v.broadcast_id = v_b and v.voter_hash = repeat('e', 64)) is not true then
    raise exception 'FALHOU e: o mesmo votante em 2 eventos, ou a chegada não gravada';
  end if;
  if exists (select 1 from information_schema.columns c
             where c.table_schema = 'manywolf' and c.table_name = 'wa_group_poll_votes'
               and c.column_name not in ('id', 'workspace_id', 'send_id', 'broadcast_id', 'group_id', 'voter_hash',
                 'options', 'voted_at', 'created_at', 'updated_at', 'received_at', 'webhook_event_id',
                 -- B17 (decisão da dona, 30/10): quem votou passa a ser guardado, só para admin e editor
                 'voter_jid', 'voter_phone', 'voter_name')) then
    raise exception 'FALHOU e: coluna a mais em wa_group_poll_votes';
  end if;

  -- versões, atributos e grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('apply_wa_poll_vote', 'ingest_wa_event') and p.prosecdef
        and p.proconfig = array['search_path=""']) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('apply_wa_poll_vote', 'ingest_wa_event')) <> 2
     or has_function_privilege('authenticated', 'manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz)', 'execute')
     or has_function_privilege('service_role', 'manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_group_poll_votes', 'select') then
    raise exception 'FALHOU: versões, atributos ou grants';
  end if;

  raise exception 'OK: B9v3: no mesmo at vale a ordem de chegada gravada (received_at e, no empate, o id do evento), mesmo com o banco processando fora de ordem; o at mais novo ainda vence; voto gravado antes da B9v3 é substituído no mesmo at; o mesmo votante é 1 linha; a linha guarda a chegada e nada do votante em claro; versões, atributos e grants (rollback proposital)';
end
$$;
