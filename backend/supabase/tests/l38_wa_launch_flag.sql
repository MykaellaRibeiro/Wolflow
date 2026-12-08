-- Liberação por conta dos grupos reais do WhatsApp (L.38, 20270141120000). Antes dela: PENDENTE. Depois:
-- a) wa_account_sync_release: conta inexistente, removida ou de outro provedor P0002; quem libera inválido 22023; conta
--    não connected 22023; connected grava quando, quem e o número, enfileira a sincronização e devolve só os 4 finais;
-- b) wa_sync_released: true só para a instância liberada com o número de agora igual ao liberado (reconectada com
--    outro número: false);
-- c) teto de 500 com a conta liberada: 501 grupos de nomes reais, ficam os 500 maiores;
-- d) wa_account_sync_revoke: sem liberação 22023; desliga e a instância volta a filtrar;
-- e) só service_role liga, desliga e lê; as colunas novas fora do front; versões.
-- Tudo como postgres; desfeito no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w uuid;
  v_a uuid; v_off uuid; v_gone uuid;
  v_inst text; v_res jsonb; v_e text; v_base text := '1203631' || lpad((floor(random() * 1e5))::int::text, 5, '0');
begin
  if not exists (select 1 from information_schema.columns c where c.table_schema = 'manywolf'
                 and c.table_name = 'wa_accounts' and c.column_name = 'sync_released_at') then
    raise exception 'PENDENTE: liberação por conta dos grupos reais ainda não aplicada (antes da 20270141120000)';
  end if;
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
    status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5599977778888', now(), now())
  returning id, evolution_instance into v_a, v_inst;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'disconnected', now()) returning id into v_off;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at,
    status_event_at, removed_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5599966665555', now(), now(), now())
  returning id into v_gone;

  -- a) ligar
  v_e := '';
  begin perform manywolf.wa_account_sync_release(gen_random_uuid(), v_user);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_account_sync_release(v_gone, v_user);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_account_sync_release(v_a, gen_random_uuid());
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_account_sync_release(v_a, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_account_sync_release(v_off, v_user);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  if v_e is distinct from 'P0002 Número de WhatsApp não encontrado.|P0002 Número de WhatsApp não encontrado.|'
       || '22023 Usuário de quem libera inválido.|22023 Usuário de quem libera inválido.|'
       || '22023 Só um número conectado pode ser liberado.|'
     or exists (select 1 from manywolf.wa_accounts a where a.workspace_id = v_w and a.sync_released_at is not null)
     or manywolf.wa_sync_released(v_inst) then
    raise exception 'FALHOU a1: recusas da liberação: %', v_e;
  end if;
  v_res := manywolf.wa_account_sync_release(v_a, v_user);
  if v_res - 'released_at' is distinct from jsonb_build_object('wa_account_id', v_a, 'workspace_id', v_w, 'final', '8888')
     or (select a.sync_released_by::text || '|' || a.sync_released_phone from manywolf.wa_accounts a where a.id = v_a)
        is distinct from v_user::text || '|5599977778888'
     or not exists (select 1 from manywolf.jobs j where j.workspace_id = v_w and j.kind = 'wa_group_sync'
                    and j.payload->>'wa_account_id' = v_a::text and j.status = 'pending') then
    raise exception 'FALHOU a2: liberação %', v_res;
  end if;

  -- b) leitura pela instância
  if not manywolf.wa_sync_released(v_inst) or manywolf.wa_sync_released('mw-' || gen_random_uuid())
     or manywolf.wa_sync_released(null) then
    raise exception 'FALHOU b1: wa_sync_released';
  end if;
  update manywolf.wa_accounts a set phone = '5599911110000' where a.id = v_a;
  if manywolf.wa_sync_released(v_inst) then
    raise exception 'FALHOU b2: reconectada com outro número continua liberada';
  end if;
  update manywolf.wa_accounts a set phone = '5599977778888' where a.id = v_a;

  -- c) teto de 500 com a conta liberada e nomes reais: os 500 maiores
  v_res := manywolf.apply_wa_group_sync(v_a, (
    select jsonb_agg(jsonb_build_object('id', v_base || lpad(i::text, 6, '0') || '@g.us', 'subject', 'Grupo ' || i,
      'size', i + 1))
    from generate_series(1, 501) i));
  if v_res->>'groups' is distinct from '500' or v_res->>'total' is distinct from '501'
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500
     or (select g.self_is_member from manywolf.wa_groups g
         where g.wa_account_id = v_a and g.group_jid = v_base || '000001@g.us') then
    raise exception 'FALHOU c: teto de 500 com a conta liberada %', v_res - 'member_jobs';
  end if;

  -- d) desligar
  v_e := '';
  begin perform manywolf.wa_account_sync_revoke(v_off, v_user);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  begin perform manywolf.wa_account_sync_revoke(v_a, null);
  exception when others then v_e := v_e || sqlstate || ' ' || sqlerrm || '|'; end;
  v_res := manywolf.wa_account_sync_revoke(v_a, v_user);
  if v_e is distinct from '22023 Número sem liberação ativa.|22023 Usuário de quem revoga inválido.|'
     or v_res - 'revoked_at' is distinct from jsonb_build_object('wa_account_id', v_a, 'workspace_id', v_w)
     or manywolf.wa_sync_released(v_inst)
     or (select num_nonnulls(a.sync_released_at, a.sync_released_by, a.sync_released_phone)
         from manywolf.wa_accounts a where a.id = v_a) <> 0 then
    raise exception 'FALHOU d: desligar: %', v_e;
  end if;
  begin
    update manywolf.wa_accounts a set sync_released_at = now() where a.id = v_a;
    raise exception 'FALHOU e1: liberação sem quem e sem número aceita';
  exception when check_violation then null;
  end;

  -- e) privilégios e versões
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_account_sync_release', 'wa_account_sync_revoke',
        'wa_sync_released') and p.prosecdef) <> 3
     or not has_function_privilege('service_role', 'manywolf.wa_account_sync_release(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wa_account_sync_revoke(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.wa_sync_released(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_account_sync_release(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_account_sync_revoke(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_sync_released(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_account_sync_release(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_sync_released(text)', 'execute')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'sync_released_at', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'sync_released_by', 'SELECT')
     or has_column_privilege('authenticated', 'manywolf.wa_accounts', 'sync_released_phone', 'SELECT')
     or not has_column_privilege('service_role', 'manywolf.wa_accounts', 'sync_released_phone', 'SELECT') then
    raise exception 'FALHOU e2: versões ou privilégios';
  end if;

  raise exception 'OK: L.38: liberar recusa conta inexistente, removida, desconectada e quem libera inválido; ligar grava quem, quando e o número e enfileira a sincronização; liberada só com o número de agora igual ao liberado; teto de 500 com nomes reais; desligar volta a filtrar e recusa sem liberação; liberação sem quem nem número recusada; só service_role liga, desliga e lê, colunas fora do front (rollback proposital)';
end
$$;
