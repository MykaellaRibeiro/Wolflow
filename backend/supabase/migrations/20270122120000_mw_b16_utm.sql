begin;

-- B16: UTM automática nos links do WhatsApp (disparo e campanha) e das campanhas de e-mail (item 2 da dona, 30/10;
-- decisões do tech lead de 03/11). O Instagram fica para depois do merge da B13 (os dois mexem no engine.ts).
-- Regras (manywolf.utm_apply, as mesmas do mw-email-sender/utm.ts): link com qualquer utm_* (sem diferenciar caixa) não
-- muda; só http/https; entra no fim da query, antes do #; acima de 2048 caracteres sai o original; nunca em
-- /functions/v1/ (mw-link, descadastro da Edge) nem nos hosts pulados: wa.me, chat.whatsapp.com e api.whatsapp.com (o
-- WhatsApp não usa a UTM, e o convite de grupo tem de ficar intacto) e os encurtadores comuns (bit.ly, tinyurl.com,
-- linktr.ee, t.co, ow.ly, buff.ly, is.gd, cutt.ly, rebrand.ly, shorturl.at, encurtador.com.br: redirecionam por conta
-- própria e não garantem levar a query ao destino), nem nos hosts que a UTM pedir (skip_hosts: o domínio de rastreio do
-- e-mail). Valores: utm_source e utm_medium do workspace por canal (padrão whatsapp/grupo-vip, wolflow/email,
-- instagram/dm), utm_campaign = nome da campanha em slug (avulso do WhatsApp: disparo-AAAA-MM-DD no fuso do workspace),
-- utm_content = link-<posição>; a campanha troca o que quiser (utm jsonb) ou desliga ({"enabled": false}). Nada de dado
-- do contato.
-- 1) workspace_utm (sem linha = padrões; membro lê; escrita só pela utm_settings_set, só admin) e utm jsonb em
--    wa_group_campaigns, wa_group_broadcasts e email_campaigns (escrita só pela campaign_utm_set, admin e editor).
-- 2) WhatsApp: wa_tracked_links.redirect_url (o destino com a UTM; nulo = sem UTM). A register_wa_links grava o link
--    como escrito em target_url (o ranking da B14b, por target_url, não muda) e a UTM em redirect_url, só na 1ª vez (a
--    repetição devolve o mesmo código e o mesmo destino); a open_wa_link devolve coalesce(redirect_url, target_url).
--    O fallback do mw-wa-worker (links originais no texto) sai sem UTM. Sem deploy.
-- 3) E-mail: o agendamento congela a UTM resolvida em email_campaign_snapshots.utm (com skip_hosts); o payload do lote
--    (email_campaign_batch_payload, que a claim devolve) leva utm; o mw-email-sender aplica depois do renderHtml e do
--    renderText e antes do rodapé. O sender antigo ignora o campo; o novo trata a falta como "sem UTM". O envio de
--    teste não leva UTM.
-- 4) RPCs: utm_settings_get (membro), utm_settings_set (admin), campaign_utm_set (admin e editor), utm_preview (membro).
--    Erros na ordem P0002 → 42501 → 22023. As RPCs de salvar campanha não mudam.
-- Guarda: nada da B16; register_wa_links, open_wa_link, email_campaign_schedule e email_campaign_batch_payload numa
-- versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.tables where table_schema = 'manywolf' and table_name = 'workspace_utm') then
    raise exception 'A B16 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('register_wa_links', '3206a50565978e362a574939c3dd3c0a'),
                             ('open_wa_link', 'cdf638c7e1369afe83521521b89c9a8c'),
                             ('email_campaign_schedule', '6724a0adbdd9bfd34d697d962aa52c69'),
                             ('email_campaign_batch_payload', '3ce4954dd49fe7dc43f736a58d2ec235') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn and p.prosecdef
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) padrão do workspace e UTM por campanha
create table manywolf.workspace_utm (
  workspace_id uuid primary key references manywolf.workspaces (id) on delete cascade,
  enabled boolean not null default true,
  whatsapp_source text not null default 'whatsapp',
  whatsapp_medium text not null default 'grupo-vip',
  email_source text not null default 'wolflow',
  email_medium text not null default 'email',
  instagram_source text not null default 'instagram',
  instagram_medium text not null default 'dm',
  updated_by uuid,
  updated_at timestamptz not null default now(),
  constraint workspace_utm_values_check check (
    whatsapp_source ~ '^[a-z0-9._-]{1,100}$' and whatsapp_medium ~ '^[a-z0-9._-]{1,100}$'
    and email_source ~ '^[a-z0-9._-]{1,100}$' and email_medium ~ '^[a-z0-9._-]{1,100}$'
    and instagram_source ~ '^[a-z0-9._-]{1,100}$' and instagram_medium ~ '^[a-z0-9._-]{1,100}$')
);
alter table manywolf.workspace_utm enable row level security;
create policy workspace_utm_select_member on manywolf.workspace_utm for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
revoke all on table manywolf.workspace_utm from public, anon, authenticated, service_role;
grant select on manywolf.workspace_utm to authenticated;

