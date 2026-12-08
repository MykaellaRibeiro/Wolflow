begin;

-- Lista de contatos para a tela de Contatos (B5.1h): busca, filtro por tag e por situação do e-mail, cursor estável.
-- a) índice do cursor (created_at desc, id desc) por workspace; sem CONCURRENTLY (migration transacional): em produção,
--    migration operacional separada, como L.4;
-- b) contacts_list: security definer, porque a situação do e-mail sai de contact_email_consents e email_suppressions,
--    que authenticated não lê (20261003120000_mw_b5_1_contact_import.sql:534-535); só esses dois campos derivados saem
--    delas. Todo membro lê (admin, editor, agent e viewer), como o select de contacts; sem 42501. Erros: P0002
--    (workspace nulo, inexistente ou de quem não é membro; tag de outro workspace) e depois 22023;
-- c) só authenticated executa, como a conversations_list (20261002120000_mw_b3_7_inbox_workspace.sql:221-225).
-- Os três e-mails (contacts.email, email_suppressions.email, contact_email_consents.email) têm o mesmo CHECK
-- email_is_valid (minúsculas, sem espaço; 20261003120000:40, :120 e 20261004210000_mw_b5_1d4_consent_email.sql:42):
-- a comparação é direta e usa a PK da lista de bloqueio e o índice (workspace_id, email) dos consentimentos.

-- a) índice do cursor
create index contacts_workspace_created_idx on manywolf.contacts (workspace_id, created_at desc, id desc);

