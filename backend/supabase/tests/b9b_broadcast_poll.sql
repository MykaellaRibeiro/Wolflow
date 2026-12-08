-- Enquete no disparo avulso (B9b, 20270105120000). Sem a migration: FALHOU. Depois: a create aceita enquete de 2 a 10
-- opções (2 e 10 passam; 1, 11, repetida, vazia, 101 caracteres, pergunta de 256 e enquete com texto recusam com
-- 22023) e guarda sem texto nem mídia; com "Marcar todos", partes poll e text, e o claim manda a poll antes da text;
-- a update troca texto por enquete num pausado e, sem os 3 campos novos (chamador de antes), mantém a enquete; o
-- detalhe traz a enquete, votos por opção só deste disparo, votantes e leitura "ativa", e null no disparo de texto,
-- sem nenhum voter_hash; viewer e agent 42501; outro workspace P0002. Gate em test dentro da transação. Nada chama a
-- Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_msg text := '22023 A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.';
  v_phone text;
  v_user uuid;
  v_w uuid; v_w2 uuid;
  v_a uuid; v_a2 uuid;
  v_g uuid[] := '{}';
  v_g2 uuid;
  v_id uuid;
  v_b2 uuid; v_b10 uuid; v_bm uuid; v_bt uuid; v_bu uuid; v_bo uuid; v_bw2 uuid;
  v_send bigint;
  v_h1 text := md5('a') || md5('b');
  v_h2 text := md5('c') || md5('d');
  v_h3 text := md5('e') || md5('f');
  v_res jsonb;
  v_err text;
  v_rev int;
  v_role text;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_at timestamptz := now() + interval '10 minutes';
  v_ten text[] := array['1','2','3','4','5','6','7','8','9','10'];
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'create_wa_group_broadcast'
                   and pg_catalog.pg_get_function_identity_arguments(p.oid) like '%p_poll_question text%') then
    raise exception 'FALHOU 0: a create do disparo avulso ainda não recebe enquete';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  -- erro de uma create (null quando passa; o id fica em pg_temp)
  create function pg_temp.create_err(p_ws uuid, p_acc uuid, p_groups uuid[], p_text text, p_mention boolean,
    p_q text, p_o text[], p_m boolean) returns text language plpgsql as $f$
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => p_ws, p_wa_account_id => p_acc,
      p_group_ids => p_groups, p_scheduled_at => now() + interval '10 minutes', p_text => p_text,
      p_mention_all => p_mention, p_poll_question => p_q, p_poll_options => p_o, p_poll_multi => p_m);
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', null, now(), now()) returning id into v_a2;
  for i in 1..2 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
    values (v_w, v_a, v_tag || i || '@g.us', 'MW teste ' || i, true, true, false) returning id into v_id;
    v_g := v_g || v_id;
  end loop;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_a2, v_tag || '9@g.us', 'MW teste 9', true) returning id into v_g2;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, group_count)
  values (v_w2, v_a2, '5500', v_at, 'Oi', 1) returning id into v_bw2;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- a) create: 2 e 10 opções passam; 1, 11, repetida, vazia, 101 caracteres, pergunta de 256 e enquete com texto
  -- recusam com 22023
  set local role authenticated;
  v_b2 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_g,
    p_scheduled_at => v_at, p_text => null, p_mention_all => false, p_poll_question => 'Vem?',
    p_poll_options => array['Sim', 'Não']);
  v_b10 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_g,
    p_scheduled_at => v_at, p_text => null, p_mention_all => false, p_poll_question => repeat('q', 255),
    p_poll_options => v_ten, p_poll_multi => true);
  foreach v_role in array array['1', '11', 'repetida', 'vazia', '101', 'pergunta', 'sem_pergunta'] loop
    v_err := pg_temp.create_err(v_w, v_a, v_g, null, false,
      case v_role when 'pergunta' then repeat('q', 256) when 'sem_pergunta' then null else 'Qual?' end,
      case v_role when '1' then array['A'] when '11' then v_ten || '11'::text when 'repetida' then array['A', 'A']
        when 'vazia' then array['A', ' '] when '101' then array['A', repeat('b', 101)] else array['A', 'B'] end, false);
    if v_err is distinct from v_msg then raise exception 'FALHOU a1 (%): %', v_role, v_err; end if;
  end loop;
  v_err := pg_temp.create_err(v_w, v_a, v_g, 'texto', false, 'Qual?', array['A', 'B'], false);
  if v_err is distinct from '22023 A enquete vai sem texto e sem arquivo.' then raise exception 'FALHOU a2: %', v_err; end if;
  reset role;
  if (select b.text is null and b.media_asset_id is null and b.poll_question = 'Vem?' and b.poll_options = array['Sim', 'Não']
        and not b.poll_multi and not b.mention_all from manywolf.wa_group_broadcasts b where b.id = v_b2) is not true
     or (select cardinality(b.poll_options) = 10 and b.poll_multi from manywolf.wa_group_broadcasts b where b.id = v_b10)
          is not true
     or (select string_agg(s.part, ',' order by s.position) from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_b2) <> 'poll,poll' then
    raise exception 'FALHOU a3: disparo com enquete gravado errado';
  end if;

  -- b) "Marcar todos": partes poll e text em cada grupo; o claim manda a poll antes da text
  set local role authenticated;
  v_bm := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_g,
    p_scheduled_at => v_at, p_text => null, p_mention_all => true, p_poll_question => 'Qual dia?',
    p_poll_options => array['Seg', 'Ter'], p_poll_multi => false);
  reset role;
  if (select string_agg(s.part, ',' order by s.position, s.part = 'text') from manywolf.wa_group_broadcast_sends s
      where s.broadcast_id = v_bm) <> 'poll,text,poll,text' then
    raise exception 'FALHOU b1: partes com "Marcar todos"';
  end if;
  perform manywolf.set_wa_group_send_gate('test');
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bm;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'broadcast_id')::uuid <> v_bm
     or v_res->'poll' <> jsonb_build_object('question', 'Qual dia?', 'options', array['Seg', 'Ter'], 'multi', false)
     or jsonb_array_length(v_res->'parts') <> 2 or v_res->'parts'->0->>'part' <> 'poll'
     or v_res->'parts'->1->>'part' <> 'text' or v_res->'mention_all' <> 'true'::jsonb then
    raise exception 'FALHOU b2: claim %', v_res;
  end if;
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'user' where b.id = v_bm;

  -- c) update: pausado de texto vira enquete; sem os 3 campos novos a enquete fica (com texto, 22023); com
  -- p_poll_multi e sem pergunta, volta a texto
  set local role authenticated;
  v_bt := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_g,
    p_scheduled_at => v_at, p_text => 'Oi', p_mention_all => false);
  perform manywolf.pause_wa_group_broadcast(v_bt);
  v_rev := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bt, p_expected_revision => 1, p_group_ids => v_g,
    p_scheduled_at => v_at, p_text => null, p_mention_all => true, p_poll_question => 'Vem?',
    p_poll_options => array['Sim', 'Não'], p_poll_multi => true);
  reset role;
  if v_rev <> 2
     or (select b.text is null and b.poll_question = 'Vem?' and b.poll_options = array['Sim', 'Não'] and b.poll_multi
           and b.mention_all and b.status = 'paused' from manywolf.wa_group_broadcasts b where b.id = v_bt) is not true
     or (select string_agg(s.part, ',' order by s.position, s.part = 'text') from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_bt) <> 'poll,text,poll,text' then
    raise exception 'FALHOU c1: texto para enquete';
  end if;
  set local role authenticated;
  v_rev := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bt, p_expected_revision => 2, p_group_ids => v_g[1:1],
    p_scheduled_at => v_at, p_text => null, p_mention_all => false);
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bt, p_expected_revision => 3, p_group_ids => v_g,
      p_scheduled_at => v_at, p_text => 'Oi', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_rev <> 3 or v_err is distinct from '22023 A enquete vai sem texto e sem arquivo.'
     or (select b.text is null and b.poll_question = 'Vem?' and b.poll_options = array['Sim', 'Não'] and b.poll_multi
           and not b.mention_all and b.group_count = 1 and b.revision = 3
         from manywolf.wa_group_broadcasts b where b.id = v_bt) is not true
     or (select string_agg(s.part, ',') from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bt) <> 'poll' then
    raise exception 'FALHOU c2: update sem os campos novos mexeu na enquete (%)', v_err;
  end if;
  set local role authenticated;
  v_rev := manywolf.update_wa_group_broadcast(p_broadcast_id => v_bt, p_expected_revision => 3, p_group_ids => v_g,
    p_scheduled_at => v_at, p_text => 'Oi de novo', p_mention_all => false, p_poll_question => null,
    p_poll_options => null, p_poll_multi => false);
  reset role;
  if v_rev <> 4
     or (select b.text = 'Oi de novo' and b.poll_question is null and b.poll_options is null and not b.poll_multi
         from manywolf.wa_group_broadcasts b where b.id = v_bt) is not true
     or (select string_agg(s.part, ',') from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bt) <> 'text,text' then
    raise exception 'FALHOU c3: enquete para texto';
  end if;

  -- d) detalhe: enquete, votos por opção só deste disparo (o retirado não conta), votantes e leitura; texto com null
  select s.id into v_send from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b2 and s.part = 'poll'
  order by s.position limit 1;
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at)
  select v_w, v_send, v_b2, s.group_id, x.h, x.o, now()
  from manywolf.wa_group_broadcast_sends s,
    (values (v_h1, array['Sim']), (v_h2, array['Sim', 'Não']), (v_h3, '{}'::text[])) x(h, o)
  where s.id = v_send;
  select s.id into v_send from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bm and s.part = 'poll'
  order by s.position limit 1;
  update manywolf.wa_group_broadcasts b set poll_options = array['Sim', 'Não'] where b.id = v_bm;
  insert into manywolf.wa_group_poll_votes (workspace_id, send_id, broadcast_id, group_id, voter_hash, options, voted_at)
  select v_w, v_send, v_bm, s.group_id, md5('z') || md5('y'), array['Não'], now()
  from manywolf.wa_group_broadcast_sends s where s.id = v_send;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w and m.user_id = v_user;
  set local role authenticated;
  v_res := manywolf.get_wa_group_broadcast(v_b2);
  reset role;
  if v_res->>'poll_question' <> 'Vem?' or v_res->'poll_options' <> '["Sim", "Não"]'::jsonb
     or v_res->'poll_multi' <> 'false'::jsonb
     or v_res->'votos' <> '[{"opcao": "Sim", "total": 2}, {"opcao": "Não", "total": 1}]'::jsonb
     or v_res->'votantes' <> '2'::jsonb or v_res->>'leitura' <> 'ativa'
     or strpos(v_res::text, v_h1) > 0 or strpos(v_res::text, v_h2) > 0 or strpos(v_res::text, v_h3) > 0 then
    raise exception 'FALHOU d1: detalhe da enquete %', v_res;
  end if;
  set local role authenticated;
  v_res := manywolf.get_wa_group_broadcast(v_bt);
  reset role;
  if v_res->>'text' <> 'Oi de novo' or v_res->'poll_question' <> 'null'::jsonb or v_res->'poll_options' <> 'null'::jsonb
     or v_res->'votos' <> 'null'::jsonb or v_res->'votantes' <> 'null'::jsonb or v_res->'leitura' <> 'null'::jsonb then
    raise exception 'FALHOU d2: detalhe do texto %', v_res;
  end if;

  -- e) viewer e agent: create e update 42501; outro workspace: create, update e detalhe P0002
  foreach v_role in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_role where m.workspace_id = v_w and m.user_id = v_user;
    set local role authenticated;
    v_err := pg_temp.create_err(v_w, v_a, v_g, null, false, 'Qual?', array['A', 'B'], false);
    if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then
      raise exception 'FALHOU e1 (%): create %', v_role, v_err;
    end if;
    v_err := null;
    begin
      perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bt, p_expected_revision => 4, p_group_ids => v_g,
        p_scheduled_at => v_at, p_text => null, p_mention_all => false, p_poll_question => 'Qual?',
        p_poll_options => array['A', 'B'], p_poll_multi => false);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then
      raise exception 'FALHOU e2 (%): update %', v_role, v_err;
    end if;
    reset role;
  end loop;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w and m.user_id = v_user;
  set local role authenticated;
  v_err := pg_temp.create_err(v_w2, v_a2, array[v_g2], null, false, 'Qual?', array['A', 'B'], false);
  if v_err is distinct from 'P0002 Workspace não encontrado.' then raise exception 'FALHOU e3: create fora %', v_err; end if;
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_bw2, p_expected_revision => 1, p_group_ids => array[v_g2],
      p_scheduled_at => v_at, p_text => null, p_mention_all => false, p_poll_question => 'Qual?',
      p_poll_options => array['A', 'B'], p_poll_multi => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from 'P0002 Disparo não encontrado.' then raise exception 'FALHOU e4: update fora %', v_err; end if;
  v_err := null;
  begin
    perform manywolf.get_wa_group_broadcast(v_bw2);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from 'P0002 Disparo não encontrado.' then raise exception 'FALHOU e5: detalhe fora %', v_err; end if;
  reset role;

  raise exception 'OK: B9b: create aceita enquete de 2 a 10 opções (1, 11, repetida, vazia, 101 caracteres, pergunta de 256 e enquete com texto recusam com 22023) e guarda sem texto nem mídia; "Marcar todos" gera poll e text, e o claim manda a poll antes; a update troca texto por enquete num pausado, mantém a enquete sem os 3 campos novos e volta a texto com p_poll_multi; o detalhe traz a enquete, votos só deste disparo, votantes e leitura ativa, null no texto e nenhum voter_hash; viewer e agent 42501; outro workspace P0002 (rollback proposital)';
end
$$;
