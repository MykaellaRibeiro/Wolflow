begin;

-- B39 (decisão da dona, 22/11): links públicos com o endereço do WolFlow, nome legível e UTM escondida.
--   a) entrada no grupo automático: <base>/g/<slug-da-loja>/<nome>  (nome = o do grupo automático, editável)
--   b) link da loja na mensagem:     <base>/l/<slug-da-loja>/<nome>  (um nome por link da mensagem, o mesmo em todos os
--      grupos do disparo; nome = o último trecho do caminho do destino, sem caminho o nome da campanha; editável)
--   c) relatório do cliente:         <base>/r/<slug-da-loja>/<nome>-<código de 12> (nome = o da campanha ou do grupo;
--      o código é o token do link: 12 caracteres base62, 71 bits; só o sha256 fica, como antes)
-- Decisões da dona (22/11): o slug da loja vem do nome da empresa (coluna nova, única entre as empresas, editável por
-- admin) e vale nos 3 formatos; o link da loja tem um nome por link da mensagem (os cliques dos links novos contam no
-- 1º grupo do disparo nos relatórios por grupo).
-- 1) public_name(texto): minúsculas, sem acento, hífen no lugar do resto, até 40 caracteres.
-- 2) workspace_slugs: o slug atual e os antigos de cada empresa (o antigo continua abrindo os links); workspace_slug
--    cria o 1º pelo nome na primeira vez; workspace_slug_get e workspace_slug_set (só admin) para a tela.
-- 3) public_links: os nomes dos 3 tipos (g, l, r), únicos por empresa e tipo (repetiu: -2, -3...). Renomear guarda o
--    nome antigo (continua abrindo, não volta a ser usado). public_link_paths (a tela mostra e copia) e
--    public_link_rename (admin e editor; g e l).
-- 4) register_wa_links_named (o mw-wa-worker): a register_wa_links de hoje (um código por envio, com a UTM congelada no
--    redirect_url) e, para cada link, o nome do link da mensagem (o mesmo em todos os grupos); devolve código e caminho.
-- 5) Abertura (só service_role): open_wa_entry_by_name (a open_wa_entry_link de hoje pelo entry_code do nome),
--    open_wa_link_by_name (a open_wa_link de hoje pelo código do nome, com a UTM no destino; o link antigo
--    /l/<slug>/<código> da B11i continua: sem nome, um código de 10 vale) e wa_results_link_open_named (o link do
--    relatório só com empresa, nome e o sha256 do código certos; senão null, o mesmo 404).
-- 6) wa_results_link_create, wa_client_report_create e email_campaign_link_create: o token passa a ser o código de 12
--    (o /resultados#<token> continua abrindo) e a resposta ganha nome e caminho ("r/<slug>/<nome>-<código>").
-- Guarda: nada da B39; as 3 funções que mudam numa versão cada, com o md5 (LF) de hoje (iguais no banco real).

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if to_regclass('manywolf.public_links') is not null or to_regclass('manywolf.workspace_slugs') is not null then
    raise exception 'A B39 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('wa_results_link_create', '426ba1736bca2f76f07ae54dcf3ffc5b'),
                             ('wa_client_report_create', 'c8fe5da02e8e7294211b546b8c1a860a'),
                             ('email_campaign_link_create', '6f728557f4ed58f0c264144328a35db8') loop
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

-- b) nome legível
create function manywolf.public_name(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(btrim(left(btrim(regexp_replace(
    translate(lower(coalesce(p_text, '')), 'áàâãäåçéèêëíìîïñóòôõöúùûüýÿ', 'aaaaaaceeeeiiiinooooouuuuyy'),
    '[^a-z0-9]+', '-', 'g'), '-'), 40), '-'), '')
$$;

-- c) slug da empresa: o atual e os antigos
create table manywolf.workspace_slugs (
  slug text primary key,
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  is_current boolean not null default true,
  created_at timestamptz not null default now(),
  constraint workspace_slugs_slug_check check (char_length(slug) <= 40 and slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$')
);
create unique index workspace_slugs_current_idx on manywolf.workspace_slugs (workspace_id) where is_current;
alter table manywolf.workspace_slugs enable row level security;
revoke all on table manywolf.workspace_slugs from public, anon, authenticated;
grant all on table manywolf.workspace_slugs to service_role;

-- d) os nomes dos links públicos
create table manywolf.public_links (
  id uuid primary key default gen_random_uuid(),
  kind text not null,
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  name text not null,
  is_current boolean not null default true,
  rotation_id uuid references manywolf.wa_rotations(id) on delete cascade,
  broadcast_id uuid references manywolf.wa_group_broadcasts(id) on delete cascade,
  position smallint,
  link_code text references manywolf.wa_tracked_links(code) on delete cascade,
  results_link_id uuid references manywolf.wa_results_links(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint public_links_kind_check check (
    (kind = 'g' and rotation_id is not null and broadcast_id is null and link_code is null and results_link_id is null)
    or (kind = 'l' and rotation_id is null and broadcast_id is not null and position between 1 and 5
        and link_code is not null and results_link_id is null)
    or (kind = 'r' and rotation_id is null and broadcast_id is null and link_code is null
        and results_link_id is not null)),
  constraint public_links_name_check check (char_length(name) <= 40 and name ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  constraint public_links_name_key unique (kind, workspace_id, name)
);
create unique index public_links_g_current_idx on manywolf.public_links (rotation_id) where is_current and kind = 'g';
create unique index public_links_l_current_idx on manywolf.public_links (broadcast_id, position)
  where is_current and kind = 'l';
create unique index public_links_r_current_idx on manywolf.public_links (results_link_id)
  where is_current and kind = 'r';
alter table manywolf.public_links enable row level security;
revoke all on table manywolf.public_links from public, anon, authenticated;
grant all on table manywolf.public_links to service_role;

-- e) o 1º nome livre do tipo na empresa: o próprio, ou com -2, -3... (dentro dos 40); quem chama segura o lock
create function manywolf.public_name_free(p_kind text, p_workspace_id uuid, p_base text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_base text := coalesce(manywolf.public_name(p_base), 'link');
  v_try text := v_base;
  n int := 1;
begin
  while exists (select 1 from manywolf.public_links l
                where l.kind = p_kind and l.workspace_id = p_workspace_id and l.name = v_try) loop
    n := n + 1;
    v_try := btrim(left(v_base, 40 - char_length(n::text) - 1), '-') || '-' || n;
  end loop;
  return v_try;
end
$$;

-- f) o slug atual da empresa; na 1ª vez, pelo nome (único entre as empresas, -2, -3...)
create function manywolf.workspace_slug(p_workspace_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slug text;
  v_base text;
  n int := 1;
begin
  select s.slug into v_slug from manywolf.workspace_slugs s where s.workspace_id = p_workspace_id and s.is_current;
  if v_slug is not null then
    return v_slug;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_slugs', 0));
  select s.slug into v_slug from manywolf.workspace_slugs s where s.workspace_id = p_workspace_id and s.is_current;
  if v_slug is not null then
    return v_slug;
  end if;
  select coalesce(manywolf.public_name(w.name), 'loja') into v_base from manywolf.workspaces w where w.id = p_workspace_id;
  if not found then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  v_slug := v_base;
  while exists (select 1 from manywolf.workspace_slugs s where s.slug = v_slug) loop
    n := n + 1;
    v_slug := btrim(left(v_base, 40 - char_length(n::text) - 1), '-') || '-' || n;
  end loop;
  insert into manywolf.workspace_slugs (slug, workspace_id) values (v_slug, p_workspace_id);
  return v_slug;
end
$$;

-- g) a tela: o slug da empresa (todo membro) e a troca (só admin; o antigo continua abrindo os links)
create function manywolf.workspace_slug_get(p_workspace_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  return jsonb_build_object('slug', manywolf.workspace_slug(p_workspace_id));
end
$$;

create function manywolf.workspace_slug_set(p_workspace_id uuid, p_slug text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_new text := manywolf.public_name(p_slug);
  v_owner uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Só admin pode mudar o endereço da empresa.' using errcode = '42501';
  end if;
  if v_new is null then
    raise exception 'Use letras, números e hífen, até 40 caracteres.' using errcode = '22023';
  end if;
  perform manywolf.workspace_slug(p_workspace_id);
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_slugs', 0));
  select s.workspace_id into v_owner from manywolf.workspace_slugs s where s.slug = v_new;
  if v_owner is not null and v_owner <> p_workspace_id then
    raise exception 'Este endereço já é de outra empresa.' using errcode = '22023';
  end if;
  update manywolf.workspace_slugs s set is_current = false
  where s.workspace_id = p_workspace_id and s.is_current and s.slug <> v_new;
  insert into manywolf.workspace_slugs (slug, workspace_id) values (v_new, p_workspace_id)
  on conflict (slug) do update set is_current = true;
  return jsonb_build_object('slug', v_new);
end
$$;

-- h) o nome atual do grupo automático; na 1ª vez, pelo nome base dele
create function manywolf.public_rotation_name(p_rotation_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r manywolf.wa_rotations%rowtype;
  v_name text;
begin
  select l.name into v_name from manywolf.public_links l
  where l.kind = 'g' and l.rotation_id = p_rotation_id and l.is_current;
  if v_name is not null then
    return v_name;
  end if;
  select * into v_r from manywolf.wa_rotations r where r.id = p_rotation_id;
  perform pg_advisory_xact_lock(hashtextextended('mw_public_links:g:' || v_r.workspace_id::text, 0));
  select l.name into v_name from manywolf.public_links l
  where l.kind = 'g' and l.rotation_id = p_rotation_id and l.is_current;
  if v_name is not null then
    return v_name;
  end if;
  v_name := manywolf.public_name_free('g', v_r.workspace_id, coalesce(manywolf.public_name(v_r.name_base), 'grupo'));
  insert into manywolf.public_links (kind, workspace_id, name, rotation_id)
  values ('g', v_r.workspace_id, v_name, p_rotation_id);
  return v_name;
end
$$;

-- i) a tela: os links de um grupo automático (g) ou de um disparo (l), com o caminho para copiar (o relatório só sai na
-- criação: o código não fica guardado)
create function manywolf.public_link_paths(p_kind text, p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
begin
  if p_kind = 'g' then
    select r.workspace_id into v_ws from manywolf.wa_rotations r where r.id = p_id and r.kind = 'rotation';
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end if;
    return jsonb_build_array(jsonb_build_object('id', p_id, 'nome', manywolf.public_rotation_name(p_id),
      'caminho', 'g/' || manywolf.workspace_slug(v_ws) || '/' || manywolf.public_rotation_name(p_id)));
  elsif p_kind = 'l' then
    select b.workspace_id into v_ws from manywolf.wa_group_broadcasts b where b.id = p_id;
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Disparo não encontrado.' using errcode = 'P0002';
    end if;
    return coalesce((
      select jsonb_agg(jsonb_build_object('id', l.id, 'posicao', l.position, 'nome', l.name,
        'caminho', 'l/' || manywolf.workspace_slug(v_ws) || '/' || l.name, 'destino', t.target_url) order by l.position)
      from manywolf.public_links l
      join manywolf.wa_tracked_links t on t.code = l.link_code
      where l.kind = 'l' and l.broadcast_id = p_id and l.workspace_id = v_ws and l.is_current), '[]'::jsonb);
  end if;
  raise exception 'Tipo de link inválido.' using errcode = '22023';
end
$$;

-- j) a tela: o nome novo (admin e editor; g pelo id do grupo automático, l pelo id do nome). O nome antigo continua
-- abrindo e não volta a ser usado por outro link; repetido, -2, -3...
create function manywolf.public_link_rename(p_kind text, p_id uuid, p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cur manywolf.public_links%rowtype;
  v_ws uuid;
  v_base text := manywolf.public_name(p_name);
  v_alias manywolf.public_links%rowtype;
  v_new text;
begin
  if p_kind = 'g' then
    select r.workspace_id into v_ws from manywolf.wa_rotations r where r.id = p_id and r.kind = 'rotation';
    if v_ws is not null and manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      perform manywolf.public_rotation_name(p_id);
      select * into v_cur from manywolf.public_links l where l.kind = 'g' and l.rotation_id = p_id and l.is_current;
    end if;
  elsif p_kind = 'l' then
    select * into v_cur from manywolf.public_links l where l.id = p_id and l.kind = 'l' and l.is_current;
    v_ws := v_cur.workspace_id;
  else
    raise exception 'Tipo de link inválido.' using errcode = '22023';
  end if;
  if v_cur.id is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Link não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem mudar o nome do link.' using errcode = '42501';
  end if;
  if v_base is null then
    raise exception 'Use letras, números e hífen, até 40 caracteres.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_public_links:' || p_kind || ':' || v_ws::text, 0));
  select * into v_cur from manywolf.public_links l where l.id = v_cur.id for update;
  if v_base <> v_cur.name then
    -- um nome antigo deste mesmo link volta a ser o atual; senão, o 1º livre
    select * into v_alias from manywolf.public_links l
    where l.kind = p_kind and l.workspace_id = v_ws and l.name = v_base and not l.is_current
      and l.rotation_id is not distinct from v_cur.rotation_id and l.broadcast_id is not distinct from v_cur.broadcast_id
      and l.position is not distinct from v_cur.position;
    update manywolf.public_links l set is_current = false where l.id = v_cur.id;
    if v_alias.id is not null then
      update manywolf.public_links l set is_current = true where l.id = v_alias.id;
      v_new := v_alias.name;
    else
      v_new := manywolf.public_name_free(p_kind, v_ws, v_base);
      insert into manywolf.public_links (kind, workspace_id, name, rotation_id, broadcast_id, position, link_code)
      values (p_kind, v_ws, v_new, v_cur.rotation_id, v_cur.broadcast_id, v_cur.position, v_cur.link_code);
    end if;
  else
    v_new := v_cur.name;
  end if;
  return jsonb_build_object('nome', v_new, 'caminho', p_kind || '/' || manywolf.workspace_slug(v_ws) || '/' || v_new);
end
$$;

-- k) o mw-wa-worker: os códigos de hoje (register_wa_links: um por envio, com a UTM no redirect_url) e o nome de cada
-- link da mensagem, o mesmo em todos os grupos do disparo (o código do 1º envio é o que o nome abre)
create function manywolf.register_wa_links_named(p_send_id bigint, p_attempt_token uuid, p_urls text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_codes text[];
  v_ws uuid;
  v_broadcast uuid;
  v_slug text;
  v_name text;
  v_seg text;
  v_out jsonb := '[]'::jsonb;
  i int;
begin
  v_codes := manywolf.register_wa_links(p_send_id, p_attempt_token, p_urls);
  select s.workspace_id, s.broadcast_id into v_ws, v_broadcast
  from manywolf.wa_group_broadcast_sends s where s.id = p_send_id;
  v_slug := manywolf.workspace_slug(v_ws);
  perform pg_advisory_xact_lock(hashtextextended('mw_public_links:l:' || v_ws::text, 0));
  for i in 1 .. cardinality(v_codes) loop
    select l.name into v_name from manywolf.public_links l
    where l.kind = 'l' and l.broadcast_id = v_broadcast and l.position = i and l.is_current;
    if v_name is null then
      -- o último trecho do caminho do destino; sem caminho, o nome da campanha
      v_seg := substring(regexp_replace(coalesce(substring(p_urls[i] from '^[A-Za-z]+://[^/?#]*(/[^?#]*)'), ''), '/+$', '')
                         from '[^/]*$');
      v_name := manywolf.public_name_free('l', v_ws, coalesce(manywolf.public_name(v_seg),
        manywolf.public_name((select c.name from manywolf.wa_group_campaign_steps st
                              join manywolf.wa_group_campaigns c on c.id = st.campaign_id
                              where st.broadcast_id = v_broadcast limit 1)), 'link'));
      insert into manywolf.public_links (kind, workspace_id, name, broadcast_id, position, link_code)
      values ('l', v_ws, v_name, v_broadcast, i, v_codes[i]);
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('code', v_codes[i], 'caminho', v_slug || '/' || v_name));
    v_name := null;
  end loop;
  return v_out;
