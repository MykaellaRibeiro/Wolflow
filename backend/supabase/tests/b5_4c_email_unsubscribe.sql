-- Descadastro (B5.4c, 20261103120000). Antes dela: PENDENTE. Depois: email_unsubscribe(p_token_hash), só service_role,
-- devolve invalid (sem efeito) para hash nulo, vazio, em maiúsculas, curto, longo, fora do hex e desconhecido; ok com o
-- from_name do snapshot, a linha unsubscribed na lista e o unsubscribed_at do destinatário; repetir dá already sem
-- mudar nada; outro destinatário com o mesmo e-mail no workspace (outra campanha) dá already e marca o dele; e-mail já
-- bloqueado por devolução dá already e o motivo fica bounced; o mesmo e-mail em outro workspace dá ok na lista dele;
-- destinatário sem snapshot dá ok sem from_name; nenhum resultado traz o e-mail; anon e authenticated não executam;
-- uma versão, SECURITY DEFINER e search_path vazio. Cada chamada guarda o resultado numa variável; a leitura vem no
-- comando seguinte. As chamadas rodam como service_role; a montagem e as leituras, como postgres.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid; v_w2 uuid;
  c_a uuid; c_b uuid; c_c uuid; c_d uuid; c_w2 uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid; v_c4 uuid;
  r_a1 uuid; r_b1 uuid; r_a2 uuid; r_c1 uuid; r_d4 uuid; r_w2 uuid;
  v_r jsonb; v_r2 jsonb; v_r3 jsonb; v_r4 jsonb;
  v_e jsonb := '{}'::jsonb;
  v_at timestamptz; v_sup_at timestamptz;
  v_n int;
  v_bad text[];
  v_bad_r jsonb := '[]'::jsonb;
  v_txt text;
  h_a2 text; h_c1 text; h_w2 text; h_d4 text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'email_unsubscribe') then
    raise exception 'PENDENTE: descadastro ainda não aplicado (antes da 20261103120000)';
  end if;

  -- 0) montagem, como postgres: w1 com as campanhas C1, C2 e C4 (C4 sem snapshot) e w2 com C3; o token de cada
  -- destinatário é um texto de 64 hex e o gravado é o sha256 dele, como na B5.4a
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Ana', 'ana@x.com') returning id into c_a;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Bia', 'bia@x.com') returning id into c_b;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Caio', 'caio@x.com') returning id into c_c;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w1, 'Duda', 'duda@x.com') returning id into c_d;
  insert into manywolf.contacts (workspace_id, name, email) values (v_w2, 'Ana', 'ana@x.com') returning id into c_w2;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_w1, 'Primeira', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_c1;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_w1, 'Segunda', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_c2;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_w2, 'Vizinha', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_c3;
  insert into manywolf.email_campaigns (workspace_id, name, subject, status, scheduled_at, started_at)
  values (v_w1, 'Sem snapshot', 'Assunto', 'sending', now() - interval '1 hour', now()) returning id into v_c4;
  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    from_name, from_local, company_address)
  values
    (v_c1, v_w1, gen_random_uuid(), '<p>1</p>', '1', '{}', 'Assunto', 'Loja Um', 'contato', 'Rua A, 1'),
    (v_c2, v_w1, gen_random_uuid(), '<p>2</p>', '2', '{}', 'Assunto', 'Loja Dois', 'contato', 'Rua A, 1'),
    (v_c3, v_w2, gen_random_uuid(), '<p>3</p>', '3', '{}', 'Assunto', 'Loja Vizinha', 'contato', 'Rua B, 2');
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c1, v_w1, c_a, 'ana@x.com', encode(sha256(convert_to(encode(sha256(convert_to(v_tag || 'a1', 'UTF8')), 'hex'),
    'UTF8')), 'hex')) returning id into r_a1;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c1, v_w1, c_b, 'bia@x.com', encode(sha256(convert_to(encode(sha256(convert_to(v_tag || 'b1', 'UTF8')), 'hex'),
    'UTF8')), 'hex')) returning id into r_b1;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c2, v_w1, c_a, 'ana@x.com', encode(sha256(convert_to(encode(sha256(convert_to(v_tag || 'a2', 'UTF8')), 'hex'),
    'UTF8')), 'hex')) returning id into r_a2;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c1, v_w1, c_c, 'caio@x.com', encode(sha256(convert_to(encode(sha256(convert_to(v_tag || 'c1', 'UTF8')),
    'hex'), 'UTF8')), 'hex')) returning id into r_c1;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c4, v_w1, c_d, 'duda@x.com', encode(sha256(convert_to(encode(sha256(convert_to(v_tag || 'd4', 'UTF8')),
    'hex'), 'UTF8')), 'hex')) returning id into r_d4;
  insert into manywolf.email_campaign_recipients (campaign_id, workspace_id, contact_id, email, unsubscribe_token_hash)
  values (v_c3, v_w2, c_w2, 'ana@x.com', encode(sha256(convert_to(encode(sha256(convert_to(v_tag || 'w2', 'UTF8')),
    'hex'), 'UTF8')), 'hex')) returning id into r_w2;
  -- caio já estava bloqueado por devolução
  insert into manywolf.email_suppressions (workspace_id, email, reason) values (v_w1, 'caio@x.com', 'bounced');

  -- 1) invalid sem efeito: nulo, vazio, maiúsculas do hash certo, 63 e 65 caracteres, fora do hex, com espaço e
  -- desconhecido (64 hex que não é de ninguém)
  select r.unsubscribe_token_hash into v_txt from manywolf.email_campaign_recipients r where r.id = r_a1;
  v_bad := array[null, '', upper(v_txt), left(v_txt, 63), v_txt || '0', repeat('g', 64), ' ' || left(v_txt, 63),
    encode(sha256(convert_to(v_tag || 'ninguem', 'UTF8')), 'hex')];
  set local role service_role;
  for v_n in 1 .. cardinality(v_bad) loop
    v_bad_r := v_bad_r || jsonb_build_array(manywolf.email_unsubscribe(v_bad[v_n]));
  end loop;
  reset role;
  if v_bad_r is distinct from (select jsonb_agg('{"resultado": "invalid"}'::jsonb) from generate_series(1, 8))
     or exists (select 1 from manywolf.email_suppressions s where s.workspace_id in (v_w1, v_w2)
                and s.email <> 'caio@x.com')
     or exists (select 1 from manywolf.email_campaign_recipients r where r.workspace_id in (v_w1, v_w2)
                and r.unsubscribed_at is not null) then
    raise exception 'FALHOU 1: invalid %', v_bad_r;
  end if;

  -- 2) ok: a linha unsubscribed na lista de w1 e o unsubscribed_at só de ana em C1; o resultado não traz o e-mail
  set local role service_role;
  v_r := manywolf.email_unsubscribe(v_txt);
  reset role;
  if v_r is distinct from '{"resultado": "ok", "from_name": "Loja Um"}'::jsonb
     or position('@' in v_r::text) > 0 or position('ana' in v_r::text) > 0
     or not exists (select 1 from manywolf.email_suppressions s where s.workspace_id = v_w1 and s.email = 'ana@x.com'
                    and s.reason = 'unsubscribed')
     or (select count(*) from manywolf.email_campaign_recipients r where r.workspace_id in (v_w1, v_w2)
         and r.unsubscribed_at is not null) <> 1
     or not exists (select 1 from manywolf.email_campaign_recipients r where r.id = r_a1 and r.unsubscribed_at is not null
                    and r.status = 'queued') then
    raise exception 'FALHOU 2: ok %', v_r;
  end if;
  -- data antiga no destinatário: repetir não pode regravar (dentro da transação o now() é o mesmo)
  update manywolf.email_campaign_recipients set unsubscribed_at = now() - interval '1 day' where id = r_a1;
  select r.unsubscribed_at into v_at from manywolf.email_campaign_recipients r where r.id = r_a1;
  select s.created_at into v_sup_at from manywolf.email_suppressions s where s.workspace_id = v_w1 and s.email = 'ana@x.com';

  -- 3) repetir: already, nada muda
  set local role service_role;
  v_r := manywolf.email_unsubscribe(v_txt);
  reset role;
  if v_r is distinct from '{"resultado": "already", "from_name": "Loja Um"}'::jsonb
     or (select count(*) from manywolf.email_suppressions s where s.workspace_id = v_w1 and s.email = 'ana@x.com') <> 1
     or (select s.created_at from manywolf.email_suppressions s where s.workspace_id = v_w1 and s.email = 'ana@x.com')
        is distinct from v_sup_at
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_a1) is distinct from v_at then
    raise exception 'FALHOU 3: repetir %', v_r;
  end if;

  -- 4) ana em C2 (mesmo e-mail, outra campanha): already com o remetente de C2 e o dela marcado; caio (devolução):
  -- already, o motivo fica bounced; ana em w2: ok na lista de w2; duda (sem snapshot): ok sem from_name
  select r.unsubscribe_token_hash into h_a2 from manywolf.email_campaign_recipients r where r.id = r_a2;
  select r.unsubscribe_token_hash into h_c1 from manywolf.email_campaign_recipients r where r.id = r_c1;
  select r.unsubscribe_token_hash into h_w2 from manywolf.email_campaign_recipients r where r.id = r_w2;
  select r.unsubscribe_token_hash into h_d4 from manywolf.email_campaign_recipients r where r.id = r_d4;
  set local role service_role;
  v_r := manywolf.email_unsubscribe(h_a2);
  v_r2 := manywolf.email_unsubscribe(h_c1);
  v_r3 := manywolf.email_unsubscribe(h_w2);
  v_r4 := manywolf.email_unsubscribe(h_d4);
  reset role;
  if v_r is distinct from '{"resultado": "already", "from_name": "Loja Dois"}'::jsonb
     or v_r2 is distinct from '{"resultado": "already", "from_name": "Loja Um"}'::jsonb
     or v_r3 is distinct from '{"resultado": "ok", "from_name": "Loja Vizinha"}'::jsonb
     or v_r4 is distinct from '{"resultado": "ok"}'::jsonb
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_a2) is null
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_c1) is null
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_w2) is null
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_d4) is null
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_b1) is not null
     or (select s.reason from manywolf.email_suppressions s where s.workspace_id = v_w1 and s.email = 'caio@x.com')
        <> 'bounced'
     or (select s.reason from manywolf.email_suppressions s where s.workspace_id = v_w2 and s.email = 'ana@x.com')
        <> 'unsubscribed'
     or (select count(*) from manywolf.email_suppressions s where s.workspace_id = v_w1) <> 3
     or (select count(*) from manywolf.email_suppressions s where s.workspace_id = v_w2) <> 1
     or exists (select 1 from manywolf.email_suppressions s where s.workspace_id in (v_w1, v_w2) and s.email = 'bia@x.com')
     or position('@' in v_r::text || v_r2::text || v_r3::text || v_r4::text) > 0 then
    raise exception 'FALHOU 4: outros destinatários % % % %', v_r, v_r2, v_r3, v_r4;
  end if;

  -- 5) privilégios: anon e authenticated não executam (authenticated chamando: 42501, sem efeito); só service_role
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform manywolf.email_unsubscribe((select encode(sha256(convert_to(v_tag || 'b1', 'UTF8')), 'hex')));
    v_e := v_e || '{"authenticated": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('authenticated', sqlstate); end;
  reset role;
  if v_e is distinct from '{"authenticated": "42501"}'::jsonb
     or has_function_privilege('anon', 'manywolf.email_unsubscribe(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_unsubscribe(text)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.email_unsubscribe(text)', 'execute')
     or has_column_privilege('authenticated', 'manywolf.email_campaign_recipients', 'unsubscribed_at', 'select')
     or (select r.unsubscribed_at from manywolf.email_campaign_recipients r where r.id = r_b1) is not null then
    raise exception 'FALHOU 5: privilégios %', v_e;
  end if;

  -- 6) uma versão, SECURITY DEFINER, search_path vazio
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'email_unsubscribe'
    and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_token_hash text'
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 1 or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf' and p.proname = 'email_unsubscribe') <> 1 then
    raise exception 'FALHOU 6: versões ou atributos (%)', v_n;
  end if;

  raise exception 'OK: B5.4c: invalid sem efeito para nulo, vazio, maiúsculas, 63 e 65 caracteres, fora do hex, com espaço e desconhecido; ok com o from_name, a linha unsubscribed e o unsubscribed_at; repetir already sem mudar nada; mesmo e-mail em outra campanha already; devolução continua bounced; outro workspace ok; sem snapshot ok sem from_name; nenhum resultado com o e-mail; só service_role executa; uma versão, SECURITY DEFINER e search_path vazio (rollback proposital)';
end
$$;
