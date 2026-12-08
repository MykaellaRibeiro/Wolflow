-- Correções da conferência da B40 (B42c, 20270181120000). Antes dela: PENDENTE. Depois:
-- a) W102: empresa arquivada há 1 h dá 22023 com hint arquivada_ha_pouco; a 4ª empresa nas 24 h da mesma pessoa dá
--    22023 com hint limite_exclusoes; pedir de novo uma que já está na fila passa (devolve o mesmo registro);
-- b) W101 e W100b: um relatório do cliente criado pela wa_client_report_create (B22b) e a conta do Instagram com token
--    na empresa apagada: o passo instagram recusa sem o instagram_meta; workspace_deletion_ig_tokens dá o token; depois
--    do instagram_meta o token sai; o finish apaga o relatório e o nome público dele (links_resultados 1) e o segredo
--    de nome fora de mw_ fica (W103);
-- c) W103: o workspace do mw_wolf_workspace_id (se existir no Vault) é protegido mesmo sem a autorização de raiz;
-- d) W100a: desconectar deixa a conta disconnected com o token no Vault, põe 1 job ig_unsubscribe na fila (repetir não
--    põe outro) e a get_ig_token não devolve o token; ig_unsubscribe_target dá o token; ig_unsubscribe_finish apaga com
--    o motivo e webhook_subscribed false, e a 2ª vez não muda nada; conta reconectada: target nulo e finish sem efeito;
--    claim_jobs pega o ig_unsubscribe de empresa arquivada;
-- e) rede de segurança da ig_data_retention: token de conta disconnected há 2 dias sem job sai ('prazo'); com job
--    pendente fica; há 8 dias com job sai; evento do Instagram sem dono com 31 dias sai; com 29 dias e o de conta que
--    existe ficam;
-- g) W105: 3 códigos travados bloqueiam a pessoa e tiram as memberships da equipe dela (cada uma no registro, sem quem
--    fez); a direta fica; desbloqueada, continua sem elas até entrar de novo pelo seletor (workspace_enter);
-- f) catálogo: as 3 novas só service_role, 1 versão, SECURITY DEFINER e search_path vazio; as colunas novas de
--    ig_accounts fora do alcance de authenticated.
-- Usa 2 usuários @wolfgestao.com que já existem em auth.users; tudo é desfeito no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  u_s uuid; e_s text; u_b uuid; e_b text; w_x uuid; w_y uuid;
  w_del uuid; w_new uuid; w_l1 uuid; w_l2 uuid; w_l3 uuid; w_ig uuid; w_arch uuid; w_wolf uuid;
  v_wa uuid; v_g uuid; v_ig uuid; v_sec uuid; v_sec_x uuid; v_src uuid;
  v_a uuid; v_a_sec uuid; v_p uuid; v_q uuid; v_r8 uuid;
  v_r jsonb; v_c jsonb; v_id uuid; v_tok uuid; v_job bigint;
  v_e text; v_m text; v_h text; v_b boolean; v_n int;
