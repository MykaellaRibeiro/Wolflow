begin;

-- B4.2b2: wa_participant_is_admin da B4.2b (20261016120000:79-90) devolvia NULL para participante objeto sem isAdmin
-- nem isSuperAdmin (ex.: {id, admin: null}, o membro comum do Baileys 7): NULL = 'true' anula a expressão e o insert em
-- wa_group_participants.is_admin (not null) falha com 23502. Todo groups.upsert com membro comum desfazia a transação e
-- o job wa_process_event virava dead. Correção: o mesmo corpo dentro de coalesce(..., false). A ingest_wa_event e a
-- apply_wa_group_members chamam a função e não mudam. Mesma assinatura: create or replace sem overload; as permissões
-- (só dentro das RPCs, 20261016120000:712) não mudam.

-- a) guarda: a função do banco tem de ser a da B4.2b. Corpo pelo md5 do prosrc com CRLF convertido em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_participant_is_admin') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'wa_participant_is_admin'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_item jsonb'
         and pg_catalog.pg_get_function_result(p.oid) = 'boolean'
         and l.lanname = 'sql' and p.provolatile = 'i' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'defcfc8f4f022c45e5db5c8c1bdcc88c') then
    raise exception 'A wa_participant_is_admin do banco não é a da B4.2b (20261016120000); nada foi aplicado.';
  end if;
end
$$;

-- b) nunca NULL: sem marca de admin é false
create or replace function manywolf.wa_participant_is_admin(p_item jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_typeof(p_item) = 'object'
    and (coalesce(p_item->>'admin' in ('admin', 'superadmin'), false)
      or p_item->'isAdmin' = 'true'::jsonb or p_item->'isSuperAdmin' = 'true'::jsonb), false)
$$;

commit;
