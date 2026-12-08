-- Workspace da conta conferido (B10e, 20261227120000). Antes dela: PENDENTE. Depois: as 9 RPCs de service_role que o
-- mw-job-worker chama com id de conta recebem p_workspace_id (default null, no fim): conta de outro workspace dá P0002
-- "Conta do Instagram não encontrada."; o workspace da conta e o null seguem como antes. A claim_outbound_send_until
-- recusa a vaga numa conta de outro workspace com o mesmo P0002, e a ig_list_media, conta que o usuário não vê. A
-- claim_outbound_send fica só como peça interna da claim_outbound_send_until: nenhum papel além do dono executa, e a
-- _until (SECURITY DEFINER) segue chamando como service_role. 1 versão de cada, atributos e grants iguais. Como
-- postgres, menos as chamadas como service_role e authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_nf text := 'P0002 Conta do Instagram não encontrada.';
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_a1 uuid; v_a2 uuid;
  v_issued timestamptz;
  v_contact uuid; v_conv uuid; v_msg uuid;
  v_url text := 'https://scontent-gru2-1.cdninstagram.com/v/t51.2885-19/foto.jpg';
  v_case record;
  v_e jsonb := '{}'::jsonb;
  v_r text;
  v_n int;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'get_ig_token' and p.pronargs = 2
  ) then
    raise exception 'PENDENTE: workspace da conta ainda não conferido (antes da 20261227120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem: a1 em w1 e a2 em w2, as duas connected e com token no Vault; o usuário é membro só de w1
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'viewer');
  select s.ig_account_id into v_a1
  from manywolf.save_ig_connection(v_w1, v_tag || '_ig1', null, null, null, null, 'token-1', now() + interval '60 days') s;
  select s.ig_account_id into v_a2
  from manywolf.save_ig_connection(v_w2, v_tag || '_ig2', null, null, null, null, 'token-2', now() + interval '60 days') s;
  select a.token_issued_at into v_issued from manywolf.ig_accounts a where a.id = v_a2;
  v_contact := manywolf.upsert_ig_contact(v_w2, v_tag || '_c', 'c');
  -- mensagem manual pending em w1, para a vaga da claim_outbound_send_until
  v_conv := manywolf.upsert_ig_conversation(v_w1, v_a1, manywolf.upsert_ig_contact(v_w1, v_tag || '_c1', 'c1'));
  insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, client_message_id)
  values (v_w1, v_conv, 'outbound', 'oi', 'pending', gen_random_uuid()) returning id into v_msg;

  -- 1) cada RPC com a conta a2: workspace w1 (errado), w2 (o da conta) e null (como antes)
  for v_case in select * from (values ('w1', v_w1), ('w2', v_w2), ('nulo', null::uuid)) as c(nome, ws) loop
    for v_r in select unnest(array['get_ig_token', 'get_ig_token_for_refresh', 'get_ig_token_for_sync',
        'claim_ig_account_profile_refresh', 'fail_ig_token_refresh', 'save_ig_account_picture',
        'save_ig_contact_profile', 'save_refreshed_ig_token', 'upsert_ig_media']) loop
      begin
        case v_r
          when 'get_ig_token' then perform manywolf.get_ig_token(v_a2, p_workspace_id => v_case.ws);
          when 'get_ig_token_for_refresh' then perform manywolf.get_ig_token_for_refresh(v_a2, p_workspace_id => v_case.ws);
          when 'get_ig_token_for_sync' then perform manywolf.get_ig_token_for_sync(v_a2, p_workspace_id => v_case.ws);
          when 'claim_ig_account_profile_refresh' then
            perform manywolf.claim_ig_account_profile_refresh(v_a2, v_issued, p_workspace_id => v_case.ws);
          when 'fail_ig_token_refresh' then
            perform manywolf.fail_ig_token_refresh(v_a2, false, v_issued, p_workspace_id => v_case.ws);
          when 'save_ig_account_picture' then
            perform manywolf.save_ig_account_picture(v_a2, v_url, v_issued, p_workspace_id => v_case.ws);
          when 'save_ig_contact_profile' then
            perform manywolf.save_ig_contact_profile(v_a2, v_contact, 'ok', 'novo_nome', null, p_workspace_id => v_case.ws);
          when 'save_refreshed_ig_token' then
            perform manywolf.save_refreshed_ig_token(v_a2, 'token-novo', now() + interval '60 days', v_issued,
              p_workspace_id => v_case.ws);
          when 'upsert_ig_media' then perform manywolf.upsert_ig_media(v_a2, '[]'::jsonb, p_workspace_id => v_case.ws);
        end case;
        v_e := v_e || jsonb_build_object(v_case.nome || ':' || v_r, 'aceito');
      exception when others then
        v_e := v_e || jsonb_build_object(v_case.nome || ':' || v_r, sqlstate || ' ' || sqlerrm);
      end;
    end loop;
  end loop;
  -- w1: todas P0002 com o texto da conta; w2 e null: nenhuma com esse P0002 (o resultado de cada uma é o de hoje)
  if (select count(*) from jsonb_each_text(v_e) e where e.key like 'w1:%' and e.value = v_nf) <> 9
     or exists (select 1 from jsonb_each_text(v_e) e where e.key not like 'w1:%' and e.value = v_nf) then
    raise exception 'FALHOU 1: %', v_e;
  end if;

  -- 2) vaga da claim_outbound_send_until numa conta de outro workspace: P0002 sem mudar nada; na conta da mensagem, o
  -- claim segue (mensagem manual: sem run, a mensagem vai para sending)
  v_e := '{}'::jsonb;
  begin
    perform manywolf.claim_outbound_send_until(v_msg, now() + interval '1 hour', v_a2, -1, gen_random_uuid());
    v_e := v_e || '{"outra_conta": "aceito"}';
  exception when others then v_e := v_e || jsonb_build_object('outra_conta', sqlstate || ' ' || sqlerrm);
  end;
  begin
    v_r := manywolf.claim_outbound_send_until(v_msg, now() + interval '1 hour', v_a1, -1, gen_random_uuid())->>'claimed';
    v_e := v_e || jsonb_build_object('mesma_conta', v_r);
  exception when others then v_e := v_e || jsonb_build_object('mesma_conta', sqlstate || ' ' || sqlerrm);
  end;
  if v_e is distinct from jsonb_build_object('outra_conta', v_nf, 'mesma_conta', 'true') then
    raise exception 'FALHOU 2: %', v_e;
  end if;

  -- 3) ig_list_media como authenticated: conta de outro workspace P0002; a do workspace do usuário lista
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform manywolf.ig_list_media(v_a2, null);
    v_e := v_e || '{"outra_conta": "aceito"}';
  exception when others then v_e := v_e || jsonb_build_object('outra_conta', sqlstate || ' ' || sqlerrm);
  end;
  begin
    v_e := v_e || jsonb_build_object('conta_do_usuario', manywolf.ig_list_media(v_a1, null)->'items');
  exception when others then v_e := v_e || jsonb_build_object('conta_do_usuario', sqlstate || ' ' || sqlerrm);
  end;
  reset role;
  if v_e is distinct from jsonb_build_object('outra_conta', v_nf, 'conta_do_usuario', '[]'::jsonb) then
    raise exception 'FALHOU 3: %', v_e;
  end if;

  -- 4) claim_outbound_send só interna: service_role não executa direto; a _until chamada como service_role segue sem
  -- erro de permissão (a mensagem já está em sending: not_claimed)
  v_e := '{}'::jsonb;
  set local role service_role;
  begin
    perform manywolf.claim_outbound_send(v_msg, -1, gen_random_uuid());
    v_e := v_e || '{"direta": "aceito"}';
  exception when others then v_e := v_e || jsonb_build_object('direta', sqlstate);
  end;
  begin
    v_e := v_e || jsonb_build_object('until',
      manywolf.claim_outbound_send_until(v_msg, now() + interval '1 hour', null, -1, gen_random_uuid())->>'reason');
  exception when others then v_e := v_e || jsonb_build_object('until', sqlstate || ' ' || sqlerrm);
  end;
  reset role;
  if v_e is distinct from jsonb_build_object('direta', '42501', 'until', 'not_claimed')
     or has_function_privilege('authenticated', 'manywolf.claim_outbound_send(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.claim_outbound_send(uuid, bigint, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.claim_outbound_send(uuid, bigint, uuid)', 'execute') then
    raise exception 'FALHOU 4: %', v_e;
  end if;

  -- 5) 1 versão de cada; as 9 e a _until: SECURITY DEFINER, search_path vazio, só service_role; ig_list_media:
  -- invoker, authenticated e service_role; volatilidade de antes (stable nas 3 de token)
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('get_ig_token', 'get_ig_token_for_refresh', 'get_ig_token_for_sync',
      'claim_ig_account_profile_refresh', 'fail_ig_token_refresh', 'save_ig_account_picture', 'save_ig_contact_profile',
      'save_refreshed_ig_token', 'upsert_ig_media', 'claim_outbound_send_until')
    and p.prosecdef and p.proconfig = array['search_path=""']
    and has_function_privilege('service_role', p.oid, 'execute')
    and not has_function_privilege('authenticated', p.oid, 'execute')
    and not has_function_privilege('anon', p.oid, 'execute')
    and p.provolatile = case when p.proname like 'get_ig_token%' then 's' else 'v' end;
  if v_n <> 10
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('get_ig_token', 'get_ig_token_for_refresh', 'get_ig_token_for_sync',
           'claim_ig_account_profile_refresh', 'fail_ig_token_refresh', 'save_ig_account_picture',
           'save_ig_contact_profile', 'save_refreshed_ig_token', 'upsert_ig_media', 'claim_outbound_send_until',
           'claim_outbound_send', 'ig_list_media')) <> 12
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'ig_list_media' and not p.prosecdef and p.provolatile = 's'
           and p.proconfig = array['search_path=""'] and has_function_privilege('authenticated', p.oid, 'execute')
           and has_function_privilege('service_role', p.oid, 'execute')
           and not has_function_privilege('anon', p.oid, 'execute')) then
    raise exception 'FALHOU 5: versões, atributos ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B10e: conta de outro workspace dá P0002 "Conta do Instagram não encontrada." nas 9 RPCs, na vaga da claim_outbound_send_until e na ig_list_media; workspace da conta e null seguem; claim_outbound_send só interna e a _until chamando como service_role; 1 versão, atributos e grants passaram (rollback proposital)';
end
$$;
