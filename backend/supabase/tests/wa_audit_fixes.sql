-- Correções WA da auditoria de 14/11 (20270165120000). Antes dela: PENDENTE. Depois:
-- 1) B19: cada tentativa vira uma linha em wa_group_create_attempts (só inserção: update recusado; nenhum privilégio);
--    a posição que falhou e é tentada de novo não apaga a tentativa anterior: com daily_max 2, a 3ª reserva é 'daily'
--    (antes, a repetida sobrescrevia o attempt_at e contava 1); a reserva sem a claim não zera o intervalo de 60 min;
--    a wa_rotation_request_create pega o lock do número sem esperar;
-- 2) o avulso com o grupo criado e sem convite falha (sem_convite, aviso wa_group_create_failed) com o número fora do
--    admin ou 24 h depois da tentativa; com o número admin e menos de 24 h, segue creating;
-- 3) o telefone de apoio digitado do avulso sai no created e no failed (o aviso do http_400 ainda o lê); o do grupo
--    automático fica;
-- 4) wa_group_forget_person apaga os webhook_events da Evolution das contas do workspace com o número (jid ou texto
--    exato) ou os jids da pessoa ('webhooks'); ficam o pendente, o de outra pessoa (também o número maior que contém o
--    dela) e o de outro workspace; a retenção leva o failed com mais de 30 dias;
-- 5) "@all" só como palavra solta na create e na update do disparo e no save da campanha (colado ou em e-mail reserva os
--    5 caracteres); o id da mensagem da campanha pelo uuid (o mesmo id em maiúsculas e o id fora do formato: "Mensagem
--    não encontrada."); o índice do ranking pelo md5 do destino aceita o destino de 2.048 caracteres com acento.
-- Montagem como postgres; as RPCs do front como authenticated; tudo desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_base text := '5511' || lpad((floor(random() * 1e7))::int::text, 7, '0');
  v_tel constant text := '+55 (11) 91234-5678';
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_wa1 uuid; v_wa2 uuid; v_wa3 uuid; v_wa5 uuid; v_sup uuid; v_other uuid;
  v_inst1 text; v_inst2 text;
  v_rot uuid; v_av uuid; v_rg uuid; v_g uuid; v_camp uuid; v_step uuid; v_b uuid;
  v_r jsonb; v_t text; v_e text; v_n int;
  v_p text; v_jid text;
  v_keep bigint[] := '{}'; v_gone bigint[] := '{}'; v_id bigint;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_group_forget_person'
                   and p.prosrc like '%WA auditoria 14/11%') then
    raise exception 'PENDENTE: correções WA da auditoria de 14/11 ainda não aplicadas (antes da 20270165120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  update manywolf.wa_group_create_gate g set mode = 'open' where g.id;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin');
  create function pg_temp.acc(p_ws uuid, p_phone text) returns uuid language plpgsql as $f$
  declare v_id uuid;
  begin
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
      status_event_at)
    values (p_ws, 'evolution', 'mw-' || gen_random_uuid(), 'connected', p_phone, now() - interval '1 day',
      now() - interval '1 day')
    returning id into v_id;
    return v_id;
  end
  $f$;
  -- o relógio anda para as tentativas e para o attempt_at da linha (delete e insert: a tabela não aceita update)
  create function pg_temp.age(p_acc uuid, p_when timestamptz) returns void language plpgsql as $f$
  begin
    with d as (delete from manywolf.wa_group_create_attempts t where t.wa_account_id = p_acc
      returning t.workspace_id, t.wa_account_id, t.rotation_group_id)
    insert into manywolf.wa_group_create_attempts (workspace_id, wa_account_id, rotation_group_id, attempted_at)
    select d.workspace_id, d.wa_account_id, d.rotation_group_id, p_when from d;
    update manywolf.wa_rotation_groups rg set attempt_at = p_when where rg.wa_account_id = p_acc
      and rg.attempt_at is not null;
  end
  $f$;
  v_wa1 := pg_temp.acc(v_w1, v_base || '1');
  v_wa2 := pg_temp.acc(v_w1, v_base || '2');
  v_wa3 := pg_temp.acc(v_w1, v_base || '4');
  v_sup := pg_temp.acc(v_w1, v_base || '9');
  v_other := pg_temp.acc(v_w2, v_base || '3');
  select a.evolution_instance into v_inst1 from manywolf.wa_accounts a where a.id = v_wa1;
  select a.evolution_instance into v_inst2 from manywolf.wa_accounts a where a.id = v_other;

  -- 1) tentativas: a posição repetida conta de novo
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, daily_max, entry_code)
  values (v_w1, v_wa2, v_sup, 'MW teste Auto', 2, manywolf.wa_rotation_code()) returning id into v_rot;
  v_t := manywolf.wa_rotation_request_create(v_rot);
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot and rg.position = 1;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  perform manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_403');
  if v_t <> 'reserved' or v_r->>'result' <> 'create'
     or (select count(*) from manywolf.wa_group_create_attempts t where t.wa_account_id = v_wa2) <> 1
     or manywolf.wa_rotation_request_create(v_rot) <> 'interval' then
    raise exception 'FALHOU 1a: 1ª tentativa: % %', v_t, v_r;
  end if;
  perform pg_temp.age(v_wa2, now() - interval '61 minutes');
  -- a mesma posição de novo: a reserva zera o attempt_at da linha, mas o intervalo segue pela tentativa gravada
  v_t := manywolf.wa_rotation_request_create(v_rot);
  if v_t <> 'reserved' or (select rg.attempt_at from manywolf.wa_rotation_groups rg where rg.id = v_rg) is not null
     or (select count(*) from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot) <> 1 then
    raise exception 'FALHOU 1b: a posição que falhou não foi reservada de novo: %', v_t;
  end if;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  perform manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_403');
  perform pg_temp.age(v_wa2, now() - interval '61 minutes');
  -- 2 tentativas em 24 h com daily_max 2: o teto vale (antes a linha guardava só a última e contava 1)
  v_t := manywolf.wa_rotation_request_create(v_rot);
  if (select count(*) from manywolf.wa_group_create_attempts t where t.wa_account_id = v_wa2 and t.rotation_group_id = v_rg) <> 2
     or v_t <> 'daily' then
    raise exception 'FALHOU 1c: a tentativa repetida não contou para o teto: %', v_t;
  end if;
  -- só inserção, sem privilégio; lock sem espera
  v_e := '';
  begin update manywolf.wa_group_create_attempts t set attempted_at = now() where t.wa_account_id = v_wa2;
  exception when others then v_e := sqlstate; end;
  if v_e <> '42501'
     or exists (select 1 from unnest(array['anon', 'authenticated', 'service_role']) r
                where has_table_privilege(r, 'manywolf.wa_group_create_attempts', 'select, insert, update, delete'))
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.wa_group_create_attempts'::regclass)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_rotation_request_create'
                      and p.prosrc like '%pg_try_advisory_xact_lock(hashtextextended(''mw_wa_group_create:''%'
                      and p.prosrc not like '%perform pg_advisory_xact_lock%') then
    raise exception 'FALHOU 1d: só inserção, privilégios ou lock: %', v_e;
  end if;
  -- o grupo automático apagado não zera o intervalo do número (antes, a tentativa sumia com a linha)
  v_wa5 := pg_temp.acc(v_w1, v_base || '5');
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, daily_max, entry_code)
  values (v_w1, v_wa5, v_sup, 'MW teste Apagado', 5, manywolf.wa_rotation_code()) returning id into v_rot;
  perform manywolf.wa_rotation_request_create(v_rot);
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  perform manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_403');
  delete from manywolf.wa_rotations r where r.id = v_rot;
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, daily_max, entry_code)
  values (v_w1, v_wa5, v_sup, 'MW teste Novo Auto', 5, manywolf.wa_rotation_code()) returning id into v_rot;
  v_t := manywolf.wa_rotation_request_create(v_rot);
  if v_t <> 'interval' then
    raise exception 'FALHOU 1e: o grupo automático apagado zerou o intervalo: %', v_t;
  end if;

  -- 2) o avulso preso no convite
  create function pg_temp.avulso(p_ws uuid, p_acc uuid, p_sup uuid, p_name text, p_admin boolean, p_at timestamptz)
  returns uuid language plpgsql as $f$
  declare v_r uuid; v_g uuid;
  begin
    insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, name_base, entry_code, kind)
    values (p_ws, p_acc, p_sup, p_name, manywolf.wa_rotation_code(), 'avulso') returning id into v_r;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
    values (p_ws, p_acc, (floor(random() * 1e15))::bigint::text || '@g.us', p_name, true, p_admin) returning id into v_g;
    insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state,
      attempt_at, group_id)
    values (p_ws, v_r, p_acc, 1, p_name, 'creating', p_at, v_g);
    return v_r;
  end
  $f$;
  v_rot := pg_temp.avulso(v_w1, v_wa3, v_sup, 'MW teste Fora do admin', false, now() - interval '1 hour');
  v_av := pg_temp.avulso(v_w1, v_wa3, v_sup, 'MW teste Velho', true, now() - interval '25 hours');
  v_camp := pg_temp.avulso(v_w1, v_wa3, v_sup, 'MW teste Novo', true, now() - interval '1 hour');
  delete from manywolf.notifications n where n.workspace_id = v_w1;
  perform manywolf.run_wa_rotations();
  select string_agg(r.name_base || ':' || rg.state || ':' || coalesce(rg.error_code, '-'), ',' order by r.name_base)
  into v_t from manywolf.wa_rotations r join manywolf.wa_rotation_groups rg on rg.rotation_id = r.id
  where r.id in (v_rot, v_av, v_camp);
  if v_t is distinct from 'MW teste Fora do admin:failed:sem_convite,MW teste Novo:creating:-,MW teste Velho:failed:sem_convite'
     -- o aviso de mesmo tipo não lido em 24 h não duplica (B19f): 1 aviso, o do 1º grupo na ordem do laço (pelo id)
     or (select string_agg(n.kind || ': ' || n.body, ' | ') from manywolf.notifications n where n.workspace_id = v_w1)
        not in ('wa_group_create_failed: Não foi possível criar o grupo "MW teste Fora do admin". Confira o número e o '
                  || 'número de apoio e tente de novo.',
                'wa_group_create_failed: Não foi possível criar o grupo "MW teste Velho". Confira o número e o número '
                  || 'de apoio e tente de novo.') then
    raise exception 'FALHOU 2: avulso preso no convite: % / %', v_t,
      (select string_agg(n.kind || ': ' || n.body, ' | ') from manywolf.notifications n where n.workspace_id = v_w1);
  end if;

  -- 3) o telefone de apoio digitado do avulso sai no created e no failed
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_av := (manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste Telefone', null, null, null, null, null, v_tel)->>'id')::uuid;
  reset role;
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_av;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  v_t := manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'created', '120363' || v_base || '@g.us', null);
  if v_t <> 'created' or (select r.support_phone from manywolf.wa_rotations r where r.id = v_av) is not null then
    raise exception 'FALHOU 3a: telefone do avulso criado: %', v_t;
  end if;
  perform pg_temp.age(v_wa1, now() - interval '2 hours');
  delete from manywolf.notifications n where n.workspace_id = v_w1;
  set local role authenticated;
  v_av := (manywolf.wa_group_create_now(v_w1, v_wa1, 'MW teste Recusa', null, null, null, null, null, v_tel)->>'id')::uuid;
  reset role;
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_av;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  v_t := manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_400');
  if v_t <> 'failed' or (select r.support_phone from manywolf.wa_rotations r where r.id = v_av) is not null
     or (select string_agg(n.kind, ',') from manywolf.notifications n where n.workspace_id = v_w1)
        is distinct from 'wa_rotation_support_phone' then
    raise exception 'FALHOU 3b: telefone do avulso recusado: %', v_t;
  end if;
  -- o grupo automático com o telefone: fica
  insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_phone, name_base, daily_max, entry_code)
  values (v_w1, v_wa3, '5511912345678', 'MW teste Auto Tel', 5, manywolf.wa_rotation_code()) returning id into v_rot;
  perform pg_temp.age(v_wa3, now() - interval '2 hours');
  v_t := manywolf.wa_rotation_request_create(v_rot);
  select rg.id into v_rg from manywolf.wa_rotation_groups rg where rg.rotation_id = v_rot;
  v_r := manywolf.claim_wa_group_create(v_rg, v_w1);
  perform manywolf.apply_wa_group_created(v_rg, v_w1, (v_r->>'token')::uuid, 'failed', null, 'http_400');
  if v_t <> 'reserved' or (select r.support_phone from manywolf.wa_rotations r where r.id = v_rot) <> '5511912345678' then
    raise exception 'FALHOU 3c: telefone do grupo automático: %', v_t;
  end if;

  -- 4) esquecer a pessoa também nos webhook_events; retenção com failed
  v_p := v_base || '77';
  v_jid := v_tag || 'lid@lid';
  insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, phone, changed_at, changed_pos)
  select v_w1, g.id, v_jid, v_p, now(), 1 from manywolf.wa_groups g where g.wa_account_id = v_wa3 limit 1;
  create function pg_temp.hook(p_inst text, p_status text, p_data jsonb, p_at timestamptz default now())
  returns bigint language sql as $f$
    insert into manywolf.webhook_events (provider, event_id, payload, status, received_at)
    values ('evolution', 'aud:' || gen_random_uuid(), jsonb_build_object('event', 'x', 'instance', p_inst, 'data', p_data),
      p_status, p_at)
    returning id
  $f$;
  v_gone := v_gone || pg_temp.hook(v_inst1, 'processed', jsonb_build_object('participant', v_p || '@s.whatsapp.net'));
  v_gone := v_gone || pg_temp.hook(v_inst1, 'ignored', jsonb_build_object('participants', jsonb_build_array(v_jid)));
  v_gone := v_gone || pg_temp.hook(v_inst1, 'failed', jsonb_build_object('voter_phone', v_p));
  v_keep := v_keep || pg_temp.hook(v_inst1, 'pending', jsonb_build_object('participant', v_p || '@s.whatsapp.net'));
  v_keep := v_keep || pg_temp.hook(v_inst1, 'processed', jsonb_build_object('participant', '9' || v_p || '@s.whatsapp.net'));
  v_keep := v_keep || pg_temp.hook(v_inst1, 'processed', jsonb_build_object('participant', v_p || '0@s.whatsapp.net'));
  v_keep := v_keep || pg_temp.hook(v_inst2, 'processed', jsonb_build_object('participant', v_p || '@s.whatsapp.net'));
  v_keep := v_keep || pg_temp.hook('mw-de-ninguem', 'processed', jsonb_build_object('participant', v_p || '@s.whatsapp.net'));
  set local role authenticated;
  v_r := manywolf.wa_group_forget_person(v_w1, v_p);
  reset role;
  if v_r->'webhooks' is distinct from '3'::jsonb
     or exists (select 1 from manywolf.webhook_events w where w.id = any (v_gone))
     or (select count(*) from manywolf.webhook_events w where w.id = any (v_keep)) <> 5 then
    raise exception 'FALHOU 4a: esquecer nos webhooks: %', v_r;
  end if;
  v_gone := '{}'; v_keep := '{}';
  v_gone := v_gone || pg_temp.hook(v_inst1, 'failed', '{}'::jsonb, now() - interval '31 days');
  v_keep := v_keep || pg_temp.hook(v_inst1, 'failed', '{}'::jsonb, now() - interval '29 days');
  v_keep := v_keep || pg_temp.hook(v_inst1, 'pending', '{}'::jsonb, now() - interval '31 days');
  perform manywolf.wa_group_retention();
  if exists (select 1 from manywolf.webhook_events w where w.id = any (v_gone))
     or (select count(*) from manywolf.webhook_events w where w.id = any (v_keep)) <> 2 then
    raise exception 'FALHOU 4b: retenção do failed';
  end if;

  -- 5) "@all" como palavra solta; id da mensagem pelo uuid; o índice pelo md5 do destino
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
  values (v_w1, v_wa1, v_tag || '5@g.us', 'MW teste 5', true, true) returning id into v_g;
  set local role authenticated;
  v_e := '';
  begin perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_wa1,
    p_group_ids => array[v_g], p_scheduled_at => now() + interval '10 minutes', p_text => repeat('a', 4092) || '@all',
    p_mention_all => true);
  exception when others then v_e := v_e || sqlstate || '|'; end;
  begin perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_wa1,
    p_group_ids => array[v_g], p_scheduled_at => now() + interval '10 minutes',
    p_text => repeat('a', 4078) || ' email@all.com', p_mention_all => true);
  exception when others then v_e := v_e || sqlstate || '|'; end;
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w1, p_wa_account_id => v_wa1, p_group_ids => array[v_g],
    p_scheduled_at => now() + interval '10 minutes', p_text => repeat('a', 4091) || E'\n@all', p_mention_all => true);
  begin perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_b, p_expected_revision => 1,
    p_group_ids => array[v_g], p_scheduled_at => now() + interval '20 minutes', p_text => repeat('a', 4092) || '@all',
    p_mention_all => true);
  exception when others then v_e := v_e || sqlstate || '|'; end;
  reset role;
  if v_e is distinct from '22023|22023|22023|' or v_b is null then
    raise exception 'FALHOU 5a: @all colado no disparo: %', v_e;
  end if;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w1, v_wa1, 'C1', array[v_g]) returning id into v_camp;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
  values (v_w1, v_camp, now() + interval '1 hour', 'text', 'Oi');
  -- a mensagem de outra campanha (o save troca as mensagens da própria; o id de outra não pode ser reusado)
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w1, v_wa1, 'C2', array[v_g]) returning id into v_rot;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body)
  values (v_w1, v_rot, now() + interval '1 hour', 'text', 'Oi') returning id into v_step;
  create function pg_temp.save(p_user uuid, p_camp uuid, p_ws uuid, p_acc uuid, p_g uuid, p_step jsonb) returns text
  language plpgsql as $f$
  begin
    perform manywolf.wa_group_campaign_save_as(p_user, p_camp, jsonb_build_object('workspace_id', p_ws,
      'wa_account_id', p_acc, 'name', 'C1', 'group_ids', jsonb_build_array(p_g),
      'steps', jsonb_build_array(p_step || jsonb_build_object('send_at', now() + interval '2 hours'))),
      (select c.draft_revision from manywolf.wa_group_campaigns c where c.id = p_camp));
    return 'ok';
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;
  v_e := pg_temp.save(v_user, v_camp, v_w1, v_wa1, v_g, jsonb_build_object('kind', 'text',
           'body', repeat('a', 4092) || '@all', 'mention_all', true))
    || '|' || pg_temp.save(v_user, v_camp, v_w1, v_wa1, v_g, jsonb_build_object('kind', 'text',
           'body', 'Oi', 'id', upper(v_step::text)))
    || '|' || pg_temp.save(v_user, v_camp, v_w1, v_wa1, v_g, jsonb_build_object('kind', 'text',
           'body', 'Oi', 'id', 'nao-e-uuid'))
    || '|' || pg_temp.save(v_user, v_camp, v_w1, v_wa1, v_g, jsonb_build_object('kind', 'text',
           'body', repeat('a', 4091) || ' @all', 'mention_all', true));
  if v_e is distinct from '22023 Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
       || '|P0002 Mensagem não encontrada.|P0002 Mensagem não encontrada.|ok' then
    raise exception 'FALHOU 5b: save da campanha: %', v_e;
  end if;
  insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url)
  select substr(md5(random()::text), 1, 10), v_w1, v_b, v_g, s.id, 5, 'https://loja.com.br/' || repeat('ç', 2020)
  from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b limit 1;
  get diagnostics v_n = row_count;
  if v_n <> 1 or to_regclass('manywolf.wa_tracked_links_workspace_url_idx') is not null
     or to_regclass('manywolf.wa_tracked_links_workspace_url_md5_idx') is null then
    raise exception 'FALHOU 5c: destino longo com acento ou índice: %', v_n;
  end if;

  -- versões
  if exists (select p.proname from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('wa_rotation_request_create', 'claim_wa_group_create',
               'wa_group_create_now', 'run_wa_rotations', 'apply_wa_group_created', 'wa_group_forget_person',
               'wa_group_retention', 'create_wa_group_broadcast', 'update_wa_group_broadcast',
               'wa_group_campaign_save_as', 'wa_link_ranking')
             group by p.proname having count(*) <> 1) then
    raise exception 'FALHOU 6: função com mais de uma versão';
  end if;

  raise exception 'OK: tentativas numa tabela só de inserção (a posição repetida conta, o teto por dia vale, update recusado, sem privilégio, lock sem espera); avulso sem convite falha fora do admin ou depois de 24 h; telefone de apoio do avulso apagado no created e no failed (o do automático fica); esquecer a pessoa apaga os webhook_events dela (jid, texto exato, lid) e deixa o pendente, o de outra pessoa e o de outro workspace; retenção do failed; @all só como palavra solta no disparo e na campanha; id da mensagem pelo uuid; destino longo com acento no índice novo; uma versão de cada (rollback proposital)';
end
$$;
