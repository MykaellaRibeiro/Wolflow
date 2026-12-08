-- Ordem dos votos da enquete (B9v2, 20270104120000). Sem a migration: FALHOU (empate exato era stale). Depois: o voto
-- mais recente vale pelo at em milissegundos; em empate exato, vale o que chegou por último; um voto realmente mais
-- velho chegando depois continua stale. Casos: (a) A e depois B no mesmo at (o webhook mandava só o segundo) → B;
-- (b) B mais novo por milissegundos chega antes do A mais velho → fica B, o A é stale; (c) empate exato chegando A e
-- depois B → B; (d) A e retirar no mesmo at → retirado (não conta). Nada chama a Evolution; a transação é desfeita no
-- OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_inst text;
  v_g uuid;
  v_b uuid;
  v_res jsonb;
  v_log text := '';
  t bigint := 1761000000000;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.vote(p_instance text, p_poll text, p_group text, p_hash text, p_opts jsonb, p_at bigint)
  returns jsonb language plpgsql as $f$
  declare
    v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('evolution', 'vote:' || p_instance || ':' || gen_random_uuid(), jsonb_build_object('event', 'poll.vote',
      'instance', p_instance, 'data', jsonb_build_object('poll_id', p_poll, 'group_jid', p_group, 'voter_hash', p_hash,
        'options', p_opts, 'at', p_at)))
    returning id into v_id;
    return manywolf.ingest_wa_event(v_id);
  end
  $f$;
  -- o voto gravado de um votante: as opções ou "sem linha"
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

  -- (a) A e depois B no mesmo at, chegando nessa ordem → B
  perform pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('a', 64), '["Opção A"]', t);
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('a', 64), '["Opção B"]', t);
  if v_res->>'reason' <> 'counted' or pg_temp.opts(v_b, repeat('a', 64)) <> 'Opção B' then
    raise exception 'FALHOU a: A e B no mesmo at, B chegou depois e ficou %', pg_temp.opts(v_b, repeat('a', 64));
  end if;

  -- (b) B mais novo por milissegundos chega antes do A mais velho → fica B; o A é stale
  perform pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('b', 64), '["Opção B"]', t + 700);
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('b', 64), '["Opção A"]', t + 200);
  if v_res->>'reason' <> 'stale' or pg_temp.opts(v_b, repeat('b', 64)) <> 'Opção B' then
    raise exception 'FALHOU b: o A 500 ms mais velho chegou depois e ficou % (%)', pg_temp.opts(v_b, repeat('b', 64)),
      v_res->>'reason';
  end if;

  -- (c) empate exato chegando A e depois B → B (outro votante, outro at)
  perform pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('c', 64), '["Opção A"]', t + 5000);
  perform pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('c', 64), '["Opção B"]', t + 5000);
  if pg_temp.opts(v_b, repeat('c', 64)) <> 'Opção B' then
    raise exception 'FALHOU c: empate exato ficou %', pg_temp.opts(v_b, repeat('c', 64));
  end if;

  -- (d) votar A e retirar no mesmo at → retirado (não conta)
  perform pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('d', 64), '["Opção A"]', t + 9000);
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL', v_tag || '1@g.us', repeat('d', 64), '[]', t + 9000);
  if v_res->>'reason' <> 'removed' or pg_temp.opts(v_b, repeat('d', 64)) <> '' then
    raise exception 'FALHOU d: votar e retirar no mesmo at ficou "%" (%)', pg_temp.opts(v_b, repeat('d', 64)),
      v_res->>'reason';
  end if;

  -- uma versão da apply_wa_poll_vote, security definer, search_path vazio e para ninguém
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosecdef
        and p.proconfig = array['search_path=""']) <> 1
     or has_function_privilege('authenticated', 'manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz)', 'execute')
     or has_function_privilege('service_role', 'manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz)', 'execute') then
    raise exception 'FALHOU: versões, atributos ou grants da apply_wa_poll_vote';
  end if;

  raise exception 'OK: B9v2: no mesmo at vale o que chegou por último (A depois B fica B; votar e retirar fica retirado); B mais novo por milissegundos não é desfeito pelo A mais velho que chega depois; uma versão, security definer, search_path vazio e para ninguém (rollback proposital)';
end
$$;
