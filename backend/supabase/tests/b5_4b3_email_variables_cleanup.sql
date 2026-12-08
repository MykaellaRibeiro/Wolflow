-- Limpeza das variáveis do destinatário depois de 30 dias (B5.4b3, 20261123120000). Antes dela: PENDENTE. Depois:
-- email_variables_cleanup limpa só destinatário em estado final (sent, unknown, failed, bounced, complained) de lote
-- fechado (sent, unknown, failed) há mais de 30 dias; não limpa: lote fechado há 29 dias, lote aberto (retry e
-- sending, com o destinatário em sending), destinatário em sending num lote fechado, nem o que já está sem variables;
-- não apaga linha; vale para todo workspace (o 2º workspace limpa o de 31 dias e guarda o de 29); devolve quantas
-- limpou (as desta montagem mais as de fora dela que já estavam vencidas, contadas antes pela mesma regra escrita
-- aqui); a 2ª chamada limpa 0; cron mw-email-variables-cleanup único, ativo, diário, chamando só a função; só
-- service_role executa; uma versão, SECURITY DEFINER e search_path vazio. Tudo como postgres, numa transação desfeita
-- no fim. Cada chamada guarda o resultado numa variável; a leitura vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid; v_k1 uuid; v_k2 uuid;
  v_vars jsonb := '{"first_name": "Ana", "name": "Ana Souza", "custom": {}}';
  v_other int;
  v_n int; v_n2 int;
  v_rows int;
  v_left text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_variables_cleanup') then
    raise exception 'PENDENTE: limpeza das variáveis depois de 30 dias ainda não aplicada (antes da 20261123120000)';
  end if;

  -- 0) montagem: w1 com a campanha k1 e 7 lotes; w2 com a campanha k2 e 2 lotes. Cada destinatário com contato
  -- próprio (e-mail único), posição e token próprios. Rótulo do caso no nome do contato.
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at, finished_at)
  values (v_w1, 'K1', 'Assunto', 'done', now() - interval '40 days', now() - interval '40 days', now() - interval '29 days')
  returning id into v_k1;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at, finished_at)
  values (v_w2, 'K2', 'Assunto', 'done', now() - interval '40 days', now() - interval '40 days', now() - interval '29 days')
  returning id into v_k2;
  -- lotes: (campanha, número, estado, há quanto tempo fechou)
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key, state, updated_at)
  select x.c, x.n, x.w, 'mw-camp-' || x.c::text || '-' || x.n, x.s, now() - x.age
  from (values
    (v_k1, 1, v_w1, 'sent', interval '31 days'),
    (v_k1, 2, v_w1, 'unknown', interval '31 days'),
    (v_k1, 3, v_w1, 'failed', interval '31 days'),
    (v_k1, 4, v_w1, 'sent', interval '29 days 1 hour'),
    (v_k1, 5, v_w1, 'retry', interval '31 days'),
    (v_k1, 6, v_w1, 'sending', interval '31 days'),
    (v_k1, 7, v_w1, 'sent', interval '31 days'),
    (v_k2, 1, v_w2, 'sent', interval '31 days'),
    (v_k2, 2, v_w2, 'sent', interval '29 days 1 hour')) as x(c, n, w, s, age);
  -- destinatários: (caso, campanha, workspace, lote, posição, estado, variables)
  create temporary table b54b3_cases (label text, c uuid, w uuid, batch int, pos int, status text, vars jsonb,
    contact uuid) on commit drop;
  insert into b54b3_cases (label, c, w, batch, pos, status, vars) values
    ('sent31', v_k1, v_w1, 1, 0, 'sent', v_vars),
    ('bounced31', v_k1, v_w1, 1, 1, 'bounced', v_vars),
    ('complained31', v_k1, v_w1, 1, 2, 'complained', v_vars),
    ('ja_limpo31', v_k1, v_w1, 1, 3, 'sent', null),
    ('unknown31', v_k1, v_w1, 2, 0, 'unknown', v_vars),
    ('failed31', v_k1, v_w1, 3, 0, 'failed', v_vars),
    ('sent29', v_k1, v_w1, 4, 0, 'sent', v_vars),
    ('retry_sending', v_k1, v_w1, 5, 0, 'sending', v_vars),
    ('aberto_sending', v_k1, v_w1, 6, 0, 'sending', v_vars),
    ('fechado_sending', v_k1, v_w1, 7, 0, 'sending', v_vars),
    ('w2_sent31', v_k2, v_w2, 1, 0, 'sent', v_vars),
    ('w2_sent29', v_k2, v_w2, 2, 0, 'sent', v_vars);
  insert into manywolf.contacts (workspace_id, name, email)
  select x.w, x.label, lower(x.label) || '-' || v_tag || '@x.com' from b54b3_cases x;
  update b54b3_cases x set contact = c.id from manywolf.contacts c
  where c.workspace_id = x.w and c.name = x.label and c.email = lower(x.label) || '-' || v_tag || '@x.com';
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, status, batch_no,
    position, unsubscribe_token_hash, variables, sent_at)
  select x.c, x.w, x.contact, lower(x.label) || '-' || v_tag || '@x.com', x.status, x.batch, x.pos,
    encode(sha256(convert_to(v_tag || x.label, 'UTF8')), 'hex'), x.vars,
    case when x.status in ('sent', 'bounced', 'complained') then now() - interval '31 days' end
  from b54b3_cases x;
  get diagnostics v_rows = row_count;
  -- as de fora desta montagem que já estavam vencidas, pela regra escrita aqui (no banco de construção, hoje, 0)
  select count(*) into v_other
  from manywolf.email_campaign_recipients r
  join manywolf.email_campaign_batches b on b.campaign_id = r.campaign_id and b.batch_no = r.batch_no
  where r.workspace_id not in (v_w1, v_w2) and r.variables is not null
    and r.status in ('sent', 'unknown', 'failed', 'bounced', 'complained')
    and b.state in ('sent', 'unknown', 'failed') and b.updated_at < now() - interval '30 days';
  if v_rows <> 12 then raise exception 'FALHOU 0: montagem com % destinatários', v_rows; end if;

  -- 1) 1ª chamada: limpa sent31, bounced31, complained31, unknown31, failed31 e w2_sent31; guarda o resto
  v_n := manywolf.email_variables_cleanup();
  select string_agg(x.label, ',' order by x.label) into v_left
  from b54b3_cases x join manywolf.email_campaign_recipients r on r.contact_id = x.contact and r.campaign_id = x.c
  where r.variables is not distinct from v_vars;
  if v_n <> 6 + v_other
     or v_left is distinct from 'aberto_sending,fechado_sending,retry_sending,sent29,w2_sent29'
     or (select count(*) from manywolf.email_campaign_recipients r where r.campaign_id in (v_k1, v_k2)) <> 12
     or exists (select 1 from b54b3_cases x join manywolf.email_campaign_recipients r
                on r.contact_id = x.contact and r.campaign_id = x.c
                where r.status is distinct from x.status or r.batch_no is distinct from x.batch) then
    raise exception 'FALHOU 1: 1ª limpeza (% de %; ficaram %)', v_n, 6 + v_other, v_left;
  end if;

  -- 2) 2ª chamada: nada mais a limpar
  v_n2 := manywolf.email_variables_cleanup();
  if v_n2 <> 0 then
    raise exception 'FALHOU 2: a 2ª limpeza limpou %', v_n2;
  end if;

  -- 3) cron único (só um job chama a função), ativo, diário às 04:23 UTC
  if (select count(*) from cron.job c where c.command ilike '%email_variables_cleanup%') <> 1
     or (select count(*) from cron.job c where c.jobname = 'mw-email-variables-cleanup' and c.schedule = '23 4 * * *'
         and c.active and c.command = 'select manywolf.email_variables_cleanup()') <> 1 then
    raise exception 'FALHOU 3: cron mw-email-variables-cleanup diferente do esperado';
  end if;

  -- 4) privilégios, versão e atributos
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_variables_cleanup') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_variables_cleanup' and p.prosecdef
                      and p.proconfig = array['search_path=""'])
     or not has_function_privilege('service_role', 'manywolf.email_variables_cleanup()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_variables_cleanup()', 'execute')
     or has_function_privilege('anon', 'manywolf.email_variables_cleanup()', 'execute') then
    raise exception 'FALHOU 4: privilégios, versão ou atributos';
  end if;

  raise exception 'OK: B5.4b3: limpa sent, bounced, complained, unknown e failed de lote fechado há 31 dias, nos 2 workspaces; guarda lote de 29 dias, lote aberto (retry e sending), destinatário em sending e o já limpo; nenhuma linha apagada nem estado mudado; 2ª chamada limpa 0; cron único, ativo, diário às 04:23 UTC; só service_role executa; uma versão, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
