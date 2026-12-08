begin;

-- B28 (ok do tech lead e da dona, 14/11): a audiência da campanha nova de e-mail mostra só as tags com pelo menos 1
-- contato que receberia o e-mail, com a contagem ao lado. Hoje a tela lê todas as tags do workspace (inclusive as do
-- Instagram, como lead-ai-drop).
-- email_audience_tags(p_workspace_id): admin e editor do workspace (P0002 para nulo e não membro; 42501 para agent e
-- viewer); as tags com a contagem dos contatos com veredito 'eligible' na email_campaign_audience (e-mail válido, o
-- consentimento do mesmo e-mail, fora da lista de bloqueio e da revisão da L.19), a mesma regra do público e da
-- estimativa da campanha; só as tags com 1 ou mais; pelo nome. Nenhuma função existente muda.
-- A lista CSV da campanha usa a importação de contatos de hoje (mw-contact-import com a tag fixa da B28, sem banco
-- novo): start_contact_import já recusa sem a marcação do consentimento e grava a origem e a data.

-- a) guarda: a B28 já no banco recusa; a email_campaign_audience numa versão, com o md5 (LF) de hoje (a regra que a
-- contagem usa)
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_audience_tags') then
    raise exception 'A B28 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_campaign_audience') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_campaign_audience'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '0ac0b432a05a2b6037ce8c390e37cb49') then
    raise exception 'email_campaign_audience diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) as tags da audiência de e-mail com a contagem
create function manywolf.email_audience_tags(p_workspace_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- B28: audiência só de e-mail
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem montar campanhas de e-mail.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'contatos', x.n) order by x.name, x.id)
    from (
      select tg.id, tg.name, count(distinct a.contact_id)::int as n
      from manywolf.email_campaign_audience(p_workspace_id, null, null) a
      join manywolf.contact_tags ct on ct.contact_id = a.contact_id and ct.workspace_id = p_workspace_id
      join manywolf.tags tg on tg.id = ct.tag_id and tg.workspace_id = p_workspace_id
      where a.verdict = 'eligible'
      group by tg.id, tg.name
    ) x
  ), '[]'::jsonb);
end
$$;

revoke all on function manywolf.email_audience_tags(uuid) from public, anon, authenticated, service_role;
grant execute on function manywolf.email_audience_tags(uuid) to authenticated;

commit;
