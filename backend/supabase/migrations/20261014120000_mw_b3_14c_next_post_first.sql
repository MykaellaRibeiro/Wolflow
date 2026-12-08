begin;

-- Gatilho "no próximo post" vincula o 1º post PUBLICADO depois de armado (B3.14c, BLOCKER do Codex na revisão de
-- e6ce87f): a B3.14 vinculava o post do 1º comentário que casava, então webhook fora de ordem, 1º post sem comentário
-- ou dois fluxos armados faziam o 2º post ganhar. Agora bind_next_trigger não decide pelo post do comentário: vincula o
-- 1º post de ig_media da conta com posted_at > armed_at, na ordem (posted_at, media_id), e compara com o do comentário.
-- O mw-job-worker lê /me/media até o armed_at e grava em ig_media antes de chamar (ig_media só cresce). result:
-- inactive (não é next ativo deste workspace), bound (o post do gatilho é o deste comentário), taken (é outro;
-- devolve bound_media_id), none (ainda não há post depois do armed_at; nada muda). Saem media_unknown e older.
-- a) guarda: bind_next_trigger é a da B3.14 (20261006120000_mw_b3_14_next_post.sql:174-219), corpo pelo md5 do prosrc
--    com CRLF convertido em LF e recusado se sobrar \r (md5 calculado do arquivo, sem consultar o banco), assinatura e
--    atributos por igualdade;
-- b) create or replace com a mesma assinatura (sem overload), security definer e execute só de service_role. O for
--    update na linha do gatilho serializa: dois comentários ao mesmo tempo em P1 e P2 vinculam P1 nas duas ordens.

-- a) guarda
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'bind_next_trigger') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'bind_next_trigger'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_trigger_id uuid, p_media_id text'
         and p.prorettype = 'jsonb'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '7de538829499157978480e12697294d0') then
    raise exception 'A bind_next_trigger do banco não é a da B3.14 (20261006120000); nada foi aplicado.';
  end if;
end
$$;

-- b) 1º post publicado depois do armado
create or replace function manywolf.bind_next_trigger(p_workspace_id uuid, p_trigger_id uuid, p_media_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ig_account_id uuid;
  v_armed_at timestamptz;
  v_bound_media_id text;
begin
  if p_media_id is null or btrim(p_media_id) = '' then
    raise exception 'O post é obrigatório.' using errcode = '22023';
  end if;

  select t.ig_account_id, t.armed_at, t.bound_media_id into v_ig_account_id, v_armed_at, v_bound_media_id
  from manywolf.flow_triggers t
  where t.id = p_trigger_id and t.workspace_id = p_workspace_id and t.active and t.post_mode = 'next'
  for update;
  if not found then
    return jsonb_build_object('result', 'inactive');
  end if;

  if v_bound_media_id is null then
    select m.media_id into v_bound_media_id
    from manywolf.ig_media m
    where m.workspace_id = p_workspace_id and m.ig_account_id = v_ig_account_id and m.posted_at > v_armed_at
    order by m.posted_at, m.media_id
    limit 1;
    if v_bound_media_id is null then
      return jsonb_build_object('result', 'none', 'armed_at', v_armed_at);
    end if;
    update manywolf.flow_triggers t
    set bound_media_id = v_bound_media_id
    where t.id = p_trigger_id and t.workspace_id = p_workspace_id;
  end if;

  return jsonb_build_object('result', case when v_bound_media_id = p_media_id then 'bound' else 'taken' end,
    'armed_at', v_armed_at, 'bound_media_id', v_bound_media_id);
end
$$;

revoke execute on function manywolf.bind_next_trigger(uuid, uuid, text) from public, anon, authenticated;
grant execute on function manywolf.bind_next_trigger(uuid, uuid, text) to service_role;

commit;
