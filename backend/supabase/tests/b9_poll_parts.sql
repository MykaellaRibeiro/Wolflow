-- Enquete no disparo de campanha (B9, 20261228120000). Sem a migration: FALHOU. Depois: pergunta de 1 a 255 e de 2 a
-- 10 opções (o limite da Evolution 2.3.7) de 1 a 100 caracteres, sem repetir (10 passa; 11, 1, repetida e 101
-- caracteres recusam); o disparo da etapa guarda a enquete sem texto nem mídia (o check recusa enquete com texto);
-- partes poll, ou poll e text "@all" com "Marcar todos"; o claim devolve poll {question, options, multi} com a parte
-- poll antes da text, e poll null no disparo sem enquete. Gate em test dentro da transação. Nada chama a Evolution; a
-- transação é desfeita no OK final.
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
  v_res jsonb;
  v_err text;
  v_ten jsonb := '["1","2","3","4","5","6","7","8","9","10"]';
  v_at timestamptz := now() + interval '10 minutes';
  v_bm uuid; v_bp uuid; v_bt uuid;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  i int;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.save_err(p_id uuid, p_payload jsonb, p_rev int) returns text language plpgsql as $f$
  begin
    perform manywolf.wa_group_campaign_save(p_id, p_payload, p_rev);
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
  for i in 1..2 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
    values (v_w, v_a, v_tag || i || '@g.us', 'MW teste ' || i, true, true, false) returning id into v_id;
    v_g := v_g || v_id;
  end loop;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) limites da enquete
  if manywolf.wa_group_poll_problem('Qual?', array['1','2','3','4','5','6','7','8','9','10']) is not null
     or manywolf.wa_group_poll_problem('Qual?', array['A', 'B']) is not null
     or manywolf.wa_group_poll_problem(repeat('q', 255), array['A', repeat('b', 100)]) is not null
     or manywolf.wa_group_poll_problem('Qual?', array['1','2','3','4','5','6','7','8','9','10','11']) is distinct from 'options'
     or manywolf.wa_group_poll_problem('Qual?', array['A']) is distinct from 'options'
     or manywolf.wa_group_poll_problem('Qual?', array['A', 'A']) is distinct from 'repeated'
     or manywolf.wa_group_poll_problem('Qual?', array['A', ' ']) is distinct from 'option'
     or manywolf.wa_group_poll_problem('Qual?', array['A', repeat('b', 101)]) is distinct from 'option'
     or manywolf.wa_group_poll_problem(repeat('q', 256), array['A', 'B']) is distinct from 'question'
     or manywolf.wa_group_poll_problem(' ', array['A', 'B']) is distinct from 'question' then
    raise exception 'FALHOU 1: limites da enquete';
  end if;

  -- 2) salvar: 11 opções e repetida recusam com o texto; 10 passam
  v_err := pg_temp.save_err(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a, 'name', 'Enquete',
    'group_ids', to_jsonb(v_g), 'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'poll',
      'poll_question', 'Qual?', 'poll_options', v_ten || '["11"]'::jsonb))), null);
  if v_err is distinct from '22023 A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.' then
    raise exception 'FALHOU 2a: 11 opções %', v_err;
  end if;
  v_err := pg_temp.save_err(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a, 'name', 'Enquete',
    'group_ids', to_jsonb(v_g), 'steps', jsonb_build_array(jsonb_build_object('send_at', v_at, 'kind', 'poll',
      'poll_question', 'Qual?', 'poll_options', '["A","A"]'::jsonb))), null);
  if v_err is distinct from '22023 A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.' then
    raise exception 'FALHOU 2b: repetida %', v_err;
  end if;
  v_res := manywolf.wa_group_campaign_save(null, jsonb_build_object('workspace_id', v_w, 'wa_account_id', v_a,
    'name', 'Enquete', 'group_ids', to_jsonb(v_g), 'steps', jsonb_build_array(
      jsonb_build_object('send_at', v_at, 'kind', 'poll', 'poll_question', 'Qual dia?', 'poll_options', v_ten,
        'poll_multi', true, 'mention_all', true),
      jsonb_build_object('send_at', v_at + interval '1 minute', 'kind', 'poll', 'poll_question', 'Vem?',
        'poll_options', '["Sim","Não"]'::jsonb),
      jsonb_build_object('send_at', v_at + interval '2 minutes', 'kind', 'text', 'body', 'Oi'))), null);
  v_c := (v_res->>'campaign_id')::uuid;

  -- 3) o cron cria os disparos: a enquete sem texto nem mídia; partes poll (+ text com "Marcar todos")
  update manywolf.wa_group_campaigns c set status = 'scheduled' where c.id = v_c;
  update manywolf.wa_group_campaign_steps st set send_at = now() + interval '1 minute' + (st.send_at - v_at)
  where st.campaign_id = v_c;
  update manywolf.wa_group_campaign_steps st set send_at = now() + interval '30 seconds' where st.campaign_id = v_c and st.kind = 'text';
  v_res := manywolf.run_wa_group_campaigns();
  select st.broadcast_id into v_bm from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.poll_multi;
  select st.broadcast_id into v_bp from manywolf.wa_group_campaign_steps st
  where st.campaign_id = v_c and st.kind = 'poll' and not st.poll_multi;
  select st.broadcast_id into v_bt from manywolf.wa_group_campaign_steps st where st.campaign_id = v_c and st.kind = 'text';
  if v_bm is null or v_bp is null or v_bt is null
     or (select b.text is null and b.media_asset_id is null and b.poll_question = 'Qual dia?'
           and cardinality(b.poll_options) = 10 and b.poll_multi and b.mention_all
         from manywolf.wa_group_broadcasts b where b.id = v_bm) is not true
     or (select string_agg(s.part, ',' order by s.position, s.part = 'text') from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_bm) <> 'poll,text,poll,text'
     or (select string_agg(s.part, ',' order by s.position) from manywolf.wa_group_broadcast_sends s
         where s.broadcast_id = v_bp) <> 'poll,poll' then
    raise exception 'FALHOU 3: disparo da enquete %', v_res;
  end if;
  v_err := null;
  begin
    insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text,
      poll_question, poll_options, group_count)
    values (v_w, v_a, v_phone, now(), 'texto', 'Qual?', array['A', 'B'], 1);
  exception when check_violation then v_err := 'check';
  end;
  if v_err is distinct from 'check' then raise exception 'FALHOU 3b: enquete com texto passou no check'; end if;

  -- 4) claim: enquete com "Marcar todos" devolve poll e as partes poll e depois text; o disparo de texto, poll null
  perform manywolf.set_wa_group_send_gate('test');
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bm;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'broadcast_id')::uuid <> v_bm
     or v_res->'poll' <> jsonb_build_object('question', 'Qual dia?', 'options', v_ten, 'multi', true)
     or v_res->'parts'->0->>'part' <> 'poll' or v_res->'parts'->1->>'part' <> 'text'
     or jsonb_array_length(v_res->'parts') <> 2 or v_res->'text' <> 'null'::jsonb then
    raise exception 'FALHOU 4a: claim da enquete %', v_res;
  end if;
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'user' where b.id = v_bm;
  update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_bt;
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'broadcast_id')::uuid <> v_bt or v_res->'poll' <> 'null'::jsonb
     or v_res->>'text' <> 'Oi' or v_res->'parts'->0->>'part' <> 'text' then
    raise exception 'FALHOU 4b: claim do texto %', v_res;
  end if;

  raise exception 'OK: B9: enquete de 2 a 10 opções de até 100 caracteres, sem repetir (10 passa; 11, 1, repetida, vazia e 101 recusam; pergunta de 1 a 255); o disparo da etapa guarda a enquete sem texto nem mídia (o check recusa enquete com texto); partes poll, e poll e text com "Marcar todos"; o claim devolve a enquete com a parte poll antes da text, e poll null sem enquete (rollback proposital)';
end
$$;
