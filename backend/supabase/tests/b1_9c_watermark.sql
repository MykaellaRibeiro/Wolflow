do $$
declare
  v_ig text;
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_c text;
  v_c2 text;
  v_c3 text;
  v_t bigint := (extract(epoch from now()) * 1000)::bigint;
  v_r jsonb;
  v_s text;
begin
  select a.ig_user_id into v_ig from manywolf.ig_accounts a order by a.connected_at limit 1;
  if v_ig is null then raise exception 'FALHOU: nenhuma ig_account para o teste'; end if;
  v_c := v_tag || '_contato';
  v_c2 := v_tag || '_contato2';
  v_c3 := v_tag || '_contato3';

  create function pg_temp.mw_ev(p_event_id text, p_entry text, p_event jsonb) returns jsonb
  language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', p_event_id, jsonb_build_object('entry_id', p_entry, 'entry_time', null, 'event', p_event))
    returning id into v_id;
    return manywolf.ingest_ig_event(v_id);
  end $f$;

  create function pg_temp.mw_status(p_mid text) returns text language sql as $f$
    select status from manywolf.messages where provider = 'instagram' and provider_message_id = p_mid
  $f$;

  create function pg_temp.mw_pend(p_tag text) returns int language sql as $f$
    select count(*)::int from manywolf.pending_message_states where provider_message_id like p_tag || '%'
  $f$;

  -- watermark gravado na conversa do contato (null se a conversa não existe)
  create function pg_temp.mw_wm(p_external_id text) returns timestamptz language sql as $f$
    select c.last_read_watermark
    from manywolf.contact_channels cc
    join manywolf.conversations c on c.contact_id = cc.contact_id and c.workspace_id = cc.workspace_id
    where cc.channel = 'instagram' and cc.external_id = p_external_id
  $f$;

  create function pg_temp.mw_eco(p_ig text, p_contact text, p_mid text, p_ts bigint) returns jsonb
  language sql as $f$
    select pg_temp.mw_ev('message:' || p_ig || ':' || p_mid, p_ig, jsonb_build_object(
      'sender', jsonb_build_object('id', p_ig), 'recipient', jsonb_build_object('id', p_contact), 'timestamp', p_ts,
      'message', jsonb_build_object('mid', p_mid, 'text', 'eco', 'is_echo', true)))
  $f$;

  create function pg_temp.mw_wmev(p_ig text, p_contact text, p_wm bigint) returns jsonb
  language sql as $f$
    select pg_temp.mw_ev('seen:' || p_ig || ':' || p_contact || ':' || p_wm, p_ig, jsonb_build_object(
      'sender', jsonb_build_object('id', p_contact), 'recipient', jsonb_build_object('id', p_ig), 'timestamp', p_wm,
      'read', jsonb_build_object('watermark', p_wm)))
  $f$;

  -- casos do B1.9b --------------------------------------------------------

  -- 1. deleted antes da mensagem: a mensagem nasce deleted
  v_r := pg_temp.mw_ev('message_deleted:' || v_ig || ':' || v_tag || '_m1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'message', jsonb_build_object('mid', v_tag || '_m1', 'is_deleted', true)));
  if v_r->>'reason' is distinct from 'state_pending' then raise exception 'FALHOU 1 deleted: %', v_r; end if;
  v_r := pg_temp.mw_ev('message:' || v_ig || ':' || v_tag || '_m1', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'message', jsonb_build_object('mid', v_tag || '_m1', 'text', 'teste')));
  if v_r->>'result' is distinct from 'processed' then raise exception 'FALHOU 1 message: %', v_r; end if;
  v_s := pg_temp.mw_status(v_tag || '_m1');
  if v_s is distinct from 'deleted' then raise exception 'FALHOU 1: status %', v_s; end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 1: pendente sobrou'; end if;

  -- 2. read antes do eco outbound: nasce read
  v_r := pg_temp.mw_ev('seen:' || v_ig || ':' || v_c || ':' || v_tag || '_m2', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'read', jsonb_build_object('mid', v_tag || '_m2')));
  if v_r->>'reason' is distinct from 'state_pending' then raise exception 'FALHOU 2 read: %', v_r; end if;
  v_r := pg_temp.mw_eco(v_ig, v_c, v_tag || '_m2', v_t);
  if v_r->>'result' is distinct from 'processed' then raise exception 'FALHOU 2 eco: %', v_r; end if;
  v_s := pg_temp.mw_status(v_tag || '_m2');
  if v_s is distinct from 'read' then raise exception 'FALHOU 2: status %', v_s; end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 2: pendente sobrou'; end if;

  -- 3a. mensagem existe, deleted, depois read: continua deleted e read não vira pendente
  perform pg_temp.mw_eco(v_ig, v_c, v_tag || '_m3', v_t);
  perform pg_temp.mw_ev('message_deleted:' || v_ig || ':' || v_tag || '_m3', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'message', jsonb_build_object('mid', v_tag || '_m3', 'is_deleted', true)));
  v_r := pg_temp.mw_ev('seen:' || v_ig || ':' || v_c || ':' || v_tag || '_m3', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'read', jsonb_build_object('mid', v_tag || '_m3')));
  if v_r->>'reason' is not null then raise exception 'FALHOU 3a read: %', v_r; end if;
  v_s := pg_temp.mw_status(v_tag || '_m3');
  if v_s is distinct from 'deleted' then raise exception 'FALHOU 3a: status %', v_s; end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 3a: pendente sobrou'; end if;

  -- 3b. deleted e read pendentes antes do eco: nasce deleted
  perform pg_temp.mw_ev('message_deleted:' || v_ig || ':' || v_tag || '_m4', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'message', jsonb_build_object('mid', v_tag || '_m4', 'is_deleted', true)));
  perform pg_temp.mw_ev('seen:' || v_ig || ':' || v_c || ':' || v_tag || '_m4', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'read', jsonb_build_object('mid', v_tag || '_m4')));
  if pg_temp.mw_pend(v_tag) <> 2 then raise exception 'FALHOU 3b: esperava 2 pendentes'; end if;
  perform pg_temp.mw_eco(v_ig, v_c, v_tag || '_m4', v_t);
  v_s := pg_temp.mw_status(v_tag || '_m4');
  if v_s is distinct from 'deleted' then raise exception 'FALHOU 3b: status %', v_s; end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 3b: pendente sobrou'; end if;

  -- 4. watermark: só as outbound até o horário viram read
  perform pg_temp.mw_eco(v_ig, v_c, v_tag || '_m5', v_t - 60000);
  perform pg_temp.mw_eco(v_ig, v_c, v_tag || '_m6', v_t - 30000);
  perform pg_temp.mw_eco(v_ig, v_c, v_tag || '_m7', v_t + 60000);
  v_r := pg_temp.mw_wmev(v_ig, v_c, v_t);
  if v_r->>'result' is distinct from 'processed' or v_r->>'reason' is not null then
    raise exception 'FALHOU 4 watermark: %', v_r;
  end if;
  if pg_temp.mw_status(v_tag || '_m5') is distinct from 'read' then raise exception 'FALHOU 4: m5 %', pg_temp.mw_status(v_tag || '_m5'); end if;
  if pg_temp.mw_status(v_tag || '_m6') is distinct from 'read' then raise exception 'FALHOU 4: m6 %', pg_temp.mw_status(v_tag || '_m6'); end if;
  if pg_temp.mw_status(v_tag || '_m7') is distinct from 'sent' then raise exception 'FALHOU 4: m7 %', pg_temp.mw_status(v_tag || '_m7'); end if;
  if pg_temp.mw_status(v_tag || '_m4') is distinct from 'deleted' then raise exception 'FALHOU 4: m4 deixou de ser deleted'; end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 4: pendente sobrou'; end if;

  -- 4b (ajustado no B1.9c). watermark de contato sem conversa: cria contato e conversa e grava o watermark
  if pg_temp.mw_wm(v_c3) is not null then raise exception 'FALHOU 4b: conversa já existia'; end if;
  v_r := pg_temp.mw_wmev(v_ig, v_c3, v_t);
  if v_r->>'result' is distinct from 'processed' or v_r->>'reason' is not null then
    raise exception 'FALHOU 4b: %', v_r;
  end if;
  if pg_temp.mw_wm(v_c3) is distinct from to_timestamp(v_t::numeric / 1000) then
    raise exception 'FALHOU 4b: watermark %', pg_temp.mw_wm(v_c3);
  end if;

  -- casos do B1.9c (contato próprio, conversa sem watermark anterior) ----

  -- 5. watermark antes do eco: eco até o horário nasce read, depois do horário nasce sent
  v_r := pg_temp.mw_wmev(v_ig, v_c2, v_t);
  if v_r->>'result' is distinct from 'processed' or v_r->>'reason' is not null then
    raise exception 'FALHOU 5 watermark: %', v_r;
  end if;
  perform pg_temp.mw_eco(v_ig, v_c2, v_tag || '_m8', v_t - 10000);
  perform pg_temp.mw_eco(v_ig, v_c2, v_tag || '_m9', v_t + 10000);
  if pg_temp.mw_status(v_tag || '_m8') is distinct from 'read' then raise exception 'FALHOU 5: m8 %', pg_temp.mw_status(v_tag || '_m8'); end if;
  if pg_temp.mw_status(v_tag || '_m9') is distinct from 'sent' then raise exception 'FALHOU 5: m9 %', pg_temp.mw_status(v_tag || '_m9'); end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 5: pendente sobrou'; end if;

  -- 6. watermark antes de eco deleted: continua deleted
  perform pg_temp.mw_ev('message_deleted:' || v_ig || ':' || v_tag || '_m10', v_ig, jsonb_build_object(
    'sender', jsonb_build_object('id', v_c2), 'recipient', jsonb_build_object('id', v_ig), 'timestamp', v_t,
    'message', jsonb_build_object('mid', v_tag || '_m10', 'is_deleted', true)));
  perform pg_temp.mw_eco(v_ig, v_c2, v_tag || '_m10', v_t - 5000);
  if pg_temp.mw_status(v_tag || '_m10') is distinct from 'deleted' then raise exception 'FALHOU 6: m10 %', pg_temp.mw_status(v_tag || '_m10'); end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 6: pendente sobrou'; end if;

  -- 7. watermark menor que o atual não reduz
  v_r := pg_temp.mw_wmev(v_ig, v_c2, v_t - 100000);
  if v_r->>'result' is distinct from 'processed' then raise exception 'FALHOU 7 watermark: %', v_r; end if;
  if pg_temp.mw_wm(v_c2) is distinct from to_timestamp(v_t::numeric / 1000) then
    raise exception 'FALHOU 7: watermark reduziu para %', pg_temp.mw_wm(v_c2);
  end if;
  perform pg_temp.mw_eco(v_ig, v_c2, v_tag || '_m11', v_t - 50000);
  if pg_temp.mw_status(v_tag || '_m11') is distinct from 'read' then raise exception 'FALHOU 7: m11 %', pg_temp.mw_status(v_tag || '_m11'); end if;
  if pg_temp.mw_pend(v_tag) <> 0 then raise exception 'FALHOU 7: pendente sobrou'; end if;

  raise exception 'OK: casos 1, 2, 3a, 3b, 4, 4b, 5, 6 e 7 passaram (rollback proposital)';
end
$$;
