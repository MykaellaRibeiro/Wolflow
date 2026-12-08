-- Apagar cliente de vez (B40, 20270178120000). Antes dela: PENDENTE. Depois:
-- a) pedido (workspace_delete_request): sem equipe (bloqueado) 42501; ativa 22023 "Arquive a empresa antes de apagar.";
--    nome errado 22023 "Digite o nome da empresa para confirmar."; empresa com autorização de raiz reservada e empresa
--    com domínio numa raiz reservada 22023 "Esta empresa é da Wolf e não pode ser apagada."; feliz (caixa e espaços das
--    pontas não importam) marca e põe na fila sem apagar nada; repetido devolve o mesmo registro; o Wolf Gestão do
--    banco é protegido;
-- b) a marcada some das arquivadas (workspaces_list), aparece "apagando" na workspace_deletions_list e não restaura
--    nem renomeia (22023);
-- c) worker: a vez traz o número, o domínio, os arquivos e os prefixos; falha transitória da Evolution volta para a
--    fila e a que não é transitória fica 'failed' com o aviso, e nas duas o banco fica intacto; o finish recusa sem os 4
--    passos; token velho PT409; novo pedido do que falhou volta para a fila;
-- d) caminho feliz: nenhuma linha com o workspace_id em nenhuma tabela, segredos do Vault e eventos dos webhooks fora;
--    o outro workspace intacto; a auditoria fica com cada passo 'ok'; repetição: o pedido P0002, o finish PT409;
-- e) catálogo: 1 versão, SECURITY DEFINER e search_path vazio; a tela só chama o pedido e a lista; a tabela sem
--    privilégio para authenticated, com RLS e sem FK; o cron mw-workspace-purge.
-- Usa 1 usuário @wolfgestao.com que já existe em auth.users; tudo é desfeito no fim.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  u_s uuid; e_s text;
  w_c uuid; w_o uuid; w_a uuid; w_g uuid; w_r uuid;
  v_ws uuid; v_acc uuid; v_ct uuid; v_cv uuid; v_wa uuid; v_g uuid; v_src uuid; v_sec uuid; v_i int;
  v_phone text;
  v_r jsonb; v_e text; v_c jsonb; v_id uuid; v_tok uuid;
  v_before_c jsonb; v_before_o jsonb; v_count jsonb;
  v_rel record; v_n bigint;
