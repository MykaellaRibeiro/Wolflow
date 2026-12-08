-- BUG do Codex na B11e (B11f, 20270121120000). Antes dela: PENDENTE. Depois:
-- 0) nenhuma linha de wa_group_participants com changed_pos nulo no banco (o backfill da migration);
-- a) o cenário do Codex: a linha de a criada pelo webhook add@T10 sem posição (linha de antes da B11e) e o remove@T10
--    de a, com id maior, pendente; depois do backfill (a posição do add) o remove é processado e a fica fora, com o
--    histórico add,remove;
-- b) o backfill por caso: webhook add → o id do add; webhook remove (pessoa fora) → o id do remove; evento da
--    sincronização → o máximo; sem evento que bata (base da 1ª sincronização) → o máximo; rodar de novo não muda nada;
-- c) entrada pela foto de T (SUGGESTION do Codex, 20270117120000:467): p saiu em T-1 e está na foto de T → volta, com
--    add em T; r saiu em T (o webhook fica antes da foto no mesmo instante) → volta, com add em T; q saiu em T+1 → fica
--    fora e sem add da sincronização; c2) s saiu pela sincronização de T45 e aparece em outra foto de T45 → volta, com
--    add em T45 (a posição dela é a da foto: (T45, máximo) <= (T45, máximo));
-- d) wa_changed_pos_backfill numa versão, search_path vazio, sem execute para anon, authenticated e service_role.
-- Tudo como postgres (dono) numa transação desfeita no fim.
do $$
declare
  c_max constant bigint := 9223372036854775807;
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_wa1 uuid; v_inst text := 'mw-' || gen_random_uuid();
  v_pa text;
  v_g uuid; v_gj text;
  v_s timestamptz := now() - interval '50 minutes';
  v_add bigint; v_rem bigint; v_drem bigint; v_eadd bigint;
  v_n int;
  v_events text;
  v_left boolean;
  v_pos jsonb;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_changed_pos_backfill') then
    raise exception 'PENDENTE: backfill da posição das linhas de antes da B11e ainda não aplicado (antes da 20270121120000)';
  end if;

  -- 0) o backfill da migration não deixou linha nula
  if exists (select 1 from manywolf.wa_group_participants p where p.changed_pos is null) then
    raise exception 'FALHOU 0: linha com changed_pos nulo depois da migration';
  end if;

  -- montagem: conta conectada; G sincronizado com b, d, p, q, r, s e o próprio número (base, sem evento)
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  v_pa := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w1, 'evolution', v_inst, 'connected', v_pa, now() - interval '1 day', now() - interval '1 day')
  returning id into v_wa1;
  v_gj := v_tag || '@g.us';
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w1, v_wa1, v_gj, 'G', true) returning id into v_g;
  perform manywolf.apply_wa_group_members(v_g, v_s, jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'd@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'p@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'q@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'), jsonb_build_object('id', v_tag || 's@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);

  -- webhook de entrada ou saída de 1 pessoa, recebido em v_s + p_min minutos; devolve o id do evento
  create function pg_temp.mw_hook(p_inst text, p_gj text, p_tag text, p_action text, p_who text, p_at timestamptz)
  returns bigint language plpgsql as $f$
  declare v_id bigint;
  begin
    insert into manywolf.webhook_events (provider, event_id, payload, received_at)
    values ('evolution', p_tag || ':' || p_who || p_action || ':' || gen_random_uuid(),
      jsonb_build_object('event', 'group-participants.update', 'instance', p_inst,
        'data', jsonb_build_object('id', p_gj, 'action', p_action,
          'participants', jsonb_build_array(p_tag || p_who || '@s.whatsapp.net'))), p_at)
    returning id into v_id;
    return v_id;
  end
  $f$;

  -- a) o add@T10 de a aplicado como antes da B11e (posição nula); o remove@T10 de a, de id maior, ainda pendente
  v_add := pg_temp.mw_hook(v_inst, v_gj, v_tag, 'add', 'a', v_s + interval '10 minutes');
  perform manywolf.ingest_wa_event(v_add);
  v_rem := pg_temp.mw_hook(v_inst, v_gj, v_tag, 'remove', 'a', v_s + interval '10 minutes');
  update manywolf.wa_group_participants p set changed_pos = null
  where p.group_id = v_g and p.participant_jid = v_tag || 'a@s.whatsapp.net';

  -- b) mais linhas de antes da B11e: d saiu por webhook em T20; e entrou pela sincronização de T30 (evento sem
  -- webhook); b é base da 1ª sincronização (a foto de T30 só a confirma, sem evento); todas sem posição. A foto de T30
  -- é parcial (p_last false, ninguém sai) e não traz a, para não mexer na linha dele
  v_drem := pg_temp.mw_hook(v_inst, v_gj, v_tag, 'remove', 'd', v_s + interval '20 minutes');
  perform manywolf.ingest_wa_event(v_drem);
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '30 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'e@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'p@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'q@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), false);
  update manywolf.wa_group_participants p set changed_pos = null
  where p.group_id = v_g and p.participant_jid in (v_tag || 'b@s.whatsapp.net', v_tag || 'd@s.whatsapp.net',
    v_tag || 'e@s.whatsapp.net');

  v_n := manywolf.wa_changed_pos_backfill();
  select jsonb_object_agg(replace(p.participant_jid, v_tag, ''), p.changed_pos) into v_pos
  from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid in (v_tag || 'a@s.whatsapp.net', v_tag || 'b@s.whatsapp.net',
    v_tag || 'd@s.whatsapp.net', v_tag || 'e@s.whatsapp.net');
  if v_n <> 4 or v_pos is distinct from jsonb_build_object('a@s.whatsapp.net', v_add, 'b@s.whatsapp.net', c_max,
       'd@s.whatsapp.net', v_drem, 'e@s.whatsapp.net', c_max) then
    raise exception 'FALHOU b: % linha(s), posições %', v_n, v_pos;
  end if;
  if manywolf.wa_changed_pos_backfill() <> 0 then
    raise exception 'FALHOU b2: a 2ª chamada mudou linha';
  end if;

  -- a, continuação: o remove pendente é processado e vale (id maior que o do add no mesmo instante)
  perform manywolf.ingest_wa_event(v_rem);
  select string_agg(e.action, ',' order by e.occurred_at, coalesce(e.webhook_event_id, c_max)) into v_events
  from manywolf.wa_group_events e
  where e.group_id = v_g and e.participant_jid = v_tag || 'a@s.whatsapp.net';
  select p.left_at is not null into v_left from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid = v_tag || 'a@s.whatsapp.net';
  if v_events is distinct from 'add,remove' or v_left is distinct from true then
    raise exception 'FALHOU a: histórico de a % e fora %; esperado add,remove e fora', v_events, v_left;
  end if;

  -- c) entrada pela foto de T40: p sai em T39, r sai em T40, q sai em T41 (os 3 webhooks processados antes da foto)
  perform manywolf.ingest_wa_event(pg_temp.mw_hook(v_inst, v_gj, v_tag, 'remove', 'p', v_s + interval '39 minutes'));
  perform manywolf.ingest_wa_event(pg_temp.mw_hook(v_inst, v_gj, v_tag, 'remove', 'r', v_s + interval '40 minutes'));
  perform manywolf.ingest_wa_event(pg_temp.mw_hook(v_inst, v_gj, v_tag, 'remove', 'q', v_s + interval '41 minutes'));
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '40 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'e@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'p@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'q@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), false);
  select jsonb_object_agg(x.who, x.st) into v_pos
  from (
    select replace(p.participant_jid, v_tag, '') as who,
      (case when p.left_at is null then 'dentro' else 'fora' end) || ':' ||
      coalesce((select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                                  order by e.occurred_at, coalesce(e.webhook_event_id, c_max))
                from manywolf.wa_group_events e
                where e.group_id = v_g and e.participant_jid = p.participant_jid), '') as st
    from manywolf.wa_group_participants p
    where p.group_id = v_g and p.participant_jid in (v_tag || 'p@s.whatsapp.net', v_tag || 'q@s.whatsapp.net',
      v_tag || 'r@s.whatsapp.net')
  ) x;
  if v_pos is distinct from jsonb_build_object(
       'p@s.whatsapp.net', 'dentro:remove@39,add@40',
       'r@s.whatsapp.net', 'dentro:remove@40,add@40',
       'q@s.whatsapp.net', 'fora:remove@41') then
    raise exception 'FALHOU c: entrada pela foto %', v_pos;
  end if;

  -- c2) a foto de T45 sem s tira s (remove da sincronização em T45); outra foto do mesmo T45 com s a traz de volta
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '45 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'e@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'p@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'),
    jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  perform manywolf.apply_wa_group_members(v_g, v_s + interval '45 minutes', jsonb_build_array(
    jsonb_build_object('id', v_tag || 'b@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'e@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 'p@s.whatsapp.net'), jsonb_build_object('id', v_tag || 'r@s.whatsapp.net'),
    jsonb_build_object('id', v_tag || 's@s.whatsapp.net'), jsonb_build_object('id', v_pa || '@s.whatsapp.net')), true);
  select (case when p.left_at is null then 'dentro' else 'fora' end) || ':' ||
    coalesce((select string_agg(e.action || '@' || (extract(epoch from e.occurred_at - v_s) / 60)::int::text, ','
                                order by e.occurred_at, e.id)
              from manywolf.wa_group_events e
              where e.group_id = v_g and e.participant_jid = p.participant_jid), '')
  into v_events
  from manywolf.wa_group_participants p
  where p.group_id = v_g and p.participant_jid = v_tag || 's@s.whatsapp.net';
  if v_events is distinct from 'dentro:remove@45,add@45' then
    raise exception 'FALHOU c2: s %; esperado dentro:remove@45,add@45', v_events;
  end if;

  -- d) versões, atributos e grants
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_changed_pos_backfill') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_changed_pos_backfill'
                      and p.proconfig = array['search_path=""'] and not p.prosecdef)
     or has_function_privilege('anon', 'manywolf.wa_changed_pos_backfill()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_changed_pos_backfill()', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_changed_pos_backfill()', 'execute') then
    raise exception 'FALHOU d: versões, atributos ou grants';
  end if;

  raise exception 'OK: B11f: nenhuma linha sem posição; linha de antes criada por webhook add@T fica com o id dele e o remove@T pendente de id maior tira a pessoa (histórico add,remove); webhook remove com o id, sincronização e base com o máximo, 2ª chamada sem mudança; entrada pela foto de T: saiu em T-1 e em T volta com add, saiu em T+1 fica fora sem add; versões e grants (rollback proposital)';
end
$$;
