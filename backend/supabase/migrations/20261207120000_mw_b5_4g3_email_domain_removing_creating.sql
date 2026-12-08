begin;

-- B5.4g3: achados do Codex na B5.4g2 (41d82b8, BLOQUEADO).
-- 1) [BUG] Remoção que começa numa reserva ('creating'): o partial limpava a tentativa e o attach continuava valendo,
--    então um cadastro atrasado (que passou do claim de 30 s) vinculava como verified um domínio cujo nome já tinha
--    sido apagado no Resend. Agora o token da tentativa é o estado durável da reserva: email_domain_attach só vincula
--    com removal_token nulo, e email_domain_delete_partial, numa linha em 'creating', tira só a marca removing_at e
--    mantém o token (a reserva não volta a valer; o abort, que só vem quando nada foi apagado, limpa o token e o
--    attach volta a valer; a próxima remoção assume a reserva e a leva). Linha fora de 'creating': como antes (fica em
--    'removing'). O status 'removing' sem id do Resend continua recusado pelo check.
-- 2) [IMPORTANT] email_domain_apply_check numa linha em 'removing' não grava nem avisa (antes o trigger segurava o
--    status, mas a função devolvia applied e avisava "As campanhas de e-mail já podem usar este domínio"); devolve
--    'gone', como em 'creating' (o mw-email-worker só aceita applied, stale e gone).
-- Assinaturas, retornos, atributos e grants iguais (create or replace). Guarda: uma versão de cada, com o md5 da
-- última definição: attach da 20261005120000, apply_check da 20261013120000, partial da 20261203120000.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  foreach v_fn in array array['email_domain_attach', 'email_domain_apply_check', 'email_domain_delete_partial'] loop
    v_md5 := case v_fn when 'email_domain_attach' then 'd6d472f7be575b178d06111479dc33b0'
                       when 'email_domain_apply_check' then 'de2352acc637ce46ea05402b61f973b1'
                       else '3c44f77b316c3f7e6ac14e6aa96abe78' end;
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (
         select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = v_fn and p.prosecdef
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% do banco não é a esperada (uma versão, md5 %); nada foi aplicado.', v_fn, v_md5;
    end if;
  end loop;
end
$$;

-- b) attach: só de 'creating' e sem tentativa de remoção (B5.2 mais o removal_token nulo)
create or replace function manywolf.email_domain_attach(p_id uuid, p_resend_domain_id text, p_status text, p_records jsonb)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_resend_domain_id is null or btrim(p_resend_domain_id) = '' or char_length(p_resend_domain_id) > 100
     or p_status is null or p_status = 'creating' or p_records is null then
    raise exception 'email_domain_attach: id do Resend, status e registros obrigatórios' using errcode = '22023';
  end if;

  update manywolf.email_domains d
  set resend_domain_id = p_resend_domain_id, status = p_status, records = p_records, last_error = null,
      last_checked_at = now(), updated_at = now(),
      verified_at = case when p_status in ('verified', 'partially_verified') then now() end
  where d.id = p_id and d.status = 'creating' and d.removal_token is null;
  return found;
end
$$;

-- c) partial: em 'creating', o token fica (estado durável da reserva removida pela metade)
create or replace function manywolf.email_domain_delete_partial(p_workspace_id uuid, p_domain_id uuid, p_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_domains d
  set removing_from = null, removing_at = null, updated_at = now(),
      removal_token = case when d.status = 'creating' then d.removal_token end
  where d.id = p_domain_id and d.workspace_id = p_workspace_id and d.removal_token = p_token;
  return found;
end
$$;

-- d) apply_check da B5.2d com 'removing' tratado como 'creating' (gone, sem gravar nem avisar)
create or replace function manywolf.email_domain_apply_check(p_id uuid, p_seen timestamptz, p_status text, p_records jsonb)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_domains;
begin
  if p_id is null or p_records is null or p_status is null or p_status not in ('not_started', 'pending', 'verified',
      'partially_verified', 'partially_failed', 'failed', 'temporary_failure') then
    raise exception 'email_domain_apply_check: id, status do Resend e registros obrigatórios' using errcode = '22023';
  end if;

  select * into v_row from manywolf.email_domains d where d.id = p_id for update;
  if not found or v_row.status in ('creating', 'removing') then
    return 'gone';
  end if;
  if v_row.verify_requested_at is distinct from p_seen then
    return 'stale';
  end if;

  update manywolf.email_domains d
  set status = p_status, records = p_records, last_error = null, last_checked_at = now(), updated_at = now(),
      verified_at = coalesce(d.verified_at, case when p_status in ('verified', 'partially_verified') then now() end)
  where d.id = p_id and d.workspace_id = v_row.workspace_id;

  if p_status = 'verified' and v_row.status <> 'verified' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_verified',
      'O domínio de envio ' || v_row.name || ' foi verificado. As campanhas de e-mail já podem usar este domínio.');
  elsif v_row.status = 'verified' and p_status <> 'verified' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_unverified',
      'O domínio de envio ' || v_row.name || ' deixou de estar verificado no provedor. '
      || 'Confira os registros DNS e clique em Verificar.');
  elsif p_status = 'failed' and v_row.status <> 'failed' then
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_domain_failed',
      'Não conseguimos verificar o domínio de envio ' || v_row.name || '. '
      || 'Confira os registros DNS e clique em Verificar.');
  end if;
  return 'applied';
end
$$;

commit;
