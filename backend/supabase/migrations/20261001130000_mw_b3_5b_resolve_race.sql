begin;

-- Correção da B3.5 (B3.5b, revisão do Codex) sobre 20261001120000_mw_b3_5_resolve_reopen.sql, mesma assinatura e
-- retorno: fechar só vale se nenhuma mensagem do lead entrou depois da leitura. A RPC lê last_inbound_at no início e o
-- UPDATE de fechar exige o mesmo valor; se o ingest gravou uma DM enquanto a RPC esperava o lock da linha, o UPDATE
-- relê a versão nova, não acha a linha e a função devolve false: a DM vence e a conversa fica aberta. Reabrir não muda.

-- guarda: a set_conversation_resolved do banco tem de ser a da B3.5 (20261001120000:323-358). Corpo comparado pelo md5
-- do prosrc com CRLF convertido em LF e recusado se sobrar \r (guardado literalmente); assinatura e atributos por
-- igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'set_conversation_resolved'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_conversation_id uuid, p_resolved boolean'
         and p.prorettype = 'boolean'::regtype and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'c8eecf1c95c5e615e9b500e0dd8e74da') then
    raise exception 'A set_conversation_resolved do banco não é a da B3.5 (20261001120000); nada foi aplicado.';
  end if;
end
$$;

-- B3.5 + a DM vence: last_inbound_at lido junto com o workspace e conferido no UPDATE de fechar
create or replace function manywolf.set_conversation_resolved(p_conversation_id uuid, p_resolved boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_last_inbound_at timestamptz;
  v_status text;
begin
  select c.workspace_id, c.last_inbound_at into v_workspace_id, v_last_inbound_at
  from manywolf.conversations c
  where c.id = p_conversation_id;
  -- conversa de outro workspace ou de quem não é membro: a mesma resposta de conversa inexistente
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Conversa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite resolver ou reabrir a conversa.' using errcode = '42501';
  end if;
  if p_resolved is null then
    raise exception 'Informe se a conversa fica resolvida ou não.' using errcode = '22023';
  end if;

  if p_resolved then
    v_status := 'closed';
  else
    v_status := 'open';
  end if;

  -- fechar: DM gravada depois da leitura muda last_inbound_at e o UPDATE não acha a linha (false, a DM vence)
  update manywolf.conversations c
  set status = v_status
  where c.id = p_conversation_id and c.workspace_id = v_workspace_id and c.status <> v_status
    and (not p_resolved or c.last_inbound_at is not distinct from v_last_inbound_at);
  return found;
end
$$;

-- mesma assinatura: o create or replace mantém as permissões da B3.5 (só authenticated)

commit;
