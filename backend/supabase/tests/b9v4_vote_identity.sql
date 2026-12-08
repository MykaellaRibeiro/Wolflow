-- Identidade do votante pela sincronização (B9v4, 20270148120000; pendência B9v3 (a)). Antes dela: PENDENTE. Depois,
-- com a sincronização ligando LID e número de cada participante:
-- a) número e depois só o LID da mesma pessoa: 1 linha (a do número) com o voto mais novo;
-- b) só o LID e depois o número: 1 linha, que passa para o hash do número e guarda o número;
-- c) a ordem da B9v3 vale entre os 2 ids: o voto mais velho pelo LID é stale e não muda a linha;
-- d) sem casamento: LID sem número na sincronização e outra pessoa pelo número ficam em linhas separadas;
-- e) 2 linhas já duplicadas viram 1, com o voto mais novo, tanto por um voto só com o LID quanto por um com o número;
-- f) retirar o voto pelo LID retira na linha do número (removed);
-- g) versão e atributos.
-- Tudo como postgres (a apply_wa_poll_vote é interna); desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_w uuid; v_a uuid; v_g uuid; v_b uuid; v_s bigint;
  v_t timestamptz := now() - interval '1 hour';
  t bigint := 1761000000000;
  v_r text; v_e text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosrc like '%B9v4%') then
    raise exception 'PENDENTE: identidade do votante pela sincronização ainda não aplicada (antes da 20270148120000)';
  end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true) returning id into v_g;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at,
    poll_question, poll_options, group_count)
  values (v_w, v_a, v_phone, 'done', now(), 'Qual?', array['Opção A', 'Opção B'], 1) returning id into v_b;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_b, v_g, 'poll', 1, 'sent', now(), v_tag || 'POLL') returning id into v_s;
  -- a sincronização: L1, L3 e L4 com número; L2 sem
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, changed_at)
  values (v_w, v_g, v_tag || 'L1@lid', '5511900000001', now()), (v_w, v_g, v_tag || 'L2@lid', null, now()),
         (v_w, v_g, v_tag || 'L3@lid', '5511900000003', now()), (v_w, v_g, v_tag || 'L4@lid', '5511900000004', now());

  -- voto: a pessoa (hash, jid e número opcional), as opções e o at
  create function pg_temp.vote(p_w uuid, p_a uuid, p_poll text, p_group text, p_hash text, p_jid text, p_phone text,
    p_opts text[], p_at bigint) returns text language sql as $f$
    select manywolf.apply_wa_poll_vote(p_w, p_a, jsonb_strip_nulls(jsonb_build_object('poll_id', p_poll,
      'group_jid', p_group, 'voter_hash', p_hash, 'voter_jid', p_jid, 'voter_phone', p_phone,
      'options', to_jsonb(p_opts), 'at', p_at)), now())
  $f$;
  create function pg_temp.h(p text) returns text language sql as $f$ select md5(p) || md5(p || 'x') $f$;
  -- as linhas de uma pessoa: "hash curto:opções:número"
  create function pg_temp.rows(p_s bigint, p_hashes text[]) returns text language sql as $f$
    select coalesce(string_agg(left(v.voter_hash, 6) || ':' || array_to_string(v.options, '|') || ':'
      || coalesce(v.voter_phone, '-'), ' ' order by v.id), 'nada')
    from manywolf.wa_group_poll_votes v where v.send_id = p_s and v.voter_hash = any (p_hashes)
  $f$;

  -- a) número e depois só o LID da mesma pessoa
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('n1'), '5511900000001@s.whatsapp.net',
    '5511900000001', array['Opção A'], t);
  v_e := v_e || '|' || pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l1'), v_tag || 'L1@lid', null,
    array['Opção B'], t + 1000);
  if v_e is distinct from 'counted|counted'
     or pg_temp.rows(v_s, array[pg_temp.h('n1'), pg_temp.h('l1')])
        is distinct from left(pg_temp.h('n1'), 6) || ':Opção B:5511900000001' then
    raise exception 'FALHOU a: número e depois LID: % %', v_e, pg_temp.rows(v_s, array[pg_temp.h('n1'), pg_temp.h('l1')]);
  end if;

  -- c) a ordem vale entre os 2 ids: o LID mais velho é stale
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l1'), v_tag || 'L1@lid', null,
    array['Opção A'], t - 5000);
  if v_e is distinct from 'stale'
     or pg_temp.rows(v_s, array[pg_temp.h('n1'), pg_temp.h('l1')])
        is distinct from left(pg_temp.h('n1'), 6) || ':Opção B:5511900000001' then
    raise exception 'FALHOU c: ordem entre os 2 ids: %', v_e;
  end if;

  -- f) retirar pelo LID retira na linha do número
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l1'), v_tag || 'L1@lid', null,
    array[]::text[], t + 2000);
  if v_e is distinct from 'removed'
     or pg_temp.rows(v_s, array[pg_temp.h('n1'), pg_temp.h('l1')])
        is distinct from left(pg_temp.h('n1'), 6) || '::5511900000001' then
    raise exception 'FALHOU f: retirar pelo LID: %', v_e;
  end if;

  -- b) só o LID e depois o número
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l3'), v_tag || 'L3@lid', null,
    array['Opção A'], t);
  v_e := v_e || '|' || pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('n3'),
    '5511900000003@s.whatsapp.net', '5511900000003', array['Opção B'], t + 1000);
  if v_e is distinct from 'counted|counted'
     or pg_temp.rows(v_s, array[pg_temp.h('n3'), pg_temp.h('l3')])
        is distinct from left(pg_temp.h('n3'), 6) || ':Opção B:5511900000003' then
    raise exception 'FALHOU b: LID e depois número: % %', v_e, pg_temp.rows(v_s, array[pg_temp.h('n3'), pg_temp.h('l3')]);
  end if;

  -- d) sem casamento: L2 sem número na sincronização e outra pessoa pelo número
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l2'), v_tag || 'L2@lid', null,
    array['Opção A'], t);
  v_e := v_e || '|' || pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('n9'),
    '5511900000009@s.whatsapp.net', '5511900000009', array['Opção A'], t);
  if v_e is distinct from 'counted|counted'
     or (select count(*) from manywolf.wa_group_poll_votes v where v.send_id = v_s
         and v.voter_hash in (pg_temp.h('l2'), pg_temp.h('n9'))) <> 2 then
    raise exception 'FALHOU d: casamento indevido: %', v_e;
  end if;

  -- e) 2 linhas já duplicadas (gravadas antes da B9v4): um voto só com o LID junta as 2 na do número
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at,
    voter_jid, voter_phone)
  values (v_w, v_s, v_b, v_g, pg_temp.h('n4'), array['Opção A'], v_t, '5511900000004@s.whatsapp.net', '5511900000004'),
         (v_w, v_s, v_b, v_g, pg_temp.h('l4'), array['Opção B'], v_t + interval '1 minute', v_tag || 'L4@lid', null);
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l4'), v_tag || 'L4@lid', null,
    array['Opção A', 'Opção B'], (extract(epoch from v_t) * 1000)::bigint + 120000);
  if v_e is distinct from 'counted'
     or pg_temp.rows(v_s, array[pg_temp.h('n4'), pg_temp.h('l4')])
        is distinct from left(pg_temp.h('n4'), 6) || ':Opção A|Opção B:5511900000004' then
    raise exception 'FALHOU e1: duplicadas pelo LID: % %', v_e, pg_temp.rows(v_s, array[pg_temp.h('n4'), pg_temp.h('l4')]);
  end if;
  -- e2) o mesmo, por um voto com o número mais velho que a linha do LID: fica a opção da linha do LID (mais nova)
  delete from manywolf.wa_group_poll_votes v where v.send_id = v_s and v.voter_hash in (pg_temp.h('n4'), pg_temp.h('l4'));
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at,
    voter_jid, voter_phone)
  values (v_w, v_s, v_b, v_g, pg_temp.h('n4'), array['Opção A'], v_t, '5511900000004@s.whatsapp.net', '5511900000004'),
         (v_w, v_s, v_b, v_g, pg_temp.h('l4'), array['Opção B'], v_t + interval '10 minutes', v_tag || 'L4@lid', null);
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('n4'), '5511900000004@s.whatsapp.net',
    '5511900000004', array['Opção A'], (extract(epoch from v_t) * 1000)::bigint + 60000);
  if v_e is distinct from 'stale'
     or pg_temp.rows(v_s, array[pg_temp.h('n4'), pg_temp.h('l4')])
        is distinct from left(pg_temp.h('n4'), 6) || ':Opção B:5511900000004' then
    raise exception 'FALHOU e2: duplicadas pelo número: % %', v_e, pg_temp.rows(v_s, array[pg_temp.h('n4'), pg_temp.h('l4')]);
  end if;

  -- g) versão
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosecdef) <> 1 then
    raise exception 'FALHOU g: versão';
  end if;

  raise exception 'OK: B9v4: número e LID da mesma pessoa (nas 2 ordens) numa linha só, com o hash do número; ordem da B9v3 entre os 2 ids; retirar pelo LID; sem casamento sem a sincronização; 2 linhas duplicadas viram 1 com o voto mais novo; versão (rollback proposital)';
end
$$;