end
$$;

-- l) abrir pelo nome (só service_role, as Edges públicas): o slug atual ou um antigo da empresa
create function manywolf.open_wa_entry_by_name(p_slug text, p_name text, p_bot boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text;
begin
  select r.entry_code into v_code
  from manywolf.workspace_slugs s
  join manywolf.public_links l on l.workspace_id = s.workspace_id and l.kind = 'g' and l.name = p_name
  join manywolf.wa_rotations r on r.id = l.rotation_id
  where s.slug = p_slug;
  if v_code is null or p_bot is null then
    return jsonb_build_object('result', 'not_found');
  end if;
  return manywolf.open_wa_entry_link(v_code, p_bot);
end
$$;

create function manywolf.open_wa_link_by_name(p_slug text, p_name text, p_bot boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text;
begin
  if p_bot is null then
    return null;
  end if;
  select l.link_code into v_code
  from manywolf.workspace_slugs s
  join manywolf.public_links l on l.workspace_id = s.workspace_id and l.kind = 'l' and l.name = p_name
  where s.slug = p_slug;
  if v_code is not null then
    return manywolf.open_wa_link(v_code, p_bot);
  end if;
  -- o link da B11i (/l/<slug do domínio>/<código>): o código de 10 sozinho
  if p_name ~ '^[A-Za-z0-9]{10}$' then
    return manywolf.open_wa_link(p_name, p_bot);
  end if;
  return null;
end
$$;

create function manywolf.wa_results_link_open_named(p_slug text, p_name text, p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' or not exists (
      select 1 from manywolf.workspace_slugs s
      join manywolf.public_links l on l.workspace_id = s.workspace_id and l.kind = 'r' and l.name = p_name
      join manywolf.wa_results_links k on k.id = l.results_link_id and k.workspace_id = l.workspace_id
      where s.slug = p_slug and k.token_hash = p_token_hash) then
    return null;
  end if;
  return manywolf.wa_results_link_open(p_token_hash);
end
$$;

-- m) o código do link do relatório: 12 caracteres base62 (71 bits) de 12 dos 14 bytes aleatórios de um uuid
create function manywolf.public_code()
returns text
language sql
volatile
set search_path = ''
as $$
  select string_agg(substr('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789',
                           1 + (pg_catalog.get_byte(b.v, k) % 62), 1), '' order by o)
  from (select pg_catalog.uuid_send(pg_catalog.gen_random_uuid()) as v) b,
       unnest(array[0, 1, 2, 3, 4, 5, 7, 9, 10, 11, 12, 13]) with ordinality as x(k, o)
$$;

-- n) o nome do link do relatório (campanha, relatório ou e-mail) e o caminho sem o código
create function manywolf.public_results_path(p_link_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_l manywolf.wa_results_links%rowtype;
  v_base text;
  v_name text;
begin
  select * into v_l from manywolf.wa_results_links k where k.id = p_link_id;
  v_base := case v_l.kind
    when 'campaign' then (select c.name from manywolf.wa_group_campaigns c where c.id = v_l.campaign_id)
    when 'email' then (select c.name from manywolf.email_campaigns c where c.id = v_l.email_campaign_id)
    else coalesce((select c.name from manywolf.wa_group_campaigns c where c.id = v_l.report_campaign_ids[1]),
                  (select g.subject from manywolf.wa_groups g where g.id = v_l.report_group_ids[1])) end;
  perform pg_advisory_xact_lock(hashtextextended('mw_public_links:r:' || v_l.workspace_id::text, 0));
  v_name := manywolf.public_name_free('r', v_l.workspace_id, coalesce(manywolf.public_name(v_base), 'relatorio'));
  insert into manywolf.public_links (kind, workspace_id, name, results_link_id)
  values ('r', v_l.workspace_id, v_name, p_link_id);
  return 'r/' || manywolf.workspace_slug(v_l.workspace_id) || '/' || v_name;
end
$$;

-- o) os 3 que criam o link do relatório: o código de 12 e o caminho
create or replace function manywolf.wa_results_link_create(p_campaign_id uuid, p_days integer default 30)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c record;
  v_token text;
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
  -- B39: o token é o código de 12 do link público (r/<slug>/<nome>-<código>); só o sha256 fica, como antes
  v_token := manywolf.public_code();
  v_expires := now() + make_interval(days => p_days);
  insert into manywolf.wa_results_links (workspace_id, campaign_id, token_hash, expires_at, created_by)
  values (v_c.workspace_id, v_c.id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), v_expires, auth.uid())
  returning id into v_id;
  -- B39: o caminho do link público (o código só sai aqui)
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires,
    'caminho', manywolf.public_results_path(v_id) || '-' || v_token);
