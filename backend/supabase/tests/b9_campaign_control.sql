-- Campanha de grupo: agendar, pausar, retomar e cancelar (B9, 20261228120000). Sem a migration: FALHOU. Depois:
-- agendar recusa sem mensagem, com etapa antes de agora + 2 min e com o número desconectado; agenda e repetir
-- devolve scheduled; pausar põe os disparos vivos da campanha em paused (user); retomar volta a running com o disparo
-- em sending (ou a scheduled, sem etapa executada); disparo da campanha pausado pelo sistema retoma pela campanha
-- rodando; cancelar pula as etapas sem disparo e cancela o disparo vivo (grupos pending canceled; o que está saindo
-- fica); repetir devolve canceled; terminada recusa. Disparo de campanha fora do avulso: a lista não mostra e update,
-- pause, resume e cancel avulsos recusam com 22023. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_g uuid[] := '{}';
  v_id uuid;
  v_c uuid;
  v_c2 uuid;
  v_b uuid;
  v_avulso uuid;
  v_res jsonb;
  v_err text;
  v_at timestamptz := now() + interval '10 minutes';
  c_camp constant text := '22023 Este disparo é de uma campanha. Controle pela campanha.';
  i int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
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
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  for i in 1..3 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
    values (v_w, v_a, v_tag || i || '@g.us', 'MW teste ' || i, true, true, false) returning id into v_id;
    v_g := v_g || v_id;
  end loop;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) agendar: sem mensagem, etapa no passado, número desconectado; depois agenda e repetir devolve scheduled
  v_c := (manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a,
    'name', 'C', 'group_ids', to_jsonb(v_g), 'steps', '[]'::jsonb), null)->>'campaign_id')::uuid;
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_schedule(%L)', v_c));
  if v_err is distinct from '22023 Escolha pelo menos um grupo e uma mensagem.' then raise exception 'FALHOU 1a: %', v_err; end if;
  perform manywolf.wa_group_campaign_save(v_c, jsonb_build_object('wa_account_id', v_a, 'name', 'C',
    'group_ids', to_jsonb(v_g), 'steps', jsonb_build_array(
      jsonb_build_object('send_at', now() + interval '1 minute', 'kind', 'text', 'body', 'Agora'),
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'Depois'))), 1);
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_schedule(%L)', v_c));
  if v_err is distinct from '22023 Horário já passou.' then raise exception 'FALHOU 1b: %', v_err; end if;
  update manywolf.wa_group_campaign_steps st set send_at = v_at + interval '1 hour' where st.campaign_id = v_c and st.body = 'Agora';
  update manywolf.wa_accounts a set status = 'disconnected' where a.id = v_a;
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_schedule(%L)', v_c));
  if v_err is distinct from '22023 Conecte o número antes de agendar o disparo.' then raise exception 'FALHOU 1c: %', v_err; end if;
  update manywolf.wa_accounts a set status = 'connected' where a.id = v_a;
  v_res := manywolf.wa_group_campaign_schedule(v_c);
  v_err := manywolf.wa_group_campaign_schedule(v_c)->>'status';
  if v_res->>'status' <> 'scheduled' or v_err <> 'scheduled'
     or (select c.status from manywolf.wa_group_campaigns c where c.id = v_c) <> 'scheduled' then
    raise exception 'FALHOU 1d: agendar %', v_res;
  end if;

  -- 2) pausar e retomar sem etapa executada: paused → scheduled
  v_err := manywolf.wa_group_campaign_control(v_c, 'pause')->>'status';
  v_err := v_err || ',' || (manywolf.wa_group_campaign_control(v_c, 'pause')->>'status');
  v_err := v_err || ',' || (manywolf.wa_group_campaign_control(v_c, 'resume')->>'status');
  if v_err <> 'paused,paused,scheduled' then
    raise exception 'FALHOU 2: pausar e retomar sem etapa executada %', v_err;
  end if;

  -- 3) com a 1ª etapa executada (o cron cria o disparo) e o disparo em envio: pausar pausa o disparo (user); retomar
  -- volta a running e o disparo a sending
  update manywolf.wa_group_campaign_steps st set send_at = now() + interval '1 minute' where st.campaign_id = v_c and st.body = 'Depois';
  perform manywolf.run_wa_group_campaigns();
  select st.broadcast_id into v_b from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'Depois';
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_b;
  update manywolf.wa_group_broadcast_sends s set status = 'sending', attempt_token = gen_random_uuid(), sending_at = now()
  where s.broadcast_id = v_b and s.position = 1;
  if (select c.status from manywolf.wa_group_campaigns c where c.id = v_c) <> 'running' then
    raise exception 'FALHOU 3: a campanha não foi a running';
  end if;
  v_err := manywolf.wa_group_campaign_control(v_c, 'pause')->>'status';
  v_err := v_err || ',' || (select b.status || ':' || b.pause_reason from manywolf.wa_group_broadcasts b where b.id = v_b);
  v_err := v_err || ',' || (manywolf.wa_group_campaign_control(v_c, 'resume')->>'status');
  v_err := v_err || ',' || (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b);
  if v_err <> 'paused,paused:user,running,sending' then
    raise exception 'FALHOU 3: pausar e retomar com disparo %', v_err;
  end if;

  -- 4) disparo pausado pelo sistema com a campanha rodando: retomar pela campanha; sem nada pausado, recusa
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'account_disconnected' where b.id = v_b;
  v_err := manywolf.wa_group_campaign_control(v_c, 'resume')->>'status';
  v_err := v_err || ',' || (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b);
  if v_err <> 'running,sending' then
    raise exception 'FALHOU 4a: retomar o disparo pausado pelo sistema %', v_err;
  end if;
  v_err := pg_temp.err(format('select manywolf.wa_group_campaign_control(%L, %L)', v_c, 'resume'));
  if v_err is distinct from '22023 A campanha não está pausada.' then raise exception 'FALHOU 4b: %', v_err; end if;

  -- 5) disparo de campanha fora do avulso: a lista não mostra; update, pause, resume e cancel recusam
  v_avulso := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a,
    p_group_ids => v_g[1:1], p_scheduled_at => now() + interval '10 minutes', p_text => 'Avulso', p_mention_all => false);
  if (select count(*) from manywolf.list_wa_group_broadcasts(v_w) l where l.id = v_b) <> 0
     or (select count(*) from manywolf.list_wa_group_broadcasts(v_w) l where l.id = v_avulso) <> 1 then
    raise exception 'FALHOU 5a: lista do avulso';
  end if;
  if pg_temp.err(format('select manywolf.pause_wa_group_broadcast(%L)', v_b)) is distinct from c_camp
     or pg_temp.err(format('select manywolf.resume_wa_group_broadcast(%L)', v_b)) is distinct from c_camp
     or pg_temp.err(format('select manywolf.cancel_wa_group_broadcast(%L)', v_b)) is distinct from c_camp
     or pg_temp.err(format('select manywolf.update_wa_group_broadcast(p_broadcast_id => %L, p_expected_revision => 1, '
          'p_group_ids => %L::uuid[], p_scheduled_at => now() + interval ''10 minutes'', p_text => ''X'', '
          'p_mention_all => false)', v_b, v_g[1:1])) is distinct from c_camp
     or manywolf.pause_wa_group_broadcast(v_avulso) <> 'paused' then
    raise exception 'FALHOU 5b: avulso com disparo de campanha';
  end if;

  -- 6) cancelar: etapa sem disparo vira skipped; o disparo vivo é cancelado (pending canceled; o que está saindo
  -- fica); repetir devolve canceled
  v_err := manywolf.wa_group_campaign_control(v_c, 'cancel')->>'status';
  v_err := v_err || ',' || (manywolf.wa_group_campaign_control(v_c, 'cancel')->>'status');
  if v_err <> 'canceled,canceled'
     or (select string_agg(st.body || ':' || st.status, ',' order by st.send_at)
         from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c) <> 'Depois:pending,Agora:skipped'
     or (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b) <> 'canceled'
     or (select string_agg(s.status, ',' order by s.position) from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_b) <> 'sending,canceled,canceled' then
    raise exception 'FALHOU 6: cancelar';
  end if;

  -- 7) terminada recusa pausa e retomada; ação desconhecida recusa
  v_c2 := (manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a,
    'name', 'C2', 'group_ids', to_jsonb(v_g), 'steps', '[]'::jsonb), null)->>'campaign_id')::uuid;
  update manywolf.wa_group_campaigns c set status = 'done' where c.id = v_c2;
  if pg_temp.err(format('select manywolf.wa_group_campaign_control(%L, %L)', v_c2, 'cancel'))
       is distinct from '22023 A campanha já terminou.'
     or pg_temp.err(format('select manywolf.wa_group_campaign_control(%L, %L)', v_c2, 'pause'))
       is distinct from '22023 Só dá para pausar campanha agendada ou rodando.'
     or pg_temp.err(format('select manywolf.wa_group_campaign_control(%L, %L)', v_c2, 'stop'))
       is distinct from '22023 Ação inválida.' then
    raise exception 'FALHOU 7: terminada';
  end if;

  raise exception 'OK: B9: agendar recusa sem mensagem, etapa no passado e número desconectado, agenda e repete; pausar e retomar sem disparo (scheduled) e com disparo (paused user → running e sending); disparo pausado pelo sistema retoma pela campanha; lista e controles avulsos sem o disparo de campanha (22023); cancelar pula as etapas sem disparo e cancela o vivo, repete; terminada recusa (rollback proposital)';
end
$$;
