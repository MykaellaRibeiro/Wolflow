begin;

-- B3.11: duas abas (ou duas pessoas) editando o mesmo fluxo não se sobrescrevem. A save_flow_draft da B2.3b
-- (20260925180000_mw_b2_3b_draft_revision.sql:8-41) gravava sempre e somava 1 em draft_revision (só o publish conferia
-- a revisão). Agora ela recebe p_expected_revision (a draft_revision que o editor leu ou recebeu do último save): se
-- for diferente da atual, comparada sob o lock da linha do fluxo, recusa com 40001 e não grava (a mw-flow-save devolve
-- 409 draft_conflict). Nula: grava como antes, para o front atual não quebrar no deploy; o L.42 a torna obrigatória
-- antes do lançamento. O resto do corpo é o da B2.3b. Parâmetro novo: drop e create (create or replace faria
-- overload), com os mesmos grants (authenticated; public e anon sem). Nada no banco depende da função (só a Edge e os
-- testes chamam; os testes passam 2 argumentos e seguem valendo com o default).

-- guarda: a save_flow_draft do banco é a da B2.3b, uma versão só, corpo pelo md5 do prosrc com CRLF convertido em LF
-- (d49fa0e4cc116f4d6334a8b052c5fcd1) e recusado se sobrar \r; assinatura, retorno e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'save_flow_draft') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'save_flow_draft'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_flow_id uuid, p_graph jsonb'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(updated_at timestamp with time zone, draft_revision bigint)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd49fa0e4cc116f4d6334a8b052c5fcd1') then
    raise exception 'A save_flow_draft do banco não é a da B2.3b (20260925180000); nada foi aplicado.';
  end if;
end
$$;

drop function manywolf.save_flow_draft(uuid, jsonb);

-- save: igual à B2.3b, mais a revisão esperada conferida sob o lock
create function manywolf.save_flow_draft(p_flow_id uuid, p_graph jsonb, p_expected_revision bigint default null)
returns table (updated_at timestamptz, draft_revision bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_updated_at timestamptz;
  v_revision bigint;
  v_current bigint;
begin
  select f.workspace_id, f.status, f.draft_revision into v_workspace_id, v_status, v_current
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  -- fluxo inexistente e sem permissão respondem igual: não revela o que existe em outro workspace
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
  end if;
  if v_status = 'archived' then
    raise exception 'Fluxo arquivado não pode ser editado.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_graph) is distinct from 'object' or octet_length(p_graph::text) > 1048576 then
    raise exception 'O rascunho precisa ser um objeto de até 1 MB.' using errcode = '22023';
  end if;
  -- B3.11: com a revisão que o editor tem, só grava se ninguém salvou depois (outra aba ou outra pessoa); comparada sob
  -- o lock da linha, acima. Nula: grava como antes (o front ainda não manda; L.42 torna obrigatória)
  if p_expected_revision is not null and p_expected_revision is distinct from v_current then
    raise exception 'O rascunho foi alterado em outra aba ou por outra pessoa.' using errcode = '40001';
  end if;

  update manywolf.flows f
  set draft_graph = p_graph, draft_revision = f.draft_revision + 1, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id
  returning f.updated_at, f.draft_revision into v_updated_at, v_revision;
  return query select v_updated_at, v_revision;
end
$$;
revoke execute on function manywolf.save_flow_draft(uuid, jsonb, bigint) from public, anon;
grant execute on function manywolf.save_flow_draft(uuid, jsonb, bigint) to authenticated;

commit;