end
$$;

create or replace function manywolf.wa_client_report_create(p_workspace_id uuid, p_group_ids uuid[], p_campaign_ids uuid[],
  p_from date, p_to date, p_days integer default 30)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_g uuid[] := coalesce((select array_agg(distinct x) from unnest(p_group_ids) x), '{}');
  v_cp uuid[] := coalesce((select array_agg(distinct x) from unnest(p_campaign_ids) x), '{}');
  v_token text;
  v_id uuid;
  v_expires timestamptz;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(v_g) x
             where x is null or not exists (select 1 from manywolf.wa_groups g
                                            where g.id = x and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(v_cp) x
             where x is null or not exists (select 1 from manywolf.wa_group_campaigns c
                                            where c.id = x and c.workspace_id = p_workspace_id
                                              and c.archived_at is null)) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerar o link para o cliente.' using errcode = '42501';
  end if;
  if cardinality(v_g) + cardinality(v_cp) = 0 then
    raise exception 'Escolha pelo menos um grupo ou uma campanha.' using errcode = '22023';
  end if;
  if cardinality(v_g) > 50 then
    raise exception 'Escolha até 50 grupos.' using errcode = '22023';
  end if;
  if cardinality(v_cp) > 20 then
    raise exception 'Escolha até 20 campanhas.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_group_campaigns c
             where c.id = any (v_cp) and c.workspace_id = p_workspace_id
               and (c.status not in ('done', 'canceled') or not exists (
                 select 1 from manywolf.wa_group_campaign_steps st
                 join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id
                   and s.workspace_id = st.workspace_id
                 where st.campaign_id = c.id and st.workspace_id = c.workspace_id and s.status = 'sent'))) then
    raise exception 'Só entram campanhas concluídas, ou canceladas depois de enviar alguma mensagem.' using errcode = '22023';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from + 1 > 92 then
    raise exception 'Escolha um período de 1 a 92 dias.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Escolha de 1 a 90 dias.' using errcode = '22023';
  end if;
  -- B39: o token é o código de 12 do link público (r/<slug>/<nome>-<código>); só o sha256 fica, como antes
  v_token := manywolf.public_code();
  v_expires := now() + make_interval(days => p_days);
  insert into manywolf.wa_results_links (workspace_id, kind, report_group_ids, report_campaign_ids, report_from,
    report_to, token_hash, expires_at, created_by)
  values (p_workspace_id, 'report', v_g, v_cp, p_from, p_to, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'),
    v_expires, auth.uid())
  returning id into v_id;
  -- B39: o caminho do link público (o código só sai aqui)
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires,
    'caminho', manywolf.public_results_path(v_id) || '-' || v_token);
