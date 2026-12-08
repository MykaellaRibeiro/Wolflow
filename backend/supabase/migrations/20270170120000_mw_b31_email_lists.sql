begin;

-- B31 (ok do tech lead e da dona, 15/11): listas na campanha de e-mail.
-- 1) Apagar lista: delete_tag (b1_11b) já apaga só a tag (contact_tags sai em cascata; os contatos ficam). Agora recusa
--    (22023, com o nome) a tag que está numa campanha de e-mail agendada, enviando ou pausada (a pausada antes do
--    início volta para agendada e lê as tags no início), e tira a tag dos rascunhos que a usam (revisão + 1; sem isso
--    o rascunho ficaria com uma tag que não existe e o salvar recusaria). Campanha enviada, cancelada ou com falha não
--    segura a tag.
-- 2) Escolher quem vai: email_campaign_exclusions (campanha, contato; só pelas RPCs). email_campaign_audience_list
--    (admin e editor) lista, paginado pelo id do contato e com busca no nome e no e-mail, quem receberia (veredito
--    eligible da email_campaign_audience); email_campaign_exclusions_set (admin e editor) troca a lista de tirados de
--    um rascunho (PT409 fora do rascunho ou com a revisão velha: agendada não muda mais); email_campaign_exclusions_get
--    (todo membro) devolve os tirados com nome e e-mail; email_campaign_start não põe os tirados na campanha.
-- delete_tag e email_campaign_start: create or replace com o corpo de hoje (md5 com CRLF trocado por LF) e só os
-- trechos "B31"; mesma assinatura, atributos e grants.

-- a) guarda: a B31 já no banco recusa; as 2 funções numa versão, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if to_regclass('manywolf.email_campaign_exclusions') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('email_campaign_audience_list',
                  'email_campaign_exclusions_set', 'email_campaign_exclusions_get')) then
    raise exception 'A B31 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('delete_tag', '885f222cd1566294edc909eea05770cc'),
      ('email_campaign_start', '13ef1af1bad06e4adde3abd326d972c6') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) os tirados de cada campanha (interna: só pelas RPCs)
create table manywolf.email_campaign_exclusions (
  campaign_id uuid not null,
  workspace_id uuid not null,
  contact_id uuid not null,
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (campaign_id, contact_id),
  constraint email_campaign_exclusions_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.email_campaigns (id, workspace_id) on delete cascade,
  constraint email_campaign_exclusions_contact_fkey foreign key (contact_id, workspace_id)
    references manywolf.contacts (id, workspace_id) on delete cascade
);
create index email_campaign_exclusions_contact_idx on manywolf.email_campaign_exclusions (contact_id);
alter table manywolf.email_campaign_exclusions enable row level security;
revoke all on table manywolf.email_campaign_exclusions from public, anon, authenticated, service_role;

