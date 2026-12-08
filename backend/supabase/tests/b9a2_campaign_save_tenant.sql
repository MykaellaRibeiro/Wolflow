-- SECURITY do Codex na B9a (B9a2, 20270116120000). Antes dela: PENDENTE. Depois: wa_group_campaign_save com
-- p_campaign_id não nulo carrega a campanha e confere o membro antes de tudo: quem não é membro do workspace dela
-- recebe P0002 "Campanha não encontrada." para campanha arquivada, não arquivada e UUID inexistente, com qualquer
-- payload (nulo, objeto vazio, lista, texto ou válido) e qualquer revisão; só depois vêm a arquivada (P0002), o papel
-- (42501) e o payload (22023). Membro viewer ou agent na não arquivada: 42501; na arquivada: P0002. Editor na
-- arquivada: P0002; na não arquivada com payload inválido: 22023; com o válido, salva. Criar (p_campaign_id nulo) fica
-- como antes: payload inválido 22023, workspace de fora P0002 "Workspace não encontrado.", viewer 42501, editor cria.
-- A re-checagem de archived_at depois da trava continua; 1 versão, SECURITY DEFINER, search_path vazio, execute só
-- para authenticated. O usuário é um que já existe em auth.users. Tudo numa transação desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_wa uuid; v_wb uuid; v_wc uuid;
  v_acc uuid;
  v_g uuid;
  v_arch uuid; v_live uuid; v_none uuid := gen_random_uuid();
  v_id uuid;
  v_p text;
  v_valid jsonb;
  v_err text;
  v_res jsonb;
  v_role text;
  v_before text;
  c_nf constant text := 'P0002 Campanha não encontrada.';
  c_role constant text := '42501 Só admin e editor podem gerenciar disparos.';
  c_fmt constant text := '22023 Campanha fora do formato.';
  c_ws constant text := 'P0002 Workspace não encontrado.';
  c_bad constant text[] := array['null', '''{}''::jsonb', '''[]''::jsonb', '''"x"''::jsonb'];
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_save' and p.prosrc like '%B9a2%') then
    raise exception 'PENDENTE: save com o membro antes da arquivada e do payload ainda não aplicado (antes da 20270116120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
  begin
    execute p_sql;
    return null;
  exception when others then
    return sqlstate || ' ' || sqlerrm;
  end
  $f$;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  -- A: o workspace da campanha; B: o do usuário; C: um sem o usuário (para o criar)
  insert into manywolf.workspaces (name) values (v_tag || '_a') returning id into v_wa;
  insert into manywolf.workspaces (name) values (v_tag || '_b') returning id into v_wb;
  insert into manywolf.workspaces (name) values (v_tag || '_c') returning id into v_wc;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_wb, v_user, 'editor');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_wa, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_acc;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_wa, v_acc, v_tag || '1@g.us', 'MW teste 1', true, true, false) returning id into v_g;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, archived_at)
  values (v_wa, v_acc, 'arquivada', array[v_g], now()) returning id into v_arch;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_wa, v_acc, 'viva', array[v_g]) returning id into v_live;
  v_valid := jsonb_build_object('workspace_id', v_wa, 'wa_account_id', v_acc, 'name', 'Nova', 'group_ids',
    jsonb_build_array(v_g), 'steps', jsonb_build_array(jsonb_build_object('send_at', now() + interval '1 hour',
      'kind', 'text', 'body', 'Oi')));
  select string_agg(c.id || ':' || c.draft_revision || ':' || (c.archived_at is not null), ',' order by c.id)
  into v_before from manywolf.wa_group_campaigns c where c.workspace_id = v_wa;
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  -- 1) de outro workspace: arquivada, não arquivada e inexistente dão o mesmo P0002, com payload inválido ou válido e
  -- com qualquer revisão
  foreach v_p in array c_bad || array[quote_literal(v_valid::text) || '::jsonb'] loop
    foreach v_id in array array[v_arch, v_live, v_none] loop
      foreach v_role in array array['1', 'null', '99'] loop
        v_err := pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %s, %s)', v_id, v_p, v_role));
        if v_err is distinct from c_nf then
          raise exception 'FALHOU 1: outro workspace, campanha %, payload %, revisão %: %',
            case v_id when v_arch then 'arquivada' when v_live then 'não arquivada' else 'inexistente' end, v_p, v_role, v_err;
        end if;
      end loop;
    end loop;
  end loop;

  -- 2) viewer e agent de A: não arquivada 42501 (antes do payload); arquivada e inexistente P0002
  foreach v_role in array array['viewer', 'agent'] loop
    delete from manywolf.memberships m where m.workspace_id = v_wa and m.user_id = v_user;
    insert into manywolf.memberships (workspace_id, user_id, role) values (v_wa, v_user, v_role);
    foreach v_p in array c_bad || array[quote_literal(v_valid::text) || '::jsonb'] loop
      if pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %s, 1)', v_live, v_p)) is distinct from c_role
         or pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %s, 1)', v_arch, v_p)) is distinct from c_nf
         or pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %s, 1)', v_none, v_p)) is distinct from c_nf then
        raise exception 'FALHOU 2: % de A com payload %', v_role, v_p;
      end if;
    end loop;
  end loop;

  -- 3) editor de A: arquivada P0002 com qualquer payload; não arquivada com payload inválido 22023 (depois do papel)
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_wa and m.user_id = v_user;
  foreach v_p in array c_bad || array[quote_literal(v_valid::text) || '::jsonb'] loop
    if pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %s, 1)', v_arch, v_p)) is distinct from c_nf then
      raise exception 'FALHOU 3a: editor na arquivada com payload %', v_p;
    end if;
  end loop;
  foreach v_p in array array['null', '''[]''::jsonb', '''"x"''::jsonb'] loop
    v_err := pg_temp.err(format('select manywolf.wa_group_campaign_save(%L, %s, 1)', v_live, v_p));
    if v_err is distinct from c_fmt then
      raise exception 'FALHOU 3b: editor na não arquivada com payload %: %', v_p, v_err;
    end if;
  end loop;
  -- nada mudou em A até aqui
  if (select string_agg(c.id || ':' || c.draft_revision || ':' || (c.archived_at is not null), ',' order by c.id)
      from manywolf.wa_group_campaigns c where c.workspace_id = v_wa) is distinct from v_before then
    raise exception 'FALHOU 3c: uma campanha de A mudou com as chamadas recusadas';
  end if;
  v_res := manywolf.wa_group_campaign_save(v_live, v_valid, 1);
  if v_res is distinct from jsonb_build_object('campaign_id', v_live, 'draft_revision', 2) then
    raise exception 'FALHOU 3d: editor não salvou a não arquivada: %', v_res;
  end if;

  -- 4) criar como antes: payload inválido 22023, workspace de fora P0002, viewer 42501, editor cria
  if pg_temp.err('select manywolf.wa_group_campaign_save(null, null, null)') is distinct from c_fmt
     or pg_temp.err(format('select manywolf.wa_group_campaign_save(null, %L::jsonb, null)',
          (v_valid || jsonb_build_object('workspace_id', v_wc))::text)) is distinct from c_ws then
    raise exception 'FALHOU 4a: criar com payload inválido ou workspace de fora';
  end if;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_wa and m.user_id = v_user;
  if pg_temp.err(format('select manywolf.wa_group_campaign_save(null, %L::jsonb, null)', v_valid::text))
       is distinct from c_role then
    raise exception 'FALHOU 4b: viewer criou ou deu outro erro';
  end if;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_wa and m.user_id = v_user;
  v_res := manywolf.wa_group_campaign_save(null, v_valid, null);
  if (v_res->>'draft_revision')::int is distinct from 1
     or not exists (select 1 from manywolf.wa_group_campaigns c
                    where c.id = (v_res->>'campaign_id')::uuid and c.workspace_id = v_wa and c.status = 'draft') then
    raise exception 'FALHOU 4c: editor não criou: %', v_res;
  end if;

  -- 5) a re-checagem depois da trava continua; 1 versão, atributos e grants. Desde a B18 (decisão do tech lead de
  -- 03/11) o corpo mora na wa_group_campaign_save_as e a pública só a chama com auth.uid(): a re-checagem é procurada lá
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_save') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p
                    where p.oid = 'manywolf.wa_group_campaign_save(uuid, jsonb, int)'::regprocedure and p.prosecdef
                      and p.proconfig = array['search_path=""']
                      and p.prosrc like '%manywolf.wa_group_campaign_save_as(auth.uid(), p_campaign_id, p_payload, p_draft_revision)%'
                      and pg_catalog.format_type(p.prorettype, null) = 'jsonb')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_save_as'
                      and p.prosrc like '%and c.archived_at is null for update%')
     or not has_function_privilege('authenticated', 'manywolf.wa_group_campaign_save(uuid, jsonb, int)', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_group_campaign_save(uuid, jsonb, int)', 'execute')
     or has_function_privilege('service_role', 'manywolf.wa_group_campaign_save(uuid, jsonb, int)', 'execute') then
    raise exception 'FALHOU 5: versões, atributos, re-checagem depois da trava ou grants';
  end if;

  raise exception 'OK: B9a2: de outro workspace, campanha arquivada, não arquivada e inexistente dão o mesmo P0002 com payload nulo, vazio, lista, texto ou válido e qualquer revisão; viewer e agent: 42501 na não arquivada e P0002 na arquivada; editor: P0002 na arquivada, 22023 no payload inválido e salva a não arquivada; criar como antes; re-checagem depois da trava, versões e grants (rollback proposital)';
end
$$;
