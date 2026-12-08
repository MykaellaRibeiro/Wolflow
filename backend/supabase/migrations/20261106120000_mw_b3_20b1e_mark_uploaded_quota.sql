begin;

-- B3.20b1e: achado do Codex na revisão de af40407..c183f8e. A flow_asset_mark_uploaded confirmava sem o lock do
-- workspace e sem a cota: uma reserva não enviada com mais de 3 h (fora da flow_asset_pending_window) deixa de contar,
-- e confirmá-la voltava a somar os bytes e podia passar de flow_asset_quota_bytes(), até em sequência; em duas sessões,
-- de 975 MB contados, duas reservas vencidas de 25 MB entravam as duas. O que muda:
-- - a confirmação pega o MESMO lock da flow_asset_reserve (hashtextextended('mw_flow_assets:' || workspace_id, 0))
--   ANTES de ler o arquivo e de contar; confirmações e reservas do workspace passam em fila, e cada uma conta com o que
--   a anterior gravou (read committed: cada comando lê o que já foi confirmado);
-- - reserva vencida só é confirmada se couber: enviados + reservas dentro da janela + ela <= cota; senão raise 53400
--   (configuration_limit_exceeded) sem gravar nada. A mw-flow-asset traduz o 53400 no mesmo 409 e no mesmo texto da
--   cota na reserva; ela tem de estar publicada ANTES deste apply (antes, o 53400 vira 500 genérico);
-- - reserva dentro da janela já está na conta e arquivo já enviado não muda nada: seguem como antes.
-- Mesma assinatura, mesmo retorno boolean (true marcou ou já estava marcado; false inexistente ou de outro workspace) e
-- mesma ordem de erro (P0002 → 42501 → 53400): create or replace sem overload, permissões mantidas (só service_role).
-- A flow_asset_reserve não muda.

-- guarda: mark_uploaded e reserve são as da B3.20a2 (20261021120000), uma versão de cada, corpo pelo md5 do prosrc
-- com CRLF convertido em LF (a reserve entra na guarda porque a confirmação depende da mesma chave de lock)
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('flow_asset_mark_uploaded', 'flow_asset_reserve')) <> 2
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
           and p.prosecdef and p.proconfig = array['search_path=""']
           and ((p.proname = 'flow_asset_mark_uploaded'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_actor uuid, '
                   || 'p_asset_id uuid'
                 and p.prorettype = 'pg_catalog.bool'::pg_catalog.regtype
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'bb6681f41008fe1b44a232514f33963d')
             or (p.proname = 'flow_asset_reserve'
                 and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_actor uuid, '
                   || 'p_kind text, p_mime text, p_size_bytes integer, p_sha256 text, p_original_name text'
                 and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'e3b6a23bf66e6a56fafc18531a3113cc'))) <> 2 then
    raise exception 'As funções da B3.20a2 no banco não são as esperadas; nada foi aplicado.';
  end if;
end
$$;

-- true marcou (ou já estava marcado, uploaded_at não muda); false para inexistente ou de outro workspace.
-- Erros: P0002 → 42501 → 53400 (reserva vencida que não cabe mais na cota; nada gravado)
create or replace function manywolf.flow_asset_mark_uploaded(p_workspace_id uuid, p_actor uuid, p_asset_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.flow_assets;
  v_used bigint;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_actor is null or not exists (
      select 1 from manywolf.memberships m
      where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role in ('admin', 'editor')) then
    raise exception 'Só admin e editor podem enviar arquivos.' using errcode = '42501';
  end if;

  -- o mesmo lock da flow_asset_reserve, antes de ler e de contar: duas confirmações (ou confirmação e reserva) do
  -- workspace ao mesmo tempo não passam da cota
  perform pg_advisory_xact_lock(hashtextextended('mw_flow_assets:' || p_workspace_id::text, 0));

  select * into v_row from manywolf.flow_assets a where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  if not found then
    return false;
  end if;
  -- reserva vencida não está na conta: só volta a contar se couber
  if v_row.uploaded_at is null and v_row.created_at <= now() - manywolf.flow_asset_pending_window() then
    select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
    where a.workspace_id = p_workspace_id
      and (a.uploaded_at is not null or a.created_at > now() - manywolf.flow_asset_pending_window());
    if v_used + v_row.size_bytes > manywolf.flow_asset_quota_bytes() then
      raise exception 'Este workspace chegou ao limite de 1 GB em arquivos.' using errcode = '53400';
    end if;
  end if;

  update manywolf.flow_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  return found;
end
$$;

commit;
