begin;

-- B23b: o workspace Wolf Gestão (aee72acf-eaca-466b-b3b1-3d05c90800cf) passa a poder cadastrar a raiz wolfgestao.com e
-- os subdomínios dela (decisão 6 da B23: subdomínio para a Wolf), além do workspace de prova que já tinha a autorização
-- (semente da B3e, dono da linha wolfgestao.com). Só uma linha nova em email_domain_root_grants; nenhuma função muda.
-- Guarda: a B23b já no banco recusa. Sem o workspace Wolf Gestão (outro banco, como o PGlite dos testes de volume da
-- bateria, que aplicam todas as migrations), não insere nada.

-- a) guarda
do $$
begin
  if to_regclass('manywolf.email_domain_root_grants') is null then
    raise exception 'Falta a email_domain_root_grants (B3e); nada foi aplicado.';
  end if;
  if exists (select 1 from manywolf.email_domain_root_grants g
             where g.workspace_id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf' and g.root = 'wolfgestao.com') then
    raise exception 'A B23b já está no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) a autorização do Wolf Gestão (só se o workspace está neste banco); a do workspace de prova fica como está
insert into manywolf.email_domain_root_grants (workspace_id, root)
select w.id, 'wolfgestao.com' from manywolf.workspaces w where w.id = 'aee72acf-eaca-466b-b3b1-3d05c90800cf';

commit;
