-- Cron da campanha de grupo, run_wa_group_campaigns (B9, 20261228120000). Sem a migration: FALHOU. Depois: etapa com
-- send_at até agora + 2 min ganha UM disparo (scheduled_at = send_at, partes pela regra da create); mais longe, não;
-- 2 voltas não duplicam; cria mesmo com 20 disparos avulsos vivos e com send_at a menos de 2 min (a create recusaria);
-- vencida há mais de 60 min vira skipped (59 min ainda sai); campanha pausada não cria; agendada vira running; etapa
-- com disparo terminado ganha sent, partial, failed ou skipped pelos grupos; campanha sem etapa pendente vai a done.
-- Nada chama a Evolution; a transação é desfeita no OK final.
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
  v_cp uuid;
  v_res jsonb;
  v_err text;
  v_at timestamptz := now() + interval '10 minutes';
  i int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  for i in 1..2 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
    values (v_w, v_a, v_tag || i || '@g.us', 'MW teste ' || i, true, true, false) returning id into v_id;
    v_g := v_g || v_id;
  end loop;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 20 disparos avulsos vivos no workspace: a create recusaria o 21º
  for i in 1..20 loop
    perform manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_g[1:1],
      p_scheduled_at => now() + interval '1 day', p_text => 'Avulso ' || i, p_mention_all => false);
  end loop;

  -- campanha agendada com 5 etapas: E1 em 30 s (a menos de 2 min), E2 em 5 min, E3 vencida há 61 min, E4 há 59 min,
  -- E5 em 90 s; uma campanha pausada com etapa em 30 s
  v_c := (manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a,
    'name', 'Cron', 'group_ids', to_jsonb(v_g), 'steps', jsonb_build_array(
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'E1'),
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'E2'),
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'E3'),
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'E4'),
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'E5'))), null)->>'campaign_id')::uuid;
  update manywolf.wa_group_campaigns c set status = 'scheduled' where c.id = v_c;
  update manywolf.wa_group_campaign_steps st
  set send_at = now() + case st.body when 'E1' then interval '30 seconds' when 'E2' then interval '5 minutes'
    when 'E3' then interval '-61 minutes' when 'E4' then interval '-59 minutes' else interval '90 seconds' end
  where st.campaign_id = v_c;
  v_cp := (manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a,
    'name', 'Pausada', 'group_ids', to_jsonb(v_g), 'steps', jsonb_build_array(
      jsonb_build_object('send_at', v_at, 'kind', 'text', 'body', 'P1'))), null)->>'campaign_id')::uuid;
  update manywolf.wa_group_campaigns c set status = 'paused' where c.id = v_cp;
  update manywolf.wa_group_campaign_steps st set send_at = now() + interval '30 seconds' where st.campaign_id = v_cp;

  -- 1) a volta cria E1, E4 e E5 (com scheduled_at = send_at e 2 partes text), pula E3 e deixa E2; a pausada não
  v_res := manywolf.run_wa_group_campaigns();
  if (v_res->>'created')::int <> 3 or (v_res->>'late')::int <> 1
     or (select string_agg(st.body || ':' || st.status || ':' || (st.broadcast_id is not null)::text, ',' order by st.body)
         from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c)
        <> 'E1:pending:true,E2:pending:false,E3:skipped:false,E4:pending:true,E5:pending:true'
     or exists (select 1 from manywolf.wa_group_campaign_steps st join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id
                where st.campaign_id = v_c and (b.scheduled_at <> st.send_at or b.status <> 'scheduled' or b.text <> st.body
                  or b.group_count <> 2
                  or (select count(*) from manywolf.wa_group_broadcast_sends s where s.broadcast_id = b.id and s.part = 'text') <> 2))
     or (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_cp) is not null
     or (select c.status from manywolf.wa_group_campaigns c where c.id = v_c) <> 'running' then
    raise exception 'FALHOU 1: 1ª volta %', v_res;
  end if;
  if (select count(*) from manywolf.wa_group_broadcasts b where b.workspace_id = v_w
      and b.status in ('scheduled', 'sending', 'paused')) <> 23 then
    raise exception 'FALHOU 1b: os disparos da campanha não passam pelo limite de 20 vivos';
  end if;

  -- 2) a 2ª volta não duplica
  v_res := manywolf.run_wa_group_campaigns();
  if (v_res->>'created')::int <> 0
     or (select count(*) from manywolf.wa_group_broadcasts b where b.workspace_id = v_w and b.text in ('E1', 'E4', 'E5')) <> 3 then
    raise exception 'FALHOU 2: 2ª volta %', v_res;
  end if;

  -- 3) etapas terminadas: E1 todos sent (sent), E4 1 de 2 (partial), E5 cancelado sem nenhum (skipped)
  update manywolf.wa_group_broadcasts b set status = 'done', finished_at = now()
  where b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c
                 and st.body in ('E1', 'E4'));
  update manywolf.wa_group_broadcast_sends s set status = 'sent', sent_at = now()
  where s.broadcast_id = (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E1');
  update manywolf.wa_group_broadcast_sends s
  set status = case when s.position = 1 then 'sent' else 'failed' end,
      error_code = case when s.position = 1 then null else 'provider_error' end,
      sent_at = case when s.position = 1 then now() end
  where s.broadcast_id = (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E4');
  update manywolf.wa_group_broadcasts b set status = 'canceled', canceled_at = now(), finished_at = now()
  where b.id = (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E5');
  update manywolf.wa_group_broadcast_sends s set status = 'canceled', error_code = 'canceled'
  where s.broadcast_id = (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E5');
  v_res := manywolf.run_wa_group_campaigns();
  if (select string_agg(st.body || ':' || st.status, ',' order by st.body) from manywolf.wa_group_campaign_steps st
      where st.campaign_id = v_c) <> 'E1:sent,E2:pending,E3:skipped,E4:partial,E5:skipped'
     or (select c.status from manywolf.wa_group_campaigns c where c.id = v_c) <> 'running' then
    raise exception 'FALHOU 3: etapas terminadas %', v_res;
  end if;

  -- 4) E2 sai, termina com os 2 grupos em failed (failed), e a campanha vai a done
  update manywolf.wa_group_campaign_steps st set send_at = now() + interval '1 minute' where st.campaign_id = v_c and st.body = 'E2';
  perform manywolf.run_wa_group_campaigns();
  update manywolf.wa_group_broadcasts b set status = 'done', finished_at = now()
  where b.id = (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E2');
  update manywolf.wa_group_broadcast_sends s set status = 'failed', error_code = 'provider_error'
  where s.broadcast_id = (select st.broadcast_id from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E2');
  v_res := manywolf.run_wa_group_campaigns();
  if (select st.status from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.body = 'E2') <> 'failed'
     or (select c.status from manywolf.wa_group_campaigns c where c.id = v_c) <> 'done' or (v_res->>'done')::int < 1 then
    raise exception 'FALHOU 4: campanha done %', v_res;
  end if;

  -- 5) unique: a etapa não aceita um 2º disparo
  v_err := null;
  begin
    update manywolf.wa_group_campaign_steps st
    set broadcast_id = (select st2.broadcast_id from manywolf.wa_group_campaign_steps st2 where st2.campaign_id = v_c and st2.body = 'E1')
    where st.campaign_id = v_c and st.body = 'E3';
  exception when unique_violation then v_err := 'unique';
  end;
  if v_err is distinct from 'unique' then raise exception 'FALHOU 5: 2 etapas no mesmo disparo'; end if;

  raise exception 'OK: B9: o cron cria 1 disparo por etapa até agora + 2 min (scheduled_at = send_at, partes da create), mesmo com 20 avulsos vivos e a menos de 2 min; 5 min espera; vencida há 61 min skipped e 59 min sai; pausada não cria; agendada vira running; 2ª volta não duplica; sent, partial, skipped e failed pelos grupos; done sem pendente; broadcast_id único (rollback proposital)';
end
$$;
