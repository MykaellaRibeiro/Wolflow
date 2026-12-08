-- B33: email_campaign_delete (20270173120000). Antes dela: PENDENTE. Depois:
-- 1) viewer → 42501; id de outro workspace → P0002; agendada → PT409; revisão velha → PT409;
-- 2) rascunho com a revisão de agora → true; some da lista e do detalhe (policy, como o front lê) e das RPCs da
--    campanha (P0002); envio de teste de apagada → P0002;
-- 3) os tirados e a UTM somem junto; as linhas de email_test_sends ficam (o teto de 20 testes por hora conta elas);
-- 4) versões e atributos (DEFINER, search_path vazio, execute só para authenticated).
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_v uuid;
  v_w uuid; v_w2 uuid; v_k1 uuid; v_k2 uuid;
  v_c uuid; v_cs uuid; v_cv uuid; v_co uuid;
  v_got jsonb := '{}'; v_n int; v_b boolean;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_campaign_delete') then
    raise exception 'PENDENTE: B33 ainda não aplicada (antes da 20270173120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  select u.id into v_v from auth.users u where u.email is not null and u.id <> v_u order by u.created_at limit 1;
  if v_u is null or v_v is null then raise exception 'FALHOU: são precisos 2 usuários com e-mail em auth.users'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin'), (v_w, v_v, 'viewer');
  insert into manywolf.contacts (workspace_id) values (v_w) returning id into v_k1;
  insert into manywolf.contacts (workspace_id) values (v_w) returning id into v_k2;
  insert into manywolf.email_campaigns (workspace_id, name, utm) values (v_w, 'Rascunho', '{"source": "loja"}')
  returning id into v_c;
  insert into manywolf.email_campaigns (workspace_id, name, status, scheduled_at)
  values (v_w, 'Agendada', 'scheduled', now() + interval '1 day') returning id into v_cs;
  insert into manywolf.email_campaigns (workspace_id, name, revision) values (v_w, 'Revisao velha', 3) returning id into v_cv;
  insert into manywolf.email_campaigns (workspace_id, name) values (v_w2, 'Do outro') returning id into v_co;
  insert into manywolf.email_campaign_exclusions (campaign_id, workspace_id, contact_id) values (v_c, v_w, v_k1), (v_c, v_w, v_k2);
  insert into manywolf.email_test_sends (workspace_id, campaign_id, requested_by, member_ids, recipients)
  values (v_w, v_c, v_u, array[v_u], 1);

  -- 1) recusas
  perform set_config('request.jwt.claims', json_build_object('sub', v_v, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_delete(v_c, 1);
  exception when others then v_got := v_got || jsonb_build_object('viewer', sqlstate || ' ' || sqlerrm); end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_delete(v_co, 1);
  exception when others then v_got := v_got || jsonb_build_object('outro', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_delete(v_cs, 1);
  exception when others then v_got := v_got || jsonb_build_object('agendada', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_delete(v_cv, 2);
  exception when others then v_got := v_got || jsonb_build_object('velha', sqlstate || ' ' || sqlerrm); end;
  if v_got is distinct from jsonb_build_object(
      'viewer', '42501 Só admin e editor podem criar e enviar campanhas.',
      'outro', 'P0002 Campanha não encontrada.',
      'agendada', 'PT409 Esta campanha já começou e não pode ser editada.',
      'velha', 'PT409 A campanha foi alterada por outra pessoa. Recarregue.') then
    reset role;
    raise exception 'FALHOU 1: recusas %', v_got;
  end if;

  -- 2) apaga; some da lista, do detalhe e das RPCs
  v_got := '{}';
  v_b := manywolf.email_campaign_delete(v_c, 1);
  v_got := jsonb_build_object('retorno', v_b,
    'lista', (select count(*) from manywolf.email_campaigns c where c.workspace_id = v_w),
    'detalhe', (select count(*) from manywolf.email_campaigns c where c.id = v_c));
  begin perform manywolf.email_campaign_delete(v_c, 2);
  exception when others then v_got := v_got || jsonb_build_object('de_novo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_exclusions_get(v_c);
  exception when others then v_got := v_got || jsonb_build_object('tirados_rpc', sqlstate); end;
  reset role;
  begin perform manywolf.email_campaign_test_prepare(v_u, v_c, array[v_u]);
  exception when others then v_got := v_got || jsonb_build_object('teste', sqlstate || ' ' || sqlerrm); end;
  if v_got is distinct from jsonb_build_object('retorno', true, 'lista', 2, 'detalhe', 0,
      'de_novo', 'P0002 Campanha não encontrada.', 'tirados_rpc', 'P0002', 'teste', 'P0002 Campanha não encontrada.') then
    raise exception 'FALHOU 2: apagar %', v_got;
  end if;

  -- 3) tirados e UTM somem junto; os testes ficam
  select jsonb_build_object('apagada', c.deleted_at is not null, 'status', c.status, 'utm', c.utm,
    'tirados', (select count(*) from manywolf.email_campaign_exclusions x where x.campaign_id = c.id),
    'testes', (select count(*) from manywolf.email_test_sends t where t.campaign_id = c.id))
  into v_got from manywolf.email_campaigns c where c.id = v_c;
  if v_got is distinct from '{"apagada": true, "status": "draft", "utm": null, "tirados": 0, "testes": 1}'::jsonb then
    raise exception 'FALHOU 3: estado %', v_got;
  end if;

  -- 4) versões e atributos
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'email_campaign_delete' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1 or not has_function_privilege('authenticated', 'manywolf.email_campaign_delete(uuid, int)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_campaign_delete(uuid, int)', 'execute')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('email_campaign_for_user', 'email_campaign_test_prepare')) <> 2 then
    raise exception 'FALHOU 4: versões ou atributos';
  end if;

  raise exception 'OK: B33: rascunho apagado some da lista, do detalhe e das RPCs; viewer 42501, outro workspace P0002, agendada e revisão velha PT409; tirados e UTM somem, testes ficam; teste de apagada P0002 (rollback proposital)';
end
$$;
