begin;

-- B3.17b: ressalva do Codex na B3.17 (20261010120000:74): a validação do link da foto aceitava "#" depois do caminho,
-- rótulo DNS começando ou terminando em hífen e rótulo acima de 63 caracteres. O que muda no banco:
-- a) save_ig_account_picture: o link passa por regex por rótulo (1 a 63 caracteres de [a-z0-9-], sem hífen na ponta,
--    domínio da Meta) e não pode ter "#" em nenhum lugar; a mesma regex do mw-job-worker/account-profile.ts, que lê
--    ainda pelo new URL(). O resto do corpo não muda. Mesma assinatura e retorno: create or replace sem overload,
--    permissões mantidas (só service_role).

-- guarda: a função do banco é a da B3.17, uma versão só, corpo pelo md5 do prosrc com CRLF convertido em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'save_ig_account_picture') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'save_ig_account_picture'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_ig_account_id uuid, p_url text, p_expected_issued_at timestamp with time zone'
         and pg_catalog.pg_get_function_result(p.oid) = 'boolean'
         and p.prosecdef and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '01da629445b13eb3d92076f84c65cf9f') then
    raise exception 'A save_ig_account_picture do banco não é a da B3.17 (20261010120000); nada foi aplicado.';
  end if;
end
$$;

-- a) link novo da foto. Conta fora de connected ou token trocado depois da leitura: resultado obsoleto, nada muda
create or replace function manywolf.save_ig_account_picture(p_ig_account_id uuid, p_url text,
  p_expected_issued_at timestamptz)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_issued_at timestamptz;
begin
  if p_ig_account_id is null or p_expected_issued_at is null then
    raise exception 'A conta e a emissão lida são obrigatórias.' using errcode = '22023';
  end if;
  select a.workspace_id, a.status, a.token_issued_at into v_workspace_id, v_status, v_issued_at
  from manywolf.ig_accounts a
  where a.id = p_ig_account_id
  for update;
  if not found then
    raise exception 'Conta do Instagram não encontrada.' using errcode = 'P0002';
  end if;
  -- cada rótulo do host com 1 a 63 de [a-z0-9-] sem hífen na ponta, domínio da Meta, depois / ou ? ou fim; sem "#"
  if p_url is null or char_length(p_url) > 2048 or strpos(p_url, '#') > 0
     or p_url !~* '^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+(cdninstagram\.com|fbcdn\.net)([/?][^#]*)?$' then
    raise exception 'Link da foto fora do formato.' using errcode = '22023';
  end if;
  if v_status <> 'connected' or v_issued_at is distinct from p_expected_issued_at then
    return false;
  end if;

  update manywolf.ig_accounts a
  set profile_picture_url = p_url, profile_synced_at = now(), updated_at = now()
  where a.id = p_ig_account_id and a.workspace_id = v_workspace_id;
  return true;
end
$$;

commit;
