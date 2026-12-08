-- Limite do Figma e busca de grupos sem acento (B43, 20270182120000). Antes dela: PENDENTE. Depois:
-- a) W080: job_failure_text('figma_import', 'falha: rate_limit') = "Limite do Figma. Tente de novo mais tarde."; o
--    resto do Figma e os outros tipos como antes; list_failed_jobs devolve o kind figma_import e esse motivo;
-- b) W110: wa_groups_search acha "Promoção Verão" por "promocao", "VERAO" e "ção", em qualquer caixa; não acha o de
--    outro número quando o número é dado; a ordem recentes com o cursor e a ordem nome; quem não é membro P0002; busca
--    acima de 100 e parâmetros inválidos 22023; não vê grupo de outro workspace;
-- c) catálogo: 1 versão, SECURITY DEFINER e search_path vazio; authenticated sim, anon não.
-- Usa 1 usuário que já existe em auth.users; tudo é desfeito no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_w uuid; v_w2 uuid; v_a uuid; v_a2 uuid; v_ax uuid;
  g1 uuid; g2 uuid; g3 uuid; gx uuid;
  v_ids uuid[]; v_e text; v_job bigint;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_groups_search') then
    raise exception 'PENDENTE: limite do Figma e busca de grupos sem acento ainda não aplicados (antes da 20270182120000)';
  end if;
  select u.id into v_u from auth.users u order by u.created_at, u.id limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users'; end if;

  -- a) W080
  if manywolf.job_failure_text('figma_import', 'falha: rate_limit') is distinct from 'Limite do Figma. Tente de novo mais tarde.'
     or manywolf.job_failure_text('figma_import', 'falha: server') is distinct from 'A tarefa falhou.'
     or manywolf.job_failure_text('ig_token_refresh', null) is distinct from 'Não foi possível renovar o acesso ao Instagram.'
     or manywolf.job_failure_text('email_domain_check', 'falha: rate_limit')
        is distinct from 'A conferência automática do domínio de envio falhou. Abra a tela do domínio e clique em Verificar.' then
    raise exception 'FALHOU a1: job_failure_text';
  end if;
  insert into manywolf.workspaces (name) values (v_tag || ' A') returning id into v_w;
  insert into manywolf.workspaces (name) values (v_tag || ' B') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w, 'figma_import', '{}'::jsonb, v_tag || ':figma', 'dead', 5, 'falha: rate_limit') returning id into v_job;
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  if not exists (select 1 from manywolf.list_failed_jobs(v_w) f where f.id = v_job and f.kind = 'figma_import'
                 and f.reason = 'Limite do Figma. Tente de novo mais tarde.') then
    raise exception 'FALHOU a2: list_failed_jobs';
  end if;
  reset role;

  -- b) W110
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '55819' || lpad((floor(random() * 1e8))::bigint::text, 8, '0'),
    now(), now()) returning id into v_a;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '55819' || lpad((floor(random() * 1e8))::bigint::text, 8, '0'),
    now(), now()) returning id into v_a2;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w2, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '55819' || lpad((floor(random() * 1e8))::bigint::text, 8, '0'),
    now(), now()) returning id into v_ax;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, created_at)
  values (v_w, v_a, v_tag || '1@g.us', 'Promoção Verão', true, now() - interval '3 minutes') returning id into g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, created_at)
  values (v_w, v_a, v_tag || '2@g.us', 'Avisos', true, now() - interval '2 minutes') returning id into g2;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, created_at)
  values (v_w, v_a2, v_tag || '3@g.us', 'PROMOCAO inverno', true, now() - interval '1 minute') returning id into g3;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w2, v_ax, v_tag || 'x@g.us', 'Promoção de fora', true) returning id into gx;
  set local role authenticated;
  if (select array_agg(s.id order by s.created_at desc) from manywolf.wa_groups_search(v_w, 'promocao') s)
       is distinct from array[g3, g1]
     or (select array_agg(s.id) from manywolf.wa_groups_search(v_w, 'VERAO') s) is distinct from array[g1]
     or (select array_agg(s.id) from manywolf.wa_groups_search(v_w, 'ção') s) is distinct from array[g3, g1]
     or (select array_agg(s.id) from manywolf.wa_groups_search(v_w, 'promoção', v_a) s) is distinct from array[g1]
     or (select count(*) from manywolf.wa_groups_search(v_w, null) s) <> 3
     or exists (select 1 from manywolf.wa_groups_search(v_w, 'fora') s) then
    raise exception 'FALHOU b1: busca sem acento';
  end if;
  -- recentes com o cursor e por nome
  v_ids := array(select s.id from manywolf.wa_groups_search(v_w, null, null, 'recentes', null, null, 2) s);
  if v_ids is distinct from array[g3, g2]
     or array(select s.id from manywolf.wa_groups_search(v_w, null, null, 'recentes',
               (select g.created_at from manywolf.wa_groups g where g.id = g2), g2, 30) s) is distinct from array[g1]
     or array(select s.id from manywolf.wa_groups_search(v_w, null, null, 'nome') s) is distinct from array[g2, g3, g1] then
    raise exception 'FALHOU b2: ordem e cursor';
  end if;
  for v_e in select unnest(array['repeat', 'ordem', 'limite', 'cursor', 'nome_cursor']) loop
    begin
      if v_e = 'repeat' then perform manywolf.wa_groups_search(v_w, repeat('a', 101));
      elsif v_e = 'ordem' then perform manywolf.wa_groups_search(v_w, null, null, 'outra');
      elsif v_e = 'limite' then perform manywolf.wa_groups_search(v_w, null, null, 'recentes', null, null, 501);
      elsif v_e = 'cursor' then perform manywolf.wa_groups_search(v_w, null, null, 'recentes', now(), null);
      else perform manywolf.wa_groups_search(v_w, null, null, 'nome', now(), g1);
      end if;
      raise exception 'FALHOU b3: % aceito', v_e;
    exception when sqlstate '22023' then null;
    end;
  end loop;
  begin
    perform manywolf.wa_groups_search(v_w2, null);
    raise exception 'FALHOU b4: não membro leu';
  exception when sqlstate 'P0002' then null;
  end;
  reset role;

  -- c) catálogo
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('wa_groups_search', 'job_failure_text')) <> 2
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_groups_search' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or not has_function_privilege('authenticated', 'manywolf.wa_groups_search(uuid, text, uuid, text, timestamptz, uuid, int)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_groups_search(uuid, text, uuid, text, timestamptz, uuid, int)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.job_failure_text(text, text)', 'execute') then
    raise exception 'FALHOU c: catálogo ou grants';
  end if;

  raise exception 'OK: B43 (20270182120000): limite do Figma com o motivo na lista de falhas; busca de grupos sem acento e sem maiúscula, por número, recentes com cursor e por nome; não membro P0002';
end
$$;
