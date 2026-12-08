-- Fusão de voto preserva a identidade (B9v5, 20270155120000; Codex no pedido 25). Antes dela: PENDENTE. Depois, com 2
-- linhas da mesma pessoa na mesma enquete (a do número, ocorrência antiga sem nome, e a do LID com o nome) e a
-- sincronização ligando o LID ao número:
-- a) ramo do LID (o voto vem só com o LID): 1 linha, a do número, com o voto mais novo, o nome da linha do LID e o número;
-- b) ramo do número (o voto vem com o número): 1 linha, a do número, com o voto certo pela ordem da B9v3 (o voto que
--    chega, mais velho que os 2, é stale; fica o da linha do LID, o mais novo), o nome da linha do LID e o número;
-- c) nenhum valor conhecido vira nulo: a linha que fica com nome mantém o dela;
-- d) a linha que fica, achada pelo LID e sem número, recebe o número e o nome da absorvida;
-- e) versão e atributos.
-- Tudo como postgres (a apply_wa_poll_vote é interna); desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_w uuid; v_a uuid; v_g uuid; v_b uuid; v_s bigint;
  t bigint := 1761000000000;
  v_e text;
  v_row record;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosrc like '%B9v5%') then
    raise exception 'PENDENTE: fusão de voto com a identidade ainda não aplicada (antes da 20270155120000)';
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
  values (v_w, v_a, v_phone, 'done', now(), 'Qual?', array['Opção A', 'Opção B', 'Opção C'], 1) returning id into v_b;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, sent_at,
    provider_message_id)
  values (v_w, v_b, v_g, 'poll', 1, 'sent', now(), v_tag || 'POLL') returning id into v_s;
  -- a sincronização: L5, L6 e L7 com número
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, changed_at)
  values (v_w, v_g, v_tag || 'L5@lid', '5511900000005', now()), (v_w, v_g, v_tag || 'L6@lid', '5511900000006', now()),
         (v_w, v_g, v_tag || 'L7@lid', '5511900000007', now());

  create function pg_temp.vote(p_w uuid, p_a uuid, p_poll text, p_group text, p_hash text, p_jid text, p_phone text,
    p_opts text[], p_at bigint) returns text language sql as $f$
    select manywolf.apply_wa_poll_vote(p_w, p_a, jsonb_strip_nulls(jsonb_build_object('poll_id', p_poll,
      'group_jid', p_group, 'voter_hash', p_hash, 'voter_jid', p_jid, 'voter_phone', p_phone,
      'options', to_jsonb(p_opts), 'at', p_at)), now())
  $f$;
  create function pg_temp.h(p text) returns text language sql as $f$ select md5(p) || md5(p || 'x') $f$;
  -- as 2 linhas da mesma pessoa, já duplicadas: a do número (antiga, sem nome) e a do LID (com o nome)
  create function pg_temp.dup(p_w uuid, p_s bigint, p_b uuid, p_g uuid, p_n text, p_l text, p_phone text, p_lid text,
    p_name text, p_at_n timestamptz, p_at_l timestamptz) returns void language sql as $f$
    insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options,
      voted_at, voter_jid, voter_phone, voter_name)
    values (p_w, p_s, p_b, p_g, p_n, array['Opção A'], p_at_n, null, p_phone, null),
           (p_w, p_s, p_b, p_g, p_l, array['Opção B'], p_at_l, p_lid, null, p_name)
  $f$;

  -- a) ramo do LID: a linha do LID (com o nome) é absorvida pela do número
  perform pg_temp.dup(v_w, v_s, v_b, v_g, pg_temp.h('n5'), pg_temp.h('l5'), '5511900000005', v_tag || 'L5@lid',
    'Nome Isca 5', to_timestamp((t - 20000) / 1000.0), to_timestamp((t - 10000) / 1000.0));
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l5'), v_tag || 'L5@lid', null,
    array['Opção C'], t);
  select count(*) as n, min(v.voter_hash) as hash, min(array_to_string(v.options, '|')) as opts,
    min(v.voter_name) as nome, min(v.voter_phone) as fone into v_row
  from manywolf.wa_group_poll_votes v where v.send_id = v_s and v.voter_hash in (pg_temp.h('n5'), pg_temp.h('l5'));
  if v_e is distinct from 'counted' or v_row.n <> 1 or v_row.hash <> pg_temp.h('n5') or v_row.opts <> 'Opção C'
     or v_row.nome is distinct from 'Nome Isca 5' or v_row.fone is distinct from '5511900000005' then
    raise exception 'FALHOU a: ramo do LID: % % % % % %', v_e, v_row.n, left(v_row.hash, 6), v_row.opts, v_row.nome,
      v_row.fone;
  end if;

  -- b) ramo do número: o voto que chega (mais velho) é stale; fica o mais novo (o da linha do LID), com o nome dela
  perform pg_temp.dup(v_w, v_s, v_b, v_g, pg_temp.h('n6'), pg_temp.h('l6'), '5511900000006', v_tag || 'L6@lid',
    'Nome Isca 6', to_timestamp((t - 20000) / 1000.0), to_timestamp((t - 10000) / 1000.0));
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('n6'), '5511900000006@s.whatsapp.net',
    '5511900000006', array['Opção C'], t - 30000);
  select count(*) as n, min(v.voter_hash) as hash, min(array_to_string(v.options, '|')) as opts,
    min(v.voter_name) as nome, min(v.voter_phone) as fone, min(v.voter_jid) as jid into v_row
  from manywolf.wa_group_poll_votes v where v.send_id = v_s and v.voter_hash in (pg_temp.h('n6'), pg_temp.h('l6'));
  if v_e is distinct from 'stale' or v_row.n <> 1 or v_row.hash <> pg_temp.h('n6') or v_row.opts <> 'Opção B'
     or v_row.nome is distinct from 'Nome Isca 6' or v_row.fone is distinct from '5511900000006'
     or v_row.jid is distinct from v_tag || 'L6@lid' then
    raise exception 'FALHOU b: ramo do número: % % % % % % %', v_e, v_row.n, left(v_row.hash, 6), v_row.opts,
      v_row.nome, v_row.fone, v_row.jid;
  end if;

  -- c) a linha que fica com nome mantém o dela (o da absorvida não troca, nulo não apaga)
  update manywolf.wa_group_poll_votes v set voter_name = 'Nome Antigo 5'
  where v.send_id = v_s and v.voter_hash = pg_temp.h('n5');
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options,
    voted_at, voter_jid, voter_phone, voter_name)
  values (v_w, v_s, v_b, v_g, pg_temp.h('l5'), array['Opção A'], to_timestamp((t + 5000) / 1000.0), v_tag || 'L5@lid',
    null, 'Nome Novo 5');
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l5'), v_tag || 'L5@lid', null,
    array['Opção B'], t + 10000);
  select count(*) as n, min(v.voter_name) as nome, min(v.voter_phone) as fone into v_row
  from manywolf.wa_group_poll_votes v where v.send_id = v_s and v.voter_hash in (pg_temp.h('n5'), pg_temp.h('l5'));
  if v_e is distinct from 'counted' or v_row.n <> 1 or v_row.nome is distinct from 'Nome Antigo 5'
     or v_row.fone is distinct from '5511900000005' then
    raise exception 'FALHOU c: valor conhecido mantido: % % % %', v_e, v_row.n, v_row.nome, v_row.fone;
  end if;

  -- d) a que fica (achada pelo LID, sem número) recebe o número e o nome da absorvida
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options,
    voted_at, voter_jid, voter_phone, voter_name)
  values (v_w, v_s, v_b, v_g, pg_temp.h('x7'), array['Opção A'], to_timestamp((t - 20000) / 1000.0), v_tag || 'L7@lid',
           null, null),
         (v_w, v_s, v_b, v_g, pg_temp.h('l7'), array['Opção B'], to_timestamp((t - 10000) / 1000.0), v_tag || 'L7@lid',
           '5511900000007', 'Nome Isca 7');
  v_e := pg_temp.vote(v_w, v_a, v_tag || 'POLL', v_tag || '1@g.us', pg_temp.h('l7'), v_tag || 'L7@lid', null,
    array['Opção C'], t);
  select count(*) as n, min(v.voter_hash) as hash, min(array_to_string(v.options, '|')) as opts,
    min(v.voter_name) as nome, min(v.voter_phone) as fone into v_row
  from manywolf.wa_group_poll_votes v where v.send_id = v_s and v.voter_hash in (pg_temp.h('x7'), pg_temp.h('l7'));
  if v_e is distinct from 'counted' or v_row.n <> 1 or v_row.hash <> pg_temp.h('x7') or v_row.opts <> 'Opção C'
     or v_row.nome is distinct from 'Nome Isca 7' or v_row.fone is distinct from '5511900000007' then
    raise exception 'FALHOU d: a que fica sem número: % % % % % %', v_e, v_row.n, left(v_row.hash, 6), v_row.opts,
      v_row.nome, v_row.fone;
  end if;

  -- e) versão e atributos
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosecdef
                      and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU e: versão ou atributos da apply_wa_poll_vote';
  end if;

  raise exception 'OK: B9v5: fusão nos 2 ramos (LID e número) com 1 linha, o voto pela ordem da B9v3 e o nome, o número e o jid da linha absorvida; valor conhecido mantido; a que fica sem número recebe o da absorvida; 1 versão (rollback proposital)';
end
$$;
