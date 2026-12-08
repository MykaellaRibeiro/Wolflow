-- Disparo em grupo, parte 1 (B4.2e1, 20261028120000). Antes dela: PENDENTE. Depois: criar (P0002 → 42501 → 22023,
-- limite de 20 vivos), pausar, retomar e cancelar (cada transição permitida e cada recusada), enqueue (scheduled vencido
-- → sending, late → failed com pending canceled, sending velho → unknown, 1 job por conta sem duplicar), claim (dono do
-- job, gate closed, test e open, intervalo de 60 a 180 s, skipped out_of_filter, not_member e not_admin fora do teto,
-- teto de 200 no fuso do workspace com a virada do dia, number_changed, account_disconnected), resultado (só com o
-- token; not_member desliga o grupo; done), ordem das travas no código e permissões. Cada chamada num comando e a
-- leitura no seguinte (o subselect do mesmo comando lê o snapshot de antes da chamada). O usuário é um que já existe
-- em auth.users. Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_gate_skip text := case when to_regclass('manywolf.workspace_slug_tombstones') is not null then 'skipped_test_gate'
                           else 'out_of_filter' end;
  -- telefones de fixture obviamente fictícios (DDD 00 não existe), sorteados no corpo até não existirem em wa_accounts;
  -- v_phone3 é o número "trocado", que nenhuma conta usa (A nunca fica connected com o telefone de X)
  v_phone text;
  v_phone2 text;
  v_phone3 text;
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a uuid; v_x uuid;
  v_g1 uuid; v_g2 uuid; v_g3 uuid; v_g4 uuid; v_g5 uuid; v_gx uuid;
  v_many uuid[];
  v_extra uuid[] := '{}';
  v_b1 uuid; v_b2 uuid; v_b3 uuid; v_b4 uuid; v_b5 uuid; v_b6 uuid; v_bl uuid; v_bu uuid; v_bw2 uuid;
  v_id uuid;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_res jsonb;
  v_txt text;
  v_err text;
  v_n int;
  v_t timestamptz;
  v_today date;
  v_send bigint;
  v_send2 bigint;
  v_attempt uuid;
  v_attempt2 uuid;
  v_fn text;
  v_src text;
  v_prev int;
  v_pos int;
  i int;