-- c) apagar tag: recusa a da campanha de e-mail que ainda vai sair; tira a dos rascunhos
create or replace function manywolf.delete_tag(p_tag_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_flow_name text;
  v_campaign_name text;
begin
  select t.workspace_id into v_workspace_id
  from manywolf.tags t
  where t.id = p_tag_id
  for update;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite editar tags.' using errcode = '42501';
  end if;

  select f.name into v_flow_name
  from manywolf.flows f
  where f.workspace_id = v_workspace_id
    and ((f.status <> 'archived'
          and (manywolf.flow_graph_uses_tag(f.draft_graph, p_tag_id)
               or exists (select 1 from manywolf.flow_versions v
                          where v.id = f.active_version_id and v.workspace_id = f.workspace_id
                            and manywolf.flow_graph_uses_tag(v.graph, p_tag_id))))
         or exists (select 1 from manywolf.flow_runs r
                    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
                    where v.flow_id = f.id and r.workspace_id = f.workspace_id
                      and r.status in ('running', 'waiting_input', 'waiting_delay')
                      and manywolf.flow_graph_uses_tag(v.graph, p_tag_id)))
  order by f.name, f.id
  limit 1;
  if found then
    raise exception 'Esta tag é usada no fluxo "%". Tire a tag do fluxo antes de apagar.', v_flow_name
      using errcode = '22023';
  end if;

  -- B31: campanha de e-mail agendada, enviando ou pausada segura a tag; o rascunho perde a tag
  select c.name into v_campaign_name
  from manywolf.email_campaigns c
  where c.workspace_id = v_workspace_id and c.status in ('scheduled', 'sending', 'paused')
    and (p_tag_id = any (c.tag_any) or p_tag_id = any (c.tag_none))
  order by c.scheduled_at, c.name, c.id
  limit 1;
  if found then
    raise exception 'Esta tag está na campanha "%", que está agendada ou em envio. Espere o envio terminar ou cancele a campanha antes de apagar.',
      v_campaign_name using errcode = '22023';
  end if;
  update manywolf.email_campaigns c
  set tag_any = array_remove(c.tag_any, p_tag_id), tag_none = array_remove(c.tag_none, p_tag_id),
      revision = c.revision + 1, updated_at = now()
  where c.workspace_id = v_workspace_id and c.status = 'draft'
    and (p_tag_id = any (c.tag_any) or p_tag_id = any (c.tag_none));

  delete from manywolf.tags t
  where t.id = p_tag_id and t.workspace_id = v_workspace_id;
  return p_tag_id;
end
$$;

-- d) início: os tirados não entram (nem na conta do teto de 50.000)
create or replace function manywolf.email_campaign_start(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_key text := manywolf.email_unsubscribe_key();
  v_eligible int;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found then
    return jsonb_build_object('started', false, 'status', 'gone');
  end if;
  if v_row.status <> 'scheduled' or v_row.scheduled_at > now() then
    return jsonb_build_object('started', false, 'status', v_row.status);
  end if;
  if v_key is null then
    raise exception 'email_campaign_start: chave de descadastro ausente no Vault' using errcode = 'P0001';
  end if;
  -- B31: sem os tirados
  select count(*) into v_eligible
  from manywolf.email_campaign_audience(v_row.workspace_id, v_row.tag_any, v_row.tag_none) a
  where a.verdict = 'eligible'
    and not exists (select 1 from manywolf.email_campaign_exclusions e
                    where e.campaign_id = v_row.id and e.contact_id = a.contact_id);
  if v_eligible > 50000 then
    update manywolf.email_campaigns c
    set status = 'failed', failed_reason = 'too_many_recipients', finished_at = now(), revision = c.revision + 1,
        updated_at = now()
    where c.id = v_row.id;
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_failed',
      'A campanha ' || v_row.name || ' não foi enviada: a campanha pode ter até 50.000 destinatários.');
    return jsonb_build_object('started', false, 'status', 'failed');
  end if;
  insert into manywolf.email_campaign_recipients (id, campaign_id, workspace_id, contact_id, email, status,
    unsubscribe_token_hash)
  select a.id, v_row.id, v_row.workspace_id, a.contact_id, a.email,
    case when a.verdict = 'eligible' then 'queued' else a.verdict end,
    encode(sha256(convert_to(encode(extensions.hmac(a.id::text, v_key, 'sha256'), 'hex'), 'UTF8')), 'hex')
  from (select gen_random_uuid() as id, x.contact_id, x.email, x.verdict
        from manywolf.email_campaign_audience(v_row.workspace_id, v_row.tag_any, v_row.tag_none) x
        where not exists (select 1 from manywolf.email_campaign_exclusions e
                          where e.campaign_id = v_row.id and e.contact_id = x.contact_id)) a
  on conflict (campaign_id, contact_id) do nothing;
  update manywolf.email_campaigns c
  set status = 'sending', started_at = now(), revision = c.revision + 1, updated_at = now()
  where c.id = v_row.id;
  perform manywolf.email_campaign_refresh_counts(v_row.id);
  return jsonb_build_object('started', true, 'status', 'sending', 'queued', v_eligible);
end
$$;

