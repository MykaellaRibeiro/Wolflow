-- Votos da enquete (B9v, 20261230120000). Sem a migration: FALHOU. Depois: o evento poll.vote (envelope do
-- mw-wa-webhook, só com o voter_hash) pela ingest_wa_event conta o voto na enquete nossa (parte poll com esse
-- provider_message_id, no grupo e na conta da instância); trocar substitui; evento mais velho não volta atrás; retirar
-- (opções vazias) não conta; 2 votantes em grupos diferentes somam; enquete que não é nossa, de outra conta, com hash
-- fora do formato ou só com opção desconhecida é ignorada; o relatório traz votos por opção na ordem, votantes e
-- leitura "ativa" na enquete (null nas outras etapas); o membro não lê a tabela direto; some com o disparo (cascade);
-- uma versão de cada função, security definer, search_path vazio e grants. Nada chama a Evolution; a transação é
-- desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text; v_phone2 text;
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid; v_x uuid;
  v_inst text; v_inst2 text;
  v_g1 uuid; v_g2 uuid;
  v_c uuid;
  v_b uuid;
  v_res jsonb;
  v_rep jsonb;
  v_err text;
  h1 text := repeat('a', 64);
  h2 text := repeat('b', 64);
  c_votes constant text := '[{"opcao": "Opção A", "total": %s}, {"opcao": "Opção B", "total": %s}]';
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
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  loop
    v_phone2 := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when v_phone2 <> v_phone and not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone2);
  end loop;
  v_inst := 'mw-' || gen_random_uuid();
  v_inst2 := 'mw-' || gen_random_uuid();
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'viewer');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', v_inst, 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', v_inst2, 'connected', v_phone2, now(), now()) returning id into v_x;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true) returning id into v_g2;
  -- campanha com uma enquete já enviada nos 2 grupos (como o worker deixa) e um texto ainda pendente
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, status)
  values (v_w, v_a, 'C', array[v_g1, v_g2], 'running') returning id into v_c;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, v_phone, 'done', now(), 'Qual?', array['Opção A', 'Opção B'], 2) returning id into v_b;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_b, v_g1, 'poll', 1, 'sent', now(), v_tag || 'POLL1'), (v_w, v_b, v_g2, 'poll', 2, 'sent', now(), v_tag || 'POLL2');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, poll_question, poll_options,
    broadcast_id, status)
  values (v_w, v_c, now() - interval '1 minute', 'poll', 'Qual?', array['Opção A', 'Opção B'], v_b, 'sent');
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
  values (v_w, v_c, now() + interval '1 hour', 'text', 'Oi');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) votar A, trocar para B, evento velho de A, retirar
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', h1, '["Opção A"]', 1000);
  if v_res->>'result' <> 'processed' or v_res->>'reason' <> 'counted' then raise exception 'FALHOU 1a: votar %', v_res; end if;
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->0;
  if v_rep->'votos' <> format(c_votes, 1, 0)::jsonb or (v_rep->>'votantes')::int <> 1 or v_rep->>'leitura' <> 'ativa' then
    raise exception 'FALHOU 1b: relatório depois de votar A %', v_rep;
  end if;
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', h1, '["Opção B"]', 2000);
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->0;
  if v_res->>'reason' <> 'counted' or v_rep->'votos' <> format(c_votes, 0, 1)::jsonb or (v_rep->>'votantes')::int <> 1 then
    raise exception 'FALHOU 1c: trocar para B % %', v_res, v_rep;
  end if;
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', h1, '["Opção A"]', 1500);
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->0;
  if v_res->>'result' <> 'ignored' or v_res->>'reason' <> 'stale' or v_rep->'votos' <> format(c_votes, 0, 1)::jsonb then
    raise exception 'FALHOU 1d: evento velho voltou atrás % %', v_res, v_rep;
  end if;
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', h1, '[]', 3000);
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->0;
  if v_res->>'reason' <> 'removed' or v_rep->'votos' <> format(c_votes, 0, 0)::jsonb or (v_rep->>'votantes')::int <> 0 then
    raise exception 'FALHOU 1e: retirar % %', v_res, v_rep;
  end if;

  -- 2) 2 votantes em grupos diferentes somam
  perform pg_temp.vote(v_inst, v_tag || 'POLL2', v_tag || '2@g.us', h2, '["Opção A"]', 4000);
  perform pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', h1, '["Opção A"]', 5000);
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->0;
  if v_rep->'votos' <> format(c_votes, 2, 0)::jsonb or (v_rep->>'votantes')::int <> 2 then
    raise exception 'FALHOU 2: 2 votantes %', v_rep;
  end if;

  -- 3) ignorados: enquete que não é nossa, grupo trocado, outra conta, hash fora do formato, só opção desconhecida
  v_res := pg_temp.vote(v_inst, 'OUTRAENQUETE', v_tag || '1@g.us', h2, '["Opção A"]', 6000);
  v_err := v_res->>'result' || ':' || (v_res->>'reason');
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '2@g.us', h2, '["Opção A"]', 6000);
  v_err := v_err || ',' || (v_res->>'result') || ':' || (v_res->>'reason');
  v_res := pg_temp.vote(v_inst2, v_tag || 'POLL1', v_tag || '1@g.us', h2, '["Opção A"]', 6000);
  v_err := v_err || ',' || (v_res->>'result') || ':' || (v_res->>'reason');
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', '5581999990000@s.whatsapp.net', '["Opção A"]', 6000);
  v_err := v_err || ',' || (v_res->>'result') || ':' || (v_res->>'reason');
  v_res := pg_temp.vote(v_inst, v_tag || 'POLL1', v_tag || '1@g.us', h2, '["Opção Z"]', 6000);
  v_err := v_err || ',' || (v_res->>'result') || ':' || (v_res->>'reason');
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->0;
  if v_err <> 'ignored:not_ours,ignored:not_ours,ignored:not_ours,ignored:bad_vote,ignored:unknown_option'
     or v_rep->'votos' <> format(c_votes, 2, 0)::jsonb or (v_rep->>'votantes')::int <> 2
     or (select count(*) from manywolf.wa_group_poll_votes v where v.voter_hash !~ '^[0-9a-f]{64}$') <> 0 then
    raise exception 'FALHOU 3: ignorados % %', v_err, v_rep;
  end if;

  -- 4) outras etapas: votos e leitura null; o membro não lê a tabela direto
  v_rep := manywolf.wa_group_campaign_report(v_c)->'steps'->1;
  if v_rep->>'kind' <> 'text' or v_rep->'votos' <> 'null'::jsonb or v_rep->'leitura' <> 'null'::jsonb then
    raise exception 'FALHOU 4a: etapa de texto %', v_rep;
  end if;
  set local role authenticated;
  v_err := null;
  begin
    perform count(*) from manywolf.wa_group_poll_votes;
  exception when insufficient_privilege then v_err := '42501';
  end;
  reset role;
  if v_err is distinct from '42501' then raise exception 'FALHOU 4b: o membro leu wa_group_poll_votes direto'; end if;

  -- 5) versões, atributos e grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_wa_event', 'wa_group_campaign_report', 'apply_wa_poll_vote')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 3
     or not has_function_privilege('authenticated', 'manywolf.wa_group_campaign_report(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_group_campaign_report(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz)', 'execute')
     or has_function_privilege('service_role', 'manywolf.apply_wa_poll_vote(uuid, uuid, jsonb, timestamptz)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ingest_wa_event(bigint)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_group_poll_votes', 'select')
     or has_table_privilege('service_role', 'manywolf.wa_group_poll_votes', 'select')
     or not exists (select 1 from pg_catalog.pg_class c where c.oid = 'manywolf.wa_group_poll_votes'::regclass and c.relrowsecurity) then
    raise exception 'FALHOU 5: versões, atributos ou grants';
  end if;

  -- 6) cascade: o disparo apagado leva os votos
  delete from manywolf.wa_group_broadcasts b where b.id = v_b;
  if exists (select 1 from manywolf.wa_group_poll_votes v where v.broadcast_id = v_b) then
    raise exception 'FALHOU 6: votos ficaram depois do disparo apagado';
  end if;

  raise exception 'OK: B9v: votar, trocar (substitui), evento velho não volta atrás, retirar não conta; 2 votantes em grupos diferentes somam; enquete que não é nossa, grupo trocado, outra conta, hash fora do formato e opção desconhecida ignorados; relatório com votos por opção na ordem, votantes e leitura ativa na enquete e null nas outras etapas; o membro não lê a tabela; versões, atributos e grants; cascade com o disparo (rollback proposital)';
end
$$;
