begin;

-- Correção da B3.1e (B3.1f) sobre 20260930190000_mw_b3_1e_contact_profile.sql, mesmas assinaturas e retornos:
-- save_ig_contact_profile exige conta connected e contato com conversa nessa conta, e aplica os efeitos das categorias
-- da Meta (368 pausa a conta e avisa; 551/1545041 marcam o contato indisponível; permissão avisa);
-- enqueue_ig_profile_fetch deixa de fora a conta com envios pausados.

-- guarda: as duas funções do banco têm de ser as da B3.1e (20260930190000:21-68 e :73-118). Corpo comparado pelo md5
-- do prosrc com CRLF convertido em LF e recusado se sobrar \r (guardado literalmente); assinatura e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'enqueue_ig_profile_fetch') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'enqueue_ig_profile_fetch'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = ''
         and p.prorettype = 'int4'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '26e0b087d1fd249f0a3928f052c6380f') then
    raise exception 'A enqueue_ig_profile_fetch do banco não é a da B3.1e (20260930190000); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_ig_account_id uuid, p_contact_id uuid, p_outcome text, p_username text, p_name text'
         and p.prorettype = 'bool'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '422ec490ca0bf55b429d53c23009d2ed') then
    raise exception 'A save_ig_contact_profile do banco não é a da B3.1e (20260930190000); nada foi aplicado.';
  end if;
end
$$;

-- a) B3.1e + conta com envios pausados (368) fora da fila até o fim da pausa
create or replace function manywolf.enqueue_ig_profile_fetch()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select b.workspace_id, 'ig_profile_fetch', jsonb_build_object('ig_account_id', b.ig_account_id, 'contacts', b.contacts),
    'ig_profile_fetch:' || b.ig_account_id::text || ':'
      || to_char(date_bin('10 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI')
  from (
    select l.workspace_id, l.ig_account_id,
      jsonb_agg(jsonb_build_object('contact_id', l.contact_id, 'igsid', l.igsid) order by l.rn) as contacts
    from (
      select k.workspace_id, k.ig_account_id, k.contact_id, k.igsid,
        row_number() over (partition by k.ig_account_id
                           order by k.profile_checked_at nulls first, k.created_at, k.contact_id) as rn
      from (
        select distinct on (ct.id) ct.id as contact_id, ct.workspace_id, cv.ig_account_id, cc.external_id as igsid,
          ct.profile_checked_at, ct.created_at
        from manywolf.contacts ct
        join manywolf.contact_channels cc
          on cc.contact_id = ct.id and cc.workspace_id = ct.workspace_id and cc.channel = 'instagram'
        join manywolf.conversations cv
          on cv.contact_id = ct.id and cv.workspace_id = ct.workspace_id and cv.channel = 'instagram'
        join manywolf.ig_accounts a
          on a.id = cv.ig_account_id and a.workspace_id = cv.workspace_id and a.status = 'connected'
            and (a.sends_paused_until is null or a.sends_paused_until <= now())
        where ct.username is null
          and (ct.profile_retry_at is null or ct.profile_retry_at <= now() or ct.last_seen_at > ct.profile_checked_at)
        order by ct.id, cv.last_message_at desc nulls last, cv.id
      ) k
    ) l
    where l.rn <= 10
    group by l.workspace_id, l.ig_account_id
  ) b
  where not exists (
    select 1 from manywolf.jobs j
    where j.kind = 'ig_profile_fetch' and j.status in ('pending', 'running')
      and j.payload->>'ig_account_id' = b.ig_account_id::text
  )
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- b) B3.1e + conta connected e vínculo contato × conta (conversa do Instagram nessa conta; o igsid é da conta).
-- Conta inexistente ou fora de connected: P0002 "Conta do Instagram não conectada.", que o worker trata como parada do
-- lote. Resultados novos: paused (368) pausa os envios da conta por 1 h, como RULES.policy_block de _shared/ig-send.ts,
-- avisa e não marca o contato; unavailable (551/1545041) é a negação mais unreachable_at, como no envio; permission é a
-- negação mais o aviso ig_permission_error. Texto do aviso só por notification_text
create or replace function manywolf.save_ig_contact_profile(p_ig_account_id uuid, p_contact_id uuid, p_outcome text,
  p_username text, p_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_old text;
  v_username text;
  v_name text;
  v_retry interval;
begin
  if p_outcome is null or p_outcome not in ('ok', 'denied', 'transient', 'unavailable', 'permission', 'paused') then
    raise exception 'Resultado da busca de perfil inválido.' using errcode = '22023';
  end if;

  select a.workspace_id into v_workspace_id
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id and a.status = 'connected';
  if not found then
    raise exception 'Conta do Instagram não conectada.' using errcode = 'P0002';
  end if;

  select ct.username into v_old
  from manywolf.contacts ct
  where ct.id = p_contact_id and ct.workspace_id = v_workspace_id
    and exists (select 1 from manywolf.conversations cv
                where cv.contact_id = ct.id and cv.workspace_id = v_workspace_id
                  and cv.ig_account_id = p_ig_account_id and cv.channel = 'instagram')
  for update;
  if not found then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;

  if p_outcome = 'paused' then
    perform manywolf.pause_ig_account_sends(p_ig_account_id, now() + interval '1 hour');
    perform manywolf.notify_workspace(v_workspace_id, 'ig_account_paused',
      manywolf.notification_text('ig_account_paused'));
    return false;
  end if;

  v_username := case when p_outcome = 'ok' then nullif(btrim(p_username), '') end;
  v_name := case when p_outcome = 'ok' then nullif(btrim(p_name), '') end;
  v_retry := case when p_outcome = 'transient' then interval '1 hour' else interval '7 days' end;

  update manywolf.contacts ct
  set username = coalesce(ct.username, v_username),
      name = coalesce(ct.name, v_name),
      profile_checked_at = now(),
      profile_retry_at = now() + v_retry,
      updated_at = now()
  where ct.id = p_contact_id and ct.workspace_id = v_workspace_id;

  if p_outcome = 'unavailable' then
    perform manywolf.mark_contact_unreachable(p_contact_id);
  end if;
  if p_outcome = 'permission' then
    perform manywolf.notify_workspace(v_workspace_id, 'ig_permission_error',
      manywolf.notification_text('ig_permission_error'));
  end if;

  return v_old is null and v_username is not null;
end
$$;

commit;