begin
  if to_regprocedure('manywolf.ig_unsubscribe_target(uuid, uuid)') is null then
    raise exception 'PENDENTE: correções da conferência da B40 ainda não aplicadas (antes da 20270181120000)';
  end if;
  select u.id, lower(btrim(u.email)) into u_s, e_s from auth.users u where manywolf.wolf_staff_email_ok(u.email)
  order by u.created_at, u.id limit 1;
  if u_s is null then
    raise exception 'FALHOU: precisa de 1 usuário @wolfgestao.com em auth.users';
  end if;
  insert into manywolf.wolf_staff as s (user_id, email, verified_at) values (u_s, e_s, now())
  on conflict (user_id) do update set email = excluded.email, verified_at = now(), blocked_at = null;
  -- os pedidos de verdade desta pessoa não entram na conta das 24 h deste teste
  update manywolf.workspace_deletions d set requested_at = now() - interval '2 days' where d.requested_by = u_s;
  perform set_config('request.jwt.claims', json_build_object('sub', u_s, 'role', 'authenticated')::text, true);

  -- montagem: a empresa que vai ser apagada, ainda ativa, com grupo, relatório do cliente, Instagram e segredos
  insert into manywolf.workspaces (name) values (v_tag || ' Apagar') returning id into w_del;
  insert into manywolf.memberships (workspace_id, user_id, role) values (w_del, u_s, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (w_del, 'evolution', 'mw-' || v_tag, 'connected', '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0'),
    now(), now()) returning id into v_wa;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (w_del, v_wa, v_tag || '@g.us', 'G', true) returning id into v_g;
  set local role authenticated;
  v_r := manywolf.wa_client_report_create(w_del, array[v_g], '{}'::uuid[], current_date - 7, current_date, 30);
  reset role;
  if v_r ->> 'caminho' is null
     or (select count(*) from manywolf.wa_results_links k where k.workspace_id = w_del and k.kind = 'report') <> 1 then
    raise exception 'FALHOU b0: relatório da B22b não criado: %', v_r - 'token';
  end if;
  v_sec := vault.create_secret('tk-' || v_tag, 'mw_ig_token_' || v_tag, '');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, vault_secret_id)
  values (w_del, v_tag || '_ig', 'connected', v_sec) returning id into v_ig;
  -- um segredo de nome fora de mw_ ligado por engano: a limpeza não o apaga (W103)
  v_sec_x := vault.create_secret('x', 'wolfos_' || v_tag, '');
  insert into manywolf.sales_sources (workspace_id, name, secret_vault_id) values (w_del, 'Loja', v_sec_x)
  returning id into v_src;
  update manywolf.workspaces w set archived_at = now() - interval '25 hours' where w.id = w_del;

  -- a) W102
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Nova', now() - interval '1 hour')
  returning id into w_new;
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' L1', now() - interval '25 hours') returning id into w_l1;
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' L2', now() - interval '25 hours') returning id into w_l2;
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' L3', now() - interval '25 hours') returning id into w_l3;
  set local role authenticated;
  begin
    perform manywolf.workspace_delete_request(w_new, v_tag || ' Nova');
  exception when others then get stacked diagnostics v_e = returned_sqlstate, v_m = message_text, v_h = pg_exception_hint;
  end;
  if v_e is distinct from '22023' or v_h is distinct from 'arquivada_ha_pouco'
     or v_m is distinct from 'A empresa precisa estar arquivada há pelo menos 24 horas para ser apagada.' then
    raise exception 'FALHOU a1: % % %', v_e, v_h, v_m;
  end if;
  v_r := manywolf.workspace_delete_request(w_del, v_tag || ' Apagar');
  v_id := (v_r ->> 'id')::uuid;
  perform manywolf.workspace_delete_request(w_l1, v_tag || ' L1');
  perform manywolf.workspace_delete_request(w_l2, v_tag || ' L2');
  v_e := null; v_h := null;
  begin
    perform manywolf.workspace_delete_request(w_l3, v_tag || ' L3');
  exception when others then get stacked diagnostics v_e = returned_sqlstate, v_m = message_text, v_h = pg_exception_hint;
  end;
  if v_e is distinct from '22023' or v_h is distinct from 'limite_exclusoes'
     or v_m is distinct from 'Você já pediu 3 exclusões nas últimas 24 horas. Tente de novo mais tarde.' then
    raise exception 'FALHOU a2: % % %', v_e, v_h, v_m;
  end if;
  if (manywolf.workspace_delete_request(w_l1, v_tag || ' L1') ->> 'workspace_id')::uuid <> w_l1 then
    raise exception 'FALHOU a3: pedir de novo a mesma empresa foi recusado';
  end if;
  reset role;
  if exists (select 1 from manywolf.workspace_deletions d where d.workspace_id in (w_new, w_l3))
     or (select w.delete_requested_at from manywolf.workspaces w where w.id = w_l3) is not null then
    raise exception 'FALHOU a4: a recusa marcou a empresa';
  end if;

  -- b) W100b, W101 e W103 na exclusão
  update manywolf.workspace_deletions d set next_run_at = '-infinity' where d.id = v_id;
  v_c := manywolf.workspace_deletion_claim();
  v_tok := (v_c ->> 'token')::uuid;
  if (v_c ->> 'id')::uuid is distinct from v_id then raise exception 'FALHOU b1: outra empresa na vez'; end if;
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'whatsapp', '{"numeros": 1}');
  v_e := null;
  begin
    perform manywolf.workspace_deletion_instagram(v_id, v_tok);
  exception when others then get stacked diagnostics v_e = returned_sqlstate, v_m = message_text;
  end;
  if v_e is distinct from '22023' or v_m not like '%assinatura no Meta%'
     or not exists (select 1 from vault.secrets s where s.id = v_sec) then
    raise exception 'FALHOU b2: o token saiu antes da assinatura: % %', v_e, v_m;
  end if;
  v_r := manywolf.workspace_deletion_ig_tokens(v_id, v_tok);
  if v_r is distinct from jsonb_build_array(jsonb_build_object('id', v_ig, 'token', 'tk-' || v_tag)) then
    raise exception 'FALHOU b3: tokens da vez: %', jsonb_array_length(v_r);
  end if;
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'instagram_meta', '{"contas": 1, "canceladas": 1}');
  v_r := manywolf.workspace_deletion_instagram(v_id, v_tok);
  if (v_r ->> 'tokens')::int <> 1 or exists (select 1 from vault.secrets s where s.id = v_sec) then
    raise exception 'FALHOU b4: o token não saiu depois da assinatura: %', v_r;
  end if;
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'email', '{"dominios": 0}');
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'storage', '{"arquivos": 0}');
  v_r := manywolf.workspace_deletion_finish(v_id, v_tok);
  if (v_r ->> 'workspace')::int <> 1 or (v_r ->> 'links_resultados')::int <> 1 or (v_r ->> 'segredos')::int <> 0
     or exists (select 1 from manywolf.wa_results_links k where k.workspace_id = w_del)
     or exists (select 1 from manywolf.public_links l where l.workspace_id = w_del)
     or not exists (select 1 from vault.secrets s where s.id = v_sec_x) then
    raise exception 'FALHOU b5: %', v_r;
  end if;

  -- c) W103: o workspace da Wolf do Vault
  select btrim(s.decrypted_secret)::uuid into w_wolf from vault.decrypted_secrets s where s.name = 'mw_wolf_workspace_id';
  if w_wolf is not null then
    delete from manywolf.email_domain_root_grants g where g.workspace_id = w_wolf;
    if not manywolf.workspace_delete_protected(w_wolf) then
      raise exception 'FALHOU c1: o workspace da Wolf do Vault não está protegido';
    end if;
  end if;
  if manywolf.workspace_delete_protected(w_l2) then raise exception 'FALHOU c2: empresa comum protegida'; end if;

  -- d) W100a: desconectar
  insert into manywolf.workspaces (name) values (v_tag || ' IG') returning id into w_ig;
  insert into manywolf.memberships (workspace_id, user_id, role) values (w_ig, u_s, 'admin');
  select s.ig_account_id into v_a from manywolf.save_ig_connection(w_ig, v_tag || '_ga', 'conta_a', 'A', null,
    'BUSINESS', 'token-a', now() + interval '50 days') s;
  update manywolf.ig_accounts a set webhook_subscribed = true where a.id = v_a;
  select a.vault_secret_id into v_a_sec from manywolf.ig_accounts a where a.id = v_a;
  set local role authenticated;
  perform manywolf.disconnect_ig_account(v_a);
  perform manywolf.disconnect_ig_account(v_a);
  reset role;
  if (select jsonb_build_array(a.status, a.vault_secret_id, a.meta_unsubscribe_result) from manywolf.ig_accounts a
      where a.id = v_a) is distinct from jsonb_build_array('disconnected', v_a_sec, null)
     or not exists (select 1 from vault.secrets s where s.id = v_a_sec)
     or (select count(*) from manywolf.jobs j where j.kind = 'ig_unsubscribe' and j.workspace_id = w_ig
         and j.payload = jsonb_build_object('ig_account_id', v_a) and j.status = 'pending') <> 1
     or manywolf.get_ig_token(v_a) is not null then
    raise exception 'FALHOU d1: desconectar';
  end if;
  v_r := manywolf.ig_unsubscribe_target(v_a, w_ig);
  if v_r is distinct from jsonb_build_object('token', 'token-a', 'secret_id', v_a_sec)
     or manywolf.ig_unsubscribe_target(v_a, w_del) is not null then
    raise exception 'FALHOU d2: target';
  end if;
  v_b := manywolf.ig_unsubscribe_finish(v_a, w_ig, v_a_sec, 'cancelada');
  if not v_b or manywolf.ig_unsubscribe_finish(v_a, w_ig, v_a_sec, 'cancelada')
     or exists (select 1 from vault.secrets s where s.id = v_a_sec)
     or (select jsonb_build_array(a.vault_secret_id, a.meta_unsubscribe_result, a.meta_unsubscribe_at is not null,
           a.webhook_subscribed) from manywolf.ig_accounts a where a.id = v_a)
        is distinct from jsonb_build_array(null, 'cancelada', true, false) then
    raise exception 'FALHOU d3: finish deu %, conta %', v_b,
      (select jsonb_build_array(a.vault_secret_id is null, a.meta_unsubscribe_result, a.webhook_subscribed)
       from manywolf.ig_accounts a where a.id = v_a);
  end if;
  v_e := null;
  begin
    perform manywolf.ig_unsubscribe_finish(v_a, w_ig, v_a_sec, 'outro');
  exception when others then v_e := sqlstate;
  end;
  if v_e is distinct from '22023' then raise exception 'FALHOU d4: motivo inválido aceito'; end if;
  -- reconectada antes do job: nada a cancelar e o token novo fica
  perform manywolf.save_ig_connection(w_ig, v_tag || '_ga', 'conta_a', 'A', null, 'BUSINESS', 'token-a2',
    now() + interval '50 days');
  select a.vault_secret_id into v_a_sec from manywolf.ig_accounts a where a.id = v_a;
  if manywolf.ig_unsubscribe_target(v_a, w_ig) is not null
     or manywolf.ig_unsubscribe_finish(v_a, w_ig, v_a_sec, 'tentativas')
     or manywolf.get_ig_token(v_a) is distinct from 'token-a2' then
    raise exception 'FALHOU d5: conta reconectada';
  end if;
  -- o job de empresa arquivada é pego
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Arq', now()) returning id into w_arch;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, next_run_at)
  values (w_arch, 'ig_unsubscribe', '{}', 'ig_unsubscribe:' || v_tag, '-infinity') returning id into v_job;
  if not exists (select 1 from manywolf.claim_jobs(array['ig_unsubscribe'], 200, 200) j where j.id = v_job) then
    raise exception 'FALHOU d6: claim_jobs não pegou o ig_unsubscribe da empresa arquivada';
  end if;

  -- e) a rede de segurança e os eventos sem dono
  select s.ig_account_id into v_p from manywolf.save_ig_connection(w_ig, v_tag || '_gp', 'p', 'P', null, 'BUSINESS',
    'token-p', now() + interval '50 days') s;
  select s.ig_account_id into v_q from manywolf.save_ig_connection(w_ig, v_tag || '_gq', 'q', 'Q', null, 'BUSINESS',
    'token-q', now() + interval '50 days') s;
  update manywolf.ig_accounts a set status = 'disconnected', disconnected_at = now() - interval '2 days'
  where a.id in (v_p, v_q);
  -- r8: conta disconnected há 8 dias, com job pendente
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, disconnected_at, vault_secret_id)
  values (w_ig, v_tag || '_g8', 'disconnected', now() - interval '8 days',
    vault.create_secret('t8', 'mw_ig_token_' || v_tag || '8', '')) returning id into v_r8;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (w_ig, 'ig_unsubscribe', jsonb_build_object('ig_account_id', v_q), 'ig_unsubscribe:q:' || v_tag),
         (w_ig, 'ig_unsubscribe', jsonb_build_object('ig_account_id', v_r8), 'ig_unsubscribe:r8:' || v_tag);
  insert into manywolf.webhook_events (provider, event_id, payload, received_at) values
    ('instagram', v_tag || '_e31', jsonb_build_object('entry_id', v_tag || '_sem_dono'), now() - interval '31 days'),
    ('instagram', v_tag || '_e29', jsonb_build_object('entry_id', v_tag || '_sem_dono'), now() - interval '29 days'),
    ('instagram', v_tag || '_edono', jsonb_build_object('entry_id', v_tag || '_gp'), now() - interval '31 days');
  perform manywolf.ig_data_retention();
  if (select jsonb_agg(jsonb_build_array(a.ig_user_id, a.vault_secret_id is null, a.meta_unsubscribe_result)
                       order by a.ig_user_id)
      from manywolf.ig_accounts a where a.id in (v_p, v_q, v_r8))
     is distinct from jsonb_build_array(jsonb_build_array(v_tag || '_g8', true, 'prazo'),
       jsonb_build_array(v_tag || '_gp', true, 'prazo'), jsonb_build_array(v_tag || '_gq', false, null)) then
    raise exception 'FALHOU e1: rede de segurança do token';
  end if;
  if exists (select 1 from manywolf.webhook_events e where e.event_id = v_tag || '_e31')
     or (select count(*) from manywolf.webhook_events e where e.event_id in (v_tag || '_e29', v_tag || '_edono')) <> 2 then
    raise exception 'FALHOU e2: eventos sem dono';
  end if;

  -- g) W105: o bloqueio automático tira as memberships da equipe
  select u.id, lower(btrim(u.email)) into u_b, e_b from auth.users u
  where manywolf.wolf_staff_email_ok(u.email) and u.id <> u_s order by u.created_at, u.id limit 1;
  if u_b is null then raise exception 'FALHOU g0: precisa de 2 usuários @wolfgestao.com em auth.users'; end if;
  delete from manywolf.wolf_staff_codes c where c.user_id = u_b;
  insert into manywolf.wolf_staff as s (user_id, email) values (u_b, e_b)
  on conflict (user_id) do update set email = excluded.email, verified_at = null, blocked_at = null;
  insert into manywolf.workspaces (name) values (v_tag || ' X') returning id into w_x;
  insert into manywolf.workspaces (name) values (v_tag || ' Y') returning id into w_y;
  insert into manywolf.memberships (workspace_id, user_id, role, source) values (w_x, u_b, 'admin', 'staff'),
    (w_y, u_b, 'editor', 'direct');
  -- 2 códigos já travados e um 3º na 5ª tentativa errada
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, attempts, created_at) values
    (u_b, repeat('a', 64), now() + interval '5 minutes', 5, now() - interval '3 minutes'),
    (u_b, repeat('b', 64), now() + interval '5 minutes', 5, now() - interval '2 minutes'),
    (u_b, repeat('c', 64), now() + interval '5 minutes', 4, now() - interval '1 minute');
  v_r := manywolf.wolf_staff_code_confirm(u_b, '00000000');
  if v_r ->> 'status' <> 'blocked'
     or (select s.blocked_at from manywolf.wolf_staff s where s.user_id = u_b) is null
     or exists (select 1 from manywolf.memberships m where m.user_id = u_b and m.source = 'staff')
     or not exists (select 1 from manywolf.memberships m where m.user_id = u_b and m.workspace_id = w_y)
     or (select count(*) from manywolf.workspace_access_log l where l.workspace_id = w_x and l.action = 'staff_block'
         and l.target_user_id = u_b and l.user_id is null) <> 1 then
    raise exception 'FALHOU g1: bloqueio automático deu %', v_r;
  end if;
  set local role authenticated;
  perform manywolf.staff_unblock(u_b, 'Conferido com a pessoa');
  reset role;
  update manywolf.wolf_staff s set verified_at = now() where s.user_id = u_b;
  if exists (select 1 from manywolf.memberships m where m.user_id = u_b and m.workspace_id = w_x)
     or manywolf.actor_has_role(u_b, w_x, array['admin']) then
    raise exception 'FALHOU g2: desbloquear devolveu a membership da equipe';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform manywolf.workspace_enter(w_x);
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', u_s, 'role', 'authenticated')::text, true);
  if not manywolf.actor_has_role(u_b, w_x, array['admin']) then
    raise exception 'FALHOU g3: entrar de novo pelo seletor não devolveu o acesso';
  end if;

  -- f) catálogo
  if exists (select 1 from unnest(array['ig_unsubscribe_target', 'ig_unsubscribe_finish', 'workspace_deletion_ig_tokens',
        'disconnect_ig_account', 'get_ig_token', 'claim_jobs', 'ig_data_retention', 'workspace_deletion_step',
        'workspace_deletion_instagram', 'workspace_deletion_finish', 'workspace_delete_protected',
        'workspace_delete_request', 'wolf_staff_code_confirm']) f(n)
      where (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
             where s.nspname = 'manywolf' and p.proname = f.n) <> 1
         or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
                        where s.nspname = 'manywolf' and p.proname = f.n and p.prosecdef
                          and p.proconfig = array['search_path=""'])) then
    raise exception 'FALHOU f1: versão, SECURITY DEFINER ou search_path';
  end if;
  if exists (select 1 from unnest(array['manywolf.ig_unsubscribe_target(uuid, uuid)',
        'manywolf.ig_unsubscribe_finish(uuid, uuid, uuid, text)', 'manywolf.workspace_deletion_ig_tokens(uuid, uuid)']) f(n)
      where has_function_privilege('authenticated', f.n, 'execute') or has_function_privilege('anon', f.n, 'execute')
         or not has_function_privilege('service_role', f.n, 'execute'))
     or has_column_privilege('authenticated', 'manywolf.ig_accounts', 'meta_unsubscribe_result', 'select')
     or not has_function_privilege('authenticated', 'manywolf.disconnect_ig_account(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.workspace_delete_request(uuid, text)', 'execute') then
    raise exception 'FALHOU f2: privilégios';
  end if;

  raise exception 'OK: B42c (20270181120000): exclusão só com 24 h de arquivada e até 3 por pessoa em 24 h; assinatura do Instagram antes do token; relatório do cliente apagado; Vault só mw_; Wolf protegida pelo Vault; desconectar guarda o token até o ig_unsubscribe e nada o usa; rede de segurança do token e eventos sem dono com 30 dias; bloqueio automático tira as memberships da equipe e desbloquear não as devolve (rollback proposital)';
end
$$;