end
$$;

create or replace function manywolf.email_campaign_link_create(p_campaign_id uuid, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_token text;
  v_id uuid;
  v_expires timestamptz;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerar o link para o cliente.' using errcode = '42501';
  end if;
  if v_row.started_at is null then
    raise exception 'O link fica disponível depois que a campanha começar a sair.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Escolha de 1 a 90 dias.' using errcode = '22023';
  end if;
  -- B39: o token é o código de 12 do link público (r/<slug>/<nome>-<código>); só o sha256 fica, como antes
  v_token := manywolf.public_code();
  v_expires := now() + make_interval(days => p_days);
  -- auditoria 15/11 (B32): como na B22, o link novo desliga o anterior da mesma campanha
  update manywolf.wa_results_links l set revoked_at = now()
  where l.kind = 'email' and l.email_campaign_id = v_row.id and l.revoked_at is null;
  insert into manywolf.wa_results_links (workspace_id, kind, email_campaign_id, token_hash, expires_at, created_by)
  values (v_row.workspace_id, 'email', v_row.id, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), v_expires,
    auth.uid())
  returning id into v_id;
  -- B39: o caminho do link público (o código só sai aqui)
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires,
    'caminho', manywolf.public_results_path(v_id) || '-' || v_token);
end
$function$;

