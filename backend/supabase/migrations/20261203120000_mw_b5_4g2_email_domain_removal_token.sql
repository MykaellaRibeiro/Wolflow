begin;

-- B5.4g2: achados do Codex na B5.4g (7e06cef, BLOQUEADO) na remoção do domínio de envio em 3 passos.
-- 1) Exclusividade por tentativa: email_domain_delete_begin devolve o token da tentativa (email_domains.removal_token)
--    e recusa com PT409 outra tentativa enquanto a 1ª está viva (marca removing_at de até 10 min); marca vencida, ou
--    apagada pelo schedule e pelo claim, é assumida com token novo. abort, partial e finish só valem com o token da
--    tentativa (antes, o abort de uma 2ª tentativa limpava a marca da 1ª).
-- 2) Remoção parcial: o begin põe a linha em 'removing' (conta como não verificado: schedule, claim e test_prepare
--    exigem 'verified') e guarda o status anterior em removing_from. abort (nada foi apagado no Resend) devolve o status
--    anterior; partial (algum DELETE pode ter valido) esquece o anterior e a linha fica em 'removing' até a próxima
--    remoção apagar o que falta (404 conta como removido) e chamar o finish. Tentativa assumida também esquece o
--    anterior (a de antes pode ter apagado). Antes, um 503 depois de um DELETE 200 tirava a marca e a linha voltava a
--    valer apontando para o id já apagado. Linha em 'creating' não muda de status (não tem id do Resend).
-- 3) Trigger: só o abort tira a linha de 'removing'; email_domain_set_status, email_domain_mark_verify e
--    email_domain_apply_check (sem mudança) não trazem de volta um domínio removido pela metade.
-- 4) email_domain_delete (B5.4a, trocada): devolve false com tentativa viva; o caminho sem token (released e expired do
--    mw-email-worker e da criação) não fura a exclusividade. A mw-email-domain conclui pela email_domain_delete_finish.
-- removal_token e removing_from ficam fora do grant de colunas do front; status 'removing' é visível ao front.
-- Guarda: uma versão de cada função trocada com o md5 da B5.4a (20261031120000), nada da B5.4g2 no banco e nenhuma
-- remoção em andamento (marca de até 10 min).

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  foreach v_fn in array array['email_domain_delete_begin', 'email_domain_delete_abort', 'email_domain_delete'] loop
    v_md5 := case v_fn when 'email_domain_delete_begin' then 'efefde31f88ef28c5a6c14d97769a5ed'
                       when 'email_domain_delete_abort' then 'aa249a3364140e20a45abb795f9e1c8d'
                       else '352c0184cf6c82016d36e88d52caa155' end;
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (
         select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = v_fn and p.prosecdef
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% do banco não é a de 20261031120000 (uma versão, md5 %); nada foi aplicado.', v_fn, v_md5;
    end if;
  end loop;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_domains'::regclass and a.attname in ('removal_token', 'removing_from')
               and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('email_domain_delete_partial', 'email_domain_delete_finish',
                                    'email_domains_removing_guard')) then
    raise exception 'A B5.4g2 já está (em parte) no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from manywolf.email_domains d where d.removing_at > now() - interval '10 minutes') then
    raise exception 'Há uma remoção de domínio em andamento; aplique de novo em 10 minutos. Nada foi aplicado.';
  end if;
end
$$;

-- b) colunas e status novo
alter table manywolf.email_domains
  add column removal_token uuid,
  add column removing_from text,
  drop constraint email_domains_status_check,
  add constraint email_domains_status_check check (status in ('creating', 'not_started', 'pending', 'verified',
    'partially_verified', 'partially_failed', 'failed', 'temporary_failure', 'removing')),
  add constraint email_domains_removing_from_check check (removing_from is null or (status = 'removing'
    and removing_from in ('not_started', 'pending', 'verified', 'partially_verified', 'partially_failed', 'failed',
                          'temporary_failure')));

-- c) só o abort (status de volta = removing_from, que some junto) tira a linha de 'removing'
create function manywolf.email_domains_removing_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.status = 'removing' and new.status is distinct from 'removing'
     and not (old.removing_from is not null and new.status = old.removing_from and new.removing_from is null) then
    new.status := 'removing';
  end if;
  return new;
end
$$;
create trigger email_domains_removing_guard before update of status on manywolf.email_domains
  for each row execute function manywolf.email_domains_removing_guard();

