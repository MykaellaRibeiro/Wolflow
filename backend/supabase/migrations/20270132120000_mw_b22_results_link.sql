begin;

-- B22: link de resultados para o cliente (decisões da dona e do tech lead de 04/11; levantamento de 04/11). Sem vendas:
-- a resposta reserva "vendas": null para a B21.
-- 1) wa_results_links: um link por campanha do WhatsApp terminada (done), aberto por um token de 32 bytes aleatórios
--    mostrado uma vez; só o sha256 do token é guardado. Gerar outro desliga o anterior da mesma campanha (no máximo 1
--    não desligado por campanha). Vence em 1 a 90 dias (padrão 30); desligar vale na hora; campanha arquivada desliga
--    (conferido na abertura); campanha apagada apaga o link.
-- 2) RPCs do front: wa_results_link_create e wa_results_link_revoke (admin e editor), wa_results_links_list (todo papel;
--    nunca o token). Erros na ordem P0002 → 42501 → 22023.
-- 3) wa_results_link_open (só service_role, chamada pela Edge mw-results-link com o sha256 do token): null para token
--    inexistente, vencido, desligado ou de campanha arquivada (a Edge responde o mesmo 404); acima de 60 aberturas por
--    minuto por link, {"status": "limite"} (contador por link e minuto, sem dado pessoal). Ao vivo: a resposta é
--    montada na hora. Só o que o cliente pode ver: nome da campanha, fuso, período, vencimento, nome dos grupos, etapas
--    enviadas (dia e hora no fuso do workspace, tipo, texto, enquete com os votos por opção e o total de votantes),
--    cliques de pessoa por link (domínio e caminho, sem query nem fragmento; links do WhatsApp fora), entradas, saídas e
--    tempo médio nos grupos da campanha (do 1º envio até agora, ou até o último envio + 7 dias, o que vier antes).
--    Nunca: número usado, created_by, códigos de erro, quem votou, jid, convite, ids internos.
-- 4) B17: o corpo da wa_group_results_summary vai para a wa_group_results_core (interna, só service_role e as funções
--    do banco: grupos em lista e o período em instantes); a pública, com a mesma assinatura, conferências, resposta e
--    grants, a chama (molde da save_as da B18).
-- Guarda: nada da B22; a wa_group_results_summary numa versão, com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if exists (select 1 from information_schema.tables where table_schema = 'manywolf'
             and table_name in ('wa_results_links', 'wa_results_link_hits')) then
    raise exception 'A B22 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_group_results_summary') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_results_summary' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ec26a3fb0f17152c4a29740f8464f495') then
    raise exception 'wa_group_results_summary diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) os links e o contador de aberturas (só pelas RPCs: nenhum privilégio direto, nem do service_role)
create table manywolf.wa_results_links (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  campaign_id uuid not null,
  token_hash text not null,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  constraint wa_results_links_campaign_fkey foreign key (campaign_id, workspace_id)
    references manywolf.wa_group_campaigns (id, workspace_id) on delete cascade,
  constraint wa_results_links_token_key unique (token_hash),
  constraint wa_results_links_token_check check (token_hash ~ '^[0-9a-f]{64}$'),
  constraint wa_results_links_expires_check check (expires_at > created_at
    and expires_at <= created_at + interval '90 days')
);
-- no máximo 1 link não desligado por campanha
create unique index wa_results_links_one_live_idx on manywolf.wa_results_links (campaign_id) where revoked_at is null;
create index wa_results_links_campaign_idx on manywolf.wa_results_links (campaign_id, created_at desc);

create table manywolf.wa_results_link_hits (
  link_id uuid not null references manywolf.wa_results_links (id) on delete cascade,
  minute timestamptz not null,
  hits integer not null,
  primary key (link_id, minute)
);

alter table manywolf.wa_results_links enable row level security;
alter table manywolf.wa_results_link_hits enable row level security;
revoke all on table manywolf.wa_results_links, manywolf.wa_results_link_hits from public, anon, authenticated, service_role;