alter table manywolf.wa_group_campaigns add column utm jsonb
  constraint wa_group_campaigns_utm_check check (utm is null or jsonb_typeof(utm) = 'object');
alter table manywolf.wa_group_broadcasts add column utm jsonb
  constraint wa_group_broadcasts_utm_check check (utm is null or jsonb_typeof(utm) = 'object');
alter table manywolf.email_campaigns add column utm jsonb
  constraint email_campaigns_utm_check check (utm is null or jsonb_typeof(utm) = 'object');
-- wa_group_broadcasts tem grant por coluna (20261109120000:69, 20261228120000:75)
grant select (utm) on manywolf.wa_group_broadcasts to authenticated;
alter table manywolf.email_campaign_snapshots add column utm jsonb;
alter table manywolf.wa_tracked_links add column redirect_url text
  constraint wa_tracked_links_redirect_check check (redirect_url is null or (char_length(redirect_url) <= 2048
    and redirect_url ~* '^https?://[^[:space:]/?#]+' and redirect_url !~ '[[:space:][:cntrl:]]'));

-- c) internas: slug, aplicar, resolver e a UTM de um disparo do WhatsApp
create function manywolf.utm_slug(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(nullif(btrim(left(btrim(regexp_replace(
    translate(lower(coalesce(p_text, '')), 'áàâãäåéèêëíìîïóòôõöúùûüçñý', 'aaaaaaeeeeiiiiooooouuuucny'),
    '[^a-z0-9]+', '-', 'g'), '-'), 100), '-'), ''), 'sem-nome')
$$;

create function manywolf.utm_apply(p_url text, p_utm jsonb, p_position int)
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
    || v_frag;
  if char_length(v_out) > 2048 then
    return p_url;
  end if;
  return v_out;
end
$$;

-- UTM em vigor: padrão do workspace no canal (sem linha, os da B16) com o que a campanha trocou; null = desligada
create function manywolf.utm_resolve(p_workspace_id uuid, p_channel text, p_override jsonb, p_default_campaign text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s manywolf.workspace_utm;
  v_source text;
  v_medium text;
begin
  select * into v_s from manywolf.workspace_utm x where x.workspace_id = p_workspace_id;
  if coalesce((p_override->>'enabled')::boolean, v_s.enabled, true) is false then
    return null;
  end if;
  v_source := case p_channel when 'whatsapp' then coalesce(v_s.whatsapp_source, 'whatsapp')
    when 'email' then coalesce(v_s.email_source, 'wolflow') else coalesce(v_s.instagram_source, 'instagram') end;
  v_medium := case p_channel when 'whatsapp' then coalesce(v_s.whatsapp_medium, 'grupo-vip')
    when 'email' then coalesce(v_s.email_medium, 'email') else coalesce(v_s.instagram_medium, 'dm') end;
  return jsonb_build_object('source', coalesce(p_override->>'source', v_source),
    'medium', coalesce(p_override->>'medium', v_medium),
    'campaign', coalesce(p_override->>'campaign', p_default_campaign),
    'content', p_override->>'content');
end
$$;

-- disparo de campanha: a UTM da campanha (nome em slug); avulso: a do disparo (disparo-AAAA-MM-DD no fuso)
create function manywolf.utm_wa_for_broadcast(p_broadcast_id uuid)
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
begin
  select b.workspace_id, b.utm, to_char(coalesce(b.scheduled_at, b.created_at) at time zone w.timezone, 'YYYY-MM-DD')
    into v_ws, v_utm, v_day
  from manywolf.wa_group_broadcasts b
  join manywolf.workspaces w on w.id = b.workspace_id
  where b.id = p_broadcast_id;
  if not found then
    return null;
  end if;
  select c.name, c.utm into v_name, v_cutm
  from manywolf.wa_group_campaign_steps s
  join manywolf.wa_group_campaigns c on c.id = s.campaign_id and c.workspace_id = s.workspace_id
  where s.broadcast_id = p_broadcast_id and s.workspace_id = v_ws;
  if found then
    return manywolf.utm_resolve(v_ws, 'whatsapp', v_cutm, manywolf.utm_slug(v_name));
  end if;
  return manywolf.utm_resolve(v_ws, 'whatsapp', v_utm, 'disparo-' || v_day);
end
$$;

-- utm de campanha ou de configuração: null ou objeto com as chaves permitidas; 'chaves' = forma inválida, 'valor' =
-- valor fora do slug; null = ok
create function manywolf.utm_problem(p_utm jsonb, p_keys text[])
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_utm is null then null
    when jsonb_typeof(p_utm) <> 'object'
      or exists (select 1 from jsonb_object_keys(p_utm) k where k <> all (p_keys))
      or (p_utm ? 'enabled' and jsonb_typeof(p_utm->'enabled') <> 'boolean') then 'chaves'
    when exists (select 1 from jsonb_each(p_utm) e
                 where e.key <> 'enabled' and (jsonb_typeof(e.value) <> 'string'
                   or e.value #>> '{}' !~ '^[a-z0-9._-]{1,100}$')) then 'valor'
    else null
  end
$$;

-- d) WhatsApp: register_wa_links grava a UTM em redirect_url; open_wa_link devolve o redirect
create or replace function manywolf.register_wa_links(p_send_id bigint, p_attempt_token uuid, p_urls text[])
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_alpha constant text := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  v_send record;
  v_codes text[] := '{}';
  v_code text;
  v_bytes bytea;
  -- B16: a UTM do disparo (campanha ou avulso), resolvida uma vez
  v_utm jsonb;
  i int;
begin
  if p_send_id is null or p_attempt_token is null or p_urls is null or cardinality(p_urls) not between 1 and 5 then
    raise exception 'register_wa_links: envio, token e de 1 a 5 links obrigatórios' using errcode = '22023';
  end if;
  for i in 1 .. cardinality(p_urls) loop
    if p_urls[i] is null or char_length(p_urls[i]) > 2048 or p_urls[i] !~* '^https?://[^[:space:]/?#]+'
       or p_urls[i] ~ '[[:space:][:cntrl:]]' then
      raise exception 'register_wa_links: link fora do formato' using errcode = '22023';
    end if;
  end loop;
  select s.id, s.workspace_id, s.broadcast_id, s.group_id into v_send
  from manywolf.wa_group_broadcast_sends s
  where s.id = p_send_id and s.status = 'sending' and s.attempt_token = p_attempt_token and s.part in ('text', 'media')
  for update;
  if not found then
    raise exception 'O envio não é desta tentativa.' using errcode = '42501';
  end if;
  v_utm := manywolf.utm_wa_for_broadcast(v_send.broadcast_id);

  for i in 1 .. cardinality(p_urls) loop
    select l.code into v_code from manywolf.wa_tracked_links l where l.send_id = p_send_id and l.position = i;
    if v_code is null then
      loop
        -- 10 de 14 bytes aleatórios do uuid (sem os 2 de versão e variante)
        v_bytes := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
        select string_agg(substr(c_alpha, 1 + (pg_catalog.get_byte(v_bytes, k) % 62), 1), '' order by k) into v_code
        from unnest(array[0, 1, 2, 3, 4, 5, 7, 9, 10, 11]) k;
        begin
          -- B16: target_url como escrito (o ranking da B14b agrupa por ele); a UTM só no redirect_url
          insert into manywolf.wa_tracked_links (code, workspace_id, broadcast_id, group_id, send_id, position, target_url,
            redirect_url)
          values (v_code, v_send.workspace_id, v_send.broadcast_id, v_send.group_id, p_send_id, i, p_urls[i],
            nullif(manywolf.utm_apply(p_urls[i], v_utm, i), p_urls[i]));
          exit;
        exception when unique_violation then
          -- código repetido (raríssimo): sorteia outro
          null;
        end;
      end loop;
    end if;
    v_codes := v_codes || v_code;
    v_code := null;
  end loop;
  return v_codes;
end
$$;

create or replace function manywolf.open_wa_link(p_code text, p_bot boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link record;
begin
  if p_code is null or p_bot is null or p_code !~ '^[A-Za-z0-9]{10}$' then
    return null;
  end if;
  select l.workspace_id, l.target_url, l.redirect_url into v_link from manywolf.wa_tracked_links l where l.code = p_code;
  if not found then
    return null;
  end if;
  -- B11c: 1 linha por link, bloco de 15 min (UTC) e tipo, com contador; acima de 250 no bloco redireciona sem contar
  insert into manywolf.wa_link_clicks as k (workspace_id, code, is_bot, clicked_at, clicks)
  values (v_link.workspace_id, p_code, p_bot, manywolf.wa_link_bucket(now()), 1)
  on conflict on constraint wa_link_clicks_code_hour_bot_key do update set clicks = k.clicks + 1
    where k.clicks < 250;
  -- B16: o destino com a UTM, quando houver
  return coalesce(v_link.redirect_url, v_link.target_url);
end
$$;

-- e) e-mail: o agendamento congela a UTM resolvida no snapshot; o payload do lote a devolve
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
  v_utm := manywolf.utm_resolve(v_row.workspace_id, 'email', v_row.utm, manywolf.utm_slug(v_row.name));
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

create or replace function manywolf.email_campaign_batch_payload(p_campaign_id uuid, p_batch_no integer, p_status text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'status', p_status,
    'campaign_id', b.campaign_id,
    'batch_no', b.batch_no,
    'idempotency_key', b.idempotency_key,
    'attempts', b.attempts,
    'from', jsonb_build_object('name', s.from_name, 'local', s.from_local, 'domain', d.name),
    'reply_to', s.reply_to,
    'subject', s.subject,
    'preheader', s.preheader,
    'html', s.html,
    'text', s.text,
    'company_address', s.company_address,
    'footer_reason', s.footer_reason,
    'workspace_name', s.workspace_name,
    -- B16: a UTM congelada no agendamento (null = sem UTM)
    'utm', s.utm,
    'recipients', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', r.id,
          'position', r.position,
          'email', r.email,
          'first_name', r.variables -> 'first_name',
          'name', r.variables -> 'name',
          'custom', coalesce(r.variables -> 'custom', '{}'::jsonb),
          'unsubscribe_token', encode(extensions.hmac(r.id::text, manywolf.email_unsubscribe_key(), 'sha256'), 'hex'))
        order by r.position)
      from manywolf.email_campaign_recipients r
      where r.campaign_id = b.campaign_id and r.batch_no = b.batch_no), '[]'::jsonb))
  from manywolf.email_campaign_batches b
  join manywolf.email_campaign_snapshots s on s.campaign_id = b.campaign_id
  left join manywolf.email_domains d on d.id = s.email_domain_id
  where b.campaign_id = p_campaign_id and b.batch_no = p_batch_no
