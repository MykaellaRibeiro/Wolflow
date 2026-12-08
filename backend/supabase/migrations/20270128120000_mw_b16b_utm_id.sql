begin;

-- B16b: utm_id com o código curto da campanha (decisão 5 da B20, 04/11; decisões do tech lead de 04/11). Todo link
-- com UTM automática ganha também utm_id=<tipo>-<8 primeiros caracteres hex do id>, com tipo e (campanha de e-mail), w
-- (campanha de WhatsApp) e d (disparo avulso de WhatsApp), para a B21 ligar a venda à campanha mesmo com nomes
-- repetidos. As regras da B16 valem igual: só quando a UTM vale para o link; link com qualquer utm_* (utm_id também)
-- não muda; antes do #; o acréscimo conta no teto de 2048 (passou, sai o original); hosts pulados; descadastro e envio
-- de teste sem UTM. O código é somado DEPOIS da utm_resolve (utm_with_id): o utm da campanha não o troca (a
-- campaign_utm_set já recusa a chave id, e uma linha antiga com id é ignorada pela utm_resolve). Congelado com o resto:
-- no redirect_url do WhatsApp (1ª vez) e no snapshot do agendamento do e-mail (o payload do lote o devolve; o
-- mw-email-sender/utm.ts aplica igual). A prévia da campanha mostra o utm_id; a padrão do workspace (sem campanha), não.
-- utm_id_resolve(workspace, código) para a B21, só service_role: achado (tipo e id), ambiguo (2 ou mais no mesmo
-- workspace) ou nao_encontrado; d- só acha disparo avulso (o de campanha leva o w- da campanha).
-- Guarda: nada da B16b; utm_apply, utm_wa_for_broadcast, email_campaign_schedule, campaign_utm_set e utm_preview numa
-- versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'utm_id_resolve') then
    raise exception 'A B16b já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('utm_apply', '80a345ab5cbd8f6c41cf57c361c5c1f0'),
                             ('utm_wa_for_broadcast', '0505ed9c799a9d28b9340cf3ba8dabae'),
                             ('email_campaign_schedule', '96572c1de10b8f8b2c5a602c72e1f091'),
                             ('campaign_utm_set', '78d5dee24e588aa4c19b078e29cd781e'),
                             ('utm_preview', 'faa54389d14e36862cd601fbc410b96a') loop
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

-- b) o código: a UTM em vigor com o id (null continua null: UTM desligada não ganha código)
create function manywolf.utm_with_id(p_utm jsonb, p_kind text, p_id uuid)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select case when p_utm is null or p_id is null then p_utm
    else p_utm || jsonb_build_object('id', p_kind || '-' || left(p_id::text, 8)) end
$$;

-- c) utm_apply (o da B16 com o &utm_id depois do utm_content)
create or replace function manywolf.utm_apply(p_url text, p_utm jsonb, p_position int)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  c_skip constant text[] := array['wa.me', 'chat.whatsapp.com', 'api.whatsapp.com', 'bit.ly', 'tinyurl.com', 'linktr.ee',
    't.co', 'ow.ly', 'buff.ly', 'is.gd', 'cutt.ly', 'rebrand.ly', 'shorturl.at', 'encurtador.com.br'];
  v_skip text[];
  v_host text;
  v_base text;
  v_frag text := '';
  v_i int;
  v_out text;
begin
  if p_url is null or p_utm is null or jsonb_typeof(p_utm) <> 'object' or p_utm->>'source' is null
     or p_utm->>'medium' is null or p_utm->>'campaign' is null
     or p_url !~* '^https?://[^[:space:]/?#]+' or p_url ~* '[?&;#]utm_' then
    return p_url;
  end if;
  v_host := lower(substring(p_url from '^[A-Za-z]+://(?:[^/?#@]*@)?([^/?#:]+)'));
  v_skip := c_skip || coalesce(array(select lower(h) from jsonb_array_elements_text(
    case when jsonb_typeof(p_utm->'skip_hosts') = 'array' then p_utm->'skip_hosts' else '[]'::jsonb end) h), '{}');
  if v_host is null or exists (select 1 from unnest(v_skip) s
                               where v_host = s or right(v_host, char_length(s) + 1) = '.' || s) then
    return p_url;
  end if;
  if substring(p_url from '^[A-Za-z]+://[^/?#]+(/[^?#]*)') like '/functions/v1/%' then
    return p_url;
  end if;
  v_i := position('#' in p_url);
  if v_i > 0 then
    v_base := left(p_url, v_i - 1);
    v_frag := substring(p_url from v_i);
  else
    v_base := p_url;
  end if;
  v_out := v_base
    || case when position('?' in v_base) = 0 then '?' when right(v_base, 1) in ('?', '&') then '' else '&' end
    || 'utm_source=' || (p_utm->>'source') || '&utm_medium=' || (p_utm->>'medium')
    || '&utm_campaign=' || (p_utm->>'campaign') || '&utm_content=' || coalesce(p_utm->>'content', 'link-' || p_position)
    -- B16b: o código da campanha (utm_with_id), quando houver
    || coalesce('&utm_id=' || (p_utm->>'id'), '')
    || v_frag;
  if char_length(v_out) > 2048 then
    return p_url;
  end if;
  return v_out;
