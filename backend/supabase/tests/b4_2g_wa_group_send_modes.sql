-- Modos do envio em grupo (B4.2g, 20261124120000). Antes dela: PENDENTE. Depois: wa_group_send_gate com mention_mode e
-- audio_mode (padrões mentionsEveryOne e sendWhatsAppAudio, checks); set_wa_group_send_modes recusa modo fora da lista
-- (22023, nada gravado) e grava os dois; claim_wa_group_send devolve no claimed o gate e os modos lidos no próprio claim
-- (dois claims com modos diferentes devolvem cada um os seus); troca só para service_role. Cada chamada num comando e a
-- leitura no seguinte. Telefones de fixture com DDD 00 (não existe). Nada chama a Evolution; a transação é desfeita no
-- OK final (gate e modos voltam ao que eram).
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_w uuid;
  v_a uuid;
  v_g1 uuid; v_g2 uuid;
  v_b uuid;
  v_job bigint;
  v_tok uuid := gen_random_uuid();
  v_res jsonb;
  v_res2 jsonb;
  v_out jsonb;
  v_err text;
  v_txt text;
begin
  if not exists (select 1 from information_schema.columns c
                 where c.table_schema = 'manywolf' and c.table_name = 'wa_group_send_gate'
                   and c.column_name = 'mention_mode') then
    raise exception 'PENDENTE: modos de menção e áudio do envio em grupo ainda não aplicados (antes da 20261124120000)';
  end if;

  -- 1) colunas: padrões e checks
  if (select string_agg(c.column_name || '=' || c.column_default || ':' || c.is_nullable, ',' order by c.column_name)
      from information_schema.columns c
      where c.table_schema = 'manywolf' and c.table_name = 'wa_group_send_gate'
        and c.column_name in ('mention_mode', 'audio_mode'))
     is distinct from 'audio_mode=''sendWhatsAppAudio''::text:NO,mention_mode=''mentionsEveryOne''::text:NO' then
    raise exception 'FALHOU 1a: colunas dos modos';
  end if;
  foreach v_txt in array array['mention', 'audio'] loop
    v_err := null;
    begin
      if v_txt = 'mention' then
        update manywolf.wa_group_send_gate g set mention_mode = 'everyone' where g.id;
      else
        update manywolf.wa_group_send_gate g set audio_mode = 'sendAudio' where g.id;
      end if;
    exception when others then v_err := sqlstate;
    end;
    if v_err is distinct from '23514' then raise exception 'FALHOU 1b: check de % %', v_txt, v_err; end if;
  end loop;

  -- 2) troca: fora da lista é 22023 e nada muda; a válida devolve e grava
  perform manywolf.set_wa_group_send_modes('mentionsEveryOne', 'sendWhatsAppAudio');
  foreach v_txt in array array['nulo', 'menção', 'áudio', 'trocados'] loop
    v_err := null;
    begin
      perform manywolf.set_wa_group_send_modes(
        case v_txt when 'nulo' then null when 'menção' then 'todos' when 'trocados' then 'sendMedia'
          else 'everyOne' end,
        case v_txt when 'áudio' then 'ptt' when 'trocados' then 'everyOne' else 'sendMedia' end);
    exception when others then v_err := sqlstate;
    end;
    if v_err is distinct from '22023' then raise exception 'FALHOU 2a: % aceito (%)', v_txt, v_err; end if;
  end loop;
  if (select g.mention_mode || ',' || g.audio_mode from manywolf.wa_group_send_gate g where g.id)
     <> 'mentionsEveryOne,sendWhatsAppAudio' then
    raise exception 'FALHOU 2b: troca recusada gravou';
  end if;
  v_out := manywolf.set_wa_group_send_modes('everyOne', 'sendMedia');
  if v_out is distinct from jsonb_build_object('mention_mode', 'everyOne', 'audio_mode', 'sendMedia')
     or (select g.mention_mode || ',' || g.audio_mode from manywolf.wa_group_send_gate g where g.id)
        <> 'everyOne,sendMedia' then
    raise exception 'FALHOU 2c: troca válida %', v_out;
  end if;

  -- 3) claim (gate test): o claimed traz o gate e os modos do momento do claim
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, false, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true, false, false) returning id into v_g2;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, started_at,
    text, mention_all, group_count)
  values (v_w, v_a, v_phone, 'sending', now(), now(), 'Oi @todos', true, 2) returning id into v_b;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
  values (v_w, v_b, v_g1, 'text', 1), (v_w, v_b, v_g2, 'text', 2);
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_tok) returning id into v_job;
  perform manywolf.set_wa_group_send_gate('test');

  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g1 or v_res->>'gate' is distinct from 'test'
     or v_res->>'mention_mode' is distinct from 'everyOne' or v_res->>'audio_mode' is distinct from 'sendMedia'
     or v_res->>'text' <> 'Oi @todos' or (v_res->>'mention_all')::boolean is not true then
    raise exception 'FALHOU 3a: claim sem os modos do momento %', v_res;
  end if;
  -- os modos mudam e o gate vai para open; o próximo claim traz os novos, o primeiro continua com os seus
  perform manywolf.set_wa_group_send_modes('mentionsEveryOne', 'sendWhatsAppAudio');
  perform manywolf.set_wa_group_send_gate('open');
  update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
  v_res2 := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res2->>'result' <> 'claimed' or (v_res2->>'group_id')::uuid <> v_g2 or v_res2->>'gate' is distinct from 'open'
     or v_res2->>'mention_mode' is distinct from 'mentionsEveryOne'
     or v_res2->>'audio_mode' is distinct from 'sendWhatsAppAudio'
     or v_res->>'mention_mode' is distinct from 'everyOne' then
    raise exception 'FALHOU 3b: segundo claim %', v_res2;
  end if;
  -- gate closed: nada de modos (não há claimed)
  perform manywolf.set_wa_group_send_gate('closed');
  v_res := manywolf.claim_wa_group_send(v_a, v_job, v_tok);
  if v_res is distinct from jsonb_build_object('result', 'gate_closed') then
    raise exception 'FALHOU 3c: gate closed %', v_res;
  end if;

  -- 4) permissões: a troca só para service_role; a claim continua só service_role; o gate sem grant para ninguém
  if not has_function_privilege('service_role', 'manywolf.set_wa_group_send_modes(text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.set_wa_group_send_modes(text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.set_wa_group_send_modes(text, text)', 'execute')
     or exists (select 1 from information_schema.routine_privileges r
                where r.routine_schema = 'manywolf' and r.routine_name = 'set_wa_group_send_modes'
                  and r.grantee = 'PUBLIC')
     or not has_function_privilege('service_role', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.claim_wa_group_send(uuid, bigint, uuid)', 'execute')
     or has_table_privilege('service_role', 'manywolf.wa_group_send_gate', 'SELECT')
     or has_table_privilege('authenticated', 'manywolf.wa_group_send_gate', 'SELECT') then
    raise exception 'FALHOU 4: permissões';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('set_wa_group_send_modes', 'claim_wa_group_send')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 2 then
    raise exception 'FALHOU 4b: security definer e search_path vazio';
  end if;

  raise exception 'OK: B4.2g: modos no gate com padrões mentionsEveryOne e sendWhatsAppAudio e checks; troca recusa nulo, menção e áudio fora da lista e trocados (22023, nada gravado) e grava a válida; claim devolve o gate e os modos do momento do claim (o segundo claim traz os novos, o primeiro fica com os seus); gate closed sem modos; troca e claim só service_role, gate sem grant, security definer e search_path vazio (rollback proposital)';
end
$$;