begin
  if to_regclass('manywolf.workspace_deletions') is null then
    raise exception 'PENDENTE: apagar cliente de vez ainda não aplicado (antes da 20270178120000)';
  end if;
  select u.id, lower(btrim(u.email)) into u_s, e_s from auth.users u where manywolf.wolf_staff_email_ok(u.email)
  order by u.created_at, u.id limit 1;
  if u_s is null then
    raise exception 'FALHOU: precisa de 1 usuário @wolfgestao.com em auth.users';
  end if;
  insert into manywolf.wolf_staff as s (user_id, email, verified_at) values (u_s, e_s, now())
  on conflict (user_id) do update set email = excluded.email, verified_at = now(), blocked_at = null;

  -- B42c (20270181120000): só arquivada há 24 h pode ser apagada; arquivadas há 25 h valem antes e depois dela
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Cliente', now() - interval '25 hours')
  returning id into w_c;
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Outro', now() - interval '25 hours')
  returning id into w_o;
  insert into manywolf.workspaces (name) values (v_tag || ' Ativa') returning id into w_a;
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Wolf', now() - interval '25 hours')
  returning id into w_g;
  insert into manywolf.workspaces (name, archived_at) values (v_tag || ' Reservado', now() - interval '25 hours')
  returning id into w_r;
  insert into manywolf.email_domain_root_grants (workspace_id, root) values (w_g, 'wolfgestao.com');
  insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
  values (w_r, 'n-' || v_tag || '.wolfaceleradora.com', v_tag || '-rsr', 'verified');

  -- o cliente e o outro com o mesmo conteúdo: Instagram com token, contato, conversa, mensagem, comentário; WhatsApp com
  -- grupo e foto; e-mail com domínio, imagem e bloqueio; arquivo de fluxo; vendas e Meta com segredo; eventos crus
  v_i := 0;
  foreach v_ws in array array[w_c, w_o] loop
    v_i := v_i + 1;
    v_sec := vault.create_secret('t', 'mw_ig_token_' || v_tag || v_i, '');
    insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, vault_secret_id)
    values (v_ws, v_tag || v_i || '_ig', 'connected', v_sec) returning id into v_acc;
    v_ct := manywolf.upsert_ig_contact(v_ws, v_tag || v_i || '_c', 'c');
    v_cv := manywolf.upsert_ig_conversation(v_ws, v_acc, v_ct);
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status)
    values (v_ws, v_cv, 'inbound', 'oi', 'received');
    insert into manywolf.ig_comments (workspace_id, ig_account_id, comment_id, commented_at, contact_id)
    values (v_ws, v_acc, v_tag || v_i || '_cm', now(), v_ct);
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('instagram', v_tag || v_i || '_ev', jsonb_build_object('entry_id', v_tag || v_i || '_ig'));
    v_phone := '55' || lpad((floor(random() * 1e11))::bigint::text, 11, '0');
    insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
    values (v_ws, 'evolution', 'mw-' || v_tag || v_i, 'connected', v_phone, now(), now()) returning id into v_wa;
    insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, picture_path)
    values (v_ws, v_wa, v_tag || v_i || '@g.us', 'G', true, 'gp-' || md5(v_tag || v_i) || '.jpg') returning id into v_g;
    insert into manywolf.wa_group_participants (workspace_id, group_id, participant_jid, is_base, changed_at, contact_id)
    values (v_ws, v_g, v_tag || v_i || 'd@s.whatsapp.net', false, now(), v_ct);
    insert into manywolf.webhook_events (provider, event_id, payload)
    values ('evolution', v_tag || v_i || '_wa', jsonb_build_object('instance', 'mw-' || v_tag || v_i));
    insert into manywolf.email_domains (workspace_id, name, resend_domain_id, status)
    values (v_ws, 'a-' || v_tag || v_i || '.com.br', v_tag || v_i || '-rs', 'pending');
    insert into manywolf.email_assets (workspace_id, id, sha256, content_type, bytes, path, created_by)
    select v_ws, x.id, repeat('d', 64), 'image/png', 10, x.id::text || '.png', u_s from (select gen_random_uuid() id) x;
    insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_ws, v_tag || '@exemplo.com', 'bounced');
    insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by)
    select x.id, v_ws, 'image', 'image/png', 10, repeat('a', 64), 'f.png', v_ws || '/' || x.id || '.png', u_s
    from (select gen_random_uuid() id) x;
    insert into manywolf.sales_sources (workspace_id, name, secret_vault_id)
    values (v_ws, 'Loja', vault.create_secret('s', 'mw_sales_' || v_tag || v_i, '')) returning id into v_src;
    insert into manywolf.webhook_events (provider, event_id, payload, status)
    values ('sales', v_src::text || ':' || v_tag, '{"status": "paid"}', 'processed');
    insert into manywolf.meta_capi_settings (workspace_id, pixel_id, token_vault_id)
    values (v_ws, '123456789', vault.create_secret('m', 'mw_meta_' || v_tag || v_i, ''));
  end loop;

  -- contagem por tabela de manywolf com workspace_id
  v_before_c := '{}'; v_before_o := '{}';
  for v_rel in select c.relname from pg_catalog.pg_class c join pg_catalog.pg_namespace s on s.oid = c.relnamespace
               where s.nspname = 'manywolf' and c.relkind = 'r' and c.relname <> 'workspace_deletions'
                 and exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.oid
                             and a.attname = 'workspace_id' and not a.attisdropped) loop
    execute format('select count(*) from manywolf.%I where workspace_id = $1', v_rel.relname) into v_n using w_c;
    if v_n > 0 then v_before_c := v_before_c || jsonb_build_object(v_rel.relname, v_n); end if;
    execute format('select count(*) from manywolf.%I where workspace_id = $1', v_rel.relname) into v_n using w_o;
    if v_n > 0 then v_before_o := v_before_o || jsonb_build_object(v_rel.relname, v_n); end if;
  end loop;

  -- a) o pedido
  perform set_config('request.jwt.claims', json_build_object('sub', u_s, 'role', 'authenticated')::text, true);
  update manywolf.wolf_staff s set blocked_at = now() where s.user_id = u_s;
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_c, v_tag || ' Cliente');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  if v_e is distinct from '42501 Acesso só para a equipe Wolf.' then raise exception 'FALHOU a1: %', v_e; end if;
  update manywolf.wolf_staff s set blocked_at = null where s.user_id = u_s;
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_a, v_tag || ' Ativa');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Arquive a empresa antes de apagar.' then raise exception 'FALHOU a2: %', v_e; end if;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_c, v_tag || ' Client');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Digite o nome da empresa para confirmar.' then raise exception 'FALHOU a3: %', v_e; end if;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_g, v_tag || ' Wolf');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Esta empresa é da Wolf e não pode ser apagada.' then raise exception 'FALHOU a4: %', v_e; end if;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_r, v_tag || ' Reservado');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Esta empresa é da Wolf e não pode ser apagada.' then raise exception 'FALHOU a5: %', v_e; end if;
  v_r := manywolf.workspace_delete_request(w_c, '  ' || upper(v_tag) || ' cliente ');
  reset role;
  v_id := (v_r ->> 'id')::uuid;
  if v_r ->> 'status' <> 'apagando' or v_r ->> 'name' <> v_tag || ' Cliente'
     or (select w.delete_requested_at from manywolf.workspaces w where w.id = w_c) is null
     or (select count(*) from manywolf.workspace_deletions d where d.workspace_id = w_c and d.status = 'pending'
         and d.requested_by = u_s) <> 1 then
    raise exception 'FALHOU a6: %', v_r;
  end if;
  set local role authenticated;
  if (manywolf.workspace_delete_request(w_c, v_tag || ' Cliente') ->> 'id')::uuid <> v_id then
    raise exception 'FALHOU a7: o pedido repetido criou outro registro';
  end if;
  reset role;
  if exists (select 1 from manywolf.workspaces w where w.id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf')
     and not manywolf.workspace_delete_protected('aee72acf-eaca-466b-b3b1-3d05c90800cf') then
    raise exception 'FALHOU a8: o Wolf Gestão não está protegido';
  end if;

  -- b) a tela
  set local role authenticated;
  if exists (select 1 from manywolf.workspaces_list(v_tag, true) l where l.id = w_c)
     or not exists (select 1 from manywolf.workspaces_list(v_tag, true) l where l.id = w_o) then
    raise exception 'FALHOU b1: a marcada nas arquivadas';
  end if;
  if not exists (select 1 from manywolf.workspace_deletions_list() l where l.id = v_id and l.status = 'apagando'
                 and l.failed_step is null) then
    raise exception 'FALHOU b2: a marcada não aparece apagando';
  end if;
  v_e := null;
  begin
    perform manywolf.workspace_restore(w_c);
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Esta empresa está sendo apagada e não pode ser restaurada.' then
    raise exception 'FALHOU b3: %', v_e;
  end if;
  v_e := null;
  begin
    perform manywolf.workspace_rename(w_c, v_tag || ' Novo');
  exception when others then v_e := sqlstate || ' ' || sqlerrm;
  end;
  if v_e is distinct from '22023 Esta empresa está sendo apagada.' then raise exception 'FALHOU b4: %', v_e; end if;
  reset role;

  -- c) worker: esta empresa primeiro na vez
  update manywolf.workspace_deletions d set next_run_at = '-infinity' where d.id = v_id;
  v_c := manywolf.workspace_deletion_claim();
  v_tok := (v_c ->> 'token')::uuid;
  if v_c ->> 'kind' <> 'run' or (v_c ->> 'id')::uuid <> v_id or (v_c ->> 'protected')::boolean
     or v_c -> 'whatsapp' -> 0 ->> 'instance' <> 'mw-' || v_tag || '1'
     or v_c -> 'domains' -> 0 ->> 'resend_domain_id' <> v_tag || '1-rs'
     or (select sum(jsonb_array_length(f -> 'paths')) from jsonb_array_elements(v_c -> 'files') f) <> 3
     or v_c -> 'prefixes' <> jsonb_build_array(
          jsonb_build_object('bucket', 'mw-flow-assets', 'prefix', w_c::text || '/'),
          jsonb_build_object('bucket', 'mw-contact-imports', 'prefix', w_c::text || '/')) then
    raise exception 'FALHOU c1: %', v_c - 'token';
  end if;
  v_e := null;
  begin
    perform manywolf.workspace_deletion_finish(v_id, v_tok);
  exception when others then v_e := sqlstate;
  end;
  if v_e is distinct from '22023' then raise exception 'FALHOU c2: finish sem os passos: %', v_e; end if;
  v_r := manywolf.workspace_deletion_fail(v_id, v_tok, 'whatsapp', 'evolution_503', true);
  if v_r <> '{"notify": false, "status": "pending"}'::jsonb then raise exception 'FALHOU c3: %', v_r; end if;
  v_e := null;
  begin
    perform manywolf.workspace_deletion_step(v_id, v_tok, 'whatsapp', '{}');
  exception when others then v_e := sqlstate;
  end;
  if v_e is distinct from 'PT409' then raise exception 'FALHOU c4: token velho: %', v_e; end if;
  update manywolf.workspace_deletions d set next_run_at = '-infinity' where d.id = v_id;
  v_c := manywolf.workspace_deletion_claim();
  v_tok := (v_c ->> 'token')::uuid;
  if (v_c ->> 'id')::uuid <> v_id or (v_c ->> 'attempt')::int <> 2 then raise exception 'FALHOU c5: %', v_c - 'token'; end if;
  v_r := manywolf.workspace_deletion_fail(v_id, v_tok, 'whatsapp', 'evolution_401', false);
  if v_r ->> 'status' <> 'failed' or not (v_r ->> 'notify')::boolean or v_r ->> 'name' <> v_tag || ' Cliente'
     or v_r ->> 'step' <> 'whatsapp' or v_r ->> 'error' <> 'evolution_401' or v_r ->> 'email' <> e_s then
    raise exception 'FALHOU c6: %', v_r;
  end if;
  -- o banco intacto depois das duas falhas
  v_count := '{}';
  for v_rel in select c.relname from pg_catalog.pg_class c join pg_catalog.pg_namespace s on s.oid = c.relnamespace
               where s.nspname = 'manywolf' and c.relkind = 'r' and c.relname <> 'workspace_deletions'
                 and exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.oid
                             and a.attname = 'workspace_id' and not a.attisdropped) loop
    execute format('select count(*) from manywolf.%I where workspace_id = $1', v_rel.relname) into v_n using w_c;
    if v_n > 0 then v_count := v_count || jsonb_build_object(v_rel.relname, v_n); end if;
  end loop;
  if v_count <> v_before_c or jsonb_typeof(v_before_c -> 'contacts') is null then
    raise exception 'FALHOU c7: a falha mexeu no banco';
  end if;
  set local role authenticated;
  if not exists (select 1 from manywolf.workspace_deletions_list() l where l.id = v_id and l.status = 'falhou'
                 and l.failed_step = 'whatsapp') then
    raise exception 'FALHOU c8: a falha não aparece na tela';
  end if;
  v_r := manywolf.workspace_delete_request(w_c, v_tag || ' Cliente');
  reset role;
  if (select d.status || ':' || d.attempts || ':' || d.requests from manywolf.workspace_deletions d where d.id = v_id)
     <> 'pending:0:2' then
    raise exception 'FALHOU c9: o novo pedido não voltou para a fila';
  end if;

  -- d) caminho feliz
  update manywolf.workspace_deletions d set next_run_at = '-infinity' where d.id = v_id;
  v_c := manywolf.workspace_deletion_claim();
  v_tok := (v_c ->> 'token')::uuid;
  if (v_c ->> 'id')::uuid <> v_id then raise exception 'FALHOU d1: outra empresa na vez'; end if;
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'whatsapp', '{"numeros": 1}');
  -- B42c: a assinatura no Meta sai antes do token (o passo instagram_meta, gravado pela Edge)
  if to_regprocedure('manywolf.workspace_deletion_ig_tokens(uuid, uuid)') is not null then
    perform manywolf.workspace_deletion_step(v_id, v_tok, 'instagram_meta', '{"contas": 1}');
  end if;
  v_r := manywolf.workspace_deletion_instagram(v_id, v_tok);
  if (v_r ->> 'tokens')::int <> 1 or (v_r ->> 'eventos')::int <> 1
     or exists (select 1 from vault.secrets s where s.name = 'mw_ig_token_' || v_tag || '1') then
    raise exception 'FALHOU d2: %', v_r;
  end if;
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'email', '{"dominios": 1}');
  perform manywolf.workspace_deletion_step(v_id, v_tok, 'storage', '{"arquivos": 3}');
  v_r := manywolf.workspace_deletion_finish(v_id, v_tok);
  -- B42c: o finish conta também os links de resultados (0 aqui)
  if v_r - 'links_resultados' <> '{"step": "database", "status": "ok", "segredos": 2, "eventos_whatsapp": 1, "eventos_vendas": 1, "workspace": 1}'::jsonb
     or coalesce((v_r ->> 'links_resultados')::int, 0) <> 0 then
    raise exception 'FALHOU d3: %', v_r;
  end if;
  v_count := '{}';
  for v_rel in select c.relname from pg_catalog.pg_class c join pg_catalog.pg_namespace s on s.oid = c.relnamespace
               where s.nspname = 'manywolf' and c.relkind = 'r' and c.relname <> 'workspace_deletions'
                 and exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.oid
                             and a.attname = 'workspace_id' and not a.attisdropped) loop
    execute format('select count(*) from manywolf.%I where workspace_id = $1', v_rel.relname) into v_n using w_c;
    if v_n > 0 then v_count := v_count || jsonb_build_object(v_rel.relname, v_n); end if;
  end loop;
  if v_count <> '{}'::jsonb or exists (select 1 from manywolf.workspaces w where w.id = w_c)
     or exists (select 1 from vault.secrets s where s.name like 'mw\_%' || v_tag || '1')
     or exists (select 1 from manywolf.webhook_events e where e.event_id like v_tag || '1\_%') then
    raise exception 'FALHOU d4: sobrou dado da empresa: %', v_count;
  end if;
  v_count := '{}';
  for v_rel in select c.relname from pg_catalog.pg_class c join pg_catalog.pg_namespace s on s.oid = c.relnamespace
               where s.nspname = 'manywolf' and c.relkind = 'r' and c.relname <> 'workspace_deletions'
                 and exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.oid
                             and a.attname = 'workspace_id' and not a.attisdropped) loop
    execute format('select count(*) from manywolf.%I where workspace_id = $1', v_rel.relname) into v_n using w_o;
    if v_n > 0 then v_count := v_count || jsonb_build_object(v_rel.relname, v_n); end if;
  end loop;
  if v_count <> v_before_o or (select count(*) from vault.secrets s where s.name like 'mw\_%' || v_tag || '2') <> 3
     or (select count(*) from manywolf.webhook_events e where e.event_id like v_tag || '2\_%') <> 2 then
    raise exception 'FALHOU d5: o outro workspace mudou';
  end if;
  if (select d.status || ':' || (select string_agg(k.key || '=' || (k.value ->> 'status'), ',' order by k.key)
                                 from jsonb_each(d.steps) k where k.key <> 'instagram_meta')
      from manywolf.workspace_deletions d where d.id = v_id)
     <> 'done:database=ok,email=ok,instagram=ok,storage=ok,whatsapp=ok' then
    raise exception 'FALHOU d6: a auditoria';
  end if;
  set local role authenticated;
  v_e := null;
  begin
    perform manywolf.workspace_delete_request(w_c, v_tag || ' Cliente');
  exception when others then v_e := sqlstate;
  end;
  reset role;
  if v_e is distinct from 'P0002' then raise exception 'FALHOU d7: pedido depois de apagada: %', v_e; end if;
  v_e := null;
  begin
    perform manywolf.workspace_deletion_finish(v_id, v_tok);
  exception when others then v_e := sqlstate;
  end;
  if v_e is distinct from 'PT409' then raise exception 'FALHOU d8: finish repetido: %', v_e; end if;

  -- e) catálogo
  if exists (select 1 from unnest(array['workspace_delete_request', 'workspace_deletions_list', 'workspace_deletion_claim',
        'workspace_deletion_step', 'workspace_deletion_instagram', 'workspace_deletion_fail', 'workspace_deletion_finish',
        'workspace_delete_protected', 'workspaces_list', 'workspace_restore', 'workspace_rename']) f(n)
      where (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
             where s.nspname = 'manywolf' and p.proname = f.n) <> 1
         or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace s on s.oid = p.pronamespace
                        where s.nspname = 'manywolf' and p.proname = f.n and p.prosecdef
                          and p.proconfig = array['search_path=""'])) then
    raise exception 'FALHOU e1: versão, SECURITY DEFINER ou search_path';
  end if;
  if not has_function_privilege('authenticated', 'manywolf.workspace_delete_request(uuid, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.workspace_deletions_list()', 'execute')
     or has_function_privilege('anon', 'manywolf.workspace_delete_request(uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.workspace_deletion_claim()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.workspace_deletion_finish(uuid, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.workspace_deletion_finish(uuid, uuid)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.workspace_deletions', 'select')
     or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'manywolf.workspace_deletions'::regclass)
     or exists (select 1 from pg_catalog.pg_constraint c
                where c.conrelid = 'manywolf.workspace_deletions'::regclass and c.contype = 'f')
     or not exists (select 1 from cron.job j where j.jobname = 'mw-workspace-purge' and j.schedule = '* * * * *'
                    and j.command like '%/functions/v1/mw-workspace-purge%' and j.command like '%mw_cron_secret%') then
    raise exception 'FALHOU e2: grants, RLS, FK ou cron';
  end if;

  raise exception 'OK: B40 (20270178120000): pedido só da equipe, com a empresa arquivada e o nome; Wolf protegida; falha da Evolution não apaga o banco; caminho feliz apaga tudo da empresa e só dela; auditoria fica; repetição idempotente';
end
$$;
