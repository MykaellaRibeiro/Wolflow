-- Reconexão do WhatsApp sem sincronizar tudo de novo (20270143120000_mw_wa_open_no_resync). Antes dela: PENDENTE.
-- A Evolution reconecta a conta a cada ~50 min ("connecting" e "open" 2 s depois). Depois da correção:
-- a) 1º open (conta em pending_qr) enfileira a sincronização dos grupos e o perfil como hoje (janela de 5 min);
-- b) open repetido (conta connected com o mesmo número) não enfileira de novo: os 2 jobs vão pela janela de 1 dia,
--    a mesma chave da sincronização diária (enqueue_wa_maintenance); o nome do perfil fica;
-- c) open depois de close (e do novo QR) enfileira como hoje;
-- d) open com número trocado enfileira como hoje;
-- e) na virada do dia, a reconexão enfileira 1 de cada, e só 1;
-- f) 1 versão, security definer.
-- O tempo dentro do teste é fixo (now() da transação): "passar o tempo" é tirar a chave dos jobs já feitos (a de hoje
-- da janela de 1 dia fica, menos na virada do dia). Tudo como postgres; desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_a uuid;
  v_inst text;
  v_pay jsonb;
  v_p1 text := '5599' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_p2 text := '5598' || lpad((floor(random() * 1e9))::int::text, 9, '0');
  v_day text := to_char(date_bin(interval '1 day', now() at time zone 'UTC', timestamp '2000-01-01'),
    'YYYY-MM-DD"T"HH24:MI');
  v_n int := 0;
  v_e bigint;
  v_res jsonb;
  v_got text;
  v_want text;
  v_k int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosrc like '%v_reconnect%') then
    raise exception 'PENDENTE: reconexão sem sincronizar tudo ainda não aplicada (antes da 20270143120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'pending_qr', now() - interval '1 hour')
  returning id, evolution_instance into v_a, v_inst;
  v_pay := jsonb_build_object('wa_account_id', v_a);

  -- a) 1º open: como hoje
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select string_agg(j.kind, ',' order by j.kind) into v_got
  from manywolf.jobs j where j.payload = v_pay and j.status = 'pending';
  if v_res->>'result' is distinct from 'processed'
     or (select a.status || '|' || a.phone from manywolf.wa_accounts a where a.id = v_a)
        is distinct from 'connected|' || v_p1
     or v_got is distinct from 'wa_group_sync,wa_profile_fetch' then
    raise exception 'FALHOU a: 1º open: % %', v_res, v_got;
  end if;
  -- o perfil chega pelo mw-wa-worker; a sincronização diária pega a chave de hoje
  update manywolf.wa_accounts a set profile_name = 'Perfil ' || v_tag where a.id = v_a;
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':feito' || v_n
  where j.payload = v_pay and j.dedupe_key <> j.kind || ':' || v_a::text || ':' || v_day;
  perform manywolf.enqueue_wa_job(v_w, 'wa_group_sync', v_a, v_pay, interval '1 day');
  update manywolf.jobs j set status = 'done' where j.payload = v_pay;

  -- b) open repetido: a sincronização já é a de hoje; o perfil só 1 vez no dia; o nome fica
  for i in 1..3 loop
    v_n := v_n + 1;
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
      'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
    returning id into v_e;
    v_res := manywolf.ingest_wa_event(v_e);
    select coalesce(string_agg(j.kind, ',' order by j.kind), '') into v_got
    from manywolf.jobs j where j.payload = v_pay and j.status = 'pending';
    v_want := case when i = 1 then 'wa_profile_fetch' else '' end;
    if v_res->>'result' is distinct from 'processed'
       or v_got is distinct from v_want
       or exists (select 1 from manywolf.jobs j where j.payload = v_pay and j.status = 'pending'
                  and j.dedupe_key <> j.kind || ':' || v_a::text || ':' || v_day)
       or (select a.status || '|' || a.phone || '|' || coalesce(a.profile_name, '') from manywolf.wa_accounts a
           where a.id = v_a) is distinct from 'connected|' || v_p1 || '|Perfil ' || v_tag then
      raise exception 'FALHOU b%: open repetido enfileirou ou perdeu o nome: % [%]', i, v_res, v_got;
    end if;
    update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':feito' || v_n
    where j.payload = v_pay and j.dedupe_key <> j.kind || ':' || v_a::text || ':' || v_day;
    update manywolf.jobs j set status = 'done' where j.payload = v_pay;
  end loop;

  -- c) close, novo QR e open: como hoje
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'close', 'statusReason', 428)), now() + v_n * interval '1 minute')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  update manywolf.wa_accounts a
  set status = 'pending_qr', status_reason = null, status_event_at = now() + v_n * interval '1 minute'
  where a.id = v_a;
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p1 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select string_agg(j.kind, ',' order by j.kind) into v_got
  from manywolf.jobs j where j.payload = v_pay and j.status = 'pending';
  if v_res->>'result' is distinct from 'processed'
     or (select a.status from manywolf.wa_accounts a where a.id = v_a) is distinct from 'connected'
     or v_got is distinct from 'wa_group_sync,wa_profile_fetch'
     or (select a.profile_name from manywolf.wa_accounts a where a.id = v_a) is not null then
    raise exception 'FALHOU c: open depois de close: % %', v_res, v_got;
  end if;
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':feito' || v_n
  where j.payload = v_pay and j.dedupe_key <> j.kind || ':' || v_a::text || ':' || v_day;
  update manywolf.jobs j set status = 'done' where j.payload = v_pay;
  update manywolf.wa_accounts a set profile_name = 'Perfil ' || v_tag where a.id = v_a;

  -- d) número trocado: como hoje
  v_n := v_n + 1;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
    'data', jsonb_build_object('state', 'open', 'wuid', v_p2 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
  returning id into v_e;
  v_res := manywolf.ingest_wa_event(v_e);
  select string_agg(j.kind, ',' order by j.kind) into v_got
  from manywolf.jobs j where j.payload = v_pay and j.status = 'pending';
  if v_res->>'result' is distinct from 'processed'
     or (select a.status || '|' || a.phone from manywolf.wa_accounts a where a.id = v_a)
        is distinct from 'connected|' || v_p2
     or v_got is distinct from 'wa_group_sync,wa_profile_fetch'
     or (select a.profile_name from manywolf.wa_accounts a where a.id = v_a) is not null then
    raise exception 'FALHOU d: número trocado: % %', v_res, v_got;
  end if;

  -- e) virada do dia: tudo o que já existe vira de ontem; a reconexão enfileira 1 de cada, e só 1
  update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':ontem' || v_n where j.payload = v_pay;
  update manywolf.wa_accounts a set profile_name = 'Perfil ' || v_tag where a.id = v_a;
  for i in 1..2 loop
    v_n := v_n + 1;
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', v_tag || ':' || v_n, jsonb_build_object('event', 'connection.update', 'instance', v_inst,
      'data', jsonb_build_object('state', 'open', 'wuid', v_p2 || '@s.whatsapp.net')), now() + v_n * interval '1 minute')
    returning id into v_e;
    v_res := manywolf.ingest_wa_event(v_e);
    v_k := case when i = 1 then 2 else 0 end;
    if v_res->>'result' is distinct from 'processed'
       or (select count(*) from manywolf.jobs j where j.payload = v_pay and j.status = 'pending'
           and j.kind in ('wa_group_sync', 'wa_profile_fetch')
           and j.dedupe_key = j.kind || ':' || v_a::text || ':' || v_day) <> v_k
       or (select count(*) from manywolf.jobs j where j.payload = v_pay and j.status = 'pending') <> v_k
       or (select a.profile_name from manywolf.wa_accounts a where a.id = v_a) is distinct from 'Perfil ' || v_tag then
      raise exception 'FALHOU e%: virada do dia: %', i, v_res;
    end if;
    update manywolf.jobs j set status = 'done', dedupe_key = j.dedupe_key || ':feito' || v_n
    where j.payload = v_pay and j.dedupe_key <> j.kind || ':' || v_a::text || ':' || v_day;
    update manywolf.jobs j set status = 'done' where j.payload = v_pay;
  end loop;

  -- f) versão
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event' and p.prosecdef) then
    raise exception 'FALHOU f: versões da ingest_wa_event';
  end if;

  raise exception 'OK: reconexão: 1º open enfileira como hoje; open repetido não enfileira de novo (sincronização pela chave do dia, perfil 1 vez no dia) e o nome fica; open depois de close e com número trocado enfileiram como hoje; virada do dia enfileira 1 de cada, e só 1; 1 versão (rollback proposital)';
end
$$;