$$;

-- f) RPCs do front
create function manywolf.utm_settings_get(p_workspace_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s manywolf.workspace_utm;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  select * into v_s from manywolf.workspace_utm x where x.workspace_id = p_workspace_id;
  return jsonb_build_object('enabled', coalesce(v_s.enabled, true),
    'whatsapp', jsonb_build_object('source', coalesce(v_s.whatsapp_source, 'whatsapp'),
      'medium', coalesce(v_s.whatsapp_medium, 'grupo-vip')),
    'email', jsonb_build_object('source', coalesce(v_s.email_source, 'wolflow'), 'medium', coalesce(v_s.email_medium, 'email')),
    'instagram', jsonb_build_object('source', coalesce(v_s.instagram_source, 'instagram'),
      'medium', coalesce(v_s.instagram_medium, 'dm')));
end
$$;

-- grava só o que veio: {"enabled": bool, "whatsapp"|"email"|"instagram": {"source", "medium"}}
create function manywolf.utm_settings_set(p_workspace_id uuid, p_settings jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_problem text;
  v_ch text;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só o admin do workspace pode mudar a UTM automática.' using errcode = '42501';
  end if;
  if p_settings is null or jsonb_typeof(p_settings) <> 'object'
     or exists (select 1 from jsonb_object_keys(p_settings) k where k <> all (array['enabled', 'whatsapp', 'email', 'instagram']))
     or (p_settings ? 'enabled' and jsonb_typeof(p_settings->'enabled') <> 'boolean') then
    raise exception 'Configuração de UTM inválida.' using errcode = '22023';
  end if;
  foreach v_ch in array array['whatsapp', 'email', 'instagram'] loop
    if p_settings ? v_ch then
      v_problem := manywolf.utm_problem(p_settings->v_ch, array['source', 'medium']);
      if v_problem = 'chaves' or jsonb_typeof(p_settings->v_ch) <> 'object' then
        raise exception 'Configuração de UTM inválida.' using errcode = '22023';
      end if;
      if v_problem = 'valor' then
        raise exception 'Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.'
          using errcode = '22023';
      end if;
    end if;
  end loop;
  insert into manywolf.workspace_utm (workspace_id) values (p_workspace_id) on conflict (workspace_id) do nothing;
  update manywolf.workspace_utm x
  set enabled = coalesce((p_settings->>'enabled')::boolean, x.enabled),
      whatsapp_source = coalesce(p_settings #>> '{whatsapp,source}', x.whatsapp_source),
      whatsapp_medium = coalesce(p_settings #>> '{whatsapp,medium}', x.whatsapp_medium),
      email_source = coalesce(p_settings #>> '{email,source}', x.email_source),
      email_medium = coalesce(p_settings #>> '{email,medium}', x.email_medium),
      instagram_source = coalesce(p_settings #>> '{instagram,source}', x.instagram_source),
      instagram_medium = coalesce(p_settings #>> '{instagram,medium}', x.instagram_medium),
      updated_by = auth.uid(), updated_at = now()
  where x.workspace_id = p_workspace_id;
  return manywolf.utm_settings_get(p_workspace_id);
end
$$;

-- p_kind: wa_campaign, wa_broadcast ou email_campaign; p_utm null volta ao padrão do workspace
create function manywolf.campaign_utm_set(p_kind text, p_id uuid, p_utm jsonb)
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
    v_utm := manywolf.utm_resolve(v_ws, 'whatsapp', p_utm, manywolf.utm_slug(v_name));
  elsif p_kind = 'wa_broadcast' then
    update manywolf.wa_group_broadcasts b set utm = p_utm, updated_at = now() where b.id = p_id;
    v_utm := manywolf.utm_wa_for_broadcast(p_id);
  else
    update manywolf.email_campaigns c set utm = p_utm, updated_by = auth.uid(), updated_at = now() where c.id = p_id;
    v_utm := manywolf.utm_resolve(v_ws, 'email', p_utm, manywolf.utm_slug(v_name));
  end if;
  return jsonb_build_object('override', p_utm, 'utm', v_utm);
end
$$;

-- o link como vai sair (posição 1): p_kind whatsapp, email ou instagram com p_id nulo = padrão do workspace;
-- wa_campaign, wa_broadcast ou email_campaign com o id (e-mail agendado: a UTM congelada no snapshot)
create function manywolf.utm_preview(p_workspace_id uuid, p_kind text, p_id uuid, p_url text)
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
    v_utm := manywolf.utm_resolve(p_workspace_id, 'whatsapp', v_override, manywolf.utm_slug(v_name));
  elsif p_kind = 'wa_broadcast' then
    v_found := exists (select 1 from manywolf.wa_group_broadcasts b where b.id = p_id and b.workspace_id = p_workspace_id);
    v_utm := manywolf.utm_wa_for_broadcast(p_id);
  elsif p_kind = 'email_campaign' then
    select c.name, c.utm, c.status into v_name, v_override, v_status from manywolf.email_campaigns c
    where c.id = p_id and c.workspace_id = p_workspace_id;
    v_found := found;
    if v_status = 'draft' then
      v_utm := manywolf.utm_resolve(p_workspace_id, 'email', v_override, manywolf.utm_slug(v_name));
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

-- g) privilégios: as internas não são chamadas de fora; as do front só por authenticated e service_role
revoke execute on function manywolf.utm_slug(text), manywolf.utm_apply(text, jsonb, integer),
  manywolf.utm_resolve(uuid, text, jsonb, text), manywolf.utm_wa_for_broadcast(uuid),
  manywolf.utm_problem(jsonb, text[]) from public, anon, authenticated;
revoke execute on function manywolf.utm_settings_get(uuid), manywolf.utm_settings_set(uuid, jsonb),
  manywolf.campaign_utm_set(text, uuid, jsonb), manywolf.utm_preview(uuid, text, uuid, text) from public, anon;
grant execute on function manywolf.utm_settings_get(uuid), manywolf.utm_settings_set(uuid, jsonb),
  manywolf.campaign_utm_set(text, uuid, jsonb), manywolf.utm_preview(uuid, text, uuid, text)
  to authenticated, service_role;

commit;
