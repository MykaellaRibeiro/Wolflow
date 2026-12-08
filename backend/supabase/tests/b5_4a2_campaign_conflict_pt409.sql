-- Conflito de revisão das campanhas com PT409 (B5.4a2, 20261127120000). Antes dela: PENDENTE. Depois: as 5 RPCs do
-- front (email_campaign_save, email_campaign_schedule, email_campaign_pause, email_campaign_resume,
-- email_campaign_cancel), chamadas como authenticated por um editor, recusam a revisão velha com PT409 e a mesma
-- mensagem de antes; a save de campanha que já começou também (PT409, "Esta campanha já começou..."); nada muda nas
-- campanhas recusadas; nenhuma das 5 tem 40001 nem 40P01 no corpo e todas têm PT409; uma versão de cada, SECURITY
-- DEFINER, search_path vazio e execute de authenticated. Usa um usuário que já existe em auth.users (nada é criado no
-- auth). Cada chamada guarda o resultado numa variável; a leitura vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_w uuid; v_t uuid;
  c_draft uuid; c_sched uuid; c_paused uuid;
  v_e jsonb := '{}'::jsonb;
  v_conf text := 'PT409 A campanha foi alterada por outra pessoa. Recarregue.';
  v_started text := 'PT409 Esta campanha já começou e não pode ser editada.';
  v_names text[] := array['email_campaign_save', 'email_campaign_schedule', 'email_campaign_pause',
    'email_campaign_resume', 'email_campaign_cancel'];
  v_n int;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = any (v_names) and p.prosrc like '%errcode = ''40001''%') then
    raise exception 'PENDENTE: conflito das campanhas com PT409 ainda não aplicado (antes da 20261127120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: precisa de 1 usuário em auth.users'; end if;

  -- 0) montagem, como postgres: workspace com o usuário editor, modelo e 3 campanhas (rascunho, agendada e pausada),
  -- todas na revisão 3
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'editor');
  insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, created_by, updated_by)
  values (v_w, 'Oferta', 'html', '<p>oi</p>', '<p>oi</p>', 'oi', v_u, v_u) returning id into v_t;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, revision)
  values (v_w, 'Rascunho', v_t, 'Promo', 3) returning id into c_draft;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, revision)
  values (v_w, 'Agendada', v_t, 'Promo', 'scheduled', now() + interval '1 day', 3) returning id into c_sched;
  insert into manywolf.email_campaigns (workspace_id, name, template_id, subject, status, scheduled_at, pause_reason,
    paused_at, revision)
  values (v_w, 'Pausada', v_t, 'Promo', 'paused', now() + interval '1 day', 'manual', now(), 3) returning id into c_paused;

  -- 1) revisão velha (2) nas 5, e a save de campanha que já começou: PT409 com a mensagem de antes
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_campaign_save(v_w, c_draft, 2, 'Rascunho', v_t, 'Promo', null, null, null, null, null);
    v_e := v_e || '{"save": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('save', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_save(v_w, c_sched, 3, 'Agendada', v_t, 'Promo', null, null, null, null, null);
    v_e := v_e || '{"save_comecou": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('save_comecou', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_schedule(c_draft, 2, (now() + interval '1 hour')::timestamp, 'America/Recife');
    v_e := v_e || '{"schedule": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('schedule', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_pause(c_sched, 2); v_e := v_e || '{"pause": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('pause', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_resume(c_paused, 2); v_e := v_e || '{"resume": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('resume', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.email_campaign_cancel(c_sched, 2); v_e := v_e || '{"cancel": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cancel', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if v_e is distinct from jsonb_build_object('save', v_conf, 'save_comecou', v_started, 'schedule', v_conf,
       'pause', v_conf, 'resume', v_conf, 'cancel', v_conf)
     or (select count(*) from manywolf.email_campaigns c where c.workspace_id = v_w and c.revision = 3
         and c.status = case c.id when c_draft then 'draft' when c_sched then 'scheduled' else 'paused' end) <> 3
     or exists (select 1 from manywolf.email_campaign_snapshots s where s.workspace_id = v_w) then
    raise exception 'FALHOU 1: conflitos %', v_e;
  end if;

  -- 2) corpo: nenhuma das 5 com 40001 nem 40P01; todas com PT409; uma versão de cada, SECURITY DEFINER, search_path
  -- vazio e execute de authenticated
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = any (v_names)
    and p.prosrc like '%PT409%' and p.prosrc not like '%40001%' and p.prosrc not like '%40P01%'
    and p.prosecdef and p.proconfig = array['search_path=""']
    and has_function_privilege('authenticated', p.oid, 'execute');
  if v_n <> 5
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = any (v_names)) <> 5 then
    raise exception 'FALHOU 2: corpos, versões ou atributos (% de 5)', v_n;
  end if;

  raise exception 'OK: B5.4a2: save, schedule, pause, resume e cancel recusam a revisão velha com PT409 e a mensagem de antes; save de campanha que já começou PT409; nada muda; nenhuma das 5 com 40001 nem 40P01; uma versão de cada, SECURITY DEFINER, search_path vazio e execute de authenticated (rollback proposital)';
end
$$;
