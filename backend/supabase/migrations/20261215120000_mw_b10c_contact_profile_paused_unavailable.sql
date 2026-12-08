begin;

-- B10c (pend:4209, BUG do Codex na B8b): na busca de perfil, 368 + 1545041 gravava a marca de indisponível e a pausa
-- da conta em 2 chamadas à save_ig_contact_profile; se a 1ª confirmava e a 2ª falhava, o contato ficava indisponível
-- e a conta sem pausa. Novo resultado 'paused_unavailable': marca o contato (como 'unavailable': tentativa gravada,
-- nova em 7 dias, unreachable_at) e pausa a conta por 1 h com o aviso (como 'paused'), na mesma transação. Mesma
-- assinatura, 1 versão; os outros resultados seguem iguais. O resto é o corpo da B3.1f (20261001150000).

-- guarda: a save_ig_contact_profile é a da B3.1f (md5 com LF) numa versão só e ainda sem paused_unavailable
do $$
declare
  v_n int;
  v_md5 text;
begin
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile';
  if v_n = 1 and v_md5 is distinct from 'aff25d39eefb48b80bdb5ff5162777ac' and exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'save_ig_contact_profile' and p.prosrc like '%paused_unavailable%'
  ) then
    raise exception 'A B10c já foi aplicada (paused_unavailable); nada foi aplicado.';
  end if;
  if v_n <> 1 or v_md5 is distinct from 'aff25d39eefb48b80bdb5ff5162777ac' then
    raise exception 'A save_ig_contact_profile não é a versão esperada da B3.1f (% versões); nada foi aplicado.', v_n;
  end if;
end
$$;

-- B3.1f + paused_unavailable (B10c); resto igual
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
  if p_outcome is null or p_outcome not in ('ok', 'denied', 'transient', 'unavailable', 'permission', 'paused',
    'paused_unavailable') then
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

  if p_outcome in ('unavailable', 'paused_unavailable') then
    perform manywolf.mark_contact_unreachable(p_contact_id);
  end if;
  -- B10c: 368 + 1545041 na busca de perfil: a pausa vai na mesma transação da marca
  if p_outcome = 'paused_unavailable' then
    perform manywolf.pause_ig_account_sends(p_ig_account_id, now() + interval '1 hour');
    perform manywolf.notify_workspace(v_workspace_id, 'ig_account_paused',
      manywolf.notification_text('ig_account_paused'));
    return false;
  end if;
  if p_outcome = 'permission' then
    perform manywolf.notify_workspace(v_workspace_id, 'ig_permission_error',
      manywolf.notification_text('ig_permission_error'));
  end if;

  return v_old is null and v_username is not null;
end
$$;

commit;
