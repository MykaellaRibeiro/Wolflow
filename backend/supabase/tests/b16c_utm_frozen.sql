-- UTM do WhatsApp congelada no 1º envio (B16c, 20270164120000). Antes dela: PENDENTE. Depois, como admin do workspace:
-- a) campaign_utm_set do disparo avulso: com envio em sending, sent ou unknown, 22023 "A UTM ficou congelada no primeiro
--    envio." e a UTM não muda; com envio só em pending, failed, skipped ou canceled, grava;
-- b) campaign_utm_set da campanha: o mesmo pelo disparo de qualquer etapa; envio de outro disparo (fora das etapas)
--    não conta;
-- c) uma versão, atributos e privilégios de antes.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w uuid; v_wa uuid; v_g uuid; v_camp uuid; v_b uuid; v_bc uuid; v_bo uuid;
  v_status text;
  v_e text;
  v_out jsonb := '{}';
  v_want jsonb := '{}';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'campaign_utm_set' and p.prosrc like '%B16c%') then
    raise exception 'PENDENTE: UTM do WhatsApp congelada no 1º envio ainda não aplicada (antes da 20270164120000)';
  end if;

  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000061', now(), now()) returning id into v_wa;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_wa, v_tag || '@g.us', 'G', true) returning id into v_g;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w, v_wa, 'Campanha', array[v_g]) returning id into v_camp;
  -- v_b: avulso; v_bc: disparo da etapa da campanha; v_bo: outro avulso (não é da campanha)
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_wa, '5581900000061', 'sending', now(), 'Veja', 1) returning id into v_b;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_wa, '5581900000061', 'sending', now(), 'Veja', 1) returning id into v_bc;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_wa, '5581900000061', 'sending', now(), 'Veja', 1) returning id into v_bo;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_w, v_camp, now(), 'text', 'Veja', v_bc);
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status)
  values (v_w, v_b, v_g, 'text', 1, 'pending'), (v_w, v_bc, v_g, 'text', 1, 'pending'),
         (v_w, v_bo, v_g, 'text', 1, 'sent');

  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  -- a) e b): cada status no envio do avulso e no da etapa
  foreach v_status in array array['pending', 'sending', 'sent', 'unknown', 'failed', 'skipped', 'canceled'] loop
    update manywolf.wa_group_broadcast_sends set status = v_status where broadcast_id in (v_b, v_bc);
    set local role authenticated;
    begin
      perform manywolf.campaign_utm_set('wa_broadcast', v_b, jsonb_build_object('campaign', 'b-' || v_status));
      v_e := 'ok';
    exception when others then v_e := sqlstate || ' ' || sqlerrm; end;
    v_out := v_out || jsonb_build_object('avulso_' || v_status, v_e);
    begin
      perform manywolf.campaign_utm_set('wa_campaign', v_camp, jsonb_build_object('campaign', 'c-' || v_status));
      v_e := 'ok';
    exception when others then v_e := sqlstate || ' ' || sqlerrm; end;
    v_out := v_out || jsonb_build_object('campanha_' || v_status, v_e);
    reset role;
    v_e := case when v_status in ('sending', 'sent', 'unknown') then '22023 A UTM ficou congelada no primeiro envio.'
                else 'ok' end;
    v_want := v_want || jsonb_build_object('avulso_' || v_status, v_e, 'campanha_' || v_status, v_e);
  end loop;
  if v_out is distinct from v_want
     -- a última gravação aceita foi a do canceled; as recusas não mudaram nada
     or (select b.utm from manywolf.wa_group_broadcasts b where b.id = v_b) is distinct from '{"campaign": "b-canceled"}'::jsonb
     or (select c.utm from manywolf.wa_group_campaigns c where c.id = v_camp) is distinct from '{"campaign": "c-canceled"}'::jsonb then
    raise exception 'FALHOU a/b: % (esperado %)', v_out, v_want;
  end if;

  -- c) versão, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'campaign_utm_set') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'campaign_utm_set' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or not has_function_privilege('authenticated', 'manywolf.campaign_utm_set(text, uuid, jsonb)', 'execute')
     or has_function_privilege('anon', 'manywolf.campaign_utm_set(text, uuid, jsonb)', 'execute') then
    raise exception 'FALHOU c: versão, atributos ou privilégios';
  end if;

  raise exception 'OK: B16c: avulso e campanha recusam a troca da UTM com envio em sending, sent ou unknown e gravam com pending, failed, skipped e canceled; envio de outro disparo não conta; versão e privilégios passaram (rollback proposital)';
end
$$;
