begin;

-- B12 (29/10): contacts_list por canal, para as abas da lista de contatos. 6º parâmetro p_channel text default null:
-- null = todos; 'email' = contacts.email não nulo; 'instagram' e 'whatsapp' = existe contact_channels com esse canal no
-- mesmo workspace (decisão da dona de 29/10: a aba WhatsApp é o canal WhatsApp confirmado, como o campo channels; o
-- contato só com telefone importado não entra). O filtro vale antes do limit 31 (páginas de 30 e cursor certos).
-- Valor inválido ou texto vazio: 22023 "Canal inválido.", conferido depois do filtro de e-mail e antes do cursor. Resto
-- do corpo, resposta, papel e erros iguais à 20261221120000. Drop da assinatura antiga e create da nova (sem overload);
-- revoke e grant iguais na nova.

-- guarda: a contacts_list é a da 20261221120000 (md5 com LF) numa versão só
do $$
declare
  v_n int;
  v_md5 text;
begin
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'contacts_list';
  if exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'contacts_list'
      and pg_catalog.pg_get_function_identity_arguments(p.oid) like '%p_channel%'
  ) then
    raise exception 'O filtro por canal já foi aplicado (contacts_list com p_channel); nada foi aplicado.';
  end if;
  if v_n <> 1 or v_md5 is distinct from 'df67dcda5e3bc513790c6fa05e4ed3a0' then
    raise exception 'A contacts_list não é a versão esperada da 20261221120000 (% versões); nada foi aplicado.', v_n;
  end if;
end
$$;

drop function manywolf.contacts_list(uuid, text, uuid[], text[], text);

-- 20261221120000 + canal; resto igual
create function manywolf.contacts_list(p_workspace_id uuid, p_search text default null, p_tag_ids uuid[] default null,
  p_email_status text[] default null, p_cursor text default null, p_channel text default null)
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
      where s.v is null or s.v not in ('no_email', 'suppressed', 'phone_link_review', 'consented', 'no_consent')) then
    raise exception 'Filtro de e-mail inválido.' using errcode = '22023';
  end if;
  -- B12: o canal, depois do filtro de e-mail e antes do cursor
  if p_channel is not null and p_channel not in ('email', 'instagram', 'whatsapp') then
    raise exception 'Canal inválido.' using errcode = '22023';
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

  -- 31 linhas: a 31ª só diz se há próxima página (30 por página desde a 20261221120000); canais, tags e origem só das
  -- linhas da página
  with page as materialized (
    select c.id, c.workspace_id, c.name, c.first_name, c.username, c.avatar_url, c.email, c.phone, c.created_at,
      s.reason as suppression_reason, st.email_status
    from manywolf.contacts c
    left join manywolf.email_suppressions s on s.workspace_id = c.workspace_id and s.email = c.email
    cross join lateral (
      select case
               when c.email is null then 'no_email'
               when s.email is not null then 'suppressed'
               when c.email_review_at is not null then 'phone_link_review'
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
      -- B12: e-mail pelo contato; Instagram e WhatsApp pelo canal confirmado (só telefone não conta)
      and (p_channel is null
        or (p_channel = 'email' and c.email is not null)
        or (p_channel <> 'email' and exists (
          select 1 from manywolf.contact_channels ch
          where ch.contact_id = c.id and ch.workspace_id = c.workspace_id and ch.channel = p_channel)))
    order by c.created_at desc, c.id desc
    limit 31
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

  if v_n > 30 then
    v_items := v_items - 30;
    v_next := encode(convert_to((v_items->29->>'created_at') || '|' || (v_items->29->>'id'), 'UTF8'), 'hex');
  end if;
  return jsonb_build_object('items', v_items, 'next_cursor', v_next);
end
$$;

revoke execute on function manywolf.contacts_list(uuid, text, uuid[], text[], text, text) from public, anon, service_role;
grant execute on function manywolf.contacts_list(uuid, text, uuid[], text[], text, text) to authenticated;

commit;