-- b) lista: 50 por página, mais novos primeiro (created_at, depois id), cursor opaco (hex de created_at|id).
-- Busca (até 100 caracteres, % e _ literais): nome ou e-mail sem acento e sem caixa (search_fold); com 3 dígitos ou
-- mais, também os dígitos do telefone. Tag: o contato tem pelo menos uma das tags (até 50). Situação do e-mail, a
-- primeira que vale: no_email (sem e-mail), suppressed (e-mail na lista de bloqueio do workspace), consented
-- (consentimento do contato com o e-mail atual, decisão 006 B5.1d4), no_consent. Origem: o mais antigo entre o primeiro
-- canal do contato (instagram ou whatsapp) e o primeiro consentimento (import); empate fica com o canal; sem nenhum,
-- unknown. Devolve { items: [...], next_cursor }
create function manywolf.contacts_list(p_workspace_id uuid, p_search text default null, p_tag_ids uuid[] default null,
  p_email_status text[] default null, p_cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_search text := nullif(btrim(p_search), '');
  v_like text;
  v_digits text;
  v_at timestamptz;
  v_id uuid;
  v_items jsonb;
  v_n int;
  v_next text;
begin
  -- workspace nulo, inexistente ou de quem não é membro: a mesma resposta; as tags, quando vêm, são do workspace
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if exists (
      select 1 from unnest(coalesce(p_tag_ids, '{}'::uuid[])) as t(id)
      where not exists (select 1 from manywolf.tags g where g.id = t.id and g.workspace_id = p_workspace_id)) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if length(v_search) > 100 then
    raise exception 'A busca pode ter até 100 caracteres.' using errcode = '22023';
  end if;
  if coalesce(cardinality(p_tag_ids), 0) > 50 then
    raise exception 'Escolha até 50 tags.' using errcode = '22023';
  end if;
  if exists (
      select 1 from unnest(coalesce(p_email_status, '{}'::text[])) as s(v)
      where s.v is null or s.v not in ('no_email', 'suppressed', 'consented', 'no_consent')) then
    raise exception 'Filtro de e-mail inválido.' using errcode = '22023';
  end if;
  if v_search is not null then
    v_like := '%' || replace(replace(replace(manywolf.search_fold(v_search), '\', '\\'), '%', '\%'), '_', '\_') || '%';
    v_digits := regexp_replace(v_search, '[^0-9]', '', 'g');
    if length(v_digits) < 3 then
      v_digits := null;
    end if;
  end if;
  if p_cursor is not null then
    begin
      v_at := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 1)::timestamptz;
      v_id := split_part(convert_from(decode(p_cursor, 'hex'), 'UTF8'), '|', 2)::uuid;
    exception when others then
      raise exception 'Cursor inválido.' using errcode = '22023';
    end;
  end if;

  -- 51 linhas: a 51ª só diz se há próxima página; canais, tags e origem só das linhas da página
  with page as materialized (
    select c.id, c.workspace_id, c.name, c.first_name, c.username, c.avatar_url, c.email, c.phone, c.created_at,
      s.reason as suppression_reason, st.email_status
    from manywolf.contacts c
    left join manywolf.email_suppressions s on s.workspace_id = c.workspace_id and s.email = c.email
    cross join lateral (
      select case
               when c.email is null then 'no_email'
               when s.email is not null then 'suppressed'
               when exists (select 1 from manywolf.contact_email_consents x
                            where x.contact_id = c.id and x.workspace_id = c.workspace_id and x.email = c.email)
                 then 'consented'
               else 'no_consent'
             end as email_status) st
    where c.workspace_id = p_workspace_id
      and (v_at is null or (c.created_at, c.id) < (v_at, v_id))
      and (coalesce(cardinality(p_tag_ids), 0) = 0 or exists (
        select 1 from manywolf.contact_tags x
        where x.contact_id = c.id and x.workspace_id = c.workspace_id and x.tag_id = any (p_tag_ids)))
      and (v_like is null
        or manywolf.search_fold(c.name) like v_like
        or manywolf.search_fold(c.email) like v_like
        or (v_digits is not null and regexp_replace(c.phone, '[^0-9]', '', 'g') like '%' || v_digits || '%'))
      and (coalesce(cardinality(p_email_status), 0) = 0 or st.email_status = any (p_email_status))
    order by c.created_at desc, c.id desc
    limit 51
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'first_name', p.first_name,
      'username', p.username,
      'avatar_url', p.avatar_url,
      'email', p.email,
      'phone', p.phone,
      'instagram_username', case when exists (
          select 1 from manywolf.contact_channels ch
          where ch.contact_id = p.id and ch.workspace_id = p.workspace_id and ch.channel = 'instagram')
        then p.username end,
      'channels', to_jsonb(array(
        select u.v from (
          select ch.channel as v from manywolf.contact_channels ch
          where ch.contact_id = p.id and ch.workspace_id = p.workspace_id
          union
          select 'email' where p.email is not null) u
        order by u.v)),
      'tags', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name, t.id), '[]'::jsonb)
               from manywolf.contact_tags x
               join manywolf.tags t on t.id = x.tag_id and t.workspace_id = x.workspace_id
               where x.contact_id = p.id and x.workspace_id = p.workspace_id),
      'email_status', p.email_status,
      'email_suppression_reason', p.suppression_reason,
      'origin', case
          when fc.created_at is null and fi.created_at is null then 'unknown'
          when fi.created_at is null or fc.created_at <= fi.created_at then fc.channel
          else 'import'
        end,
      'created_at', p.created_at)
    order by p.created_at desc, p.id desc), '[]'::jsonb), count(*)
    into v_items, v_n
  from page p
  left join lateral (
    select ch.channel, ch.created_at from manywolf.contact_channels ch
    where ch.contact_id = p.id and ch.workspace_id = p.workspace_id
    order by ch.created_at, ch.channel
    limit 1) fc on true
  left join lateral (
    select min(x.created_at) as created_at from manywolf.contact_email_consents x
    where x.contact_id = p.id and x.workspace_id = p.workspace_id) fi on true;

  if v_n > 50 then
    v_items := v_items - 50;
    v_next := encode(convert_to((v_items->49->>'created_at') || '|' || (v_items->49->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

-- c) só authenticated: depende da membership do auth.uid()
revoke execute on function manywolf.contacts_list(uuid, text, uuid[], text[], text) from public, anon, service_role;
grant execute on function manywolf.contacts_list(uuid, text, uuid[], text[], text) to authenticated;

commit;