-- p) privilégios: as internas sem grant; a tela (authenticated) e as Edges (service_role)
revoke execute on function manywolf.public_name(text), manywolf.public_name_free(text, uuid, text),
  manywolf.workspace_slug(uuid), manywolf.public_rotation_name(uuid), manywolf.public_code(),
  manywolf.public_results_path(uuid)
  from public, anon, authenticated, service_role;
revoke execute on function manywolf.workspace_slug_get(uuid), manywolf.workspace_slug_set(uuid, text),
  manywolf.public_link_paths(text, uuid), manywolf.public_link_rename(text, uuid, text)
  from public, anon, service_role;
grant execute on function manywolf.workspace_slug_get(uuid), manywolf.workspace_slug_set(uuid, text),
  manywolf.public_link_paths(text, uuid), manywolf.public_link_rename(text, uuid, text)
  to authenticated;
revoke execute on function manywolf.register_wa_links_named(bigint, uuid, text[]),
  manywolf.open_wa_entry_by_name(text, text, boolean), manywolf.open_wa_link_by_name(text, text, boolean),
  manywolf.wa_results_link_open_named(text, text, text)
  from public, anon, authenticated;
grant execute on function manywolf.register_wa_links_named(bigint, uuid, text[]),
  manywolf.open_wa_entry_by_name(text, text, boolean), manywolf.open_wa_link_by_name(text, text, boolean),
  manywolf.wa_results_link_open_named(text, text, text)
  to service_role;

commit;