begin
  if not exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
                 where n.nspname = 'manywolf' and c.relname = 'wa_group_send_gate') then
    raise exception 'PENDENTE: disparo em grupo ainda não aplicado (antes da 20261028120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  perform manywolf.set_wa_group_send_gate('closed');
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  loop
    v_phone2 := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when v_phone2 <> v_phone and not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone2);
  end loop;
  loop
    v_phone3 := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when v_phone3 not in (v_phone, v_phone2)
      and not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone3);
  end loop;

  -- 0) w1 (o usuário é admin) com a conta A connected e os grupos; w2 (sem o usuário) com a conta X e o grupo GX
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone2, now(), now()) returning id into v_x;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '1@g.us', 'MW teste 1', true, false, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '2@g.us', 'MW teste 2', true, false, false) returning id into v_g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '3@g.us', 'Grupo real', true, false, false) returning id into v_g3;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '4@g.us', 'MW teste 4', false, false, false) returning id into v_g4;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w1, v_a, v_tag || '5@g.us', 'MW teste 5', true, false, true) returning id into v_g5;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_x, v_tag || 'x@g.us', 'MW teste X', true) returning id into v_gx;
  v_many := '{}';
  for i in 1..51 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
    values (v_w1, v_a, v_tag || 'm' || i || '@g.us', 'MW teste m' || i, true) returning id into v_id;
    v_many := v_many || v_id;
  end loop;

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) criar: P0002 (workspace sem o usuário, conta e grupo de outro workspace) → 42501 → 22023
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w2, p_wa_account_id => v_x, p_group_ids => array[v_gx], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from 'P0002 Workspace não encontrado.' then raise exception 'FALHOU 1a: %', v_err; end if;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_x, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from 'P0002 Número de WhatsApp não encontrado.' then raise exception 'FALHOU 1b: %', v_err; end if;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_gx], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from 'P0002 Grupo não encontrado.' then raise exception 'FALHOU 1c: %', v_err; end if;
  reset role;
  foreach v_txt in array array['viewer', 'agent'] loop
    update manywolf.memberships m set role = v_txt where m.workspace_id = v_w1 and m.user_id = v_user;
    set local role authenticated;
    v_err := null;
    begin
      perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    reset role;
    if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then
      raise exception 'FALHOU 1d (%): %', v_txt, v_err;
    end if;
  end loop;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  foreach v_txt in array array['0', '51', 'repetido', 'cedo', 'tarde', 'vazio', 'longo'] loop
    v_err := null;
    begin
      perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a,
        p_group_ids => case v_txt when '0' then '{}'::uuid[] when '51' then v_many when 'repetido' then array[v_g1, v_g1]
          else array[v_g1] end,
        p_scheduled_at => case v_txt when 'cedo' then now() + interval '1 minute' when 'tarde' then now() + interval '61 days'
          else now() + interval '10 minutes' end,
        p_text => case v_txt when 'vazio' then '   ' when 'longo' then repeat('a', 4097) else 'oi' end, p_mention_all => false);
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is null or left(v_err, 5) <> '22023' then raise exception 'FALHOU 1e (%): %', v_txt, v_err; end if;
  end loop;
  reset role;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_a;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'oi', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  update manywolf.wa_accounts a set status = 'connected' where a.id = v_a;
  if v_err is distinct from '22023 Conecte o número antes de agendar o disparo.' then raise exception 'FALHOU 1f: %', v_err; end if;

  -- 2) criar com sucesso (editor): scheduled, @todos marcado, 5 envios pending na ordem, o número da conta
  set local role authenticated;
  v_b1 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2, v_g3, v_g4, v_g5],
    p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi @Todos, reunião às 10h', p_mention_all => true);
  reset role;
  if (select count(*) from manywolf.wa_group_broadcasts b
      where b.id = v_b1 and b.status = 'scheduled' and b.mention_all and b.group_count = 5 and b.sender_phone = v_phone
        and b.created_by = v_user and b.text = 'Oi @Todos, reunião às 10h') <> 1
     or (select string_agg(s.position::text || ':' || s.part || ':' || s.status, ',' order by s.position)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b1)
        is distinct from '1:text:pending,2:text:pending,3:text:pending,4:text:pending,5:text:pending' then
    raise exception 'FALHOU 2: disparo criado';
  end if;

  -- 3) limite de 20 vivos por workspace: mais 19 cabem, o 21º não; cancelados deixam de contar
  set local role authenticated;
  for i in 1..19 loop
    v_id := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'extra', p_mention_all => false);
    v_extra := v_extra || v_id;
  end loop;
  v_err := null;
  begin
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'extra', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 Este workspace já tem 20 disparos agendados, pausados ou em envio.' then
    raise exception 'FALHOU 3: 21º disparo vivo: %', v_err;
  end if;
  foreach v_id in array v_extra loop
    v_txt := manywolf.cancel_wa_group_broadcast(v_id);
  end loop;
  reset role;
  if (select count(*) from manywolf.wa_group_broadcasts b
      where b.workspace_id = v_w1 and b.status in ('scheduled', 'sending', 'paused')) <> 1 then
    raise exception 'FALHOU 3: cancelados ainda vivos';
  end if;

  -- 4) transições do usuário: pause de scheduled, pause repetido, resume para scheduled; cancel com pending canceled,
  -- cancel repetido; recusas: pause e resume de cancelado, resume de não pausado, viewer, outro workspace
  set local role authenticated;
  v_txt := manywolf.pause_wa_group_broadcast(v_b1);
  reset role;
  if v_txt <> 'paused' or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_b1)
     is distinct from 'paused:user' then
    raise exception 'FALHOU 4a: pause % ', v_txt;
  end if;
  set local role authenticated;
  v_txt := manywolf.pause_wa_group_broadcast(v_b1);
  if v_txt <> 'paused' then raise exception 'FALHOU 4b: pause repetido %', v_txt; end if;
  v_txt := manywolf.resume_wa_group_broadcast(v_b1);
  reset role;
  if v_txt <> 'scheduled' or (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b1) <> 'scheduled'
     or (select b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_b1) is not null then
    raise exception 'FALHOU 4c: resume %', v_txt;
  end if;
  set local role authenticated;
  v_b2 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'cancelar', p_mention_all => false);
  v_txt := manywolf.cancel_wa_group_broadcast(v_b2);
  reset role;
  if v_txt <> 'canceled'
     or (select count(*) from manywolf.wa_group_broadcasts b
         where b.id = v_b2 and b.status = 'canceled' and b.canceled_at is not null and b.pause_reason is null) <> 1
     or (select count(*) from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_b2 and s.status = 'canceled' and s.error_code = 'canceled') <> 2 then
    raise exception 'FALHOU 4d: cancel %', v_txt;
  end if;
  set local role authenticated;
  v_txt := manywolf.cancel_wa_group_broadcast(v_b2);
  if v_txt <> 'canceled' then raise exception 'FALHOU 4e: cancel repetido %', v_txt; end if;
  v_err := null;
  begin
    perform manywolf.pause_wa_group_broadcast(v_b2);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 O disparo já terminou.' then raise exception 'FALHOU 4f: pause de cancelado %', v_err; end if;
  v_err := null;
  begin
    perform manywolf.resume_wa_group_broadcast(v_b1);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from '22023 O disparo não está pausado.' then raise exception 'FALHOU 4g: resume de scheduled %', v_err; end if;
  reset role;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.pause_wa_group_broadcast(v_b1);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_err is distinct from '42501 Só admin e editor podem gerenciar disparos.' then raise exception 'FALHOU 4h: viewer %', v_err; end if;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text, group_count)
  values (v_w2, v_x, v_phone2, now() + interval '10 minutes', 'outro', 1) returning id into v_bw2;
  set local role authenticated;
  foreach v_txt in array array['pause', 'resume', 'cancel'] loop
    v_err := null;
    begin
      if v_txt = 'pause' then perform manywolf.pause_wa_group_broadcast(v_bw2);
      elsif v_txt = 'resume' then perform manywolf.resume_wa_group_broadcast(v_bw2);
      else perform manywolf.cancel_wa_group_broadcast(v_bw2); end if;
    exception when others then v_err := sqlstate || ' ' || sqlerrm;
    end;
    if v_err is distinct from 'P0002 Disparo não encontrado.' then raise exception 'FALHOU 4i (%): %', v_txt, v_err; end if;
  end loop;
  reset role;
  -- resume recusado com a conta desconectada e com o número trocado
  set local role authenticated;
  v_txt := manywolf.pause_wa_group_broadcast(v_b1);
  reset role;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_a;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.resume_wa_group_broadcast(v_b1);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_err is distinct from '22023 Conecte o número do disparo antes de retomar.' then raise exception 'FALHOU 4j: %', v_err; end if;
  update manywolf.wa_accounts a set status = 'connected', phone = v_phone3 where a.id = v_a;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.resume_wa_group_broadcast(v_b1);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  update manywolf.wa_accounts a set phone = v_phone where a.id = v_a;
  if v_err is distinct from '22023 O número conectado não é o mesmo do disparo.' then raise exception 'FALHOU 4k: %', v_err; end if;
  set local role authenticated;
  v_txt := manywolf.resume_wa_group_broadcast(v_b1);
  reset role;

  -- 5) enqueue: b1 vencido vai a sending; bl (61 min) vira failed late com os pending canceled; bu com um sending
  -- velho: unknown; 1 job wa_group_send para a conta e a repetição não duplica
  update manywolf.wa_group_broadcasts b set scheduled_at = now() - interval '1 minute' where b.id = v_b1;
  set local role authenticated;
  v_bl := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'atrasado', p_mention_all => false);
  v_bu := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes', p_text => 'velho', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set scheduled_at = now() - interval '61 minutes' where b.id = v_bl;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now(), scheduled_at = now() + interval '1 day'
  where b.id = v_bu;
  update manywolf.wa_group_broadcast_sends s set status = 'sending', sending_at = now() - interval '3 minutes',
    attempt_token = gen_random_uuid()
  where s.broadcast_id = v_bu and s.position = 1;
  v_res := manywolf.enqueue_wa_group_sends();
  if (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b1) <> 'sending'
     or (select b.started_at from manywolf.wa_group_broadcasts b where b.id = v_b1) is null
     or (select b.status || ':' || b.failed_reason from manywolf.wa_group_broadcasts b where b.id = v_bl) <> 'failed:late'
     or (select s.status from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_bl) <> 'canceled'
     or (select s.status || ':' || s.error_code from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_bu and s.position = 1) <> 'unknown:not_confirmed'
     or (select count(*) from manywolf.jobs j
         where j.kind = 'wa_group_send' and j.workspace_id = v_w1 and j.status = 'pending'
           and j.payload = jsonb_build_object('wa_account_id', v_a)) <> 1
     or (v_res->>'started')::int < 1 or (v_res->>'late')::int < 1 or (v_res->>'unknown')::int < 1 then
    raise exception 'FALHOU 5: enqueue %', v_res;
  end if;
  v_res := manywolf.enqueue_wa_group_sends();
  if (select count(*) from manywolf.jobs j where j.kind = 'wa_group_send' and j.workspace_id = v_w1) <> 1 then
    raise exception 'FALHOU 5: enqueue repetido duplicou o job %', v_res;
  end if;
  set local role authenticated;
  v_txt := manywolf.cancel_wa_group_broadcast(v_bu);
  reset role;

  -- 6) claim: dono do job e gate closed
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w1, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, gen_random_uuid());
  if v_res->>'result' <> 'not_owner' then raise exception 'FALHOU 6a: dono do job %', v_res; end if;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'gate_closed'
     or exists (select 1 from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b1 and s.status <> 'pending') then
    raise exception 'FALHOU 6b: gate closed %', v_res;
  end if;

  -- 7) gate test: g1 sai com intervalo de 60 a 180 s; antes dele, wait; g2 sai; g3 (fora de "MW teste"), g4 (sem o
  -- número) e g5 (só admin) viram skipped e não contam no teto
  perform manywolf.set_wa_group_send_gate('test');
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_attempt := (v_res->>'attempt_token')::uuid;
  v_send := ((v_res->'parts')->0->>'send_id')::bigint;
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g1 or v_res->>'text' <> 'Oi @Todos, reunião às 10h'
     or (v_res->>'mention_all')::boolean is not true or v_res->>'group_jid' <> v_tag || '1@g.us'
     or (select s.status || ':' || (s.attempt_token = v_attempt)::text from manywolf.wa_group_broadcast_sends s
         where s.id = v_send) <> 'sending:true'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 1
     or (select a.group_send_next_at from manywolf.wa_accounts a where a.id = v_a)
        not between now() + interval '60 seconds' and now() + interval '180 seconds' then
    raise exception 'FALHOU 7a: claim de g1 %', v_res;
  end if;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'wait' then raise exception 'FALHOU 7b: antes do intervalo %', v_res; end if;
  update manywolf.wa_accounts a set group_send_next_at = now() - interval '1 second' where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_attempt2 := (v_res->>'attempt_token')::uuid;
  v_send2 := ((v_res->'parts')->0->>'send_id')::bigint;
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g2 then raise exception 'FALHOU 7c: g2 %', v_res; end if;
  update manywolf.wa_accounts a set group_send_next_at = now() - interval '1 second' where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'empty'
     or (select string_agg(s.position::text || ':' || s.status || ':' || coalesce(s.error_code, '-'), ',' order by s.position)
         from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b1)
        -- B42b (20270180120000): o pulado pela trava de teste grava skipped_test_gate (antes out_of_filter)
        <> '1:sending:-,2:sending:-,3:skipped:' || v_gate_skip || ',4:skipped:not_member,5:skipped:not_admin'
     or (select a.group_send_count from manywolf.wa_accounts a where a.id = v_a) <> 2
     or (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b1) <> 'sending' then
    raise exception 'FALHOU 7d: skipped fora do teto %', v_res;
  end if;

  -- 8) resultado: token errado not_owner; sent; failed not_member desliga o grupo; sem pending nem sending, done;
  -- resultado fora da lista 22023
  v_txt := manywolf.apply_wa_group_send_outcome(v_send, gen_random_uuid(), 'sent', 'ABC', null, null);
  if v_txt <> 'not_owner' then raise exception 'FALHOU 8a: token errado %', v_txt; end if;
  v_err := null;
  begin
    perform manywolf.apply_wa_group_send_outcome(v_send, v_attempt, 'sent', 'ABC', 'not_member', null);
  exception when others then v_err := sqlstate;
  end;
  if v_err is distinct from '22023' then raise exception 'FALHOU 8b: sent com código %', v_err; end if;
  v_txt := manywolf.apply_wa_group_send_outcome(v_send, v_attempt, 'sent', 'ABC', null, null);
  if v_txt <> 'sent' or (select s.status || ':' || s.provider_message_id from manywolf.wa_group_broadcast_sends s
                         where s.id = v_send) <> 'sent:ABC' then
    raise exception 'FALHOU 8c: sent %', v_txt;
  end if;
  v_txt := manywolf.apply_wa_group_send_outcome(v_send, v_attempt, 'sent', 'XYZ', null, null);
  if v_txt <> 'not_owner' then raise exception 'FALHOU 8d: resultado repetido %', v_txt; end if;
  v_txt := manywolf.apply_wa_group_send_outcome(v_send2, v_attempt2, 'failed', null, 'not_member', 'HTTP 400');
  if v_txt <> 'failed'
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g2) is distinct from false
     or (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b1) <> 'done'
     or (select b.finished_at from manywolf.wa_group_broadcasts b where b.id = v_b1) is null then
    raise exception 'FALHOU 8e: failed e done %', v_txt;
  end if;
  update manywolf.wa_groups g set self_is_member = true where g.id = v_g2;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.cancel_wa_group_broadcast(v_b1);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_err is distinct from '22023 O disparo já terminou.' then raise exception 'FALHOU 8f: cancel de done %', v_err; end if;

  -- 9) gate open: o grupo fora de "MW teste" sai
  perform manywolf.set_wa_group_send_gate('open');
  set local role authenticated;
  v_b3 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g3], p_scheduled_at => now() + interval '10 minutes', p_text => 'aberto', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set scheduled_at = now() - interval '1 minute' where b.id = v_b3;
  v_res := manywolf.enqueue_wa_group_sends();
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g3 then raise exception 'FALHOU 9: gate open %', v_res; end if;
  v_txt := manywolf.apply_wa_group_send_outcome(((v_res->'parts')->0->>'send_id')::bigint,
    (v_res->>'attempt_token')::uuid, 'unknown', null, 'not_confirmed', 'timeout');

  -- 10) teto de 200 no fuso do workspace (Asia/Tokyo, longe do UTC do servidor): no teto, daily_limit e o próximo
  -- envio para 00:00 de amanhã nesse fuso; com o dia anterior gravado, a virada zera e o envio sai
  update manywolf.workspaces w set timezone = 'Asia/Tokyo' where w.id = v_w1;
  v_today := (now() at time zone 'Asia/Tokyo')::date;
  set local role authenticated;
  v_b4 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'teto', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_b4;
  update manywolf.wa_accounts a set group_send_day = v_today, group_send_count = 200, group_send_next_at = null
  where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  v_t := (v_today + 1)::timestamp at time zone 'Asia/Tokyo';
  if v_res->>'result' <> 'daily_limit'
     or (select a.group_send_next_at from manywolf.wa_accounts a where a.id = v_a) is distinct from v_t
     or exists (select 1 from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b4 and s.status <> 'pending') then
    raise exception 'FALHOU 10a: teto %', v_res;
  end if;
  update manywolf.wa_accounts a set group_send_day = v_today - 1, group_send_count = 200, group_send_next_at = null
  where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed'
     or (select a.group_send_day || ':' || a.group_send_count from manywolf.wa_accounts a where a.id = v_a)
        <> v_today || ':1' then
    raise exception 'FALHOU 10b: virada do dia %', v_res;
  end if;
  v_txt := manywolf.apply_wa_group_send_outcome(((v_res->'parts')->0->>'send_id')::bigint,
    (v_res->>'attempt_token')::uuid, 'sent', 'K1', null, null);

  -- 11) número trocado pausa o disparo (number_changed); conta desconectada pausa (account_disconnected)
  set local role authenticated;
  v_b5 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'troca', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_b5;
  update manywolf.wa_accounts a set phone = v_phone3, group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'empty'
     or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_b5)
        <> 'paused:number_changed' then
    raise exception 'FALHOU 11a: number_changed %', v_res;
  end if;
  update manywolf.wa_accounts a set phone = v_phone where a.id = v_a;
  set local role authenticated;
  v_b6 := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'queda', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_b6;
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'account_disconnected'
     or (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_b6)
        <> 'paused:account_disconnected'
     or exists (select 1 from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b6 and s.status <> 'pending') then
    raise exception 'FALHOU 11b: account_disconnected %', v_res;
  end if;
  update manywolf.wa_accounts a set status = 'connected' where a.id = v_a;

  -- 11c) intervalo sorteado: 50 claims seguidos (gate open, 50 grupos); todos de 60 a 180 s e a faixa percorrida
  -- (algum abaixo de 120 s e algum acima): com 30 a 120 s, ou fixo, falha
  set local role authenticated;
  v_id := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_a, p_group_ids => v_many[1:50], p_scheduled_at => now() + interval '10 minutes', p_text => 'intervalo', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_id;
  v_n := 0;
  v_prev := 1000;
  v_pos := 0;
  for i in 1..50 loop
    update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
    v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
    if v_res->>'result' <> 'claimed' then raise exception 'FALHOU 11c: claim % %', i, v_res; end if;
    v_n := extract(epoch from (v_res->>'next_at')::timestamptz - now())::int;
    if v_n not between 60 and 180 then raise exception 'FALHOU 11c: intervalo de % s', v_n; end if;
    v_prev := least(v_prev, v_n);
    v_pos := greatest(v_pos, v_n);
  end loop;
  if v_prev >= 120 or v_pos <= 120 then
    raise exception 'FALHOU 11c: faixa do sorteio não percorrida (mín % s, máx % s)', v_prev, v_pos;
  end if;

  -- 12) ordem das travas no código de cada RPC (workspace → conta → disparo → envios → grupos): as marcas "-- trava N:"
  -- aparecem em ordem crescente. A prova de concorrência é na e4
  foreach v_fn in array array['create_wa_group_broadcast', 'pause_wa_group_broadcast', 'resume_wa_group_broadcast',
    'cancel_wa_group_broadcast', 'enqueue_wa_group_sends', 'claim_wa_group_send', 'apply_wa_group_send_outcome'] loop
    select p.prosrc into v_src from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = v_fn;
    v_prev := 0;
    v_n := 0;
    for i in 1..5 loop
      v_pos := position('-- trava ' || i || ':' in v_src);
      continue when v_pos = 0;
      if v_pos < v_prev then raise exception 'FALHOU 12: % com a trava % fora de ordem', v_fn, i; end if;
      v_prev := v_pos;
      v_n := v_n + 1;
    end loop;
    if v_n < 2 or position('-- trava 2:' in v_src) = 0 then raise exception 'FALHOU 12: % sem as travas', v_fn; end if;
  end loop;

  -- 13) permissões: front para authenticated; worker só service_role; gate e a interna para ninguém; tabelas só leitura
  -- pelo membro, colunas ocultas e o gate fechado
  if not has_function_privilege('authenticated', 'manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or has_function_privilege('anon', 'manywolf.create_wa_group_broadcast(uuid, uuid, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.pause_wa_group_broadcast(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.resume_wa_group_broadcast(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.cancel_wa_group_broadcast(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.cancel_wa_group_broadcast(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.enqueue_wa_group_sends()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.enqueue_wa_group_sends()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.set_wa_group_send_gate(text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.set_wa_group_send_gate(text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.finish_wa_group_broadcast_if_done(uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'INSERT')
     or has_table_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'UPDATE')
     or has_table_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'DELETE')
     or has_table_privilege('service_role', 'manywolf.wa_group_broadcast_sends', 'UPDATE')
     or has_table_privilege('authenticated', 'manywolf.wa_group_send_gate', 'SELECT')
     or has_table_privilege('service_role', 'manywolf.wa_group_send_gate', 'SELECT')
     or not has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'status', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcasts', 'created_by_email', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'attempt_token', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_group_broadcast_sends', 'error_detail', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'group_send_count', 'SELECT') then
    raise exception 'FALHOU 13: permissões';
  end if;

  raise exception 'OK: B4.2e1: criar com P0002 (workspace, conta e grupo de fora), 42501 (viewer e agent) e 22023 (0 e 51 grupos, repetido, horário cedo e tarde, texto vazio e longo, conta desconectada), 20 vivos e o 21º recusado; pause, pause repetido, resume para scheduled, cancel com pending canceled e repetido; recusas de pause de cancelado, resume de scheduled, viewer, outro workspace, conta desconectada e número trocado; enqueue com sending, late, unknown e 1 job sem duplicar; claim com dono do job, gate closed, test (intervalo de 60 a 180 s, wait, skipped out_of_filter, not_member e not_admin fora do teto) e open; resultado com token, sent, failed not_member desligando o grupo e done; teto de 200 no fuso do workspace e virada do dia; number_changed e account_disconnected; ordem das travas no código; permissões (rollback proposital)';
end
$$;