-- c) B17: o núcleo do resumo (interno) e a pública chamando-o
create function manywolf.wa_group_results_core(p_workspace_id uuid, p_group_ids uuid[], p_start timestamptz,
  p_end timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c_sync_pos constant bigint := 9223372036854775807;
  v_tz text;
  v_start timestamptz := p_start;
  v_end timestamptz := p_end;
  -- os dias (no fuso do workspace) que o período toca, para a atividade (wa_group_activity é por dia)
  p_from date;
  p_to date;
  v_out jsonb;
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  p_from := (v_start at time zone v_tz)::date;
  p_to := ((v_end - interval '1 microsecond') at time zone v_tz)::date;

  with grp as (
    select g.id, a.phone as self_phone
    from manywolf.wa_groups g
    join manywolf.wa_accounts a on a.id = g.wa_account_id and a.workspace_id = g.workspace_id
    where g.workspace_id = p_workspace_id and (p_group_ids is null or g.id = any (p_group_ids))
  ),
  ev as (
    select e.id, e.group_id, e.participant_jid, e.action, e.occurred_at,
      coalesce(e.webhook_event_id, c_sync_pos) as pos
    from manywolf.wa_group_events e
    join grp on grp.id = e.group_id
    where e.workspace_id = p_workspace_id and e.phone is distinct from grp.self_phone
  ),
  per as (
    select * from ev where ev.occurred_at >= v_start and ev.occurred_at < v_end
  ),
  stays as (
    select extract(epoch from r.occurred_at - prev.occurred_at) as secs
    from per r
    cross join lateral (
      select p.action, p.occurred_at
      from ev p
      where p.group_id = r.group_id and p.participant_jid = r.participant_jid
        and (p.occurred_at, p.pos, p.id) < (r.occurred_at, r.pos, r.id)
      order by p.occurred_at desc, p.pos desc, p.id desc
      limit 1
    ) prev
    where r.action = 'remove' and prev.action = 'add'
  ),
  now_in as (
    select gp.is_base
    from manywolf.wa_group_participants gp
    join grp on grp.id = gp.group_id
    where gp.workspace_id = p_workspace_id and gp.left_at is null and gp.phone is distinct from grp.self_phone
  ),
  act as (
    select x.participant_jid, x.phone, x.messages, x.votes
    from manywolf.wa_group_activity x
    join grp on grp.id = x.group_id
    where x.workspace_id = p_workspace_id and x.day between p_from and p_to
  )
  select jsonb_build_object(
    'entradas', (select count(*) from per where per.action = 'add'),
    'saidas', (select count(*) from per where per.action = 'remove'),
    'estadias_fechadas', (select count(*) from stays),
    'tempo_medio_segundos', (select round(avg(stays.secs))::bigint from stays),
    'ainda_no_grupo', (select count(*) from now_in where not now_in.is_base),
    'ja_estavam', (select count(*) from now_in where now_in.is_base),
    'pessoas_que_interagiram', (select count(distinct coalesce(act.phone, act.participant_jid)) from act
                                where act.messages + act.votes > 0),
    'mensagens', (select coalesce(sum(act.messages), 0) from act),
    'votos', (select coalesce(sum(act.votes), 0) from act))
  into v_out;
  return v_out;
end
$$;

create or replace function manywolf.wa_group_results_summary(p_workspace_id uuid, p_from date, p_to date,
  p_group_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if p_group_id is not null and not exists (
      select 1 from manywolf.wa_groups g where g.id = p_group_id and g.workspace_id = p_workspace_id) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;

  -- B22: o corpo mora na wa_group_results_core (a mesma conta, sem a conferência de papel, para o link público)
  return manywolf.wa_group_results_core(p_workspace_id,
    case when p_group_id is null then null else array[p_group_id] end, v_start, v_end);
end
$$;

-- d) o link como o cliente vê: domínio e caminho, sem query nem fragmento; WhatsApp (wa.me, whatsapp.com e
-- subdomínios) e o que não é http/https saem (null)
create function manywolf.wa_results_link_display(p_url text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when x.h is null or x.h = 'wa.me' or x.h like '%.wa.me' or x.h = 'whatsapp.com' or x.h like '%.whatsapp.com' then null
    else x.h || coalesce(x.p, '') end
  from (select lower(substring(p_url from '^[Hh][Tt][Tt][Pp][Ss]?://(?:[^/?#@]*@)?([^/?#:]+)')) as h,
               substring(p_url from '^[A-Za-z]+://[^/?#]+(/[^?#]*)') as p) x
$$;

-- e) RPCs do front
-- p_days: de 1 a 90 (padrão 30). Devolve o token UMA vez; só o sha256 fica. Desliga o link anterior da campanha.
create function manywolf.wa_results_link_create(p_campaign_id uuid, p_days integer default 30)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c record;
  v_token text;
  v_bytes bytea := ''::bytea;
  v_u bytea;
  v_id uuid;
  v_expires timestamptz;
begin
  select c.id, c.workspace_id, c.status, c.archived_at into v_c
  from manywolf.wa_group_campaigns c where c.id = p_campaign_id for update;
  if not found or v_c.archived_at is not null
     or not manywolf.has_role(v_c.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_c.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerar o link de resultados.' using errcode = '42501';
  end if;
  if v_c.status <> 'done' then
    raise exception 'O link de resultados sai quando a campanha termina.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Escolha de 1 a 90 dias.' using errcode = '22023';
  end if;
  update manywolf.wa_results_links l set revoked_at = now()
  where l.campaign_id = v_c.id and l.workspace_id = v_c.workspace_id and l.revoked_at is null;
  -- 32 bytes aleatórios em base64url sem "=" (43 caracteres): de 3 gen_random_uuid (gerador forte do Postgres), só os
  -- 14 bytes aleatórios de cada um (sem o de versão e o de variante), como a register_wa_links; sem pgcrypto
  for i in 1 .. 3 loop
    v_u := pg_catalog.uuid_send(pg_catalog.gen_random_uuid());
    v_bytes := v_bytes || substring(v_u from 1 for 6) || substring(v_u from 8 for 1) || substring(v_u from 10 for 7);
  end loop;
  v_token := rtrim(translate(encode(substring(v_bytes from 1 for 32), 'base64'), '+/', '-_'), '=');
  v_expires := now() + make_interval(days => p_days);
  insert into manywolf.wa_results_links (workspace_id, campaign_id, token_hash, expires_at, created_by)
  values (v_c.workspace_id, v_c.id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), v_expires, auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires);
end
$$;

create function manywolf.wa_results_link_revoke(p_link_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  select l.workspace_id into v_ws from manywolf.wa_results_links l where l.id = p_link_id for update;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Link não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem desligar o link de resultados.' using errcode = '42501';
  end if;
  update manywolf.wa_results_links l set revoked_at = coalesce(l.revoked_at, now()) where l.id = p_link_id;
  return true;
end
$$;

-- os links da campanha, do mais novo ao mais velho; status ativo, vencido ou desligado; nunca o token nem o hash
create function manywolf.wa_results_links_list(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c record;
begin
  select c.id, c.workspace_id, c.archived_at into v_c from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if not found or not manywolf.has_role(v_c.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', l.id, 'created_at', l.created_at, 'expires_at', l.expires_at,
        'revoked_at', l.revoked_at,
        'status', case when l.revoked_at is not null or v_c.archived_at is not null then 'desligado'
                       when l.expires_at <= now() then 'vencido' else 'ativo' end)
      order by l.created_at desc, l.id)
    from manywolf.wa_results_links l
    where l.campaign_id = v_c.id and l.workspace_id = v_c.workspace_id), '[]'::jsonb);
