begin;

-- B5.4g4: achado do Codex na B5.4g3 (8cea278, BLOQUEADO). O token que o partial preservava numa reserva ('creating')
-- era apagado pelo abort de uma tentativa posterior (begin → partial → novo begin → abort → attach vinculava como
-- verified um domínio possivelmente removido no Resend). Agora a marca de remoção possivelmente efetivada é durável e
-- separada do token: email_domains.removal_partial_at (fora do grant de colunas do front). O partial a grava; o begin a
-- grava quando assume uma tentativa anterior (que pode ter apagado antes de cair); nenhum abort a apaga (o abort não
-- muda: nunca toca a coluna); o attach recusa com ela; só o finish (a linha sai) a resolve. O abort da 1ª tentativa
-- íntegra continua devolvendo o estado anterior (a marca não existe nela). Assinaturas, retornos, atributos e grants
-- iguais (create or replace). Guarda: uma versão de cada função trocada com o md5 da última definição (begin da
-- 20261203120000; attach e partial da 20261207120000) e a coluna ainda inexistente.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  foreach v_fn in array array['email_domain_delete_begin', 'email_domain_attach', 'email_domain_delete_partial'] loop
    v_md5 := case v_fn when 'email_domain_delete_begin' then '62f817e1333eaac4f434f4a4fa31990e'
                       when 'email_domain_attach' then 'b237ae0375617137fe08a5b1255b9063'
                       else '208fcd6e4c1b992c4caaf40f0a5f642e' end;
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (
         select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = v_fn and p.prosecdef
           and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% do banco não é a esperada (uma versão, md5 %); nada foi aplicado.', v_fn, v_md5;
    end if;
  end loop;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_domains'::regclass and a.attname = 'removal_partial_at'
               and not a.attisdropped) then
    raise exception 'A B5.4g4 já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) marca durável de remoção possivelmente efetivada
alter table manywolf.email_domains add column removal_partial_at timestamptz;

-- c) begin da B5.4g2: tentativa assumida grava a marca
create or replace function manywolf.email_domain_delete_begin(p_workspace_id uuid, p_domain_id uuid)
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
  -- só a tentativa que começa da linha íntegra pode devolver o status; assumida ou de linha parcial, não. B5.4g4: a
  -- tentativa assumida pode ter apagado no Resend antes de cair, então a marca durável fica gravada
  update manywolf.email_domains d
  set removal_token = v_token, removing_at = now(), updated_at = now(),
      removal_partial_at = case when v_row.removal_token is not null then coalesce(d.removal_partial_at, now())
                                else d.removal_partial_at end,
      removing_from = case when v_row.status in ('creating', 'removing') or v_row.removal_token is not null then null
                           else v_row.status end,
      status = case when v_row.status = 'creating' then 'creating' else 'removing' end
  where d.id = p_domain_id and d.workspace_id = p_workspace_id;
  return v_token;
end
$$;

-- d) attach da B5.4g3: também recusa com a marca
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
  where d.id = p_id and d.status = 'creating' and d.removal_token is null and d.removal_partial_at is null;
  return found;
end
$$;

-- e) partial da B5.4g3: grava a marca
create or replace function manywolf.email_domain_delete_partial(p_workspace_id uuid, p_domain_id uuid, p_token uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.email_domains d
  set removing_from = null, removing_at = null, updated_at = now(),
      removal_partial_at = coalesce(d.removal_partial_at, now()),
      removal_token = case when d.status = 'creating' then d.removal_token end
  where d.id = p_domain_id and d.workspace_id = p_workspace_id and d.removal_token = p_token;
  return found;
end
$$;

commit;
