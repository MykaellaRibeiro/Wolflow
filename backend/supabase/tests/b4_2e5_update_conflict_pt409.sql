-- Conflito de revisão da update_wa_group_broadcast em PT409 (B4.2e5, 20261126120000). Antes dela (o corpo ainda tem o
-- 40001): PENDENTE. Depois: a revisão errada e a revisão velha dão PT409 com a mesma mensagem; a certa grava e devolve a
-- nova; nenhuma versão da função tem 40001 ou 40P01; assinatura, uma versão só, security definer, search_path vazio e
-- grants iguais aos da B4.2e2. Chamada como authenticated (usuário que já existe em auth.users, admin do workspace de
-- teste). Cada chamada num comando e a leitura no seguinte. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_g1 uuid; v_g2 uuid;
  v_b uuid;
  v_n int;
  v_err text;
  c_msg constant text := 'PT409 O disparo foi alterado por outra pessoa. Recarregue.';
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast'
               and position('errcode = ''40001''' in p.prosrc) > 0) then
    raise exception 'PENDENTE: conflito da update_wa_group_broadcast ainda em 40001 (antes da 20261126120000)';
  end if;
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
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, false, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true, false, false) returning id into v_g2;

  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '10 minutes', p_text => 'Oi', p_mention_all => false);

  -- 1) revisão errada (2, a lida é 1): PT409 com a mesma mensagem, nada muda
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_b, p_expected_revision => 2, p_group_ids => array[v_g2], p_scheduled_at => now() + interval '20 minutes', p_text => 'Outro', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  if v_err is distinct from c_msg then raise exception 'FALHOU 1: revisão errada %', v_err; end if;
  reset role;
  if (select count(*) from manywolf.wa_group_broadcasts b where b.id = v_b and b.revision = 1 and b.text = 'Oi') <> 1 then
    raise exception 'FALHOU 1b: conflito gravou';
  end if;

  -- 2) revisão certa grava e devolve 2; a velha (1) de novo é PT409
  set local role authenticated;
  v_n := manywolf.update_wa_group_broadcast(p_broadcast_id => v_b, p_expected_revision => 1, p_group_ids => array[v_g2], p_scheduled_at => now() + interval '20 minutes', p_text => 'Outro', p_mention_all => false);
  reset role;
  if v_n <> 2 or (select count(*) from manywolf.wa_group_broadcasts b
                  where b.id = v_b and b.revision = 2 and b.text = 'Outro') <> 1 then
    raise exception 'FALHOU 2a: update certa %', v_n;
  end if;
  set local role authenticated;
  v_err := null;
  begin
    perform manywolf.update_wa_group_broadcast(p_broadcast_id => v_b, p_expected_revision => 1, p_group_ids => array[v_g1], p_scheduled_at => now() + interval '20 minutes', p_text => 'x', p_mention_all => false);
  exception when others then v_err := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_err is distinct from c_msg then raise exception 'FALHOU 2b: revisão velha %', v_err; end if;

  -- 3) uma versão só, sem 40001 nem 40P01, assinatura, definer, search_path e grants da B4.2e2
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast') <> 1
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'update_wa_group_broadcast'
                  and (position('40001' in p.prosrc) > 0 or position('40P01' in p.prosrc) > 0
                    or not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('authenticated',
       'manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute')
     or has_function_privilege('anon',
       'manywolf.update_wa_group_broadcast(uuid, int, uuid[], timestamptz, text, boolean, uuid, text, text[], boolean)', 'execute') then
    raise exception 'FALHOU 3: versão, código, definer ou grants';
  end if;

  raise exception 'OK: B4.2e5: revisão errada e revisão velha dão PT409 com a mesma mensagem e nada gravam; a certa grava e devolve 2; uma versão da update, sem 40001 nem 40P01, security definer, search_path vazio, execute para authenticated e não para anon (rollback proposital)';
end
$$;
