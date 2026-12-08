-- Pausa automática por falhas (B2, 20261224120000; 02-TRD "pausa automática com mais de 20% de falha no lote"). Sem a
-- migration: FALHOU. Depois: ao gravar o resultado de um grupo, com o disparo em sending, os últimos 10 grupos
-- concluídos (sent ou failed; unknown, skipped e canceled não contam), no mínimo 5 e failed/concluídos > 0,20, pausam o
-- disparo com failure_rate e 1 aviso no sino com o texto do motivo. Casos: 4 concluídos com 2 failed não pausa; 5 com 2
-- pausa; 10 com 2 não pausa (0,20 não passa de 0,20); 11 com 3, mas só 2 nos últimos 10, não pausa; disparo já
-- pausado ou cancelado não muda. O resultado devolvido continua o de sempre. Grupos concluídos são marcados direto na
-- tabela, com horários em ordem; o último resultado entra pela apply_wa_group_send_outcome. Nada chama a Evolution; a
-- transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_groups uuid[] := '{}';
  v_id uuid;
  v_b uuid;
  v_txt text;
  v_case record;
  v_send bigint;
  v_tok uuid;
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
  for i in 1..14 loop
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin,
      announce)
    values (v_w, v_a, v_tag || i || '@g.us', 'MW teste ' || i, true, true, false) returning id into v_id;
    v_groups := v_groups || v_id;
  end loop;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- cada caso: os grupos já concluídos (S sent, F failed, U unknown, K skipped, C canceled, do mais antigo ao mais
  -- novo), o status do disparo antes do último resultado (failed provider_error, sempre de outro grupo) e o esperado
  for v_case in
    select * from (values
      (1, 'SFS', 'sending', 'sending:-', 0),
      (2, 'SFSS', 'sending', 'paused:failure_rate', 1),
      (3, 'SSSFSSSSS', 'sending', 'sending:-', 0),
      (4, 'FSSSSFSSSS', 'sending', 'sending:-', 0),
      (5, 'SFSUUKC', 'sending', 'sending:-', 0),
      (6, 'SFSS', 'paused', 'paused:user', 0),
      (7, 'SFSS', 'canceled', 'canceled:-', 0)
    ) x(n, done, before, expected, notices)
  loop
    set local role authenticated;
    v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_groups,
      p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi', p_mention_all => false);
    reset role;
    update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() - interval '1 hour'
    where b.id = v_b;
    for i in 1..length(v_case.done) loop
      update manywolf.wa_group_broadcast_sends s
      set status = case substr(v_case.done, i, 1) when 'S' then 'sent' when 'F' then 'failed' when 'U' then 'unknown'
                     when 'K' then 'skipped' else 'canceled' end,
          error_code = case substr(v_case.done, i, 1) when 'S' then null when 'F' then 'provider_error'
                         when 'U' then 'not_confirmed' when 'K' then 'out_of_filter' else 'canceled' end,
          sent_at = case when substr(v_case.done, i, 1) = 'S' then now() - interval '30 minutes' + i * interval '1 minute' end,
          updated_at = now() - interval '30 minutes' + i * interval '1 minute'
      where s.broadcast_id = v_b and s.position = i;
    end loop;
    -- o próximo grupo saindo (reserva com token, como o claim deixa)
    v_tok := gen_random_uuid();
    update manywolf.wa_group_broadcast_sends s
    set status = 'sending', attempt_token = v_tok, sending_at = now(), updated_at = now()
    where s.broadcast_id = v_b and s.position = length(v_case.done) + 1
    returning s.id into v_send;
    if v_case.before = 'paused' then
      set local role authenticated;
      perform manywolf.pause_wa_group_broadcast(v_b);
      reset role;
    elsif v_case.before = 'canceled' then
      set local role authenticated;
      perform manywolf.cancel_wa_group_broadcast(v_b);
      reset role;
    end if;
    v_txt := manywolf.apply_wa_group_send_outcome(v_send, v_tok, 'failed', null, 'provider_error', 'teste');
    if v_txt <> 'failed'
       or (select b.status || ':' || coalesce(b.pause_reason, '-') from manywolf.wa_group_broadcasts b where b.id = v_b)
          <> v_case.expected
       or (select count(*) from manywolf.notifications n
           where n.workspace_id = v_w and n.kind = 'wa_group_broadcast_paused') <> v_case.notices then
      raise exception 'FALHOU %: concluídos % + F com o disparo em %: %, avisos %, resultado %', v_case.n, v_case.done,
        v_case.before,
        (select b.status || ':' || coalesce(b.pause_reason, '-') from manywolf.wa_group_broadcasts b where b.id = v_b),
        (select count(*) from manywolf.notifications n
         where n.workspace_id = v_w and n.kind = 'wa_group_broadcast_paused'), v_txt;
    end if;
    -- cada caso começa sem aviso e sem disparo vivo (o limite de 20 vivos por workspace)
    delete from manywolf.notifications n where n.workspace_id = v_w;
    update manywolf.wa_group_broadcasts b
    set status = 'canceled', pause_reason = null, canceled_at = now(), finished_at = now()
    where b.id = v_b and b.status <> 'canceled';
  end loop;

  -- 8) texto do aviso da pausa por falhas e o motivo na lista do check
  set local role authenticated;
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => v_groups,
    p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi', p_mention_all => false);
  reset role;
  update manywolf.wa_group_broadcasts b set status = 'sending' where b.id = v_b;
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'failure_rate' where b.id = v_b;
  if (select count(*) from manywolf.notifications n
      where n.workspace_id = v_w and n.kind = 'wa_group_broadcast_paused' and n.user_id is null
        and n.body like 'O disparo em grupo de % foi pausado porque mais de 20% dos grupos falharam. Confira o número antes de retomar.') <> 1 then
    raise exception 'FALHOU 8: texto do aviso da pausa por falhas';
  end if;

  -- 9) uma versão da apply_wa_group_send_outcome e da wa_group_broadcast_paused_notify, security definer, search_path
  -- vazio; a apply só para service_role; a do aviso para ninguém
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('apply_wa_group_send_outcome', 'wa_group_broadcast_paused_notify')) <> 2
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('apply_wa_group_send_outcome', 'wa_group_broadcast_paused_notify')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('service_role',
       'manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)', 'execute')
     or has_function_privilege('authenticated',
       'manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.apply_wa_group_send_outcome(bigint, uuid, text, text, text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_group_broadcast_paused_notify()', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_broadcast_paused_notify()', 'execute') then
    raise exception 'FALHOU 9: versões, definer, search_path ou grants';
  end if;

  raise exception 'OK: B2: pausa por falhas nos últimos 10 grupos concluídos (mínimo 5, mais de 20%%): 4 com 2 não pausa, 5 com 2 pausa com failure_rate e 1 aviso, 10 com 2 não pausa, 11 com 3 e 2 nos últimos 10 não pausa, unknown, skipped e canceled não contam, pausado e cancelado não mudam; texto do aviso; uma versão de cada, security definer, search_path vazio e grants (rollback proposital)';
end
$$;
