begin;

-- B43 (pedido da dona, 24/11).
-- a) W080: job_failure_text dá à importação do Figma barrada pelo limite do Figma (kind figma_import, last_error
--    "falha: rate_limit", o que a mw-email-figma grava no 429) o motivo "Limite do Figma. Tente de novo mais tarde.";
--    antes caía em "A tarefa falhou.". O tipo "Importação do Figma" o front já mostra pelo kind (Failures.tsx,
--    KIND_LABELS); a list_failed_jobs não muda (devolve o kind e o motivo, como hoje).
-- b) W110: wa_groups_search(workspace, busca, número, ordem, cursor, limite) (authenticated, todo membro): a busca pelo
--    nome do grupo sem acento e sem maiúscula, nos 2 lados pela manywolf.search_fold (translate, já usada na
--    workspaces_list). Sem extensão (a unaccent não existe no banco) e nada no schema public (o banco é compartilhado).
-- Guarda: nada da B43; job_failure_text numa versão, com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'wa_groups_search') then
    raise exception 'A B43 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'job_failure_text') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'job_failure_text'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '8dcecd3abc8b4b67b5d7634242c2ff37') then
    raise exception 'job_failure_text diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) W080: o motivo da importação do Figma barrada pelo limite do Figma (o resto igual)
create or replace function manywolf.job_failure_text(p_kind text, p_last_error text)
 returns text
 language sql
 immutable
 set search_path to ''
as $function$
  select case
    when p_kind in ('send_manual_message', 'run_flow')
      then 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.'
    when p_kind = 'email_domain_check'
      then 'A conferência automática do domínio de envio falhou. Abra a tela do domínio e clique em Verificar.'
    -- B43 (W080): o 429 do Figma (a mw-email-figma grava "falha: rate_limit")
    when p_kind = 'figma_import' and p_last_error = 'falha: rate_limit'
      then 'Limite do Figma. Tente de novo mais tarde.'
    when p_last_error = 'tentativas esgotadas: worker não finalizou'
      then 'O processamento travou e as tentativas acabaram.'
    when p_last_error like 'a Meta recusou%código 190)'
      then 'O acesso ao Instagram expirou. Reconecte a conta.'
    when p_last_error like 'a Meta recusou%'
      then 'O Instagram recusou o pedido.'
    when p_last_error like 'falha de rede:%'
      then 'Não conseguimos falar com o Instagram.'
    when p_kind = 'ig_token_refresh' then 'Não foi possível renovar o acesso ao Instagram.'
    when p_kind = 'ig_media_sync' then 'Não foi possível atualizar os posts do Instagram.'
    else 'A tarefa falhou.'
  end
$function$;

-- c) W110: a busca de grupos sem acento e sem maiúscula. p_order 'recentes' (padrão): os mais novos primeiro
-- (created_at e id, desc), com o cursor (p_before_created_at e p_before_id, os 2 juntos); 'nome': pelo nome sem acento
-- (o cursor não vale). p_wa_account_id null: todos os números do workspace. p_limit de 1 a 500 (padrão 30)
create function manywolf.wa_groups_search(
  p_workspace_id uuid,
  p_search text default null,
  p_wa_account_id uuid default null,
  p_order text default 'recentes',
  p_before_created_at timestamptz default null,
  p_before_id uuid default null,
  p_limit int default 30)
returns table (id uuid, wa_account_id uuid, subject text, size int, synced_at timestamptz, created_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_q text := nullif(btrim(coalesce(p_search, '')), '');
  v_fold text;
  v_order text := coalesce(p_order, 'recentes');
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if char_length(v_q) > 100 then
    raise exception 'A busca aceita até 100 caracteres.' using errcode = '22023';
  end if;
  if v_order not in ('recentes', 'nome') or p_limit is null or p_limit not between 1 and 500
     or ((p_before_created_at is null) <> (p_before_id is null))
     or (v_order = 'nome' and p_before_created_at is not null) then
    raise exception 'Busca de grupos inválida.' using errcode = '22023';
  end if;
  v_fold := manywolf.search_fold(v_q);
  if v_order = 'nome' then
    return query
    select g.id, g.wa_account_id, g.subject, g.size, g.synced_at, g.created_at
    from manywolf.wa_groups g
    where g.workspace_id = p_workspace_id
      and (p_wa_account_id is null or g.wa_account_id = p_wa_account_id)
      and (v_fold is null or strpos(manywolf.search_fold(coalesce(g.subject, '')), v_fold) > 0)
    order by manywolf.search_fold(coalesce(g.subject, '')), g.id
    limit p_limit;
    return;
  end if;
  return query
  select g.id, g.wa_account_id, g.subject, g.size, g.synced_at, g.created_at
  from manywolf.wa_groups g
  where g.workspace_id = p_workspace_id
    and (p_wa_account_id is null or g.wa_account_id = p_wa_account_id)
    and (v_fold is null or strpos(manywolf.search_fold(coalesce(g.subject, '')), v_fold) > 0)
    and (p_before_created_at is null or g.created_at < p_before_created_at
         or (g.created_at = p_before_created_at and g.id < p_before_id))
  order by g.created_at desc, g.id desc
  limit p_limit;
end
$$;

revoke execute on function manywolf.wa_groups_search(uuid, text, uuid, text, timestamptz, uuid, int)
  from public, anon, authenticated;
grant execute on function manywolf.wa_groups_search(uuid, text, uuid, text, timestamptz, uuid, int)
  to authenticated, service_role;

commit;
