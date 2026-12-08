-- Vendas: entrada genérica, tabela e ligação com contato e origem (B20a, 20270127120000). Antes dela: PENDENTE. Depois:
-- a) fontes (só admin): create devolve id, URL e o segredo uma vez (no Vault, nunca na lista); rotate troca o segredo
--    (o antigo deixa de valer); disable desliga; P0002 (de fora), 42501 (editor), 22023 (plataforma, nome);
-- b) ingestão (só service_role): venda paga nova cria; a mesma entrega 2 vezes = duplicate (1 linha); a mesma venda com
--    outra entrega e o mesmo status = unchanged; reembolso = updated; o status nunca volta; fonte desligada = P0002;
--    campo inválido = 22023; o workspace vem da fonte, nunca do payload; o webhook_events só com o status;
-- c) contato pela regra de chave: e-mail existente (email); só telefone com 1 contato, também sem o 9 (phone);
--    telefone de 2 contatos ou de contato com outro e-mail (ambiguo, sem contato); sem e-mail nem telefone (sem); novo
--    (novo, sem aceite de e-mail marketing);
-- d) isolamento: a mesma order_id em 2 workspaces são 2 vendas; a lista de um não mostra a do outro;
-- e) sales_list (todo papel): período, status, página, P0002 e 22023;
-- f) retenção: e-mail, telefone e rastreio apagados depois de 2 anos (a venda fica); venda apagada depois de 5 anos;
--    webhook_events das vendas com mais de 30 dias saem; cron mw-sales-retention;
-- g) versões, atributos e privilégios.
-- Montagem como postgres; as chamadas de membro como authenticated; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid;
  v_w1 uuid; v_w2 uuid;
  v_src jsonb; v_src2 jsonb; v_rot jsonb; v_off uuid; v_s1 uuid; v_s2 uuid;
  v_r jsonb; v_r2 jsonb;
  v_sale record;
  v_c_mail uuid; v_c_tel uuid; v_c_dup1 uuid; v_c_dup2 uuid; v_c_other uuid;
  v_e jsonb := '{}';
  v_got jsonb;
  v_page jsonb;
  v_secret text;
  -- ontem, no minuto: as datas da venda principal (a lista por período não depende do dia em que o teste roda)
  v_t0 timestamptz := date_trunc('minute', now()) - interval '1 day';
  v_d0 date;