-- d) begin: token da tentativa; 2ª tentativa com a 1ª viva recusa (PT409); campanha viva recusa (22023)
drop function manywolf.email_domain_delete_begin(uuid, uuid);
create function manywolf.email_domain_delete_begin(p_workspace_id uuid, p_domain_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
  v_token uuid := gen_random_uuid();
begin
  select * into v_row from manywolf.email_domains d
  where d.id = p_domain_id and d.workspace_id = p_workspace_id for update;
  if not found then
    raise exception 'Domínio de envio não encontrado.' using errcode = 'P0002';
  end if;
  if v_row.removal_token is not null and v_row.removing_at > now() - interval '10 minutes' then
    raise exception 'O domínio já está sendo removido. Aguarde alguns segundos e atualize a página.' using errcode = 'PT409';
  end if;
  if manywolf.email_domain_has_live_campaign(p_domain_id) then
    raise exception 'Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.'
      using errcode = '22023';
  end if;
  -- só a tentativa que começa da linha íntegra pode devolver o status; assumida ou de linha parcial, não
  update manywolf.email_domains d
  set removal_token = v_token, removing_at = now(), updated_at = now(),
      removing_from = case when v_row.status in ('creating', 'removing') or v_row.removal_token is not null then null
                           else v_row.status end,
      status = case when v_row.status = 'creating' then 'creating' else 'removing' end
  where d.id = p_domain_id and d.workspace_id = p_workspace_id;
  return v_token;
end
$$;

-- e) abort: nada foi apagado no Resend; tira a marca e devolve o status anterior (se a tentativa começou da linha íntegra)
drop function manywolf.email_domain_delete_abort(uuid, uuid);
create function manywolf.email_domain_delete_abort(p_workspace_id uuid, p_domain_id uuid, p_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_domains d
  set status = coalesce(d.removing_from, d.status), removing_from = null, removal_token = null, removing_at = null,
      updated_at = now()
  where d.id = p_domain_id and d.workspace_id = p_workspace_id and d.removal_token = p_token;
  return found;
end
$$;

-- f) partial: algum DELETE pode ter valido; tira a marca e a linha fica em 'removing' (sem status para voltar)
create function manywolf.email_domain_delete_partial(p_workspace_id uuid, p_domain_id uuid, p_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_domains d
  set removing_from = null, removal_token = null, removing_at = null, updated_at = now()
  where d.id = p_domain_id and d.workspace_id = p_workspace_id and d.removal_token = p_token;
  return found;
end
$$;

-- g) finish: todo DELETE no Resend deu 2xx ou 404; leva a linha. Token de outra tentativa recusa (PT409); released só
-- de 'creating' (senão a tentativa termina e devolve false); campanha viva recusa (última barreira). false: a linha já
-- não existia ou saiu de 'creating'
create function manywolf.email_domain_delete_finish(p_workspace_id uuid, p_domain_id uuid, p_token uuid, p_reason text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_reason is null or p_reason not in ('removed', 'released') then
    raise exception 'email_domain_delete_finish: motivo inválido' using errcode = '22023';
  end if;
  select * into v_row from manywolf.email_domains d
  where d.id = p_domain_id and d.workspace_id = p_workspace_id for update;
  if not found then
    return false;
  end if;
  if p_token is null or v_row.removal_token is distinct from p_token then
    raise exception 'O domínio já está sendo removido. Aguarde alguns segundos e atualize a página.' using errcode = 'PT409';
  end if;
  if p_reason = 'released' and v_row.status <> 'creating' then
    update manywolf.email_domains d set removal_token = null, removing_at = null, updated_at = now()
    where d.id = p_domain_id and d.workspace_id = p_workspace_id;
    return false;
  end if;
  if manywolf.email_domain_has_live_campaign(p_domain_id) then
    raise exception 'Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.'
      using errcode = '22023';
  end if;
  delete from manywolf.email_domains d where d.id = p_domain_id and d.workspace_id = p_workspace_id;
  return true;
end
$$;

-- h) email_domain_delete da B5.4a (20261031120000:1127-1165) mais a recusa com tentativa viva
create or replace function manywolf.email_domain_delete(p_id uuid, p_reason text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_reason is null or p_reason not in ('removed', 'released', 'expired') then
    raise exception 'email_domain_delete: motivo inválido' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found then
    return false;
  end if;
  if v_row.removal_token is not null and v_row.removing_at > now() - interval '10 minutes' then
    return false;
  end if;
  if p_reason = 'released' and v_row.status <> 'creating' then
    return false;
  end if;
  if p_reason = 'expired'
     and not (v_row.status <> 'creating' and v_row.verified_at is null
              and v_row.created_at < now() - interval '7 days') then
    return false;
  end if;
  if manywolf.email_domain_has_live_campaign(p_id) then
    raise exception 'Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.'
      using errcode = '22023';
  end if;

  delete from manywolf.email_domains d where d.id = p_id and d.workspace_id = v_row.workspace_id;
  if p_reason = 'expired' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_expired',
      'O domínio de envio ' || v_row.name || ' foi removido porque não foi verificado em 7 dias. '
      || 'Cadastre de novo quando os registros DNS estiverem publicados.');
  end if;
  return true;
end
$$;

-- i) permissões: só service_role (create or replace da email_domain_delete mantém as dela)
revoke execute on function manywolf.email_domains_removing_guard() from public, anon, authenticated, service_role;
revoke execute on function manywolf.email_domain_delete_begin(uuid, uuid),
  manywolf.email_domain_delete_abort(uuid, uuid, uuid), manywolf.email_domain_delete_partial(uuid, uuid, uuid),
  manywolf.email_domain_delete_finish(uuid, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function manywolf.email_domain_delete_begin(uuid, uuid),
  manywolf.email_domain_delete_abort(uuid, uuid, uuid), manywolf.email_domain_delete_partial(uuid, uuid, uuid),
  manywolf.email_domain_delete_finish(uuid, uuid, uuid, text)
  to service_role;

commit;
