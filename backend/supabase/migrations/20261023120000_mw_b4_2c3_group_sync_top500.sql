begin;

-- B4.2c3 (Codex da B4.2b a B4.2c2, achado 6): na apply_wa_group_sync da B4.2b (20261016120000:438-525) a saída de
-- grupos comparava com todos os ids recebidos (v_all, :494-497), não com os 500 mantidos: grupo que ficou fora dos 500
-- com mais membros continuava com self_is_member true e dados velhos. Agora a saída compara com os mantidos
-- (v_kept_jids, devolvidos pelo próprio insert). Mesma assinatura e mesma resposta: create or replace sem overload; a
-- mw-wa-worker não muda e as permissões (20261016120000:708-724) ficam.

-- a) guarda: a função do banco tem de ser a da B4.2b. Corpo pelo md5 do prosrc com CRLF convertido em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_sync') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_sync'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_wa_account_id uuid, p_groups jsonb'
         and pg_catalog.pg_get_function_result(p.oid) = 'jsonb'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '72672372cb78b061e07152fb908cb61c') then
    raise exception 'A apply_wa_group_sync do banco não é a da B4.2b (20261016120000); nada foi aplicado.';
  end if;
end
$$;

-- b) igual à B4.2b, menos a saída: grupo que não está entre os mantidos (não veio na lista ou ficou fora dos 500) perde
-- self_is_member e self_is_admin
create or replace function manywolf.apply_wa_group_sync(p_wa_account_id uuid, p_groups jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max constant int := 500;
  v_workspace_id uuid;
  v_status text;
  v_all text[];
  v_kept_jids text[];
  v_kept int;
  v_left int;
  v_jobs int;
begin
  if p_groups is null or jsonb_typeof(p_groups) <> 'array' then
    raise exception 'apply_wa_group_sync: lista de grupos obrigatória' using errcode = '22023';
  end if;
  select a.workspace_id, a.status into v_workspace_id, v_status
  from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.provider = 'evolution'
  for update;
  if not found then
    raise exception 'apply_wa_group_sync: conta não encontrada' using errcode = 'P0002';
  end if;
  if v_status <> 'connected' then
    return jsonb_build_object('result', 'account_disconnected');
  end if;

  select coalesce(array_agg(distinct g->>'id'), '{}') into v_all
  from jsonb_array_elements(p_groups) g
  where jsonb_typeof(g) = 'object' and g->>'id' ~ '@g\.us$';
  -- lista sem nenhum grupo válido pode ser falha da Evolution (reconexão): nada muda; o worker loga
  if cardinality(v_all) = 0 then
    return jsonb_build_object('result', 'empty_ignored');
  end if;

  with kept as (
    insert into manywolf.wa_groups as wg
      (workspace_id, wa_account_id, group_jid, subject, size, announce, picture_url, self_is_member, synced_at)
    select v_workspace_id, p_wa_account_id, t.jid, t.subject, t.size, t.announce, t.picture_url, true, now()
    from (
      select distinct on (g->>'id') g->>'id' as jid, nullif(btrim(g->>'subject'), '') as subject,
        case when g->>'size' ~ '^[0-9]{1,9}$' then (g->>'size')::int end as size,
        case when jsonb_typeof(g->'announce') = 'boolean' then (g->>'announce')::boolean end as announce,
        case when g->>'pictureUrl' ~ '^https://' then g->>'pictureUrl' end as picture_url
      from jsonb_array_elements(p_groups) with ordinality e(g, n)
      where jsonb_typeof(g) = 'object' and g->>'id' ~ '@g\.us$'
      order by g->>'id', e.n
    ) t
    order by t.size desc nulls last, t.jid
    limit c_max
    on conflict (wa_account_id, group_jid) do update
      set subject = coalesce(excluded.subject, wg.subject), size = excluded.size, announce = excluded.announce,
          picture_url = excluded.picture_url, self_is_member = true, synced_at = excluded.synced_at, updated_at = now()
    returning wg.group_jid
  )
  select coalesce(array_agg(k.group_jid), '{}'), count(*)::int into v_kept_jids, v_kept from kept k;

  update manywolf.wa_groups g
  set self_is_member = false, self_is_admin = false, synced_at = now(), updated_at = now()
  where g.wa_account_id = p_wa_account_id and g.workspace_id = v_workspace_id and g.group_jid <> all (v_kept_jids)
    and (g.self_is_member is distinct from false or g.self_is_admin is distinct from false);
  get diagnostics v_left = row_count;

  if cardinality(v_all) > c_max then
    perform manywolf.notify_workspace(v_workspace_id, 'wa_groups_truncated',
      'O número participa de mais de 500 grupos. Só os 500 com mais membros foram sincronizados.');
  end if;

  -- num insert só (até 500 grupos): mesma chave do enqueue_wa_job, janela de 5 min; o lock da conta (for update acima)
  -- serializa duas sincronizações do mesmo número
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select v_workspace_id, 'wa_group_members', jsonb_build_object('wa_account_id', p_wa_account_id, 'group_id', g.id),
    'wa_group_members:' || g.id::text || ':'
      || to_char(date_bin('5 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI')
  from manywolf.wa_groups g
  where g.wa_account_id = p_wa_account_id and g.workspace_id = v_workspace_id and g.self_is_member
    and g.synced_at = now()
    and (g.members_synced_at is null or g.members_synced_at < now() - interval '24 hours')
    and not exists (
      select 1 from manywolf.jobs j
      where j.kind = 'wa_group_members' and j.status in ('pending', 'running') and j.payload->>'group_id' = g.id::text
    )
  on conflict (dedupe_key) do nothing;
  get diagnostics v_jobs = row_count;

  return jsonb_build_object('result', 'applied', 'groups', v_kept, 'total', cardinality(v_all), 'left', v_left,
    'member_jobs', v_jobs);
end
$$;

commit;