end
$$;

-- d) o disparo do WhatsApp: campanha w-<id da campanha>; avulso d-<id do disparo>
create or replace function manywolf.utm_wa_for_broadcast(p_broadcast_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_utm jsonb;
  v_day text;
  v_name text;
  v_cutm jsonb;
  v_camp uuid;
begin
  select b.workspace_id, b.utm, to_char(coalesce(b.scheduled_at, b.created_at) at time zone w.timezone, 'YYYY-MM-DD')
    into v_ws, v_utm, v_day
  from manywolf.wa_group_broadcasts b
  join manywolf.workspaces w on w.id = b.workspace_id
  where b.id = p_broadcast_id;
  if not found then
    return null;
  end if;
  select c.id, c.name, c.utm into v_camp, v_name, v_cutm
  from manywolf.wa_group_campaign_steps s
  join manywolf.wa_group_campaigns c on c.id = s.campaign_id and c.workspace_id = s.workspace_id
  where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws;
  if found then
    return manywolf.utm_with_id(manywolf.utm_resolve(v_ws, 'whatsapp', v_cutm, manywolf.utm_slug(v_name)), 'w', v_camp);
  end if;
  return manywolf.utm_with_id(manywolf.utm_resolve(v_ws, 'whatsapp', v_utm, 'disparo-' || v_day), 'd', p_broadcast_id);
end
$$;

-- e) o e-mail: o código congelado no snapshot junto com o resto
create or replace function manywolf.email_campaign_schedule(p_id uuid, p_revision integer, p_local timestamp without time zone, p_timezone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_campaigns;
  v_tpl manywolf.email_templates;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_at timestamptz;
  v_eligible int;
  -- B16: a UTM resolvida agora, congelada no snapshot (o domínio de rastreio em skip_hosts)
  v_utm jsonb;
begin
  v_row := manywolf.email_campaign_for_user(p_id, true);
  if v_row.status <> 'draft' then
    raise exception 'Esta campanha já começou e não pode ser editada.' using errcode = 'PT409';
  end if;
  if p_revision is distinct from v_row.revision then
    raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
  end if;
  select * into v_tpl from manywolf.email_templates t
  where t.id = v_row.template_id and t.workspace_id = v_row.workspace_id and t.deleted_at is null;
  if not found then
    raise exception 'Escolha um modelo salvo.' using errcode = '22023';
  end if;
  if v_row.subject is null or p_local is null or p_timezone is null
     or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = p_timezone) then
    raise exception 'Dados da campanha inválidos.' using errcode = '22023';
  end if;
  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_row.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de agendar.' using errcode = '22023';
  end if;
  v_at := p_local at time zone p_timezone;
  if v_at < now() + interval '5 minutes' then
    raise exception 'Agende para pelo menos 5 minutos a partir de agora.' using errcode = '22023';
  end if;
  if v_at > now() + interval '30 days' then
    raise exception 'Agende para no máximo 30 dias a partir de agora.' using errcode = '22023';
  end if;
  select * into v_domain from manywolf.email_domains d where d.workspace_id = v_row.workspace_id for update;
  if found and v_domain.removing_at <= now() - interval '10 minutes' then
    update manywolf.email_domains d set removing_at = null where d.id = v_domain.id;
    v_domain.removing_at := null;
  end if;
  if v_domain.id is null or v_domain.status <> 'verified' or v_domain.removing_at is not null then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;
  select count(*) into v_eligible
  from manywolf.email_campaign_audience(v_row.workspace_id, v_row.tag_any, v_row.tag_none) a
  where a.verdict = 'eligible';
  if v_eligible > 50000 then
    raise exception 'A campanha pode ter até 50.000 destinatários.' using errcode = '22023';
  end if;
  v_utm := manywolf.utm_with_id(manywolf.utm_resolve(v_row.workspace_id, 'email', v_row.utm,
    manywolf.utm_slug(v_row.name)), 'e', v_row.id);
  if v_utm is not null then
    v_utm := v_utm || jsonb_build_object('skip_hosts', case when v_domain.tracking_subdomain is null then '[]'::jsonb
      else jsonb_build_array(v_domain.tracking_subdomain || '.' || v_domain.name) end);
  end if;

  insert into manywolf.email_campaign_snapshots (campaign_id, workspace_id, template_id, html, text, variables, subject,
    preheader, from_name, from_local, reply_to, company_address, email_domain_id, footer_reason, workspace_name, utm)
  values (v_row.id, v_row.workspace_id, v_tpl.id, v_tpl.html, v_tpl.text, v_tpl.variables, v_row.subject,
    v_row.preheader, v_sender.from_name, v_row.from_local, v_row.reply_to, v_sender.company_address, v_domain.id,
    v_sender.footer_reason, (select w.name from manywolf.workspaces w where w.id = v_row.workspace_id), v_utm);
  update manywolf.email_campaigns c
  set status = 'scheduled', scheduled_at = v_at, revision = c.revision + 1, updated_by = auth.uid(), updated_at = now()
  where c.id = v_row.id
  returning * into v_row;
  return jsonb_build_object('revision', v_row.revision, 'scheduled_at', v_row.scheduled_at, 'elegiveis', v_eligible);
