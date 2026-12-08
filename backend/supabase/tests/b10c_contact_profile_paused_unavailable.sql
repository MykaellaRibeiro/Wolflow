-- Busca de perfil com 368 + 1545041 (B10c, 20261215120000). Antes dela: PENDENTE. Depois: save_ig_contact_profile
-- com 'paused_unavailable' marca o contato indisponível (unreachable_at e nova tentativa em 7 dias) e pausa a conta
-- por 1 h com o aviso, na mesma transação; falha na pausa desfaz a marca; a 2ª chamada mais tarde estende a pausa a
-- partir dela e não cria aviso novo enquanto o anterior não foi lido; lido, a próxima cria (B10c2); os outros
-- resultados seguem iguais ('paused' não marca). 1 versão, SECURITY DEFINER com search_path
-- vazio, só service_role executa. Tudo como postgres (dono); o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_a1 uuid; v_a2 uuid;
  v_c1 uuid; v_c2 uuid; v_c3 uuid;
  v_r boolean;
  v_until timestamptz;
  v_n int;
  v_e text;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile' and p.prosrc like '%paused_unavailable%'
  ) then
    raise exception 'PENDENTE: paused_unavailable ainda não aplicado (antes da 20261215120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a1') returning id into v_a1;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w, v_tag || '_a2') returning id into v_a2;
  v_c1 := manywolf.upsert_ig_contact(v_w, v_tag || '_c1', null);
  v_c2 := manywolf.upsert_ig_contact(v_w, v_tag || '_c2', null);
  v_c3 := manywolf.upsert_ig_contact(v_w, v_tag || '_c3', null);
  perform manywolf.upsert_ig_conversation(v_w, v_a1, v_c1);
  perform manywolf.upsert_ig_conversation(v_w, v_a2, v_c2);
  perform manywolf.upsert_ig_conversation(v_w, v_a1, v_c3);

  -- 1) paused_unavailable: marca e pausa juntas, com o aviso
  v_r := manywolf.save_ig_contact_profile(v_a1, v_c1, 'paused_unavailable', null, null);
  select a.sends_paused_until into v_until from manywolf.ig_accounts a where a.id = v_a1;
  select count(*) into v_n from manywolf.contacts ct
  where ct.id = v_c1 and ct.unreachable_at is not null and ct.profile_checked_at is not null
    and ct.profile_retry_at > now() + interval '6 days' and ct.username is null;
  if v_r is distinct from false or v_n <> 1 or v_until is null or v_until < now() + interval '59 minutes' then
    raise exception 'FALHOU 1: retorno %, contato marcado %, pausa %', v_r, v_n, v_until;
  end if;
  select count(*) into v_n from manywolf.notifications nt where nt.workspace_id = v_w and nt.kind = 'ig_account_paused';
  if v_n <> 1 then raise exception 'FALHOU 1: % avisos de conta pausada', v_n; end if;

  -- 2) 2ª chamada "mais tarde" (B10c2): o DO é uma transação só e o now() não anda, então a 1ª chamada é recuada 50 min
  -- (a pausa e o aviso dela). A 2ª estende a pausa a partir dela (now() + 1 h) e não cria aviso novo enquanto o
  -- anterior não foi lido; depois de lido, a 3ª cria um aviso novo
  update manywolf.ig_accounts a set sends_paused_until = a.sends_paused_until - interval '50 minutes' where a.id = v_a1;
  update manywolf.notifications nt set created_at = nt.created_at - interval '50 minutes'
  where nt.workspace_id = v_w and nt.kind = 'ig_account_paused';
  select a.sends_paused_until into v_until from manywolf.ig_accounts a where a.id = v_a1;
  perform manywolf.save_ig_contact_profile(v_a1, v_c1, 'paused_unavailable', null, null);
  select count(*) into v_n from manywolf.notifications nt where nt.workspace_id = v_w and nt.kind = 'ig_account_paused';
  if v_n <> 1 or (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_a1)
       is distinct from greatest(v_until, now() + interval '1 hour')
     or (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_a1) <= v_until then
    raise exception 'FALHOU 2: % avisos ou a pausa não foi estendida a partir da 2ª chamada', v_n;
  end if;
  update manywolf.notifications nt set read_at = now() where nt.workspace_id = v_w and nt.kind = 'ig_account_paused';
  perform manywolf.save_ig_contact_profile(v_a1, v_c1, 'paused_unavailable', null, null);
  select count(*) into v_n from manywolf.notifications nt where nt.workspace_id = v_w and nt.kind = 'ig_account_paused';
  if v_n <> 2 then raise exception 'FALHOU 2: aviso lido e % avisos depois da 3ª chamada', v_n; end if;

  -- 3) falha na pausa (depois da marca) desfaz a marca: as duas na mesma transação
  create function manywolf.mwteste_b10c_block() returns trigger language plpgsql as $f$
  begin
    raise exception 'pausa bloqueada no teste' using errcode = 'P0001';
  end $f$;
  execute format('create trigger mwteste_b10c_block before update on manywolf.ig_accounts for each row when '
    || '(new.id = %L) execute function manywolf.mwteste_b10c_block()', v_a2);
  begin
    perform manywolf.save_ig_contact_profile(v_a2, v_c2, 'paused_unavailable', null, null);
    v_e := 'ACEITO';
  exception when others then
    v_e := sqlstate;
  end;
  select count(*) into v_n from manywolf.contacts ct
  where ct.id = v_c2 and (ct.unreachable_at is not null or ct.profile_checked_at is not null);
  if v_e is distinct from 'P0001' or v_n <> 0
     or (select a.sends_paused_until from manywolf.ig_accounts a where a.id = v_a2) is not null then
    raise exception 'FALHOU 3: % e % marca(s) sem a pausa', v_e, v_n;
  end if;
  drop trigger mwteste_b10c_block on manywolf.ig_accounts;
  drop function manywolf.mwteste_b10c_block();

  -- 4) os outros resultados seguem iguais: 'paused' só pausa, sem marcar
  perform manywolf.save_ig_contact_profile(v_a1, v_c3, 'paused', null, null);
  select count(*) into v_n from manywolf.contacts ct
  where ct.id = v_c3 and ct.unreachable_at is null and ct.profile_checked_at is null;
  if v_n <> 1 then raise exception 'FALHOU 4: paused marcou o contato'; end if;
  begin
    perform manywolf.save_ig_contact_profile(v_a1, v_c3, 'outra_coisa', null, null);
    v_e := 'ACEITO';
  exception when others then
    v_e := sqlstate;
  end;
  if v_e is distinct from '22023' then raise exception 'FALHOU 4: resultado inválido deu %', v_e; end if;

  -- 5) 1 versão, SECURITY DEFINER com search_path vazio, só service_role executa
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile' and p.prosecdef
    and p.proconfig = array['search_path=""'];
  if v_n <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile') <> 1
     or has_function_privilege('authenticated', 'manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)', 'execute')
     or not has_function_privilege('service_role', 'manywolf.save_ig_contact_profile(uuid, uuid, text, text, text, uuid)',
       'execute') then
    raise exception 'FALHOU 5: versões ou privilégios (%)', v_n;
  end if;

  raise exception 'OK: B10c: paused_unavailable marca e pausa juntas com o aviso; a 2ª chamada mais tarde estende a pausa sem aviso novo enquanto o anterior não foi lido e, lido, cria outro; falha na pausa desfaz a marca; paused só pausa; resultado inválido 22023; 1 versão, SECURITY DEFINER, search_path vazio e só service_role passaram (rollback proposital)';
end
$$;