begin
  if not exists (select 1 from information_schema.tables where table_schema = 'manywolf' and table_name = 'sales') then
    raise exception 'PENDENTE: vendas ainda não aplicadas (antes da 20270127120000)';
  end if;

  select u.id into v_u from auth.users u order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w1', 'America/Recife') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_u, 'admin');

  -- a) fontes como admin
  perform set_config('request.jwt.claims', json_build_object('sub', v_u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_src := manywolf.sales_source_create(v_w1, 'generic', '  Checkout da Wolf  ');
  v_off := (manywolf.sales_source_create(v_w1, 'generic', 'Desligada') ->> 'id')::uuid;
  perform manywolf.sales_source_disable(v_w1, v_off);
  perform manywolf.sales_source_disable(v_w1, v_off);
  v_got := manywolf.sales_sources_list(v_w1);
  begin perform manywolf.sales_source_create(v_w2, 'generic', 'x');
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_source_create(v_w1, 'hotmart', 'x');
  exception when others then v_e := v_e || jsonb_build_object('plataforma', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_source_create(v_w1, 'generic', '   ');
  exception when others then v_e := v_e || jsonb_build_object('nome', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_source_rotate(v_w1, gen_random_uuid());
  exception when others then v_e := v_e || jsonb_build_object('rot_fonte', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_source_rotate(v_w1, v_off);
  exception when others then v_e := v_e || jsonb_build_object('rot_desligada', sqlstate || ' ' || sqlerrm); end;
  reset role;
  v_s1 := (v_src ->> 'id')::uuid;
  v_secret := v_src ->> 'secret';
  if v_src ->> 'name' <> 'Checkout da Wolf' or v_src ->> 'provider' <> 'generic'
     or v_src ->> 'url' <> 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-sales-webhook/' || v_s1
     or v_secret !~ '^[0-9a-f]{64}$'
     or (select s.secret from manywolf.sales_source_secret(v_s1) s) is distinct from v_secret
     or exists (select 1 from manywolf.sales_source_secret(v_off))
     or jsonb_array_length(v_got) <> 2 or v_got::text like '%' || v_secret || '%'
     or (select count(*) from jsonb_array_elements(v_got) x where x ? 'secret' or x ? 'secret_vault_id') <> 0
     or (select (x ->> 'enabled')::boolean from jsonb_array_elements(v_got) x where x ->> 'id' = v_off::text) is not false
     or v_e is distinct from jsonb_build_object(
       'fora', 'P0002 Workspace não encontrado.',
       'plataforma', '22023 Plataforma não suportada.',
       'nome', '22023 Informe um nome de até 80 caracteres.',
       'rot_fonte', 'P0002 Fonte de vendas não encontrada.',
       'rot_desligada', '22023 Fonte de vendas desativada.') then
    raise exception 'FALHOU a: fontes % %', v_got, v_e;
  end if;
  -- o editor não gerencia; rotate troca o segredo e o antigo deixa de valer
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_u;
  v_e := '{}';
  set local role authenticated;
  begin perform manywolf.sales_source_create(v_w1, 'generic', 'x');
  exception when others then v_e := v_e || jsonb_build_object('create', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_source_rotate(v_w1, v_s1);
  exception when others then v_e := v_e || jsonb_build_object('rotate', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_sources_list(v_w1);
  exception when others then v_e := v_e || jsonb_build_object('list', sqlstate || ' ' || sqlerrm); end;
  reset role;
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_u;
  set local role authenticated;
  v_rot := manywolf.sales_source_rotate(v_w1, v_s1);
  reset role;
  if v_e is distinct from jsonb_build_object(
       'create', '42501 Só o admin do workspace pode gerenciar as fontes de vendas.',
       'rotate', '42501 Só o admin do workspace pode gerenciar as fontes de vendas.',
       'list', '42501 Só o admin do workspace pode gerenciar as fontes de vendas.')
     or v_rot ->> 'secret' !~ '^[0-9a-f]{64}$' or v_rot ->> 'secret' = v_secret
     or (select s.secret from manywolf.sales_source_secret(v_s1) s) is distinct from v_rot ->> 'secret'
     or (select count(*) from vault.secrets x where x.name = 'mw_sales_source_' || v_s1) <> 1 then
    raise exception 'FALHOU a2: editor ou rotação % %', v_e, v_rot ? 'secret';
  end if;

  -- b) ingestão: nova, a mesma entrega, a mesma venda, reembolso, status que não volta
  v_r := manywolf.sales_ingest(v_s1, 'ev-1', 'PED-1', 'paid', 19700, 'BRL', v_t0,
    'compra+' || v_tag || '@example.com', '+5581987654321', 'Cliente Teste',
    '{"source": "wolflow", "medium": "email", "campaign": "black-friday"}', '{"fbp": "fb.1.1.2"}');
  v_r2 := manywolf.sales_ingest(v_s1, 'ev-1', 'PED-1', 'paid', 19700, 'BRL', v_t0,
    'compra+' || v_tag || '@example.com', '+5581987654321', 'Cliente Teste', null, null);
  v_got := jsonb_build_object('novo', v_r ->> 'status', 'entrega', v_r2 ->> 'status',
    'mesma_venda', manywolf.sales_ingest(v_s1, 'ev-2', 'PED-1', 'paid', 19700, 'BRL', v_t0 + interval '1 minute',
      null, null, null, null, null) ->> 'status',
    'reembolso', manywolf.sales_ingest(v_s1, 'ev-3', 'PED-1', 'refunded', 19700, 'BRL', v_t0 + interval '21 hours',
      null, null, null, null, null) ->> 'status',
    'volta_pago', manywolf.sales_ingest(v_s1, 'ev-4', 'PED-1', 'paid', 19700, 'BRL', v_t0 + interval '22 hours',
      null, null, null, null, null) ->> 'status',
    'chargeback', manywolf.sales_ingest(v_s1, 'ev-5', 'PED-1', 'chargeback', 19700, 'BRL', v_t0 + interval '23 hours',
      null, null, null, null, null) ->> 'status');
  select * into v_sale from manywolf.sales s where s.id = (v_r ->> 'sale_id')::uuid;
  if v_got is distinct from '{"novo": "created", "entrega": "duplicate", "mesma_venda": "unchanged",
       "reembolso": "updated", "volta_pago": "unchanged", "chargeback": "unchanged"}'::jsonb
     or v_r2 ->> 'sale_id' <> v_r ->> 'sale_id'
     or (select count(*) from manywolf.sales s where s.source_id = v_s1) <> 1
     or v_sale.workspace_id <> v_w1 or v_sale.status <> 'refunded' or v_sale.amount_minor <> 19700
     or v_sale.currency <> 'BRL' or v_sale.paid_at <> v_t0 or v_sale.refunded_at <> v_t0 + interval '21 hours'
     or v_sale.canceled_at is not null or v_sale.occurred_at <> v_t0
     or v_sale.email <> 'compra+' || v_tag || '@example.com' or v_sale.phone <> '+5581987654321'
     or v_sale.utm <> '{"source": "wolflow", "medium": "email", "campaign": "black-friday"}'
     or v_sale.tracking <> '{"fbp": "fb.1.1.2"}' or v_sale.match_by <> 'novo'
     or (select count(*) from manywolf.webhook_events w where w.provider = 'sales' and w.event_id like v_s1 || ':%') <> 5
     or exists (select 1 from manywolf.webhook_events w where w.provider = 'sales' and w.event_id like v_s1 || ':%'
                and w.payload - 'status' <> '{}'::jsonb)
     or (select s.last_event_at from manywolf.sales_sources s where s.id = v_s1) is null then
    raise exception 'FALHOU b: ingestão % %', v_got, to_jsonb(v_sale) - 'email' - 'phone';
  end if;
  -- o contato novo: o da venda, sem aceite de e-mail marketing
  if not exists (select 1 from manywolf.contacts c where c.id = v_sale.contact_id and c.workspace_id = v_w1
                 and c.email = 'compra+' || v_tag || '@example.com' and c.phone = '+5581987654321'
                 and c.name = 'Cliente Teste')
     or exists (select 1 from manywolf.contact_email_consents k where k.contact_id = v_sale.contact_id) then
    raise exception 'FALHOU b2: contato novo ausente ou com aceite';
  end if;
  -- fonte desligada, campo inválido, fonte inexistente
  v_e := '{}';
  begin perform manywolf.sales_ingest(v_off, 'ev-x', 'PED-X', 'paid', 1, 'BRL', now(), null, null, null, null, null);
  exception when others then v_e := v_e || jsonb_build_object('desligada', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(gen_random_uuid(), 'ev-x', 'PED-X', 'paid', 1, 'BRL', now(), null, null, null, null, null);
  exception when others then v_e := v_e || jsonb_build_object('inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED-X', 'paid', 1, 'brl', now(), null, null, null, null, null);
  exception when others then v_e := v_e || jsonb_build_object('moeda', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED-X', 'pago', 1, 'BRL', now(), null, null, null, null, null);
  exception when others then v_e := v_e || jsonb_build_object('status', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED-X', 'paid', -1, 'BRL', now(), null, null, null, null, null);
  exception when others then v_e := v_e || jsonb_build_object('valor', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED X', 'paid', 1, 'BRL', now(), null, null, null, null, null);
  exception when others then v_e := v_e || jsonb_build_object('pedido', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED-X', 'paid', 1, 'BRL', now(), 'Fulano@Example.com', null, null,
    null, null);
  exception when others then v_e := v_e || jsonb_build_object('email', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED-X', 'paid', 1, 'BRL', now(), null, '81987654321', null, null,
    null);
  exception when others then v_e := v_e || jsonb_build_object('telefone', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_ingest(v_s1, 'ev-x', 'PED-X', 'paid', 1, 'BRL', now(), null, null, null,
    '{"campanha": "x"}', null);
  exception when others then v_e := v_e || jsonb_build_object('utm', sqlstate || ' ' || sqlerrm); end;
  if v_e is distinct from jsonb_build_object(
       'desligada', 'P0002 Fonte de vendas não encontrada.',
       'inexistente', 'P0002 Fonte de vendas não encontrada.',
       'moeda', '22023 Venda inválida.', 'status', '22023 Venda inválida.', 'valor', '22023 Venda inválida.',
       'pedido', '22023 Venda inválida.', 'email', '22023 Venda inválida.', 'telefone', '22023 Venda inválida.',
       'utm', '22023 Venda inválida.')
     or exists (select 1 from manywolf.sales s where s.order_id = 'PED-X')
     or exists (select 1 from manywolf.webhook_events w where w.provider = 'sales' and w.event_id like '%:ev-x') then
    raise exception 'FALHOU b3: recusas %', v_e;
  end if;

  -- c) contato pela regra de chave
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Por e-mail', 'mail+' || v_tag || '@example.com')
  returning id into v_c_mail;
  -- celular BR gravado sem o 9 casa com o número com o 9 (phone_match_key)
  insert into manywolf.contacts (workspace_id, name, phone) values (v_w1, 'Por telefone', '+558187776666')
  returning id into v_c_tel;
  insert into manywolf.contacts (workspace_id, name, phone) values (v_w1, 'Dup 1', '+5581955554444') returning id into v_c_dup1;
  insert into manywolf.contacts (workspace_id, name, phone) values (v_w1, 'Dup 2', '+5581955554444') returning id into v_c_dup2;
  insert into manywolf.contacts (workspace_id, name, email, phone)
  values (v_w1, 'Outro e-mail', 'outro+' || v_tag || '@example.com', '+5581933332222') returning id into v_c_other;
  perform manywolf.sales_ingest(v_s1, 'c-1', 'C-1', 'paid', 1, 'BRL', now(), 'mail+' || v_tag || '@example.com',
    '+5581955554444', null, null, null);
  perform manywolf.sales_ingest(v_s1, 'c-2', 'C-2', 'paid', 1, 'BRL', now(), null, '+5581987776666', null, null, null);
  perform manywolf.sales_ingest(v_s1, 'c-3', 'C-3', 'paid', 1, 'BRL', now(), null, '+5581955554444', null, null, null);
  perform manywolf.sales_ingest(v_s1, 'c-4', 'C-4', 'paid', 1, 'BRL', now(), 'novo2+' || v_tag || '@example.com',
    '+5581933332222', null, null, null);
  perform manywolf.sales_ingest(v_s1, 'c-5', 'C-5', 'paid', 1, 'BRL', now(), null, null, null, null, null);
  perform manywolf.sales_ingest(v_s1, 'c-6', 'C-6', 'paid', 1, 'BRL', now(), null, '+5581911110000', null, null, null);
  v_got := jsonb_build_object(
    'email', (select jsonb_build_array(s.match_by, s.contact_id = v_c_mail) from manywolf.sales s
      where s.source_id = v_s1 and s.order_id = 'C-1'),
    'telefone', (select jsonb_build_array(s.match_by, s.contact_id = v_c_tel) from manywolf.sales s
      where s.source_id = v_s1 and s.order_id = 'C-2'),
    'dois', (select jsonb_build_array(s.match_by, s.contact_id is null) from manywolf.sales s
      where s.source_id = v_s1 and s.order_id = 'C-3'),
    'outro_email', (select jsonb_build_array(s.match_by, s.contact_id is null) from manywolf.sales s
      where s.source_id = v_s1 and s.order_id = 'C-4'),
    'sem', (select jsonb_build_array(s.match_by, s.contact_id is null) from manywolf.sales s
      where s.source_id = v_s1 and s.order_id = 'C-5'),
    'so_telefone_novo', (select jsonb_build_array(s.match_by, c.phone, c.email is null) from manywolf.sales s
      join manywolf.contacts c on c.id = s.contact_id where s.source_id = v_s1 and s.order_id = 'C-6'));
  if v_got is distinct from jsonb_build_object('email', '["email", true]'::jsonb, 'telefone', '["phone", true]'::jsonb,
       'dois', '["ambiguo", true]'::jsonb, 'outro_email', '["ambiguo", true]'::jsonb, 'sem', '["sem", true]'::jsonb,
       'so_telefone_novo', '["novo", "+5581911110000", true]'::jsonb)
     or exists (select 1 from manywolf.contacts c where c.workspace_id = v_w1 and c.email = 'novo2+' || v_tag || '@example.com')
     or (select c.email from manywolf.contacts c where c.id = v_c_tel) is not null then
    raise exception 'FALHOU c: contato %', v_got;
  end if;

  -- d) isolamento: a fonte de w2 grava em w2; a mesma order_id em w2 é outra venda
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w2, v_u, 'admin');
  set local role authenticated;
  v_src2 := manywolf.sales_source_create(v_w2, 'generic', 'Outra');
  reset role;
  delete from manywolf.memberships m where m.workspace_id = v_w2 and m.user_id = v_u;
  v_s2 := (v_src2 ->> 'id')::uuid;
  v_r := manywolf.sales_ingest(v_s2, 'ev-1', 'PED-1', 'paid', 500, 'USD', now(), 'compra+' || v_tag || '@example.com',
    null, null, null, null);
  if v_r ->> 'status' <> 'created'
     or (select s.workspace_id from manywolf.sales s where s.id = (v_r ->> 'sale_id')::uuid) <> v_w2
     or (select c.workspace_id from manywolf.sales s join manywolf.contacts c on c.id = s.contact_id
         where s.id = (v_r ->> 'sale_id')::uuid) <> v_w2
     or (select count(*) from manywolf.sales s where s.order_id = 'PED-1' and s.workspace_id in (v_w1, v_w2)) <> 2 then
    raise exception 'FALHOU d: isolamento %', v_r;
  end if;

  -- e) sales_list: viewer lê; só o próprio workspace; período, status e página
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_u;
  v_e := '{}';
  set local role authenticated;
  v_page := manywolf.sales_list(v_w1, current_date - 30, current_date + 1, null, null, 3);
  v_got := manywolf.sales_list(v_w1, current_date - 30, current_date + 1, null, v_page ->> 'next_cursor', 100);
  v_d0 := (v_t0 at time zone 'America/Recife')::date;
  v_r := manywolf.sales_list(v_w1, v_d0, v_d0, 'refunded', null, 50);
  begin perform manywolf.sales_list(v_w2, current_date, current_date, null, null, 50);
  exception when others then v_e := v_e || jsonb_build_object('fora', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_list(v_w1, current_date, current_date - 1, null, null, 50);
  exception when others then v_e := v_e || jsonb_build_object('periodo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_list(v_w1, current_date - 92, current_date, null, null, 50);
  exception when others then v_e := v_e || jsonb_build_object('periodo_longo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_list(v_w1, current_date, current_date, 'pago', null, 50);
  exception when others then v_e := v_e || jsonb_build_object('status', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_list(v_w1, current_date, current_date, null, 'xx', 50);
  exception when others then v_e := v_e || jsonb_build_object('pagina', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.sales_list(v_w1, current_date, current_date, null, null, 0);
  exception when others then v_e := v_e || jsonb_build_object('limite', sqlstate || ' ' || sqlerrm); end;
  reset role;
  if jsonb_array_length(v_page -> 'items') <> 3 or v_page ->> 'next_cursor' is null
     or jsonb_array_length(v_got -> 'items') <> 4 or v_got ->> 'next_cursor' is not null
     or exists (select 1 from jsonb_array_elements((v_page -> 'items') || (v_got -> 'items')) x
                where (x ->> 'id')::uuid not in (select s.id from manywolf.sales s where s.workspace_id = v_w1))
     or (select count(distinct x ->> 'id') from jsonb_array_elements((v_page -> 'items') || (v_got -> 'items')) x) <> 7
     or jsonb_array_length(v_r -> 'items') <> 1
     or (v_r -> 'items' -> 0) - 'id' - 'contact' - 'source' - 'meta' - 'campanha' <> jsonb_build_object('order_id', 'PED-1', 'status', 'refunded',
       'amount_minor', 19700, 'currency', 'BRL', 'occurred_at', v_t0,
       'paid_at', v_t0, 'refunded_at', v_t0 + interval '21 hours', 'canceled_at', null,
       'email', 'compra+' || v_tag || '@example.com', 'phone', '+5581987654321', 'match_by', 'novo',
       'utm', '{"source": "wolflow", "medium": "email", "campaign": "black-friday"}'::jsonb)
     or v_r -> 'items' -> 0 -> 'source' <> jsonb_build_object('id', v_s1, 'name', 'Checkout da Wolf')
     or v_r -> 'items' -> 0 -> 'contact' <> jsonb_build_object('id', v_sale.contact_id, 'name', 'Cliente Teste')
     or v_e is distinct from jsonb_build_object(
       'fora', 'P0002 Workspace não encontrado.',
       'periodo', '22023 Escolha um período de 1 a 92 dias.',
       'periodo_longo', '22023 Escolha um período de 1 a 92 dias.',
       'status', '22023 Filtro de status inválido.',
       'pagina', '22023 Página inválida. Recarregue a lista.',
       'limite', '22023 Escolha de 1 a 100 vendas por página.') then
    raise exception 'FALHOU e: sales_list % % % %', jsonb_array_length(v_page -> 'items'), jsonb_array_length(v_got -> 'items'),
      v_r -> 'items' -> 0, v_e;
  end if;

  -- f) retenção: 1 ano fica; 3 anos perde e-mail, telefone e rastreio; 6 anos sai; webhook_events de 31 dias sai
  update manywolf.sales s set occurred_at = now() - interval '1 year' where s.workspace_id = v_w1 and s.order_id = 'C-1';
  update manywolf.sales s set occurred_at = now() - interval '3 years' where s.workspace_id = v_w1 and s.order_id = 'PED-1';
  update manywolf.sales s set occurred_at = now() - interval '6 years' where s.workspace_id = v_w1 and s.order_id = 'C-2';
  update manywolf.webhook_events w set received_at = now() - interval '31 days'
  where w.provider = 'sales' and w.event_id = v_s1 || ':ev-1';
  v_got := manywolf.sales_retention();
  v_r := manywolf.sales_retention();
  if (v_got ->> 'anonimizadas')::int < 1 or (v_got ->> 'apagadas')::int < 1 or (v_got ->> 'eventos')::int < 1
     or (v_r ->> 'anonimizadas')::int <> 0 or (v_r ->> 'apagadas')::int <> 0
     or not exists (select 1 from manywolf.sales s where s.workspace_id = v_w1 and s.order_id = 'PED-1'
                    and s.email is null and s.phone is null and s.tracking is null and s.pii_cleared_at is not null
                    and s.amount_minor = 19700 and s.utm is not null and s.contact_id is not null)
     or not exists (select 1 from manywolf.sales s where s.workspace_id = v_w1 and s.order_id = 'C-1'
                    and s.email is not null and s.pii_cleared_at is null)
     or exists (select 1 from manywolf.sales s where s.workspace_id = v_w1 and s.order_id = 'C-2')
     or exists (select 1 from manywolf.webhook_events w where w.provider = 'sales' and w.event_id = v_s1 || ':ev-1')
     or not exists (select 1 from manywolf.webhook_events w where w.provider = 'sales' and w.event_id = v_s1 || ':ev-2')
     or (select count(*) from cron.job j where j.jobname = 'mw-sales-retention'
         and j.command like '%manywolf.sales_retention()%') <> 1 then
    raise exception 'FALHOU f: retenção % %', v_got, v_r;
  end if;

  -- g) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('sales_source_create', 'sales_source_rotate', 'sales_source_disable',
        'sales_sources_list', 'sales_list', 'sales_ingest', 'sales_source_secret', 'sales_contact_link',
        'sales_status_rank', 'sales_retention')) <> 10
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('sales_source_create', 'sales_source_rotate',
                  'sales_source_disable', 'sales_sources_list', 'sales_list', 'sales_ingest', 'sales_source_secret')
                  and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']))
     or not has_function_privilege('authenticated', 'manywolf.sales_source_create(uuid, text, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.sales_source_rotate(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.sales_source_disable(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.sales_sources_list(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.sales_list(uuid, date, date, text, text, integer)', 'execute')
     or has_function_privilege('anon', 'manywolf.sales_list(uuid, date, date, text, text, integer)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz, text, text, text, jsonb, jsonb)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.sales_ingest(uuid, text, text, text, bigint, text, timestamptz, text, text, text, jsonb, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.sales_source_secret(uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.sales_source_secret(uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.sales_contact_link(uuid, text, text, text)', 'execute')
     or has_function_privilege('service_role', 'manywolf.sales_retention()', 'execute')
     or has_function_privilege('authenticated', 'manywolf.sales_retention()', 'execute')
     or has_table_privilege('authenticated', 'manywolf.sales', 'select')
     or has_table_privilege('service_role', 'manywolf.sales', 'select')
     or has_table_privilege('authenticated', 'manywolf.sales_sources', 'select')
     or has_table_privilege('anon', 'manywolf.sales_sources', 'select') then
    raise exception 'FALHOU g: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B20a: fontes só do admin com o segredo uma vez no Vault e a rotação que invalida o antigo; ingestão idempotente pela entrega e pela venda, status que só avança, workspace pela fonte; contato pela regra de chave (e-mail, telefone único também sem o 9, ambíguo, sem, novo sem aceite); isolamento; lista por período, status e página; retenção de 2 e 5 anos e dos eventos; versões e privilégios (rollback proposital)';
end
$$;
