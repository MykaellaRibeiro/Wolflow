begin;

-- Perfil do contato do Instagram (B3.1e). DM, postback e eco chegam só com sender.id, sem username; o ingest não muda.
-- A cada invocação o mw-job-worker chama enqueue_ig_profile_fetch; o handler ig_profile_fetch lê
-- GET /<IGSID>?fields=username,name e grava por save_ig_contact_profile. Foto não é guardada: a URL da CDN da Meta
-- pode expirar (docs/pendencias-tecnicas.md, B3.1e).

-- a) última tentativa e quando pode tentar de novo
alter table manywolf.contacts
  add column profile_checked_at timestamptz,
  add column profile_retry_at timestamptz;

-- b) a varredura só olha contato sem username
create index contacts_profile_pending_idx on manywolf.contacts (workspace_id, profile_retry_at)
  where username is null;

-- c) fila: um job por conta connected por janela de 10 min UTC, com até 10 contatos sem username, com igsid e liberados
-- (nunca tentados, retry vencido ou que escreveram depois da última tentativa). A conta é a da conversa mais recente
-- do contato. Conta com job pending ou running fica de fora: worker parado não acumula lotes com os mesmos contatos.
-- Devolve quantos jobs criou
create function manywolf.enqueue_ig_profile_fetch()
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

-- d) resultado de uma tentativa, com o workspace da conta: ok grava username e name só onde estão vazios (nunca
-- sobrescreve); toda tentativa grava profile_checked_at. Próxima tentativa: transient em 1 h; ok e denied em 7 dias,
-- ou antes se o contato escrever. Devolve true só quando o username foi preenchido agora
create function manywolf.save_ig_contact_profile(p_ig_account_id uuid, p_contact_id uuid, p_outcome text,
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
  if p_outcome is null or p_outcome not in ('ok', 'denied', 'transient') then
    raise exception 'Resultado da busca de perfil inválido.' using errcode = '22023';
  end if;

  select a.workspace_id into v_workspace_id from manywolf.ig_accounts a where a.id = p_ig_account_id;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;

  select ct.username into v_old
  from manywolf.contacts ct
  where ct.id = p_contact_id and ct.workspace_id = v_workspace_id
  for update;
  if not found then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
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

  return v_old is null and v_username is not null;
end
$$;

revoke execute on function manywolf.enqueue_ig_profile_fetch() from public, anon, authenticated;
revoke execute on function manywolf.save_ig_contact_profile(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function manywolf.enqueue_ig_profile_fetch() to service_role;
grant execute on function manywolf.save_ig_contact_profile(uuid, uuid, text, text, text) to service_role;

commit;