-- e) quem receberia: { contatos [{ contact_id, nome, email }], total, proximo }; pelo id do contato; busca sem caixa
-- no nome e no e-mail (% e _ valem como texto); limite de 1 a 100
create function manywolf.email_campaign_audience_list(p_workspace_id uuid, p_tag_any uuid[], p_tag_none uuid[],
  p_search text default null, p_limit int default 50, p_after uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_q text := nullif(btrim(coalesce(p_search, '')), '');
  v_list jsonb;
  v_n int;
  v_total int;
  v_next uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem montar campanhas de e-mail.' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 100 or char_length(coalesce(v_q, '')) > 100 then
    raise exception 'Use um limite de 1 a 100 e uma busca de até 100 caracteres.' using errcode = '22023';
  end if;
  perform manywolf.email_campaign_tags_ok(p_workspace_id, p_tag_any, p_tag_none);
  v_q := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  with a as (
    select x.contact_id, c.name, x.email
    from manywolf.email_campaign_audience(p_workspace_id, p_tag_any, p_tag_none) x
    join manywolf.contacts c on c.id = x.contact_id and c.workspace_id = p_workspace_id
    where x.verdict = 'eligible'
      and (v_q is null or c.name ilike v_q escape '\' or x.email ilike v_q escape '\')
  )
  select (select count(*) from a),
    coalesce((select jsonb_agg(jsonb_build_object('contact_id', p.contact_id, 'nome', p.name, 'email', p.email)
                               order by p.contact_id)
              from (select * from a where p_after is null or a.contact_id > p_after
                    order by a.contact_id limit p_limit) p), '[]'::jsonb)
    into v_total, v_list;
  v_n := jsonb_array_length(v_list);
  if v_n = p_limit then
    v_next := (v_list -> (v_n - 1) ->> 'contact_id')::uuid;
    if not exists (select 1 from manywolf.email_campaign_audience(p_workspace_id, p_tag_any, p_tag_none) x
                   join manywolf.contacts c on c.id = x.contact_id and c.workspace_id = p_workspace_id
                   where x.verdict = 'eligible' and x.contact_id > v_next
                     and (v_q is null or c.name ilike v_q escape '\' or x.email ilike v_q escape '\')) then
      v_next := null;
    end if;
  end if;
  return jsonb_build_object('contatos', v_list, 'total', v_total, 'proximo', v_next);
end
$$;

-- f) troca os tirados do rascunho; contato de fora do workspace é ignorado; devolve { excluidos }
create function manywolf.email_campaign_exclusions_set(p_campaign_id uuid, p_revision int, p_contact_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_n int;
begin
  v_row := manywolf.email_campaign_for_user(p_campaign_id, true);
  if v_row.status <> 'draft' then
    raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = 'PT409';
  end if;
  if p_revision is distinct from v_row.revision then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  if coalesce(cardinality(p_contact_ids), 0) > 50000 then
    raise exception 'Tire até 50.000 contatos.' using errcode = '22023';
  end if;
  delete from manywolf.email_campaign_exclusions e
  where e.campaign_id = v_row.id and e.contact_id <> all (coalesce(p_contact_ids, '{}'));
  insert into manywolf.email_campaign_exclusions (campaign_id, workspace_id, contact_id, created_by)
  select v_row.id, v_row.workspace_id, c.id, auth.uid()
  from manywolf.contacts c
  where c.workspace_id = v_row.workspace_id and c.id = any (coalesce(p_contact_ids, '{}'))
  on conflict (campaign_id, contact_id) do nothing;
  select count(*) into v_n from manywolf.email_campaign_exclusions e where e.campaign_id = v_row.id;
  return jsonb_build_object('excluidos', v_n);
end
$$;

-- g) os tirados com nome e e-mail (todo membro): { excluidos [{ contact_id, nome, email }] }, pelo nome
create function manywolf.email_campaign_exclusions_get(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
begin
  v_row := manywolf.email_campaign_for_user(p_campaign_id, false);
  return jsonb_build_object('excluidos', coalesce((
    select jsonb_agg(jsonb_build_object('contact_id', c.id, 'nome', c.name, 'email', c.email)
                     order by c.name nulls last, c.email, c.id)
    from manywolf.email_campaign_exclusions e
    join manywolf.contacts c on c.id = e.contact_id and c.workspace_id = e.workspace_id
    where e.campaign_id = v_row.id), '[]'::jsonb));
end
$$;

-- h) permissões: as 3 novas só authenticated (o papel é conferido dentro)
revoke all on function manywolf.email_campaign_audience_list(uuid, uuid[], uuid[], text, int, uuid),
  manywolf.email_campaign_exclusions_set(uuid, int, uuid[]), manywolf.email_campaign_exclusions_get(uuid)
  from public, anon, authenticated, service_role;
grant execute on function manywolf.email_campaign_audience_list(uuid, uuid[], uuid[], text, int, uuid),
  manywolf.email_campaign_exclusions_set(uuid, int, uuid[]), manywolf.email_campaign_exclusions_get(uuid)
  to authenticated;

commit;