end
$$;

-- f) campaign_utm_set: devolve a UTM com o código
create or replace function manywolf.campaign_utm_set(p_kind text, p_id uuid, p_utm jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_status text;
  v_name text;
  v_problem text;
  v_utm jsonb;
begin
  if p_kind = 'wa_campaign' then
    select c.workspace_id, c.name into v_ws, v_name from manywolf.wa_group_campaigns c where c.id = p_id for update;
  elsif p_kind = 'wa_broadcast' then
    select b.workspace_id into v_ws from manywolf.wa_group_broadcasts b where b.id = p_id for update;
  elsif p_kind = 'email_campaign' then
    select c.workspace_id, c.status, c.name into v_ws, v_status, v_name from manywolf.email_campaigns c
    where c.id = p_id for update;
  end if;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem mudar a UTM da campanha.' using errcode = '42501';
  end if;
  if p_kind = 'email_campaign' and v_status <> 'draft' then
    raise exception 'A UTM desta campanha ficou congelada no agendamento.' using errcode = '22023';
  end if;
  v_problem := manywolf.utm_problem(p_utm, array['enabled', 'source', 'medium', 'campaign', 'content']);
  if v_problem = 'chaves' then
    raise exception 'Configuração de UTM inválida.' using errcode = '22023';
  end if;
  if v_problem = 'valor' then
    raise exception 'Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.' using errcode = '22023';
  end if;

  if p_kind = 'wa_campaign' then
    update manywolf.wa_group_campaigns c set utm = p_utm, updated_at = now() where c.id = p_id;
    v_utm := manywolf.utm_with_id(manywolf.utm_resolve(v_ws, 'whatsapp', p_utm, manywolf.utm_slug(v_name)), 'w', p_id);
  elsif p_kind = 'wa_broadcast' then
    update manywolf.wa_group_broadcasts b set utm = p_utm, updated_at = now() where b.id = p_id;
    v_utm := manywolf.utm_wa_for_broadcast(p_id);
  else
    update manywolf.email_campaigns c set utm = p_utm, updated_by = auth.uid(), updated_at = now() where c.id = p_id;
    v_utm := manywolf.utm_with_id(manywolf.utm_resolve(v_ws, 'email', p_utm, manywolf.utm_slug(v_name)), 'e', p_id);
  end if;
  return jsonb_build_object('override', p_utm, 'utm', v_utm);
end
$$;

-- g) prévia: a da campanha com o código (a padrão do workspace e o snapshot como estão)
create or replace function manywolf.utm_preview(p_workspace_id uuid, p_kind text, p_id uuid, p_url text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_utm jsonb;
  v_found boolean := true;
  v_status text;
  v_name text;
  v_override jsonb;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_kind in ('whatsapp', 'email', 'instagram') and p_id is null then
    v_utm := manywolf.utm_resolve(p_workspace_id, p_kind, null, 'nome-da-campanha');
  elsif p_kind = 'wa_campaign' then
    select c.name, c.utm into v_name, v_override from manywolf.wa_group_campaigns c
    where c.id = p_id and c.workspace_id = p_workspace_id;
    v_found := found;
    v_utm := manywolf.utm_with_id(manywolf.utm_resolve(p_workspace_id, 'whatsapp', v_override,
      manywolf.utm_slug(v_name)), 'w', p_id);
  elsif p_kind = 'wa_broadcast' then
    v_found := exists (select 1 from manywolf.wa_group_broadcasts b where b.id = p_id and b.workspace_id = p_workspace_id);
    v_utm := manywolf.utm_wa_for_broadcast(p_id);
  elsif p_kind = 'email_campaign' then
    select c.name, c.utm, c.status into v_name, v_override, v_status from manywolf.email_campaigns c
    where c.id = p_id and c.workspace_id = p_workspace_id;
    v_found := found;
    if v_status = 'draft' then
      v_utm := manywolf.utm_with_id(manywolf.utm_resolve(p_workspace_id, 'email', v_override,
        manywolf.utm_slug(v_name)), 'e', p_id);
    else
      select s.utm into v_utm from manywolf.email_campaign_snapshots s where s.campaign_id = p_id;
    end if;
  else
    v_found := false;
  end if;
  if not v_found then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if p_url is null or char_length(p_url) > 2048 or p_url !~* '^https?://[^[:space:]/?#]+' or p_url ~ '[[:space:][:cntrl:]]' then
    raise exception 'Informe um link que comece com http:// ou https://.' using errcode = '22023';
  end if;
  return manywolf.utm_apply(p_url, v_utm, 1);
end
$$;

-- h) para a B21: o código de volta para a campanha do workspace
create function manywolf.utm_id_resolve(p_workspace_id uuid, p_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_lo uuid;
  v_hi uuid;
  v_kind text;
  v_ids uuid[];
begin
  if p_workspace_id is null or p_code is null or p_code !~ '^[edw]-[0-9a-f]{8}$' then
    return '{"status": "nao_encontrado"}'::jsonb;
  end if;
  -- os ids que começam com os 8 hex do código (a ordem do uuid é a dos bytes, a mesma do texto em minúsculas)
  v_lo := (substr(p_code, 3) || '-0000-0000-0000-000000000000')::uuid;
  v_hi := (substr(p_code, 3) || '-ffff-ffff-ffff-ffffffffffff')::uuid;
  if left(p_code, 1) = 'e' then
    v_kind := 'email_campaign';
    select array(select c.id from manywolf.email_campaigns c
                 where c.workspace_id = p_workspace_id and c.id between v_lo and v_hi limit 2) into v_ids;
  elsif left(p_code, 1) = 'w' then
    v_kind := 'wa_campaign';
    select array(select c.id from manywolf.wa_group_campaigns c
                 where c.workspace_id = p_workspace_id and c.id between v_lo and v_hi limit 2) into v_ids;
  else
    v_kind := 'wa_broadcast';
    select array(select b.id from manywolf.wa_group_broadcasts b
                 where b.workspace_id = p_workspace_id and b.id between v_lo and v_hi
                   and not exists (select 1 from manywolf.wa_group_campaign_steps s
                                   where s.broadcast_id = b.id and s.workspace_id = b.workspace_id)
                 limit 2) into v_ids;
  end if;
  if cardinality(v_ids) = 1 then
    return jsonb_build_object('status', 'achado', 'kind', v_kind, 'id', v_ids[1]);
  elsif cardinality(v_ids) > 1 then
    return '{"status": "ambiguo"}'::jsonb;
  end if;
  return '{"status": "nao_encontrado"}'::jsonb;
end
$$;

-- i) privilégios: as internas não são chamadas de fora; a utm_id_resolve só pela service_role (as outras mantêm os
-- grants: create or replace)
revoke execute on function manywolf.utm_with_id(jsonb, text, uuid), manywolf.utm_id_resolve(uuid, text)
  from public, anon, authenticated;
grant execute on function manywolf.utm_id_resolve(uuid, text) to service_role;

commit;
