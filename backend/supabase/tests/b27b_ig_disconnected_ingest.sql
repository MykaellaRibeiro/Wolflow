-- Conta desconectada para de gravar e purge completo (B27b, 20270160120000). Antes dela: PENDENTE. Depois, com a
-- conta D (desconectada) e a E (conectada) no mesmo workspace:
-- a) ingest_ig_event de D (comentário, mensagem e um evento já processado que volta no retry): ignored com o motivo
--    account_disconnected, a linha do evento sai e nada é gravado (contato, comentário, mensagem); o comentário de E é
--    processado;
-- b) ig_account_purge de D: os posts de D saem (os de E ficam), username, nome e foto ficam nulos, o ig_user_id vira
--    'purged:' || md5 do id e webhook_subscribed false; 2ª chamada não muda a marca; a linha de D e o gatilho que
--    aponta para ela ficam;
-- c) depois do purge, evento com o id antigo de D é ignorado e apagado; reconectar com o id antigo cria uma conta nova
--    (outro id, connected) e o evento seguinte é processado nela;
-- d) uma versão de cada, atributos e privilégios de antes.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid; v_d uuid; v_e uuid; v_new uuid; v_f uuid; v_v uuid; v_t uuid;
  v_ev bigint;
  v_res jsonb;
  v_r1 jsonb;
  v_case record;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'ingest_ig_event' and p.prosrc like '%B27b%') then
    raise exception 'PENDENTE: conta desconectada parando de gravar ainda não aplicada (antes da 20270160120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  select s.ig_account_id into v_d from manywolf.save_ig_connection(v_w, v_tag || '_gd', 'conta_d', 'D', 'https://exemplo.com/d.jpg',
    'BUSINESS', 'token-d', now() + interval '50 days') s;
  select s.ig_account_id into v_e from manywolf.save_ig_connection(v_w, v_tag || '_ge', 'conta_e', 'E', null, 'BUSINESS',
    'token-e', now() + interval '50 days') s;
  -- D com a assinatura do webhook ligada (como a Edge deixa depois do OAuth) e desconectada há 31 dias (B27c,
  -- 20270164120000: o purge só apaga conta desconectada há 30 dias ou mais)
  update manywolf.ig_accounts set status = 'disconnected', disconnected_at = now() - interval '31 days',
    webhook_subscribed = true
  where id = v_d;
  insert into manywolf.flows (workspace_id, name, status) values (v_w, 'fluxo b27b', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w, v_f, 1,
    jsonb_build_object('schema_version', 1, 'nodes', jsonb_build_array(), 'edges', jsonb_build_array()))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, active)
  values (v_w, v_f, v_v, 'ig_comment', v_d, true) returning id into v_t;

  -- eventos como o mw-ig-webhook grava (comentário: entry_time em segundos; mensagem: timestamp em ms)
  create function pg_temp.mw_comment(p_entry text, p_id text, p_from text, p_status text default 'pending')
  returns bigint language sql as $f$
    insert into manywolf.webhook_events (provider, event_id, payload, status)
    values ('instagram', 'comment:' || p_id, jsonb_build_object('entry_id', p_entry,
      'entry_time', extract(epoch from now())::bigint, 'event', jsonb_build_object('field', 'comments', 'value',
        jsonb_build_object('id', p_id, 'text', 'quero', 'from', jsonb_build_object('id', p_from, 'username', p_from),
          'media', jsonb_build_object('id', p_id || '_post')))), p_status)
    returning id;
  $f$;
  create function pg_temp.mw_message(p_entry text, p_mid text, p_from text) returns bigint language sql as $f$
    insert into manywolf.webhook_events (provider, event_id, payload, status)
    values ('instagram', 'message:' || p_mid, jsonb_build_object('entry_id', p_entry, 'event', jsonb_build_object(
      'sender', jsonb_build_object('id', p_from), 'recipient', jsonb_build_object('id', p_entry),
      'timestamp', (extract(epoch from now()) * 1000)::bigint,
      'message', jsonb_build_object('mid', p_mid, 'text', 'oi'))), 'pending')
    returning id;
  $f$;
  -- nada gravado do contato p_from nem dos ids do evento
  create function pg_temp.mw_nothing(p_w uuid, p_from text, p_ids text[]) returns boolean language sql as $f$
    select not exists (select 1 from manywolf.contact_channels cc where cc.workspace_id = p_w and cc.external_id = p_from)
       and not exists (select 1 from manywolf.ig_comments ic where ic.comment_id = any (p_ids))
       and not exists (select 1 from manywolf.messages m where m.provider_message_id = any (p_ids))
       and not exists (select 1 from manywolf.webhook_events e where e.provider = 'instagram'
                       and split_part(e.event_id, ':', 2) = any (p_ids));
  $f$;

  -- a) D desconectada: comentário, mensagem e evento já processado que volta
  for v_case in select * from (values ('comentário'), ('mensagem'), ('já processado')) c(nome) loop
    v_ev := case v_case.nome
      when 'comentário' then pg_temp.mw_comment(v_tag || '_gd', v_tag || '_c1', v_tag || '_s1')
      when 'mensagem' then pg_temp.mw_message(v_tag || '_gd', v_tag || '_m1', v_tag || '_s1')
      else pg_temp.mw_comment(v_tag || '_gd', v_tag || '_c2', v_tag || '_s1', 'processed') end;
    v_res := manywolf.ingest_ig_event(v_ev);
    if v_res is distinct from '{"result": "ignored", "reason": "account_disconnected"}'::jsonb
       or exists (select 1 from manywolf.webhook_events e where e.id = v_ev) then
      raise exception 'FALHOU a: % de D deu %', v_case.nome, v_res;
    end if;
  end loop;
  if not pg_temp.mw_nothing(v_w, v_tag || '_s1', array[v_tag || '_c1', v_tag || '_m1', v_tag || '_c2']) then
    raise exception 'FALHOU a: a conta desconectada gravou';
  end if;
  -- E conectada: processado
  v_ev := pg_temp.mw_comment(v_tag || '_ge', v_tag || '_c3', v_tag || '_s2');
  v_res := manywolf.ingest_ig_event(v_ev);
  if v_res ->> 'result' is distinct from 'processed' or v_res ->> 'event_kind' is distinct from 'comment'
     or (select ic.ig_account_id from manywolf.ig_comments ic where ic.comment_id = v_tag || '_c3') is distinct from v_e
     or (select e.status from manywolf.webhook_events e where e.id = v_ev) is distinct from 'processed' then
    raise exception 'FALHOU a: comentário de E deu %', v_res;
  end if;

  -- b) purge de D: posts e perfil
  insert into manywolf.ig_media (workspace_id, ig_account_id, media_id, caption, permalink, synced_at)
  values (v_w, v_d, v_tag || '_pd1', 'legenda', 'https://exemplo.com/p/1', now()),
         (v_w, v_d, v_tag || '_pd2', 'legenda', 'https://exemplo.com/p/2', now()),
         (v_w, v_e, v_tag || '_pe1', 'legenda', 'https://exemplo.com/p/3', now());
  v_r1 := manywolf.ig_account_purge(v_d);
  perform manywolf.ig_account_purge(v_d);
  if (v_r1 ->> 'posts')::int is distinct from 2
     or (select count(*) from manywolf.ig_media m where m.ig_account_id = v_d) <> 0
     or (select count(*) from manywolf.ig_media m where m.ig_account_id = v_e) <> 1
     or (select jsonb_build_array(a.workspace_id, a.status, a.ig_user_id, a.username, a.name, a.profile_picture_url,
                                  a.webhook_subscribed, a.vault_secret_id)
         from manywolf.ig_accounts a where a.id = v_d)
        not in (jsonb_build_array(v_w, 'disconnected', 'purged:' || md5(v_tag || '_gd'), null, null, null, false, null),
                -- B27c (20270164120000): a marca termina com o id interno
                jsonb_build_array(v_w, 'disconnected', 'purged:' || md5(v_tag || '_gd') || ':' || v_d, null, null, null,
                                  false, null))
     or not exists (select 1 from manywolf.flow_triggers t where t.id = v_t and t.ig_account_id = v_d)
     or (select a.username from manywolf.ig_accounts a where a.id = v_e) is distinct from 'conta_e' then
    raise exception 'FALHOU b: purge deu % e %', v_r1,
      (select to_jsonb(a) - 'vault_secret_id' from manywolf.ig_accounts a where a.id = v_d);
  end if;

  -- c) depois do purge: o id antigo é ignorado e apagado; reconectar cria conta nova e o evento é processado nela
  v_ev := pg_temp.mw_comment(v_tag || '_gd', v_tag || '_c4', v_tag || '_s1');
  v_res := manywolf.ingest_ig_event(v_ev);
  if v_res is distinct from '{"result": "ignored", "reason": "account_disconnected"}'::jsonb
     or not pg_temp.mw_nothing(v_w, v_tag || '_s1', array[v_tag || '_c4']) then
    raise exception 'FALHOU c: evento da conta apagada deu %', v_res;
  end if;
  select s.ig_account_id into v_new from manywolf.save_ig_connection(v_w, v_tag || '_gd', 'conta_d', 'D', null,
    'BUSINESS', 'token-d2', now() + interval '50 days') s;
  if v_new is null or v_new = v_d
     or (select a.status from manywolf.ig_accounts a where a.id = v_new) is distinct from 'connected'
     or (select a.ig_user_id from manywolf.ig_accounts a where a.id = v_d)
        not in ('purged:' || md5(v_tag || '_gd'), 'purged:' || md5(v_tag || '_gd') || ':' || v_d) then
    raise exception 'FALHOU c: reconectar deu % (antiga %)', v_new, v_d;
  end if;
  v_ev := pg_temp.mw_comment(v_tag || '_gd', v_tag || '_c5', v_tag || '_s1');
  v_res := manywolf.ingest_ig_event(v_ev);
  if v_res ->> 'result' is distinct from 'processed'
     or (select ic.ig_account_id from manywolf.ig_comments ic where ic.comment_id = v_tag || '_c5') is distinct from v_new then
    raise exception 'FALHOU c: evento da conta nova deu %', v_res;
  end if;

  -- d) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'ig_account_purge') and p.prosecdef
        and p.proconfig = array['search_path=""']) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('ingest_ig_event', 'ig_account_purge')) <> 2
     or has_function_privilege('authenticated', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ingest_ig_event(bigint)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.ig_account_purge(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.ig_account_purge(uuid)', 'execute') then
    raise exception 'FALHOU d: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B27b: conta desconectada (comentário, mensagem e já processado) ignorada sem gravar e sem o evento bruto, conectada processada; purge com posts, perfil e marca (2ª igual), linha e gatilho ficam; id antigo ignorado depois do purge, reconectar cria conta nova e processa; versões e privilégios passaram (rollback proposital)';
end
$$;