end
$$;

-- f) a abertura pela Edge (só service_role): null = não encontrado (inexistente, vencido, desligado, campanha
-- arquivada); {"status": "limite"} acima de 60 por minuto; {"status": "ok", "resultado": {...}}
create function manywolf.wa_results_link_open(p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_limit constant int := 60;
  v_l manywolf.wa_results_links;
  v_c manywolf.wa_group_campaigns;
  v_tz text;
  v_hits int;
  v_first timestamptz;
  v_last timestamptz;
  v_end timestamptz;
  v_mov jsonb;
  c_fmt constant text := 'YYYY-MM-DD"T"HH24:MI';
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return null;
  end if;
  select * into v_l from manywolf.wa_results_links l where l.token_hash = p_token_hash;
  if not found or v_l.revoked_at is not null or v_l.expires_at <= now() then
    return null;
  end if;
  select * into v_c from manywolf.wa_group_campaigns c where c.id = v_l.campaign_id and c.workspace_id = v_l.workspace_id;
  if not found or v_c.archived_at is not null then
    return null;
  end if;
  insert into manywolf.wa_results_link_hits as h (link_id, minute, hits)
  values (v_l.id, date_trunc('minute', now()), 1)
  on conflict (link_id, minute) do update set hits = h.hits + 1
  returning h.hits into v_hits;
  delete from manywolf.wa_results_link_hits h where h.link_id = v_l.id and h.minute < date_trunc('minute', now()) - interval '5 minutes';
  if v_hits > c_limit then
    return '{"status": "limite"}'::jsonb;
  end if;

  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_c.workspace_id;
  -- o período: do 1º envio da campanha até agora, ou até o último envio + 7 dias, o que vier antes
  select min(s.sent_at), max(s.sent_at) into v_first, v_last
  from manywolf.wa_group_campaign_steps st
  join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.workspace_id = st.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and s.status = 'sent' and s.sent_at is not null;
  v_end := least(now(), v_last + interval '7 days');
  if v_first is not null and v_end > v_first then
    v_mov := manywolf.wa_group_results_core(v_c.workspace_id, v_c.group_ids, v_first, v_end);
  end if;

  return jsonb_build_object('status', 'ok', 'resultado', jsonb_build_object(
    'campanha', jsonb_build_object('nome', v_c.name, 'fuso', v_tz),
    'periodo', case when v_first is null then null else jsonb_build_object(
      'de', to_char(v_first at time zone v_tz, c_fmt), 'ate', to_char(v_end at time zone v_tz, c_fmt)) end,
    'vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt),
    'grupos', coalesce((select jsonb_agg(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome') order by g.subject)
                        from manywolf.wa_groups g
                        where g.id = any (v_c.group_ids) and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
    'etapas', coalesce((
      select jsonb_agg(jsonb_build_object(
          'quando', to_char(st.send_at at time zone v_tz, c_fmt),
          'tipo', case st.kind when 'text' then 'texto' when 'image' then 'imagem' when 'video' then 'vídeo'
                    when 'audio' then 'áudio' when 'poll' then 'enquete' else 'documento' end,
          'texto', case when st.kind = 'poll' then null else st.body end,
          'enquete', case when st.kind = 'poll' then jsonb_build_object(
            'pergunta', st.poll_question,
            'opcoes', (select coalesce(jsonb_agg(jsonb_build_object('opcao', o.opt, 'votos', (
                  select count(*) from manywolf.wa_group_poll_votes v
                  where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and o.opt = any (v.options))::int)
                order by o.ord), '[]'::jsonb)
              from unnest(st.poll_options) with ordinality o(opt, ord)),
            'votantes', (select count(*) from manywolf.wa_group_poll_votes v
              where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id
                and cardinality(v.options) > 0)::int) end)
        order by st.send_at, st.id)
      from manywolf.wa_group_campaign_steps st
      where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and st.status in ('sent', 'partial')),
      '[]'::jsonb),
    'cliques', coalesce((
      select jsonb_agg(jsonb_build_object('link', x.link, 'cliques', x.n) order by x.n desc, x.link)
      from (
        select manywolf.wa_results_link_display(l.target_url) as link,
          coalesce(sum(k.clicks) filter (where not k.is_bot), 0)::int as n
        from manywolf.wa_group_campaign_steps st
        join manywolf.wa_tracked_links l on l.broadcast_id = st.broadcast_id and l.workspace_id = st.workspace_id
        left join manywolf.wa_link_clicks k on k.code = l.code and k.workspace_id = l.workspace_id
        where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id
        group by 1) x
      where x.link is not null), '[]'::jsonb),
    'grupos_movimento', case when v_mov is null then null else jsonb_build_object(
      'entradas', v_mov->'entradas', 'saidas', v_mov->'saidas', 'tempo_medio_segundos', v_mov->'tempo_medio_segundos') end,
    'vendas', null));
end
$$;

-- g) privilégios: as internas não são chamadas de fora; a abertura só pela service_role; as do front por authenticated
revoke execute on function manywolf.wa_group_results_core(uuid, uuid[], timestamptz, timestamptz),
  manywolf.wa_results_link_display(text), manywolf.wa_results_link_open(text) from public, anon, authenticated;
grant execute on function manywolf.wa_results_link_open(text) to service_role;
revoke execute on function manywolf.wa_results_link_create(uuid, integer), manywolf.wa_results_link_revoke(uuid),
  manywolf.wa_results_links_list(uuid) from public, anon;
grant execute on function manywolf.wa_results_link_create(uuid, integer), manywolf.wa_results_link_revoke(uuid),
  manywolf.wa_results_links_list(uuid) to authenticated;

commit;
