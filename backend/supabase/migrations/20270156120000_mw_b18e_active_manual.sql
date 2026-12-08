begin;

-- B18e: um manual só (ok do tech lead e da dona, 13/11). O "Gerar com IA" (rascunho wa_campaign) passa a usar o manual
-- ativo da Wolf, como o lançamento. O pedido do Gerar com IA não guarda o manual (o do lançamento guarda o id e a
-- versão), e o service_role não lê a wa_launch_manuals: ai_active_launch_manual() devolve a versão, o texto e os params
-- do manual ativo para a mw-flow-ai. Sem manual ativo, o mesmo erro do pedido do lançamento (22023 "Cadastre o manual de
-- disparos antes de gerar a campanha."). Só service_role. Nada mais muda: o manual continua editado só pelo
-- scripts/manual-cadastrar.ts (a tela sai do front).

-- a) guarda: B18e já no banco recusa; o manual da B18c-1 no banco
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'ai_active_launch_manual') then
    raise exception 'A B18e já está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'manywolf'
                 and table_name = 'wa_launch_manuals' and column_name = 'is_active') then
    raise exception 'Falta o manual de disparos (B18c-1); nada foi aplicado.';
  end if;
end
$$;

-- b) o manual ativo, para a mw-flow-ai
create function manywolf.ai_active_launch_manual()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  select jsonb_build_object('version', m.version, 'body', m.body, 'params', m.params) into v_out
  from manywolf.wa_launch_manuals m where m.is_active;
  if v_out is null then
    raise exception 'Cadastre o manual de disparos antes de gerar a campanha.' using errcode = '22023';
  end if;
  return v_out;
end
$$;

-- c) privilégios: só o service_role
revoke execute on function manywolf.ai_active_launch_manual() from public, anon, authenticated;
grant execute on function manywolf.ai_active_launch_manual() to service_role;

commit;
