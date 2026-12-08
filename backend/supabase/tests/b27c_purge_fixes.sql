-- Correções da auditoria de 14/11 no purge do Instagram (B27c, 20270164120000). Antes dela: PENDENTE. Depois, no
-- workspace W com as contas A, B e C (desconectadas há 32, 33 e 31 dias), E (conectada), R (desconectada há 31 dias e
-- reconectada) e S (desconectada há 10 dias):
-- a) ig_data_retention com o purge de B dando erro (trigger do teste em ig_media): a rotina não cai, B fica como
--    estava e A e C são apagadas (marca 'purged:' || md5 do id || ':' || id interno);
-- b) os eventos do webhook de A saem; os de E e o evento de outro provedor com o mesmo entry_id ficam; o índice
--    webhook_events_ig_entry_idx existe com a expressão e o filtro do Instagram;
-- c) evento com o id de A depois do purge: ignorado; reconectar o mesmo @ cria A2; desconectar A2 há 31 dias e apagar
--    de novo não esbarra no unique (marca de A2 diferente da de A); evento com o id: ignorado;
-- d) purge seguinte de A2 (já marcada): o evento sem processar com o id original sai; o de E fica;
-- e) R (reconectada depois da escolha da rotina) e S (menos de 30 dias): ig_account_purge sai com skipped e nada muda;
-- f) uma versão de cada, atributos e privilégios de antes.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid; v_a uuid; v_b uuid; v_c uuid; v_e uuid; v_r uuid; v_s uuid; v_a2 uuid;
  v_ev bigint;
  v_res jsonb;
  v_err text;
  v_snap jsonb;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ig_account_purge' and p.prosrc like '%B27c%') then
    raise exception 'PENDENTE: correções do purge do Instagram ainda não aplicadas (antes da 20270164120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  -- até 3 contas fora de disconnected por workspace: A, B e C nascem e são desconectadas antes das outras
  select s.ig_account_id into v_a from manywolf.save_ig_connection(v_w, v_tag || '_ga', 'conta_a', 'A', null, 'BUSINESS',
    'token-a', now() + interval '50 days') s;
  select s.ig_account_id into v_b from manywolf.save_ig_connection(v_w, v_tag || '_gb', 'conta_b', 'B', null, 'BUSINESS',
    'token-b', now() + interval '50 days') s;
  select s.ig_account_id into v_c from manywolf.save_ig_connection(v_w, v_tag || '_gc', 'conta_c', 'C', null, 'BUSINESS',
    'token-c', now() + interval '50 days') s;
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '32 days' where id = v_a;
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '33 days' where id = v_b;
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '31 days' where id = v_c;
  select s.ig_account_id into v_e from manywolf.save_ig_connection(v_w, v_tag || '_ge', 'conta_e', 'E', null, 'BUSINESS',
    'token-e', now() + interval '50 days') s;
  select s.ig_account_id into v_r from manywolf.save_ig_connection(v_w, v_tag || '_gr', 'conta_r', 'R', null, 'BUSINESS',
    'token-r', now() + interval '50 days') s;
  select s.ig_account_id into v_s from manywolf.save_ig_connection(v_w, v_tag || '_gs', 'conta_s', 'S', null, 'BUSINESS',
    'token-s', now() + interval '50 days') s;
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '10 days' where id = v_s;
  -- R: desconectada há 31 dias e reconectada (a save_ig_connection não limpa a data)
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '31 days' where id = v_r;
  perform manywolf.save_ig_connection(v_w, v_tag || '_gr', 'conta_r', 'R', null, 'BUSINESS', 'token-r2',
    now() + interval '50 days');

  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, caption, permalink, synced_at)
  select v_w, x.id, v_tag || '_p' || x.n, 'legenda', 'https://exemplo.com/p/' || x.n, now()
  from (values (v_a, 'a'), (v_b, 'b'), (v_c, 'c'), (v_r, 'r'), (v_s, 's')) x(id, n);

  -- eventos como o mw-ig-webhook grava
  create function pg_temp.mw_event(p_provider text, p_entry text, p_id text, p_status text) returns bigint
  language sql as $f$
    insert into manywolf.webhook_events (provider, event_id, payload, status)
    values (p_provider, 'comment:' || p_id, jsonb_build_object('entry_id', p_entry,
      'entry_time', extract(epoch from now())::bigint, 'event', jsonb_build_object('field', 'comments', 'value',
        jsonb_build_object('id', p_id, 'text', 'quero', 'from', jsonb_build_object('id', p_id || '_s', 'username', 'x'),
          'media', jsonb_build_object('id', p_id || '_post')))), p_status)
    returning id;
  $f$;
  create function pg_temp.mw_events(p_provider text, p_entry text) returns int language sql as $f$
    select count(*)::int from manywolf.webhook_events e where e.provider = p_provider and e.payload ->> 'entry_id' = p_entry;
  $f$;
  perform pg_temp.mw_event('instagram', v_tag || '_ga', v_tag || '_ea1', 'processed');
  perform pg_temp.mw_event('instagram', v_tag || '_ga', v_tag || '_ea2', 'pending');
  perform pg_temp.mw_event('instagram', v_tag || '_ge', v_tag || '_ee1', 'processed');
  perform pg_temp.mw_event('resend', v_tag || '_ga', v_tag || '_ex1', 'processed');
  perform pg_temp.mw_event('instagram', v_tag || '_gr', v_tag || '_er1', 'processed');

  -- a) o purge de B dá erro; a rotina segue com A e C
  create function manywolf.mwteste_b27c_fail() returns trigger language plpgsql as $f$
  begin
    raise exception 'mwteste_b27c: erro no purge';
  end $f$;
  execute format('create trigger mwteste_b27c_fail before delete on manywolf.ig_media for each row when '
    || '(old.ig_account_id = %L) execute function manywolf.mwteste_b27c_fail()', v_b);
  begin
    perform manywolf.ig_data_retention();
  exception when others then
    raise exception 'FALHOU a: a rotina caiu com o erro de uma conta (%: %)', sqlstate, sqlerrm;
  end;
  if (select jsonb_build_array(a.ig_user_id, a.username) from manywolf.ig_accounts a where a.id = v_b)
       is distinct from jsonb_build_array(v_tag || '_gb', 'conta_b')
     or not exists (select 1 from manywolf.ig_media m where m.ig_account_id = v_b)
     or (select jsonb_agg(jsonb_build_array(a.ig_user_id, a.username) order by a.ig_user_id) from manywolf.ig_accounts a
         where a.id in (v_a, v_c))
        is distinct from (select jsonb_agg(x order by x->>0) from (values
          (jsonb_build_array('purged:' || md5(v_tag || '_ga') || ':' || v_a, null)),
          (jsonb_build_array('purged:' || md5(v_tag || '_gc') || ':' || v_c, null))) v(x))
     or exists (select 1 from manywolf.ig_media m where m.ig_account_id in (v_a, v_c)) then
    raise exception 'FALHOU a: depois da rotina B %, A e C %',
      (select jsonb_build_array(a.ig_user_id, a.username) from manywolf.ig_accounts a where a.id = v_b),
      (select jsonb_agg(a.ig_user_id) from manywolf.ig_accounts a where a.id in (v_a, v_c));
  end if;
  drop trigger mwteste_b27c_fail on manywolf.ig_media;

  -- b) só os eventos do Instagram de A saíram; o índice
  if pg_temp.mw_events('instagram', v_tag || '_ga') <> 0 or pg_temp.mw_events('instagram', v_tag || '_ge') <> 1
     or pg_temp.mw_events('resend', v_tag || '_ga') <> 1 or pg_temp.mw_events('instagram', v_tag || '_gr') <> 1 then
    raise exception 'FALHOU b: eventos A %, E %, outro provedor %, R %', pg_temp.mw_events('instagram', v_tag || '_ga'),
      pg_temp.mw_events('instagram', v_tag || '_ge'), pg_temp.mw_events('resend', v_tag || '_ga'),
      pg_temp.mw_events('instagram', v_tag || '_gr');
  end if;
  if not exists (select 1 from pg_catalog.pg_indexes i where i.schemaname = 'manywolf'
                 and i.indexname = 'webhook_events_ig_entry_idx' and i.tablename = 'webhook_events'
                 and i.indexdef like '%((payload ->> ''entry_id''::text))%'
                 and i.indexdef like '%WHERE (provider = ''instagram''::text)%') then
    raise exception 'FALHOU b: índice webhook_events_ig_entry_idx';
  end if;

  -- c) o mesmo @ reconectado e apagado de novo
  v_ev := pg_temp.mw_event('instagram', v_tag || '_ga', v_tag || '_ea3', 'pending');
  v_res := manywolf.ingest_ig_event(v_ev);
  if v_res is distinct from '{"result": "ignored", "reason": "account_disconnected"}'::jsonb then
    raise exception 'FALHOU c: evento da conta apagada deu %', v_res;
  end if;
  select s.ig_account_id into v_a2 from manywolf.save_ig_connection(v_w, v_tag || '_ga', 'conta_a', 'A', null,
    'BUSINESS', 'token-a2', now() + interval '50 days') s;
  if v_a2 is null or v_a2 = v_a then
    raise exception 'FALHOU c: reconectar deu %', v_a2;
  end if;
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '31 days' where id = v_a2;
  begin
    v_res := manywolf.ig_account_purge(v_a2);
  exception when others then
    raise exception 'FALHOU c: 2º purge do mesmo @ deu %: %', sqlstate, sqlerrm;
  end;
  if (select a.ig_user_id from manywolf.ig_accounts a where a.id = v_a2)
       is distinct from 'purged:' || md5(v_tag || '_ga') || ':' || v_a2
     or (select a.ig_user_id from manywolf.ig_accounts a where a.id = v_a)
       is distinct from 'purged:' || md5(v_tag || '_ga') || ':' || v_a then
    raise exception 'FALHOU c: marcas %', (select jsonb_agg(a.ig_user_id) from manywolf.ig_accounts a where a.id in (v_a, v_a2));
  end if;
  v_ev := pg_temp.mw_event('instagram', v_tag || '_ga', v_tag || '_ea4', 'pending');
  v_res := manywolf.ingest_ig_event(v_ev);
  if v_res is distinct from '{"result": "ignored", "reason": "account_disconnected"}'::jsonb
     or exists (select 1 from manywolf.webhook_events e where e.id = v_ev) then
    raise exception 'FALHOU c: evento depois do 2º purge deu %', v_res;
  end if;

  -- d) purge seguinte de A2: o evento sem processar com o id original sai; o de E fica
  perform pg_temp.mw_event('instagram', v_tag || '_ga', v_tag || '_ea5', 'pending');
  perform pg_temp.mw_event('instagram', v_tag || '_ge', v_tag || '_ee2', 'pending');
  v_res := manywolf.ig_account_purge(v_a2);
  if pg_temp.mw_events('instagram', v_tag || '_ga') <> 0 or pg_temp.mw_events('instagram', v_tag || '_ge') <> 2
     or (v_res ->> 'webhook_events')::int is distinct from 1
     or (select a.ig_user_id from manywolf.ig_accounts a where a.id = v_a2)
       is distinct from 'purged:' || md5(v_tag || '_ga') || ':' || v_a2 then
    raise exception 'FALHOU d: purge seguinte deu % (A %, E %)', v_res, pg_temp.mw_events('instagram', v_tag || '_ga'),
      pg_temp.mw_events('instagram', v_tag || '_ge');
  end if;

  -- e) R reconectada e S com 10 dias: nada muda
  v_snap := (select jsonb_agg(jsonb_build_array(a.id, a.ig_user_id, a.username, a.status, a.vault_secret_id is not null,
                (select count(*) from manywolf.ig_media m where m.ig_account_id = a.id)) order by a.id)
             from manywolf.ig_accounts a where a.id in (v_r, v_s));
  for v_err in select unnest(array['R', 'S']) loop
    v_res := manywolf.ig_account_purge(case v_err when 'R' then v_r else v_s end);
    if v_res is distinct from '{"skipped": true}'::jsonb then
      raise exception 'FALHOU e: purge de % deu %', v_err, v_res;
    end if;
  end loop;
  if (select jsonb_agg(jsonb_build_array(a.id, a.ig_user_id, a.username, a.status, a.vault_secret_id is not null,
         (select count(*) from manywolf.ig_media m where m.ig_account_id = a.id)) order by a.id)
      from manywolf.ig_accounts a where a.id in (v_r, v_s)) is distinct from v_snap
     or pg_temp.mw_events('instagram', v_tag || '_gr') <> 1 then
    raise exception 'FALHOU e: R ou S mudaram: %', v_snap;
  end if;

  -- f) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'ig_account_purge', 'ig_data_retention')
        and p.prosecdef and p.proconfig = array['search_path=""']) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'ig_account_purge', 'ig_data_retention')) <> 3
     or has_function_privilege('authenticated', 'manywolf.ig_account_purge(uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ig_data_retention()', 'execute')
     or has_function_privilege('anon', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ig_account_purge(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ig_data_retention()', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_ig_event(bigint)', 'execute') then
    raise exception 'FALHOU f: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B27c: rotina segue com o erro de uma conta (a conta com erro fica, as outras saem com a marca e o id interno); só os eventos do Instagram da conta saem e o índice existe; o mesmo @ reconectado e apagado de novo sem erro de unique e o evento ignorado; purge seguinte apaga o evento sem processar pelo md5; conta reconectada e com menos de 30 dias não mudam; versões e privilégios passaram (rollback proposital)';
end
$$;
