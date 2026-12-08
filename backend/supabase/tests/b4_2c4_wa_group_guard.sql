-- Teto de 500 grupos ativos por todos os caminhos e RPCs do filtro de prova (B4.2c4, 20261025120000). Antes dela: nada a
-- conferir. Depois (com a B4.2c5, 20261105120000, o groups.upsert não grava membros nem ativa grupo: os 500 ativos vêm
-- da apply_wa_group_members): com 500 ativos, groups.upsert com 501 grupos não cria o 501º (reason groups_limit) nem
-- grava participante ou job duplicado;
-- repetição already_done; grupo ativo com nome novo atualiza; add do próprio número em grupo desconhecido não grava
-- nada; apply_wa_group_members de grupo inativo com 500 ativos responde groups_limit sem gravar e, com uma vaga, ativa
-- o grupo (exatos 500); com uma vaga, o 501º entra pelo groups.upsert sem membro e a apply_wa_group_members o ativa;
-- enqueue_wa_group_members_by_event (instância
-- desconhecida, prefixo vazio, fora do prefixo, prefixo com curinga,
-- grupo inativo, grupo de outra conta, queued e deduped com o payload da apply_wa_group_sync);
-- mark_wa_group_out_of_filter só no workspace do grupo; anon e authenticated sem execute. Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text := '5593' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_phone2 text := '5594' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_base text := '16' || lpad((floor(random() * 1e6))::bigint::text, 6, '0');
  v_w uuid;
  v_w2 uuid;
  v_a uuid;
  v_a2 uuid;
  v_i text;
  v_i2 text;
  v_e bigint;
  v_res jsonb;
  v_txt text;
  v_g1 uuid;
  v_g2 uuid;
  v_g3 uuid;
  v_other uuid;
  v_ok boolean;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'enqueue_wa_group_members_by_event') then
    raise exception 'OK: teto de 500 pelo webhook ainda não aplicado (antes da 20261025120000)';
  end if;

  -- conta A (número v_phone) e conta B em outro workspace, as duas connected pelo open
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  select r.wa_account_id, r.evolution_instance into v_a, v_i from manywolf.start_wa_connection(v_w, null) r;
  select r.wa_account_id, r.evolution_instance into v_a2, v_i2 from manywolf.start_wa_connection(v_w2, null) r;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open', jsonb_build_object('event', 'connection.update', 'instance', v_i,
    'data', jsonb_build_object('state', 'open', 'wuid', v_phone || '@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open2', jsonb_build_object('event', 'connection.update', 'instance', v_i2,
    'data', jsonb_build_object('state', 'open', 'wuid', v_phone2 || '@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  if (select count(*) from manywolf.wa_accounts a where a.id in (v_a, v_a2) and a.status = 'connected') <> 2 then
    raise exception 'FALHOU 0: as duas contas connected';
  end if;

  -- 1) groups.upsert (caminho do webhook) com 500 grupos, todos com o número da conta nos participants (B4.2c5,
  -- 20261105120000): 500 linhas, nenhuma ativa, nenhum participante e 500 jobs de membros; a worker ativa os 500 pela
  -- apply_wa_group_members. Com 500 ativos, groups.upsert com 501 grupos: o 501º sem linha (groups_limit), nenhum
  -- participante novo e nenhum job duplicado
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up500', jsonb_build_object('event', 'groups.upsert', 'instance', v_i, 'data', (
    select jsonb_agg(jsonb_build_object('id', v_base || lpad(i::text, 6, '0') || '@g.us', 'subject', 'MW teste ' || i,
      'participants', jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net'))) order by i)
    from generate_series(1, 500) i)), now() + interval '90 seconds')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'processed' or v_res->>'reason' is not null
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a) <> 500
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 0
     or exists (select 1 from manywolf.wa_group_participants gp
                join manywolf.wa_groups g on g.id = gp.group_id where g.wa_account_id = v_a)
     or (select count(*) from manywolf.jobs j
         where j.kind = 'wa_group_members' and j.workspace_id = v_w and j.status = 'pending') <> 500 then
    raise exception 'FALHOU 1: groups.upsert com 500 gravou membro, ativou grupo ou não enfileirou %', v_res;
  end if;
  declare
    v_gid uuid;
    v_applied int := 0;
  begin
    for v_gid in select g.id from manywolf.wa_groups g where g.wa_account_id = v_a order by g.group_jid loop
      v_res := manywolf.apply_wa_group_members(v_gid, now(),
        jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net')), true);
      if v_res->>'result' = 'applied' then
        v_applied := v_applied + 1;
      end if;
    end loop;
    if v_applied <> 500
       or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500 then
      raise exception 'FALHOU 1: apply_wa_group_members ativou % de 500', v_applied;
    end if;
  end;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up501', jsonb_build_object('event', 'groups.upsert', 'instance', v_i, 'data', (
    select jsonb_agg(jsonb_build_object('id', v_base || lpad(i::text, 6, '0') || '@g.us', 'subject', 'MW teste ' || i,
      'participants', jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net'),
        '5593000000009@s.whatsapp.net')) order by i)
    from generate_series(1, 501) i)), now() + interval '2 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'processed' or v_res->>'reason' is distinct from 'groups_limit'
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a) <> 500
     or exists (select 1 from manywolf.wa_groups g where g.wa_account_id = v_a
                and g.group_jid = v_base || '000501@g.us')
     or (select count(*) from manywolf.wa_group_participants gp
         join manywolf.wa_groups g on g.id = gp.group_id where g.wa_account_id = v_a) <> 500
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w) <> 500 then
    raise exception 'FALHOU 1b: groups.upsert com 501 %', v_res;
  end if;

  -- 2) o mesmo evento de novo: nada muda
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'already_done'
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a) <> 500 then
    raise exception 'FALHOU 2: repetição %', v_res;
  end if;

  select g.id into v_g1 from manywolf.wa_groups g where g.wa_account_id = v_a and g.group_jid = v_base || '000001@g.us';
  select g.id into v_g2 from manywolf.wa_groups g where g.wa_account_id = v_a and g.group_jid = v_base || '000002@g.us';
  select g.id into v_g3 from manywolf.wa_groups g where g.wa_account_id = v_a and g.group_jid = v_base || '000003@g.us';

  -- 3) grupo ativo com nome novo: atualiza, mesmo com 500 ativos
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':rename1', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_object('id', v_base || '000001@g.us', 'subject', 'MW teste novo')), now() + interval '3 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'processed' or v_res->>'reason' is not null
     or (select g.subject from manywolf.wa_groups g where g.id = v_g1) is distinct from 'MW teste novo' then
    raise exception 'FALHOU 3: grupo ativo com nome novo %', v_res;
  end if;

  -- 4) add do próprio número em grupo desconhecido (ligaria o 501º): ignored groups_limit, nada gravado; add de
  -- terceiro em grupo ativo segue gravando
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':addself', jsonb_build_object('event', 'group-participants.update', 'instance', v_i,
    'data', jsonb_build_object('id', v_base || '999999@g.us', 'action', 'add',
      'participants', jsonb_build_array(v_phone || '@s.whatsapp.net'))), now() + interval '4 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'ignored' or v_res->>'reason' <> 'groups_limit'
     or exists (select 1 from manywolf.wa_groups g where g.wa_account_id = v_a and g.group_jid = v_base || '999999@g.us')
     or exists (select 1 from manywolf.wa_group_events ge where ge.webhook_event_id = v_e)
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500 then
    raise exception 'FALHOU 4: add do próprio número em grupo desconhecido %', v_res;
  end if;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':addother', jsonb_build_object('event', 'group-participants.update', 'instance', v_i,
    'data', jsonb_build_object('id', v_base || '000001@g.us', 'action', 'add',
      'participants', jsonb_build_array('5593000000001@s.whatsapp.net'))), now() + interval '4 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'processed'
     or (select count(*) from manywolf.wa_group_events ge where ge.webhook_event_id = v_e) <> 1 then
    raise exception 'FALHOU 4b: add de terceiro em grupo ativo %', v_res;
  end if;

  -- 5) grupo 2 fica inativo (como a sincronização faz com quem saiu dos 500): com 499 ativos, o 501º entra pelo
  -- groups.upsert sem participante e com job de membros (B4.2c5), e a apply_wa_group_members (worker) ativa ele: 500.
  -- members_synced_at do grupo 2 volta a nulo (a seção 1 o ativou pela apply_wa_group_members): a seção 6 confere que
  -- o groups_limit não grava a leitura
  update manywolf.wa_groups g set self_is_member = false, members_synced_at = null where g.id = v_g2;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':up501b', jsonb_build_object('event', 'groups.upsert', 'instance', v_i,
    'data', jsonb_build_array(jsonb_build_object('id', v_base || '000501@g.us', 'subject', 'MW teste 501',
      'participants', jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net'))))),
    now() + interval '5 minutes')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  if v_res->>'result' <> 'processed' or v_res->>'reason' is not null
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 499
     or (select g.self_is_member from manywolf.wa_groups g
         where g.wa_account_id = v_a and g.group_jid = v_base || '000501@g.us') is not null
     or exists (select 1 from manywolf.wa_group_participants gp join manywolf.wa_groups g on g.id = gp.group_id
                where g.wa_account_id = v_a and g.group_jid = v_base || '000501@g.us')
     or (select count(*) from manywolf.jobs j join manywolf.wa_groups g on g.id::text = j.payload->>'group_id'
         where j.kind = 'wa_group_members' and j.status = 'pending' and g.wa_account_id = v_a
           and g.group_jid = v_base || '000501@g.us') <> 1 then
    raise exception 'FALHOU 5: com uma vaga o 501º entra sem membro e com job %', v_res;
  end if;
  v_res := manywolf.apply_wa_group_members((select g.id from manywolf.wa_groups g
      where g.wa_account_id = v_a and g.group_jid = v_base || '000501@g.us'), now(),
    jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net')), true);
  if v_res->>'result' <> 'applied'
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500
     or (select g.self_is_member from manywolf.wa_groups g
         where g.wa_account_id = v_a and g.group_jid = v_base || '000501@g.us') is distinct from true then
    raise exception 'FALHOU 5b: a apply_wa_group_members ativa o 501º %', v_res;
  end if;
  -- jobs de membros dos groups.upsert das seções 1, 3 e 5 (a worker rodaria): a seção 7 confere o enqueue por evento
  -- partindo de nenhum job
  delete from manywolf.jobs j where j.kind = 'wa_group_members' and j.workspace_id = v_w;

  -- 6) apply_wa_group_members do grupo 2 (inativo) com 500 ativos: groups_limit, nada gravado, segue inativo
  v_res := manywolf.apply_wa_group_members(v_g2, now(),
    jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net'), '5593000000002@s.whatsapp.net'), true);
  if v_res is distinct from jsonb_build_object('result', 'groups_limit')
     or exists (select 1 from manywolf.wa_group_participants gp
                where gp.group_id = v_g2 and gp.participant_jid = '5593000000002@s.whatsapp.net')
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g2) is distinct from false
     or (select g.members_synced_at from manywolf.wa_groups g where g.id = v_g2) is not null then
    raise exception 'FALHOU 6: apply_wa_group_members de grupo inativo com 500 ativos %', v_res;
  end if;
  -- grupo ativo segue aplicando
  v_res := manywolf.apply_wa_group_members(v_g3, now(),
    jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net')), true);
  if v_res->>'result' <> 'applied' then
    raise exception 'FALHOU 6b: apply_wa_group_members de grupo ativo %', v_res;
  end if;
  -- com uma vaga (grupo 4 inativo, 499 ativos), a sincronização de membros com o próprio número ativa o grupo 2: 500
  update manywolf.wa_groups g set self_is_member = false
  where g.wa_account_id = v_a and g.group_jid = v_base || '000004@g.us';
  v_res := manywolf.apply_wa_group_members(v_g2, now(),
    jsonb_build_array(jsonb_build_object('id', v_phone || '@s.whatsapp.net'), '5593000000002@s.whatsapp.net'), true);
  if v_res->>'result' <> 'applied'
     or (select g.self_is_member from manywolf.wa_groups g where g.id = v_g2) is distinct from true
     or (select g.members_synced_at from manywolf.wa_groups g where g.id = v_g2) is null
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500 then
    raise exception 'FALHOU 6c: com uma vaga, apply_wa_group_members ativa o grupo %', v_res;
  end if;

  -- 7) enqueue_wa_group_members_by_event
  if manywolf.enqueue_wa_group_members_by_event('mw-' || gen_random_uuid(), v_base || '000001@g.us', 'MW teste')
       <> 'unknown_instance' then
    raise exception 'FALHOU 7a: instância desconhecida';
  end if;
  v_ok := false;
  begin
    perform manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000001@g.us', '');
  exception when sqlstate '22023' then
    v_ok := true;
  end;
  if not v_ok then
    raise exception 'FALHOU 7b: prefixo vazio sem 22023';
  end if;
  if manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000003@g.us', 'Outro') <> 'out_of_filter'
     or manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000003@g.us', 'MW%') <> 'out_of_filter'
     or manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000003@g.us', '_W teste') <> 'out_of_filter'
     or manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000004@g.us', 'MW teste') <> 'out_of_filter' then
    raise exception 'FALHOU 7c: fora do prefixo, curinga e grupo inativo';
  end if;
  -- grupo só da conta B, chamado pela instância de A
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_a2, v_base || '888888@g.us', 'MW teste B', true) returning id into v_other;
  if manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '888888@g.us', 'MW teste') <> 'out_of_filter' then
    raise exception 'FALHOU 7d: grupo de outra conta';
  end if;
  v_txt := manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000001@g.us', 'MW teste');
  if v_txt <> 'queued' then
    raise exception 'FALHOU 7e: 1ª chamada %', v_txt;
  end if;
  v_txt := manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000001@g.us', 'MW teste');
  if v_txt <> 'deduped'
     or (select count(*) from manywolf.jobs j where j.kind = 'wa_group_members'
         and j.payload = jsonb_build_object('wa_account_id', v_a, 'group_id', v_g1)
         and j.workspace_id = v_w and j.status = 'pending') <> 1 then
    raise exception 'FALHOU 7e: 2ª chamada deduped e 1 job (%)', v_txt;
  end if;

  -- 8) mark_wa_group_out_of_filter: outro workspace não muda; o certo zera o nome; repetido false; depois o webhook não
  -- enfileira mais. Cada chamada num comando e a leitura no seguinte: o subselect do mesmo comando lê o snapshot de
  -- antes da chamada e não vê o update dela
  v_ok := manywolf.mark_wa_group_out_of_filter(v_g3, v_w2);
  if v_ok or (select g.subject from manywolf.wa_groups g where g.id = v_g3) is distinct from 'MW teste 3' then
    raise exception 'FALHOU 8a: outro workspace mudou o nome (retorno %)', v_ok;
  end if;
  v_ok := manywolf.mark_wa_group_out_of_filter(v_g3, v_w);
  if not v_ok or (select g.subject from manywolf.wa_groups g where g.id = v_g3) is not null then
    raise exception 'FALHOU 8b: nome zerado (retorno %)', v_ok;
  end if;
  v_ok := manywolf.mark_wa_group_out_of_filter(v_g3, v_w);
  v_txt := manywolf.enqueue_wa_group_members_by_event(v_i, v_base || '000003@g.us', 'MW teste');
  if v_ok or v_txt <> 'out_of_filter' then
    raise exception 'FALHOU 8c: repetido false e webhook fora do filtro (retorno %, %)', v_ok, v_txt;
  end if;

  -- 9) permissões
  if has_function_privilege('anon', 'manywolf.enqueue_wa_group_members_by_event(text, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.enqueue_wa_group_members_by_event(text, text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.mark_wa_group_out_of_filter(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.mark_wa_group_out_of_filter(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.enqueue_wa_group_members_by_event(text, text, text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.mark_wa_group_out_of_filter(uuid, uuid)', 'execute') then
    raise exception 'FALHOU 9: permissões';
  end if;

  raise exception 'OK: B4.2c4: groups.upsert com 500 sem membro nem grupo ativo e 500 jobs, 500 ativos pela apply_wa_group_members, groups.upsert com 501 sem o 501º (groups_limit), sem participante nem job duplicado, repetição sem mudança, grupo ativo renomeia, add do próprio número em grupo desconhecido sem gravar, apply_wa_group_members de inativo com 500 ativos groups_limit e, com uma vaga, ativa o grupo (500); com uma vaga o 501º entra pelo groups.upsert sem membro e a apply_wa_group_members o ativa; enqueue por evento (desconhecida, 22023, fora do prefixo, curinga, inativo, outra conta, queued, deduped); nome zerado só no workspace certo; só service_role executa (rollback proposital)';
end
$$;
