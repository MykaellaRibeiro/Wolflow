-- B34: imagens do e-mail até 5 MB (20270174120000). Antes dela: PENDENTE. Depois:
-- 1) email_asset_reserve: 5.242.880 B dá new; 5.242.881 B dá 22023 "A imagem pode ter até 5 MB.";
-- 2) email_assets_bytes_check aceita 5.242.880 e recusa 5.242.881;
-- 3) o bucket mw-email-assets com file_size_limit 5.242.880; a cota de 200 MB continua;
-- 4) versões e atributos.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_u uuid; v_w uuid;
  v_st text; v_id uuid; v_path text; v_up boolean;
  v_got jsonb := '{}';
begin
  if not exists (select 1 from pg_catalog.pg_constraint c
                 where c.conrelid = 'manywolf.email_assets'::regclass and c.conname = 'email_assets_bytes_check'
                   and pg_catalog.pg_get_constraintdef(c.oid) like '%5242880%') then
    raise exception 'PENDENTE: B34 ainda não aplicada (antes da 20270174120000)';
  end if;
  select u.id into v_u from auth.users u where u.email is not null order by u.created_at limit 1;
  if v_u is null then raise exception 'FALHOU: nenhum usuário com e-mail em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_u, 'admin');

  -- 1) a reserva
  select s.status, s.id, s.path into v_st, v_id, v_path
  from manywolf.email_asset_reserve(v_w, v_u, repeat('ab', 32), 'image/png', 5242880) s;
  v_got := jsonb_build_object('5mb', v_st);
  begin perform manywolf.email_asset_reserve(v_w, v_u, repeat('cd', 32), 'image/png', 5242881);
  exception when others then v_got := v_got || jsonb_build_object('5mb_mais_1', sqlstate || ' ' || sqlerrm); end;
  if v_got is distinct from '{"5mb": "new", "5mb_mais_1": "22023 A imagem pode ter até 5 MB."}'::jsonb then
    raise exception 'FALHOU 1: reserva %', v_got;
  end if;

  -- 2) a tabela
  v_got := '{}';
  begin
    -- só o tamanho fora (o path segue a regra <id>.png): o 23514 é o do bytes
    insert into manywolf.email_assets (id, workspace_id, sha256, content_type, bytes, path, created_by)
    values ('00000000-0000-4000-8000-0000000b3400', v_w, repeat('ef', 32), 'image/png', 5242881,
            '00000000-0000-4000-8000-0000000b3400.png', v_u);
  exception when check_violation then
    get stacked diagnostics v_path = constraint_name;
    v_got := jsonb_build_object('tabela_5mb_mais_1', sqlstate || ' ' || v_path);
  end;
  if v_got is distinct from '{"tabela_5mb_mais_1": "23514 email_assets_bytes_check"}'::jsonb
     or (select a.bytes from manywolf.email_assets a where a.id = v_id) <> 5242880 then
    raise exception 'FALHOU 2: tabela %', v_got;
  end if;

  -- 3) o bucket
  if not exists (select 1 from storage.buckets b where b.id = 'mw-email-assets' and b.file_size_limit = 5242880) then
    raise exception 'FALHOU 3: bucket mw-email-assets sem o teto de 5 MB';
  end if;

  -- 4) versões e atributos (como a B5.3b: DEFINER, search_path vazio, só service_role)
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_asset_reserve') <> 1
     or not has_function_privilege('service_role', 'manywolf.email_asset_reserve(uuid, uuid, text, text, int)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.email_asset_reserve(uuid, uuid, text, text, int)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_asset_reserve(uuid, uuid, text, text, int)', 'execute') then
    raise exception 'FALHOU 4: versões ou atributos';
  end if;

  raise exception 'OK: B34: reserva de 5 MB new e 5 MB + 1 recusada com o texto; tabela aceita 5 MB e recusa 5 MB + 1; bucket com 5 MB (rollback proposital)';
end
$$;
