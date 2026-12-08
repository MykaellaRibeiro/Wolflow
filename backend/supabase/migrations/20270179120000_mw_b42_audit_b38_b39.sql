begin;

-- B42 · correções da auditoria da [C] sobre a B38 e a B39 (planilha W083 a W091; pedido da dona, 23/11).
-- W083) membership da equipe (source 'staff') só vale com a equipe verificada, sem bloqueio e com o login ainda
--       @wolfgestao.com (wolf_staff_user_ok, nas has_role, actor_has_role e current_workspace_ids). staff_block(pessoa,
--       motivo) (equipe verificada): bloqueia, apaga as memberships 'staff' da pessoa e registra cada uma em
--       workspace_access_log ('staff_block', com quem foi bloqueado); as 'direct' ficam.
-- W084) código da equipe com 8 dígitos e comparação em tempo constante (ct_equal); no máximo 30 códigos por hora no
--       projeto todo (acima: status global_limit e o alerta em wolf_staff_alerts, só com o domínio e o hash do
--       e-mail); depois de 3 códigos travados por erro, 24 h sem código novo (status cooldown).
-- W085) as 12 RPCs que liam memberships direto para autorizar passam pelo has_role / actor_has_role; o membro de
--       empresa arquivada recebe 42501 "Esta empresa está arquivada." com hint workspace_archived
--       (workspace_archived_guard). actor_workspace_access (service_role) para as Edges mw-wa-connect,
--       mw-ig-oauth-start e mw-ig-oauth-callback, que liam memberships direto.
-- W086) a renovação do token do Instagram também roda na empresa arquivada (enqueue_ig_token_refresh e claim_jobs);
--       não envia nada.
-- W087) public_link_guard e public_link_miss (service_role, a mw-link): clique repetido do mesmo IP (hash com sal,
--       feito na Edge) no mesmo link e no mesmo bloco de 15 min conta como robô (não soma human_clicks nem enche o
--       grupo do rodízio); mais de 30 links não encontrados por IP em 10 min: 429.
-- W088) o link do relatório passa a r/<slug>/<nome>#<código> (o código depois do #); o formato antigo continua abrindo.
--       public_link_paths ganha o tipo r (o caminho sem o código, que não fica guardado).
-- W089) nome de link com o formato do código antigo (10 ou 12 letras e dígitos): o código primeiro na abertura; criar
--       com esse formato ganha -2; renomear recusa (hint nome_reservado).
-- W091) endereço da empresa: no máximo 3 trocas em 30 dias; nome de link: no máximo 5 renomes por dia por link (hint
--       limite_trocas), contados em public_name_changes.
-- W090 é só na Edge mw-link (o slug do domínio da B11i aceito como era nas rotas antigas).
-- Guarda: nada da B42; as 27 funções que mudam numa versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if to_regclass('manywolf.public_name_changes') is not null or to_regclass('manywolf.wolf_staff_alerts') is not null
     or exists (select 1 from cron.job c where c.jobname = 'mw-public-link-prune') then
    raise exception 'A B42 já está no banco; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.wolf_staff') is null or to_regclass('manywolf.public_links') is null then
    raise exception 'A B38 e a B39 precisam estar no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('has_role', 'bbffbe0893eb1f0c77db46405c62db9a'),
      ('actor_has_role', '63d3b01af738357db0a8a86c9d1f78aa'),
      ('current_workspace_ids', 'aa2179f36ea1a76a2dba1bfe7d3e98d1'),
      ('wolf_staff_code_issue', '2ca2ddf6353e278a935ade11841e701d'),
      ('wolf_staff_code_confirm', '899cbd859d7f56c9ac880953547136ac'),
      ('email_asset_mark_uploaded', 'c88aefd3c3a2e622870f98b22c02886e'),
      ('email_asset_reserve', 'f8307f3ebae060027689ba5dccfdf0d8'),
      ('email_campaign_test_prepare', '3c9bf4fce3ae8d7696ccf50045ed9c04'),
      ('email_send_status', '46553389354e49dd069b88d956efb281'),
      ('email_template_save', 'af3c4cd308eadd62f72aa1bd2023b2d4'),
      ('email_test_prepare_to', 'e007a11836e63fd67a6d1fde6becef8b'),
      ('email_test_template_prepare', 'c3ca4afa4e34ef15ed487b70acd91f59'),
      ('flow_asset_mark_uploaded', 'ca498e5e78ff2e13c5992aba5b6fee1c'),
      ('flow_asset_reserve', 'e3b6a23bf66e6a56fafc18531a3113cc'),
      ('publish_flow_version', '1a2054a41e47572f1558cf0fc20d54c3'),
      ('request_ai_flow_draft', '874879409d0fe89caca03620720f2232'),
      ('set_ai_flow_draft_status', '2db406cd6cb72848b76abf4ee0ba3f8c'),
      ('enqueue_ig_token_refresh', '87c509b6580305618a0ae33aaa6d4310'),
      ('claim_jobs', '6052ab50ef9ee926bd56b733da151513'),
      ('open_wa_link_by_name', '68750ff207604469dd62087bcbeae2dc'),
      ('public_name_free', '1beae25f9f0e00af90b736e23a545182'),
      ('public_link_rename', '000fbda04e5e18ae14ae19826c536de2'),
      ('workspace_slug_set', '3e4023d249a773b5008e9545753cb013'),
      ('public_link_paths', '86e4308cab7d4de507717e2a18d18b4b'),
      ('wa_results_link_create', 'fc70220ea7c4c22374f74a43d58432aa'),
      ('wa_client_report_create', '54bc4e62fe7cb20a176cd23c951165b3'),
      ('email_campaign_link_create', '83bff5a7903691fc15cd105198a877f6') loop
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

-- b) W083: o bloqueio com motivo e quem bloqueou; o registro com a pessoa bloqueada
alter table manywolf.wolf_staff
  add column blocked_reason text,
  add column blocked_by uuid references auth.users(id) on delete set null,
  add constraint wolf_staff_blocked_reason_check check (blocked_reason is null or char_length(blocked_reason) <= 200);
alter table manywolf.workspace_access_log
  add column target_user_id uuid references auth.users(id) on delete set null,
  drop constraint workspace_access_log_action_check,
  add constraint workspace_access_log_action_check
    check (action in ('create', 'enter', 'rename', 'archive', 'restore', 'staff_block'));

-- c) W083: a equipe de uma pessoa (o is_wolf_staff para qualquer usuário): o e-mail de hoje do login @wolfgestao.com,
-- verificado com esse mesmo e-mail e sem bloqueio
create function manywolf.wolf_staff_user_ok(p_user_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from auth.users u
    join manywolf.wolf_staff s on s.user_id = u.id
    where u.id = p_user_id and manywolf.wolf_staff_email_ok(u.email)
      and s.email = lower(btrim(u.email)) and s.verified_at is not null and s.blocked_at is null)
$$;

-- d) W083: bloquear alguém da equipe (equipe verificada): marca o bloqueio, apaga as memberships 'staff' da pessoa e
-- registra cada uma; as 'direct' não mudam
create function manywolf.staff_block(p_user_id uuid, p_motivo text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_email text;
  v_motivo text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_n int;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or not found then
    raise exception 'Pessoa não encontrada.' using errcode = 'P0002';
  end if;
  if p_user_id = auth.uid() then
    raise exception 'Você não pode bloquear o próprio acesso.' using errcode = '22023';
  end if;
  if v_motivo is null or char_length(v_motivo) > 200 or v_motivo ~ '[[:cntrl:]]' then
    raise exception 'Escreva o motivo do bloqueio (até 200 caracteres).' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  -- quem tem login @wolfgestao.com fica bloqueado (também sem ter verificado: não verifica depois)
  if manywolf.wolf_staff_email_ok(v_email) then
    insert into manywolf.wolf_staff as s (user_id, email, blocked_at, blocked_reason, blocked_by)
    values (p_user_id, v_email, now(), v_motivo, auth.uid())
    on conflict (user_id) do update
      set blocked_at = coalesce(s.blocked_at, now()), blocked_reason = excluded.blocked_reason,
          blocked_by = excluded.blocked_by, updated_at = now();
  end if;
  with d as (delete from manywolf.memberships m where m.user_id = p_user_id and m.source = 'staff'
             returning m.workspace_id),
       l as (insert into manywolf.workspace_access_log (workspace_id, user_id, action, target_user_id)
             select d.workspace_id, auth.uid(), 'staff_block', p_user_id from d returning 1)
  select count(*) into v_n from l;
  return jsonb_build_object('user_id', p_user_id, 'bloqueado', true, 'memberships_removidas', v_n);
end
$$;

-- e) W084: o teto do projeto (contagem por hora), o alerta e a comparação em tempo constante
create index wolf_staff_codes_created_idx on manywolf.wolf_staff_codes (created_at);
create table manywolf.wolf_staff_alerts (
  id bigint generated always as identity primary key,
  kind text not null,
  email_domain text not null,
  email_hash text not null,
  created_at timestamptz not null default now(),
  constraint wolf_staff_alerts_kind_check check (kind in ('global_limit')),
  constraint wolf_staff_alerts_hash_check check (email_hash ~ '^[0-9a-f]{16}$'),
  constraint wolf_staff_alerts_domain_check check (char_length(email_domain) <= 255 and email_domain !~ '@')
);
alter table manywolf.wolf_staff_alerts enable row level security;
revoke all on manywolf.wolf_staff_alerts from public, anon, authenticated;
grant all on manywolf.wolf_staff_alerts to service_role;

-- sem saída antecipada: o tempo não depende de onde os dois diferem
create function manywolf.ct_equal(p_a text, p_b text)
returns boolean language plpgsql immutable set search_path = ''
as $$
declare
  a bytea := convert_to(coalesce(p_a, ''), 'UTF8');
  b bytea := convert_to(coalesce(p_b, ''), 'UTF8');
  la int := length(convert_to(coalesce(p_a, ''), 'UTF8'));
  lb int := length(convert_to(coalesce(p_b, ''), 'UTF8'));
  d int := 0;
  i int;
begin
  d := la # lb;
  for i in 0 .. greatest(la, lb) - 1 loop
    d := d | ((case when i < la then get_byte(a, i) else 0 end) # (case when i < lb then get_byte(b, i) else 0 end));
  end loop;
  return d = 0 and p_a is not null and p_b is not null;
end
$$;

-- f) W085: o membro (válido) da empresa arquivada recebe o erro amigável em vez do "não encontrado"
create function manywolf.workspace_archived_guard(p_user_id uuid, p_workspace_id uuid)
returns void language plpgsql stable security definer set search_path = ''
as $$
begin
  if p_user_id is not null and p_workspace_id is not null and exists (
       select 1 from manywolf.memberships m
       join manywolf.workspaces w on w.id = m.workspace_id
       where m.workspace_id = p_workspace_id and m.user_id = p_user_id and w.archived_at is not null
         and (m.source <> 'staff' or manywolf.wolf_staff_user_ok(m.user_id))) then
    raise exception 'Esta empresa está arquivada.' using errcode = '42501', hint = 'workspace_archived';
  end if;
end
$$;

-- o papel de quem chama pelas Edges com service_role (no lugar de ler memberships direto): ok com o papel, a empresa
-- arquivada (workspace_archived) ou none (não é membro, o workspace não existe ou a equipe sem verificação)
create function manywolf.actor_workspace_access(p_actor uuid, p_workspace_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_role text;
begin
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = p_workspace_id and m.user_id = p_actor
    and (m.source <> 'staff' or manywolf.wolf_staff_user_ok(m.user_id));
  if v_role is null then
    return jsonb_build_object('status', 'none');
  end if;
  if exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id and w.archived_at is not null) then
    return jsonb_build_object('status', 'workspace_archived');
  end if;
  if not manywolf.actor_has_role(p_actor, p_workspace_id, array[v_role]) then
    return jsonb_build_object('status', 'none');
  end if;
  return jsonb_build_object('status', 'ok', 'role', v_role);
end
$$;

-- g) W087: o clique repetido do mesmo IP (hash com sal, feito na Edge; nunca o IP) e os não encontrados por IP
create table manywolf.public_link_hits (
  link_key text not null,
  ip_hash text not null,
  bucket timestamptz not null,
  constraint public_link_hits_pkey primary key (link_key, ip_hash, bucket),
  constraint public_link_hits_key_check check (char_length(link_key) <= 120),
  constraint public_link_hits_ip_check check (ip_hash ~ '^[0-9a-f]{32}$')
);
create index public_link_hits_bucket_idx on manywolf.public_link_hits (bucket);
create table manywolf.public_link_misses (
  id bigint generated always as identity primary key,
  ip_hash text not null,
  at timestamptz not null default now(),
  constraint public_link_misses_ip_check check (ip_hash ~ '^[0-9a-f]{32}$')
);
create index public_link_misses_ip_idx on manywolf.public_link_misses (ip_hash, at);
create index public_link_misses_at_idx on manywolf.public_link_misses (at);
alter table manywolf.public_link_hits enable row level security;
alter table manywolf.public_link_misses enable row level security;
revoke all on manywolf.public_link_hits, manywolf.public_link_misses from public, anon, authenticated;
grant all on manywolf.public_link_hits, manywolf.public_link_misses to service_role;

-- blocked: mais de 30 não encontrados do IP nos últimos 10 min (o pedido é recusado com 429). repeat: o IP já abriu
-- este link neste bloco de 15 min (a Edge conta como robô). Sem chave (robô), só o blocked
create function manywolf.public_link_guard(p_ip_hash text, p_key text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_blocked boolean;
  v_new int := 0;
begin
  if p_ip_hash is null or p_ip_hash !~ '^[0-9a-f]{32}$' then
    return jsonb_build_object('blocked', false, 'repeat', false);
  end if;
  v_blocked := (select count(*) from manywolf.public_link_misses x
                where x.ip_hash = p_ip_hash and x.at > now() - interval '10 minutes') >= 30;
  if v_blocked or p_key is null or char_length(p_key) > 120 then
    return jsonb_build_object('blocked', v_blocked, 'repeat', false);
  end if;
  insert into manywolf.public_link_hits (link_key, ip_hash, bucket)
  values (p_key, p_ip_hash, manywolf.wa_link_bucket(now()))
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return jsonb_build_object('blocked', false, 'repeat', v_new = 0);
end
$$;

create function manywolf.public_link_miss(p_ip_hash text)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if p_ip_hash is not null and p_ip_hash ~ '^[0-9a-f]{32}$' then
    insert into manywolf.public_link_misses (ip_hash) values (p_ip_hash);
  end if;
end
$$;

-- h) W089: o formato do código antigo (10 ou 12 letras e dígitos) é reservado para nome de link
create function manywolf.public_name_reserved(p_name text)
returns boolean language sql immutable set search_path = ''
as $$ select coalesce(p_name ~ '^[A-Za-z0-9]{10}$' or p_name ~ '^[A-Za-z0-9]{12}$', false) $$;

-- i) W091: as trocas do endereço e dos nomes dos links (para os limites)
create table manywolf.public_name_changes (
  id bigint generated always as identity primary key,
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  target text not null,
  created_at timestamptz not null default now(),
  constraint public_name_changes_target_check check (target ~ '^(slug|g|l):[0-9a-f-]{36}(:[1-5])?$')
);
create index public_name_changes_target_idx on manywolf.public_name_changes (target, created_at);
alter table manywolf.public_name_changes enable row level security;
revoke all on manywolf.public_name_changes from public, anon, authenticated;
grant all on manywolf.public_name_changes to service_role;

-- j) as funções de hoje com os trechos B42 (mesma assinatura, atributos e grants)
create or replace function manywolf.has_role(p_workspace_id uuid, p_roles text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ select exists (select 1 from manywolf.memberships m
       where m.workspace_id = p_workspace_id and m.user_id = auth.uid() and m.role = any (p_roles)
         -- B38: workspace arquivado não dá acesso a ninguém
         and not exists (select 1 from manywolf.workspaces w where w.id = m.workspace_id and w.archived_at is not null)
         -- B42: membership da equipe (source staff) só vale com a equipe verificada, sem bloqueio e o login
         -- ainda @wolfgestao.com
         and (m.source <> 'staff' or manywolf.wolf_staff_user_ok(m.user_id))) $function$;

create or replace function manywolf.actor_has_role(p_actor uuid, p_workspace_id uuid, p_roles text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (select 1 from manywolf.memberships m
                 where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role = any (p_roles)
                   -- B38: workspace arquivado não dá acesso a ninguém
                   and not exists (select 1 from manywolf.workspaces w where w.id = m.workspace_id and w.archived_at is not null)
         -- B42: membership da equipe (source staff) só vale com a equipe verificada, sem bloqueio e o login
         -- ainda @wolfgestao.com
         and (m.source <> 'staff' or manywolf.wolf_staff_user_ok(m.user_id)))
$function$;

create or replace function manywolf.current_workspace_ids()
 RETURNS SETOF uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ select m.workspace_id from manywolf.memberships m where m.user_id = auth.uid()
  -- B38: workspace arquivado não dá acesso a ninguém
  and not exists (select 1 from manywolf.workspaces w where w.id = m.workspace_id and w.archived_at is not null)
  -- B42: membership da equipe (source staff) só vale com a equipe verificada, sem bloqueio e o login
  -- ainda @wolfgestao.com
  and (m.source <> 'staff' or manywolf.wolf_staff_user_ok(m.user_id)) $function$;

create or replace function manywolf.wolf_staff_code_issue(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_code text;
  v_exp timestamptz;
  v_last_lock timestamptz;
  v_domain text;
  v_hash text;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or v_email is null or not manywolf.wolf_staff_email_ok(v_email) then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  select * into v_staff from manywolf.wolf_staff s where s.user_id = p_user_id for update;
  if found and v_staff.blocked_at is not null then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  if found and v_staff.verified_at is not null and v_staff.email = v_email then
    return jsonb_build_object('status', 'verified');
  end if;
  -- B42: depois de 3 códigos travados por erro, 24 h sem código novo (contadas do último travado)
  select max(c.created_at) into v_last_lock from manywolf.wolf_staff_codes c
  where c.user_id = p_user_id and c.attempts >= 5;
  if v_last_lock > now() - interval '24 hours'
     and (select count(*) from manywolf.wolf_staff_codes c
          where c.user_id = p_user_id and c.attempts >= 5 and c.created_at > v_last_lock - interval '24 hours') >= 3 then
    return jsonb_build_object('status', 'cooldown', 'until', v_last_lock + interval '24 hours');
  end if;
  if (select count(*) from manywolf.wolf_staff_codes c
      where c.user_id = p_user_id and c.created_at > now() - interval '1 hour') >= 3 then
    raise exception 'Limite de 3 códigos por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;
  -- B42: no máximo 30 códigos por hora no projeto todo; acima, recusa e registra o alerta (só o domínio e o hash do
  -- e-mail, nunca o endereço)
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code_global', 0));
  if (select count(*) from manywolf.wolf_staff_codes c where c.created_at > now() - interval '1 hour') >= 30 then
    v_domain := split_part(v_email, '@', 2);
    v_hash := left(encode(sha256(convert_to(v_email, 'UTF8')), 'hex'), 16);
    insert into manywolf.wolf_staff_alerts (kind, email_domain, email_hash) values ('global_limit', v_domain, v_hash);
    return jsonb_build_object('status', 'global_limit', 'email_domain', v_domain, 'email_hash', v_hash);
  end if;
  -- e-mail trocado no login: a verificação antiga não vale
  insert into manywolf.wolf_staff as s (user_id, email) values (p_user_id, v_email)
  on conflict (user_id) do update
    set email = excluded.email,
        verified_at = case when s.email = excluded.email then s.verified_at else null end,
        updated_at = now();
  -- o código anterior deixa de valer
  update manywolf.wolf_staff_codes c set expires_at = now()
  where c.user_id = p_user_id and c.used_at is null and c.expires_at > now();
  -- B42: 40 bits aleatórios do gen_random_uuid (gerador forte do Postgres) em 8 dígitos
  v_code := lpad((('x' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))::bit(40)::bigint % 100000000)::text,
    8, '0');
  v_exp := now() + interval '10 minutes';
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, created_at)
  values (p_user_id, manywolf.wolf_staff_code_hash(p_user_id, v_code), v_exp, clock_timestamp());
  return jsonb_build_object('status', 'sent', 'code', v_code, 'email', v_email, 'expires_at', v_exp);
end
$function$;

create or replace function manywolf.wolf_staff_code_confirm(p_user_id uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_c manywolf.wolf_staff_codes;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or v_email is null or not manywolf.wolf_staff_email_ok(v_email) then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- B42: 8 dígitos
  if p_code is null or p_code !~ '^[0-9]{8}$' then
    raise exception 'Digite os 8 números do código.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_wolf_staff_code:' || p_user_id::text, 0));
  select * into v_staff from manywolf.wolf_staff s where s.user_id = p_user_id for update;
  if found and v_staff.blocked_at is not null then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  if found and v_staff.verified_at is not null and v_staff.email = v_email then
    return jsonb_build_object('status', 'verified');
  end if;
  select * into v_c from manywolf.wolf_staff_codes c
  where c.user_id = p_user_id and c.used_at is null
  order by c.created_at desc, c.id
  limit 1
  for update;
  if not found or v_staff.user_id is null then
    return jsonb_build_object('status', 'no_code');
  end if;
  if v_c.attempts >= 5 then
    return jsonb_build_object('status', 'locked');
  end if;
  if v_c.expires_at <= now() then
    return jsonb_build_object('status', 'expired');
  end if;
  -- B42: comparação em tempo constante
  if not manywolf.ct_equal(v_c.code_hash, manywolf.wolf_staff_code_hash(p_user_id, p_code)) then
    update manywolf.wolf_staff_codes c set attempts = c.attempts + 1 where c.id = v_c.id;
    return jsonb_build_object('status', case when v_c.attempts + 1 >= 5 then 'locked' else 'wrong' end,
      'restantes', 5 - (v_c.attempts + 1));
  end if;
  update manywolf.wolf_staff_codes c set used_at = now() where c.id = v_c.id;
  update manywolf.wolf_staff s set email = v_email, verified_at = now(), updated_at = now() where s.user_id = p_user_id;
  return jsonb_build_object('status', 'verified');
end
$function$;

create or replace function manywolf.email_asset_mark_uploaded(p_workspace_id uuid, p_actor uuid, p_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_actor, p_workspace_id);
  if p_actor is null or not manywolf.actor_has_role(p_actor, p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem enviar imagens.' using errcode = '42501';
  end if;
  update manywolf.email_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_id and a.workspace_id = p_workspace_id;
  return found;
end
$function$;

create or replace function manywolf.email_asset_reserve(p_workspace_id uuid, p_actor uuid, p_sha256 text, p_content_type text, p_bytes integer)
 RETURNS TABLE(status text, id uuid, path text, uploaded boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_assets;
  v_used bigint;
  v_id uuid;
  v_path text;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_actor, p_workspace_id);
  if p_actor is null or not manywolf.actor_has_role(p_actor, p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem enviar imagens.' using errcode = '42501';
  end if;
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'Imagem inválida.' using errcode = '22023';
  end if;
  if p_content_type is null or p_content_type not in ('image/png', 'image/jpeg', 'image/gif') then
    raise exception 'Use imagem PNG, JPG ou GIF.' using errcode = '22023';
  end if;
  -- B34: até 5 MB
  if p_bytes is null or p_bytes not between 1 and 5242880 then
    raise exception 'A imagem pode ter até 5 MB.' using errcode = '22023';
  end if;

  -- duas reservas ao mesmo tempo no workspace não passam do teto
  perform pg_advisory_xact_lock(hashtextextended('mw_email_assets:' || p_workspace_id::text, 0));

  select * into v_row from manywolf.email_assets a where a.workspace_id = p_workspace_id and a.sha256 = p_sha256;
  if found then
    return query select 'existing'::text, v_row.id, v_row.path, v_row.uploaded_at is not null;
    return;
  end if;
  select coalesce(sum(a.bytes), 0) into v_used from manywolf.email_assets a where a.workspace_id = p_workspace_id;
  if v_used + p_bytes > 209715200 then
    return query select 'quota'::text, null::uuid, null::text, false;
    return;
  end if;

  v_id := gen_random_uuid();
  v_path := v_id::text || '.'
    || case p_content_type when 'image/png' then 'png' when 'image/jpeg' then 'jpg' else 'gif' end;
  insert into manywolf.email_assets (id, workspace_id, sha256, content_type, bytes, path, created_by)
  values (v_id, p_workspace_id, p_sha256, p_content_type, p_bytes, v_path, p_actor);
  return query select 'new'::text, v_id, v_path, false;
end
$function$;

create or replace function manywolf.email_template_save(p_workspace_id uuid, p_actor uuid, p_id uuid, p_expected_revision integer, p_name text, p_kind text, p_source text, p_html text, p_text text, p_variables text[])
 RETURNS TABLE(status text, id uuid, revision integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_row manywolf.email_templates;
  v_rev int;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_actor, p_workspace_id);
  if p_actor is null or not manywolf.actor_has_role(p_actor, p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 1 and 120 or v_name ~ '[\r\n]' then
    raise exception 'O nome do modelo deve ter de 1 a 120 caracteres, numa linha só.' using errcode = '22023';
  end if;
  if p_kind is null or p_kind not in ('blocks', 'html') then
    raise exception 'Tipo de modelo inválido.' using errcode = '22023';
  end if;
  if p_source is null or p_html is null or p_text is null or octet_length(p_source) > 1048576
     or octet_length(p_html) > 1048576 or octet_length(p_text) > 1048576 then
    raise exception 'O modelo pode ter até 1 MB.' using errcode = '22023';
  end if;
  if p_variables is null or cardinality(p_variables) > 100 or not manywolf.email_template_variables_ok(p_variables) then
    raise exception 'Variáveis do modelo inválidas.' using errcode = '22023';
  end if;
  if p_id is not null and p_expected_revision is null then
    raise exception 'Revisão obrigatória ao salvar um modelo existente.' using errcode = '22023';
  end if;

  if p_id is null then
    insert into manywolf.email_templates (workspace_id, name, kind, source, html, text, variables, created_by,
      updated_by)
    values (p_workspace_id, v_name, p_kind, p_source, p_html, p_text, p_variables, p_actor, p_actor)
    returning * into v_row;
    return query select 'created'::text, v_row.id, v_row.revision;
    return;
  end if;

  select * into v_row from manywolf.email_templates t
  where t.id = p_id and t.workspace_id = p_workspace_id for update;
  if not found or v_row.deleted_at is not null then
    return query select 'gone'::text, p_id, null::int;
    return;
  end if;
  if v_row.kind <> p_kind then
    raise exception 'O tipo do modelo não muda depois de criado.' using errcode = '22023';
  end if;
  if v_row.revision <> p_expected_revision then
    return query select 'conflict'::text, v_row.id, v_row.revision;
    return;
  end if;
  update manywolf.email_templates t
  set name = v_name, source = p_source, html = p_html, text = p_text, variables = p_variables,
      revision = t.revision + 1, updated_by = p_actor, updated_at = now()
  where t.id = v_row.id and t.workspace_id = p_workspace_id
  returning t.revision into v_rev;
  return query select 'saved'::text, v_row.id, v_rev;
end
$function$;

create or replace function manywolf.flow_asset_mark_uploaded(p_workspace_id uuid, p_actor uuid, p_asset_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.flow_assets;
  v_used bigint;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_actor, p_workspace_id);
  if p_actor is null or not manywolf.actor_has_role(p_actor, p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem enviar arquivos.' using errcode = '42501';
  end if;

  -- o mesmo lock da flow_asset_reserve, antes de ler e de contar: duas confirmações (ou confirmação e reserva) do
  -- workspace ao mesmo tempo não passam da cota
  perform pg_advisory_xact_lock(hashtextextended('mw_flow_assets:' || p_workspace_id::text, 0));

  select * into v_row from manywolf.flow_assets a where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  if not found then
    return false;
  end if;
  -- reserva vencida não está na conta: só volta a contar se couber
  if v_row.uploaded_at is null and v_row.created_at <= now() - manywolf.flow_asset_pending_window() then
    select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
    where a.workspace_id = p_workspace_id
      and (a.uploaded_at is not null or a.created_at > now() - manywolf.flow_asset_pending_window());
    if v_used + v_row.size_bytes > manywolf.flow_asset_quota_bytes() then
      raise exception 'Este workspace chegou ao limite de 1 GB em arquivos.' using errcode = '53400';
    end if;
  end if;

  update manywolf.flow_assets a
  set uploaded_at = coalesce(a.uploaded_at, now())
  where a.id = p_asset_id and a.workspace_id = p_workspace_id;
  return found;
end
$function$;

create or replace function manywolf.flow_asset_reserve(p_workspace_id uuid, p_actor uuid, p_kind text, p_mime text, p_size_bytes integer, p_sha256 text, p_original_name text)
 RETURNS TABLE(status text, id uuid, kind text, mime text, path text, original_name text, uploaded boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.flow_assets;
  v_ext text := manywolf.flow_asset_ext(p_kind, p_mime);
  v_max int;
  v_used bigint;
  v_id uuid;
  v_path text;
begin
  if p_workspace_id is null or not exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_actor, p_workspace_id);
  if p_actor is null or not manywolf.actor_has_role(p_actor, p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem enviar arquivos.' using errcode = '42501';
  end if;
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'Arquivo inválido.' using errcode = '22023';
  end if;
  if v_ext is null then
    raise exception 'Use imagem PNG ou JPG, PDF, vídeo (MP4, OGG, AVI, MOV, WEBM) ou áudio (AAC, M4A, WAV, MP4).'
      using errcode = '22023';
  end if;
  v_max := case p_kind when 'image' then 8000000 else 25000000 end;
  if p_size_bytes is null or p_size_bytes not between 1 and v_max then
    raise exception 'A imagem pode ter até 8 MB; PDF, vídeo e áudio, até 25 MB.' using errcode = '22023';
  end if;
  if p_original_name is null or char_length(p_original_name) not between 1 and 200
     or p_original_name ~ '[\r\n/\\]' then
    raise exception 'O nome do arquivo deve ter de 1 a 200 caracteres, sem quebra de linha, / ou \.'
      using errcode = '22023';
  end if;

  -- duas reservas ao mesmo tempo no workspace não passam da cota
  perform pg_advisory_xact_lock(hashtextextended('mw_flow_assets:' || p_workspace_id::text, 0));

  select coalesce(sum(a.size_bytes), 0) into v_used from manywolf.flow_assets a
  where a.workspace_id = p_workspace_id
    and (a.uploaded_at is not null or a.created_at > now() - manywolf.flow_asset_pending_window());

  select * into v_row from manywolf.flow_assets a
  where a.workspace_id = p_workspace_id and a.sha256 = p_sha256 and a.kind = p_kind;
  if found then
    if v_row.uploaded_at is null then
      -- fora da janela não está em v_used: só volta a contar se couber
      if v_row.created_at <= now() - manywolf.flow_asset_pending_window()
         and v_used + v_row.size_bytes > manywolf.flow_asset_quota_bytes() then
        return query select 'quota'::text, null::uuid, null::text, null::text, null::text, null::text, false;
        return;
      end if;
      update manywolf.flow_assets a set created_at = now()
      where a.id = v_row.id and a.workspace_id = p_workspace_id;
    end if;
    return query select 'existing'::text, v_row.id, v_row.kind, v_row.mime, v_row.path, v_row.original_name,
      v_row.uploaded_at is not null;
    return;
  end if;
  if v_used + p_size_bytes > manywolf.flow_asset_quota_bytes() then
    return query select 'quota'::text, null::uuid, null::text, null::text, null::text, null::text, false;
    return;
  end if;

  v_id := gen_random_uuid();
  v_path := p_workspace_id::text || '/' || v_id::text || '.' || v_ext;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by)
  values (v_id, p_workspace_id, p_kind, p_mime, p_size_bytes, p_sha256, p_original_name, v_path, p_actor);
  return query select 'new'::text, v_id, p_kind, p_mime, v_path, p_original_name, false;
end
$function$;

create or replace function manywolf.email_campaign_test_prepare(p_user_id uuid, p_campaign_id uuid, p_member_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_role text;
  v_gate text;
  v_allowed text;
  v_ws_name text;
  v_tpl manywolf.email_templates;
  v_snap manywolf.email_campaign_snapshots;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_html text;
  v_text text;
  v_subject text;
  v_preheader text;
  v_from_name text;
  v_from_local text;
  v_reply text;
  v_address text;
  v_reason text;
  v_name text;
  v_used int;
  v_id uuid;
begin
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id;
  -- B33: campanha apagada não manda e-mail de teste
  if not found or v_row.deleted_at is not null then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_user_id, v_row.workspace_id);
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_row.workspace_id and m.user_id = p_user_id
    and manywolf.actor_has_role(p_user_id, m.workspace_id, array[m.role]);
  if v_role is null then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;

  -- gate (B23): envio de teste com a trava diferente de closed, liberado ou não; no test, os membros em @resend.dev
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_row.workspace_id;
  -- auditoria 15/11 (B23): o teste exige o workspace liberado e sem pausa por reputação, em qualquer modo da trava
  v_allowed := manywolf.email_send_allowed(v_row.workspace_id, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- membros: de 1 a 5, distintos, todos do workspace e com e-mail de login
  if p_member_ids is null or cardinality(p_member_ids) not between 1 and 5
     or exists (select 1 from unnest(p_member_ids) x(id) where x.id is null)
     or (select count(distinct x.id) from unnest(p_member_ids) x(id)) <> cardinality(p_member_ids)
     or (select count(*) from manywolf.memberships m join auth.users u on u.id = m.user_id
         where m.workspace_id = v_row.workspace_id and m.user_id = any (p_member_ids)
           and u.email is not null and btrim(u.email) <> '') <> cardinality(p_member_ids) then
    raise exception 'Escolha de 1 a 5 membros do workspace.' using errcode = '22023';
  end if;
  if v_gate = 'test' and exists (select 1 from auth.users u
                                 where u.id = any (p_member_ids) and lower(btrim(u.email)) not like '%@resend.dev') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  if v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
    raise exception 'Esta campanha não aceita mais envio de teste.' using errcode = '22023';
  end if;
  if v_row.status = 'draft' then
    -- rascunho: o modelo e os campos atuais
    select * into v_tpl from manywolf.email_templates t
    where t.id = v_row.template_id and t.workspace_id = v_row.workspace_id and t.deleted_at is null;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    if v_row.subject is null then
      raise exception 'Dados da campanha inválidos.' using errcode = '22023';
    end if;
    select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_row.workspace_id;
    if not found then
      raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
    end if;
    v_html := v_tpl.html;
    v_text := v_tpl.text;
    v_subject := v_row.subject;
    v_preheader := v_row.preheader;
    v_from_name := v_sender.from_name;
    v_from_local := v_row.from_local;
    v_reply := v_row.reply_to;
    v_address := v_sender.company_address;
    v_reason := v_sender.footer_reason;
    v_name := v_ws_name;
    select * into v_domain from manywolf.email_domains d where d.workspace_id = v_row.workspace_id;
  else
    -- agendada, em andamento ou pausada: o congelado
    select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
    if not found then
      raise exception 'Escolha um modelo salvo.' using errcode = '22023';
    end if;
    v_html := v_snap.html;
    v_text := v_snap.text;
    v_subject := v_snap.subject;
    v_preheader := v_snap.preheader;
    v_from_name := v_snap.from_name;
    v_from_local := v_snap.from_local;
    v_reply := v_snap.reply_to;
    v_address := v_snap.company_address;
    v_reason := v_snap.footer_reason;
    v_name := coalesce(v_snap.workspace_name, v_ws_name);
    select * into v_domain from manywolf.email_domains d
    where d.id = v_snap.email_domain_id and d.workspace_id = v_row.workspace_id;
  end if;
  -- B3e: membro descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_row.workspace_id and u.id = any (p_member_ids)) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- teto por workspace, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_row.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_row.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + cardinality(p_member_ids) > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, campaign_id, requested_by, member_ids, recipients)
  values (v_row.workspace_id, v_row.id, p_user_id, p_member_ids, cardinality(p_member_ids))
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'campaign_id', v_row.id,
    'workspace_name', v_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'footer_reason', v_reason,
    'recipients', (select jsonb_agg(jsonb_build_object('user_id', x.id, 'email', lower(btrim(u.email)))
                                    order by x.ordinality)
                   from unnest(p_member_ids) with ordinality as x(id, ordinality)
                   join auth.users u on u.id = x.id));
end
$function$;

create or replace function manywolf.email_test_template_prepare(p_user_id uuid, p_template_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_tpl manywolf.email_templates;
  v_role text;
  v_gate text;
  v_allowed text;
  v_ws_name text;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_email text;
  v_used int;
  v_id uuid;
begin
  select * into v_tpl from manywolf.email_templates t where t.id = p_template_id and t.deleted_at is null;
  if not found then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_user_id, v_tpl.workspace_id);
  select m.role into v_role from manywolf.memberships m
  where m.workspace_id = v_tpl.workspace_id and m.user_id = p_user_id
    and manywolf.actor_has_role(p_user_id, m.workspace_id, array[m.role]);
  if v_role is null then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;

  -- gate (B23): envio de teste com a trava diferente de closed, liberado ou não (o destino é o próprio login)
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_tpl.workspace_id;
  -- auditoria 15/11 (B23): o teste exige o workspace liberado e sem pausa por reputação, em qualquer modo da trava
  v_allowed := manywolf.email_send_allowed(v_tpl.workspace_id, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_tpl.workspace_id;
  if not found then
    raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
  end if;
  -- B3e: quem clicou e está descadastrado do workspace não recebe nem o teste
  if exists (select 1 from manywolf.email_suppressions s join auth.users u on s.email = lower(btrim(u.email))
             where s.workspace_id = v_tpl.workspace_id and u.id = p_user_id) then
    raise exception 'Este e-mail descadastrou e não recebe envios deste workspace.' using errcode = '22023';
  end if;
  select * into v_domain from manywolf.email_domains d where d.workspace_id = v_tpl.workspace_id;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- o destino: só o e-mail de login de quem clicou
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if v_email is null or v_email = '' then
    raise exception 'email_test_template_prepare: usuário sem e-mail de login' using errcode = '22023';
  end if;

  -- teto por workspace, o mesmo do teste de campanha, somado em série
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_tpl.workspace_id::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_tpl.workspace_id and t.created_at > now() - interval '1 hour';
  if v_used + 1 > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_test_sends (workspace_id, template_id, requested_by, member_ids, recipients)
  values (v_tpl.workspace_id, v_tpl.id, p_user_id, array[p_user_id], 1)
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'template_id', v_tpl.id,
    'workspace_name', v_ws_name,
    'from', jsonb_build_object('name', v_sender.from_name, 'local', 'contato', 'domain', v_domain.name),
    'reply_to', null,
    'subject', '[Teste] ' || v_tpl.name,
    'preheader', null,
    'html', v_tpl.html,
    'text', v_tpl.text,
    'company_address', v_sender.company_address,
    'footer_reason', v_sender.footer_reason,
    'recipients', jsonb_build_array(jsonb_build_object('user_id', p_user_id, 'email', v_email)));
end
$function$;

create or replace function manywolf.email_test_prepare_to(p_user_id uuid, p_template_id uuid, p_campaign_id uuid, p_emails text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_tpl manywolf.email_templates;
  v_row manywolf.email_campaigns;
  v_snap manywolf.email_campaign_snapshots;
  v_sender manywolf.email_sender_settings;
  v_domain manywolf.email_domains;
  v_ws uuid;
  v_role text;
  v_gate text;
  v_allowed text;
  v_ws_name text;
  v_emails text[] := '{}';
  v_email text;
  v_send text[] := '{}';
  v_skipped jsonb := '[]'::jsonb;
  v_reason text;
  v_html text;
  v_text text;
  v_subject text;
  v_preheader text;
  v_from_name text;
  v_from_local text;
  v_reply text;
  v_address text;
  v_footer text;
  v_name text;
  v_used int;
  v_id uuid;
  i int;
begin
  if (p_template_id is null) = (p_campaign_id is null) then
    raise exception 'email_test_prepare_to: um modelo ou uma campanha' using errcode = '22023';
  end if;

  -- o modelo ou a campanha e o papel, com os textos de hoje
  if p_template_id is not null then
    select * into v_tpl from manywolf.email_templates t where t.id = p_template_id and t.deleted_at is null;
    v_ws := v_tpl.workspace_id;
  else
    select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id and c.deleted_at is null;
    v_ws := v_row.workspace_id;
  end if;
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(p_user_id, v_ws);
  select m.role into v_role from manywolf.memberships m where m.workspace_id = v_ws and m.user_id = p_user_id
    and manywolf.actor_has_role(p_user_id, m.workspace_id, array[m.role]);
  if v_ws is null or v_role is null then
    if p_template_id is not null then
      raise exception 'Modelo não encontrado.' using errcode = 'P0002';
    end if;
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    if p_template_id is not null then
      raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
    end if;
    raise exception 'Só admin e editor podem criar e enviar campanhas.' using errcode = '42501';
  end if;

  -- trava: a regra e os textos dos testes de hoje
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  select w.name into v_ws_name from manywolf.workspaces w where w.id = v_ws;
  v_allowed := manywolf.email_send_allowed(v_ws, true);
  if v_allowed = 'not_released' then
    raise exception 'O envio de e-mail deste workspace ainda está em liberação pela Wolf.' using errcode = '22023';
  elsif v_allowed = 'reputation' then
    raise exception 'O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.'
      using errcode = '22023';
  elsif v_allowed <> 'ok' then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- endereços: de 1 a 5, válidos e sem repetir; o inválido ou repetido volta pela posição, sem raise
  if p_emails is null or cardinality(p_emails) not between 1 and 5 then
    raise exception 'Escolha de 1 a 5 e-mails.' using errcode = '22023';
  end if;
  for i in 1 .. cardinality(p_emails) loop
    v_email := lower(btrim(coalesce(p_emails[i], '')));
    if not manywolf.email_is_valid(v_email) then
      return jsonb_build_object('invalid', i);
    end if;
    if v_email = any (v_emails) then
      return jsonb_build_object('repeated', i);
    end if;
    v_emails := v_emails || v_email;
  end loop;
  if v_gate = 'test' and exists (select 1 from unnest(v_emails) e(x) where e.x not like '%@resend.dev') then
    raise exception 'O envio de e-mails está desligado no momento.' using errcode = '22023';
  end if;

  -- conteúdo
  if p_template_id is not null then
    select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_ws;
    if not found then
      raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
    end if;
    v_html := v_tpl.html;
    v_text := v_tpl.text;
    v_subject := v_tpl.name;
    v_preheader := null;
    v_from_name := v_sender.from_name;
    v_from_local := 'contato';
    v_reply := null;
    v_address := v_sender.company_address;
    v_footer := v_sender.footer_reason;
    v_name := v_ws_name;
    select * into v_domain from manywolf.email_domains d where d.workspace_id = v_ws;
  else
    if v_row.status not in ('draft', 'scheduled', 'sending', 'paused') then
      raise exception 'Esta campanha não aceita mais envio de teste.' using errcode = '22023';
    end if;
    if v_row.status = 'draft' then
      select * into v_tpl from manywolf.email_templates t
      where t.id = v_row.template_id and t.workspace_id = v_ws and t.deleted_at is null;
      if not found then
        raise exception 'Escolha um modelo salvo.' using errcode = '22023';
      end if;
      if v_row.subject is null then
        raise exception 'Dados da campanha inválidos.' using errcode = '22023';
      end if;
      select * into v_sender from manywolf.email_sender_settings s where s.workspace_id = v_ws;
      if not found then
        raise exception 'Cadastre o endereço da empresa antes de enviar o teste.' using errcode = '22023';
      end if;
      v_html := v_tpl.html;
      v_text := v_tpl.text;
      v_subject := v_row.subject;
      v_preheader := v_row.preheader;
      v_from_name := v_sender.from_name;
      v_from_local := v_row.from_local;
      v_reply := v_row.reply_to;
      v_address := v_sender.company_address;
      v_footer := v_sender.footer_reason;
      v_name := v_ws_name;
      select * into v_domain from manywolf.email_domains d where d.workspace_id = v_ws;
    else
      select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
      if not found then
        raise exception 'Escolha um modelo salvo.' using errcode = '22023';
      end if;
      v_html := v_snap.html;
      v_text := v_snap.text;
      v_subject := v_snap.subject;
      v_preheader := v_snap.preheader;
      v_from_name := v_snap.from_name;
      v_from_local := v_snap.from_local;
      v_reply := v_snap.reply_to;
      v_address := v_snap.company_address;
      v_footer := v_snap.footer_reason;
      v_name := coalesce(v_snap.workspace_name, v_ws_name);
      select * into v_domain from manywolf.email_domains d
      where d.id = v_snap.email_domain_id and d.workspace_id = v_ws;
    end if;
  end if;
  if v_domain.id is null or v_domain.status <> 'verified'
     or (v_domain.removing_at is not null and v_domain.removing_at > now() - interval '10 minutes') then
    raise exception 'O domínio de envio precisa estar verificado.' using errcode = '22023';
  end if;

  -- pulados: descadastrado, devolução ou reclamação no workspace
  foreach v_email in array v_emails loop
    select s.reason into v_reason from manywolf.email_suppressions s where s.workspace_id = v_ws and s.email = v_email;
    if v_reason is null then
      v_send := v_send || v_email;
    else
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('email', v_email, 'motivo',
        case v_reason when 'unsubscribed' then 'Descadastrou e não recebe envios deste workspace.'
                      else 'Está na lista de bloqueio deste workspace (devolução ou reclamação).' end));
    end if;
  end loop;
  if cardinality(v_send) = 0 then
    return jsonb_build_object('test_id', null, 'recipients', '[]'::jsonb, 'skipped', v_skipped);
  end if;

  -- teto por workspace, o mesmo dos testes de hoje: cada endereço que sai conta 1
  perform pg_advisory_xact_lock(hashtextextended('mw_email_test:' || v_ws::text, 0));
  select coalesce(sum(t.recipients), 0) into v_used from manywolf.email_test_sends t
  where t.workspace_id = v_ws and t.created_at > now() - interval '1 hour';
  if v_used + cardinality(v_send) > 20 then
    raise exception 'Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  -- a linha como hoje: quem clicou em member_ids (uma vez por destinatário), sem o endereço digitado
  insert into manywolf.email_test_sends (workspace_id, template_id, campaign_id, requested_by, member_ids, recipients)
  values (v_ws, p_template_id, p_campaign_id, p_user_id, array_fill(p_user_id, array[cardinality(v_send)]),
          cardinality(v_send))
  returning id into v_id;
  return jsonb_build_object(
    'test_id', v_id,
    'idempotency_key', 'mw-test-' || v_id::text,
    'template_id', p_template_id,
    'campaign_id', p_campaign_id,
    'workspace_name', v_name,
    'from', jsonb_build_object('name', v_from_name, 'local', v_from_local, 'domain', v_domain.name),
    'reply_to', v_reply,
    'subject', '[Teste] ' || v_subject,
    'preheader', v_preheader,
    'html', v_html,
    'text', v_text,
    'company_address', v_address,
    'footer_reason', v_footer,
    'recipients', (select jsonb_agg(jsonb_build_object('email', e.x) order by e.n)
                   from unnest(v_send) with ordinality e(x, n)),
    'skipped', v_skipped);
end
$function$;

create or replace function manywolf.email_send_status(p_workspace_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_allowed text;
  v_cap int;
  v_used int;
begin
  -- B42: pelo has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(auth.uid(), p_workspace_id);
  if p_workspace_id is null
     or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  v_allowed := manywolf.email_send_allowed(p_workspace_id, false);
  if v_allowed in ('ok', 'reputation') then
    select q.cap, q.used_today into v_cap, v_used from manywolf.email_daily_quota(p_workspace_id) q;
  end if;
  return jsonb_build_object('liberado', v_allowed = 'ok', 'teto_hoje', v_cap, 'usado_hoje', v_used,
    'motivo', case v_allowed when 'ok' then null when 'not_released' then 'em_liberacao'
                             when 'reputation' then 'reputacao' else 'freio' end);
end
$function$;

create or replace function manywolf.publish_flow_version(p_flow_id uuid, p_user_id uuid, p_graph jsonb, p_expected_revision bigint)
 RETURNS TABLE(version_id uuid, version integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_workspace_id uuid;
  v_status text;
  v_revision bigint;
  v_active_version_id uuid;
  v_version int;
  v_version_id uuid;
  v_count int;
  v_trigger jsonb;
  v_keywords text[];
  v_post_mode text;
  v_armed_from timestamptz;
  v_armed_at timestamptz;
  v_bound_media_id text;
  v_keep boolean := false;
  v_prev record;
begin
  select f.workspace_id, f.status, f.draft_revision, f.active_version_id
    into v_workspace_id, v_status, v_revision, v_active_version_id
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  -- sem auth.uid(): quem publica chega pelo parâmetro e é conferido direto em memberships
  -- B42: pelo actor_has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  if found then
    perform manywolf.workspace_archived_guard(p_user_id, v_workspace_id);
  end if;
  if v_workspace_id is null or not manywolf.actor_has_role(p_user_id, v_workspace_id, array['admin', 'editor']) or exists (
    -- B38: workspace arquivado não publica (publicar ativa o fluxo)
    select 1 from manywolf.workspaces w where w.id = v_workspace_id and w.archived_at is not null
  ) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
  end if;
  if v_status = 'archived' then
    raise exception 'Fluxo arquivado não pode ser publicado.' using errcode = '22023';
  end if;
  if v_revision is distinct from p_expected_revision then
    raise exception 'o rascunho mudou' using errcode = 'PT409';
  end if;

  select count(*), (array_agg(n->'data'))[1] into v_count, v_trigger
  from jsonb_array_elements(
    case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
  ) n
  where n->>'type' = 'trigger';
  if v_count <> 1 then
    raise exception 'O fluxo precisa de exatamente 1 gatilho.' using errcode = '22023';
  end if;

  -- B3.20c: anexo só de arquivo deste workspace, já enviado e do mesmo kind; attachments fora de lista e item fora do
  -- formato também recusam (vale para quem chamar a rpc sem passar pela mw-flow-publish)
  if exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
    ) n
    where n->'data' ? 'attachments' and jsonb_typeof(n->'data'->'attachments') <> 'array'
  ) or exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
    ) n
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(n->'data'->'attachments') = 'array' then n->'data'->'attachments' else '[]'::jsonb end
    ) a
    left join manywolf.flow_assets fa
      on fa.workspace_id = v_workspace_id
     and fa.id = case when jsonb_typeof(a) = 'object'
                       and a->>'asset_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                      then (a->>'asset_id')::uuid end
    where fa.id is null or fa.uploaded_at is null or fa.kind is distinct from a->>'type'
  ) then
    raise exception 'O fluxo usa um anexo que não existe neste workspace, não terminou de enviar ou é de outro tipo.'
      using errcode = '22023';
  end if;

  -- B3.28c: quantidade e combinação dos anexos de cada nó, também no banco (o limite da Meta, que o validador da Edge
  -- confere): de 1 a 10 imagens, ou um único vídeo, áudio ou PDF; lista vazia, mais de 10 ou mistura recusam
  if exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes' else '[]'::jsonb end
    ) n
    where jsonb_typeof(n->'data'->'attachments') = 'array'
      and (jsonb_array_length(n->'data'->'attachments') = 0
           or jsonb_array_length(n->'data'->'attachments') > 10
           or (jsonb_array_length(n->'data'->'attachments') > 1
               and exists (select 1 from jsonb_array_elements(n->'data'->'attachments') a
                           where a->>'type' is distinct from 'image')))
  ) then
    raise exception 'A mensagem pode ter de 1 a 10 imagens ou um único vídeo, áudio ou PDF.' using errcode = '22023';
  end if;

  -- B3.28c: tempo sem resposta do nó de mensagem, inteiro de 1 a 1380, também no banco (o validador da Edge não é o
  -- único caminho de escrita)
  if not manywolf.flow_message_timeouts_ok(p_graph) then
    raise exception 'O tempo sem resposta do nó de mensagem precisa ser um número inteiro de 1 a 1380 minutos.'
      using errcode = '22023';
  end if;

  v_keywords := array(select jsonb_array_elements_text(coalesce(v_trigger->'keywords', '[]'::jsonb)));
  -- sem post_mode no grafo: o comportamento de antes, pelo media_id
  v_post_mode := coalesce(v_trigger->>'post_mode', case when v_trigger->>'media_id' is null then 'any' else 'specific' end);
  if v_post_mode = 'next' then
    v_armed_from := (v_trigger->>'armed_from')::timestamptz;
    select t.kind, t.ig_account_id, t.match_mode, t.keywords, t.post_mode, t.armed_from, t.armed_at, t.bound_media_id
      into v_prev
    from manywolf.flow_triggers t
    where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.flow_version_id = v_active_version_id
    for update;
    if found then
      v_keep := v_prev.post_mode = 'next'
        and v_prev.kind = v_trigger->>'kind'
        and v_prev.ig_account_id = (v_trigger->>'ig_account_id')::uuid
        and v_prev.match_mode = v_trigger->>'match_mode'
        and v_prev.keywords = v_keywords
        and v_prev.armed_from is not distinct from v_armed_from;
    end if;
    if v_keep then
      v_armed_at := v_prev.armed_at;
      v_bound_media_id := v_prev.bound_media_id;
    else
      -- armed_from no passado ou ausente: vale a partir da publicação (greatest ignora null)
      v_armed_at := greatest(now(), v_armed_from);
    end if;
  end if;

  select coalesce(max(fv.version), 0) + 1 into v_version
  from manywolf.flow_versions fv
  where fv.flow_id = p_flow_id and fv.workspace_id = v_workspace_id;

  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph, published_by)
  values (v_workspace_id, p_flow_id, v_version, p_graph, p_user_id)
  returning id into v_version_id;

  -- gatilhos antigos ficam, inativos
  update manywolf.flow_triggers t
  set active = false
  where t.flow_id = p_flow_id and t.workspace_id = v_workspace_id and t.active;

  -- a FK composta (ig_account_id, workspace_id) recusa conta de outro workspace
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id, media_id,
    keywords, match_mode, post_mode, armed_from, armed_at, bound_media_id)
  values (v_workspace_id, p_flow_id, v_version_id, v_trigger->>'kind', (v_trigger->>'ig_account_id')::uuid,
    v_trigger->>'media_id', v_keywords, v_trigger->>'match_mode', v_post_mode, v_armed_from, v_armed_at,
    v_bound_media_id);

  update manywolf.flows f
  set active_version_id = v_version_id, status = 'active', draft_graph = p_graph, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id;

  return query select v_version_id, v_version;
end
$function$;

create or replace function manywolf.request_ai_flow_draft(p_workspace_id uuid, p_source_type text, p_media_id text, p_source_text text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_text text;
  v_id uuid;
begin
  -- B42: pelo has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
  perform manywolf.workspace_archived_guard(auth.uid(), p_workspace_id);
  select m.role into v_role
  from manywolf.memberships m
  where m.workspace_id = p_workspace_id and m.user_id = auth.uid() and manywolf.has_role(m.workspace_id, array[m.role]);
  if not found then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Seu papel neste workspace não permite gerar rascunho por IA.' using errcode = '42501';
  end if;

  if p_source_type is null or p_source_type not in ('post', 'roteiro') then
    raise exception 'Escolha um post ou cole um roteiro.' using errcode = '22023';
  end if;
  if p_source_type = 'post' then
    if p_media_id is null or btrim(p_media_id) = '' or p_source_text is not null then
      raise exception 'Escolha o post que vira o fluxo.' using errcode = '22023';
    end if;
    if not exists (select 1 from manywolf.ig_media g where g.media_id = p_media_id and g.workspace_id = p_workspace_id) then
      raise exception 'Post não encontrado.' using errcode = 'P0002';
    end if;
  else
    v_text := btrim(coalesce(p_source_text, ''));
    if p_media_id is not null or v_text = '' or char_length(v_text) > 8000 then
      raise exception 'O roteiro precisa ter de 1 a 8.000 caracteres.' using errcode = '22023';
    end if;
  end if;
  -- B18: 10 por hora e 30 por dia por workspace, somando Instagram e WhatsApp
  perform manywolf.ai_draft_quota_check(p_workspace_id);

  insert into manywolf.ai_flow_drafts (workspace_id, source_type, media_id, source_text, created_by)
  values (p_workspace_id, p_source_type, case when p_source_type = 'post' then p_media_id end, v_text, auth.uid())
  returning id into v_id;

  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'ai_flow_draft', jsonb_build_object('draft_id', v_id), 'ai_flow_draft:' || v_id);
  return v_id;
end
$function$;

create or replace function manywolf.set_ai_flow_draft_status(p_draft_id uuid, p_status text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_workspace_id uuid;
  v_status text;
  v_flow_id uuid;
  v_role text;
  -- B18: a campanha do WhatsApp do rascunho
  v_campaign uuid;
  -- B18c-2: a origem (o wa_launch em geração pode ser descartado)
  v_source text;
begin
  if p_status is null or p_status not in ('accepted', 'discarded') then
    raise exception 'Use accepted ou discarded.' using errcode = '22023';
  end if;
  select d.workspace_id, d.status, d.flow_id, d.wa_campaign_id, d.source_type
    into v_workspace_id, v_status, v_flow_id, v_campaign, v_source
  from manywolf.ai_flow_drafts d
  where d.id = p_draft_id
  for update;
  if found then
    -- B42: pelo has_role (barra a empresa arquivada e a equipe sem verificação); arquivada: workspace_archived
    perform manywolf.workspace_archived_guard(auth.uid(), v_workspace_id);
    select m.role into v_role
    from manywolf.memberships m
    where m.workspace_id = v_workspace_id and m.user_id = auth.uid() and manywolf.has_role(m.workspace_id, array[m.role]);
  end if;
  if v_role is null then
    raise exception 'Rascunho não encontrado.' using errcode = 'P0002';
  end if;
  if v_role not in ('admin', 'editor') then
    raise exception 'Seu papel neste workspace não permite mudar este rascunho.' using errcode = '42501';
  end if;

  if v_status = p_status then
    return false;
  end if;
  if (p_status = 'accepted' and not (v_status = 'done' and (v_flow_id is not null or v_campaign is not null)))
     or (p_status = 'discarded' and v_status not in ('pending', 'failed', 'done')
         and not (v_status = 'running' and v_source = 'wa_launch')) then
    raise exception 'Este rascunho não pode mudar para esse estado.' using errcode = '22023';
  end if;
  update manywolf.ai_flow_drafts d
  set status = p_status, finished_at = coalesce(d.finished_at, now())
  where d.id = p_draft_id;
  -- B18: descartado com a campanha ainda em rascunho: ela é arquivada (a agendada ou em andamento fica)
  if p_status = 'discarded' and v_campaign is not null and exists (
       select 1 from manywolf.wa_group_campaigns c
       where c.id = v_campaign and c.workspace_id = v_workspace_id and c.status = 'draft' and c.archived_at is null) then
    perform manywolf.wa_group_campaign_archive(v_campaign);
  end if;
  return true;
end
$function$;

create or replace function manywolf.enqueue_ig_token_refresh()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_n int;
begin
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select a.workspace_id, 'ig_token_refresh', jsonb_build_object('ig_account_id', a.id),
    'ig_token_refresh:' || a.id::text || ':' || to_char(now() at time zone 'UTC', 'YYYY-MM-DD')
  from manywolf.ig_accounts a
  where a.status = 'connected'
    -- B42: a empresa arquivada também renova (só renova o token; nada é enviado)
    and a.token_expires_at <= now() + interval '10 days'
    and a.token_expires_at > now()
    and a.token_issued_at <= now() - interval '24 hours'
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$function$;

create or replace function manywolf.claim_jobs(p_kinds text[], p_limit integer DEFAULT 20, p_per_workspace integer DEFAULT 5)
 RETURNS SETOF manywolf.jobs
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  -- recupera presos sem esperar linhas travadas; esgotados viram dead. B10f: rascunho da IA preso vira dead em qualquer
  -- tentativa (a IA pode ter sido chamada; voltar para a fila chamaria de novo); a fail_orphan_ai_flow_drafts fecha o
  -- draft
  with presos as (
    select id
    from manywolf.jobs
    where status = 'running' and locked_at < now() - interval '10 minutes'
    for update skip locked
  )
  update manywolf.jobs j
  set status = case when j.attempts >= j.max_attempts or j.kind = 'ai_flow_draft' then 'dead' else 'pending' end,
      last_error = case when j.attempts >= j.max_attempts then 'tentativas esgotadas: worker não finalizou'
                        when j.kind = 'ai_flow_draft' then 'worker não finalizou: o rascunho da IA não é gerado de novo'
                        else j.last_error end,
      locked_at = null,
      claim_token = null,
      updated_at = now()
  from presos p
  where j.id = p.id;

  return query
  with travados as (
    select j.id, j.workspace_id, j.next_run_at
    from manywolf.jobs j
    where j.status = 'pending'
      and j.next_run_at <= now()
      and j.attempts < j.max_attempts
      and j.kind = any (p_kinds)
      -- B38: job de workspace arquivado não é pego (fica pending); só o processamento do webhook do WhatsApp
      -- (wa_process_event, só recebe) segue. B42: e a renovação do token do Instagram (ig_token_refresh, não envia)
      and (j.workspace_id is null or j.kind in ('wa_process_event', 'ig_token_refresh')
           or not exists (select 1 from manywolf.workspaces w where w.id = j.workspace_id and w.archived_at is not null))
    order by j.next_run_at, j.id
    limit p_limit * 5
    for update skip locked
  ),
  escolhidos as (
    select t.id
    from (
      select id, next_run_at,
             row_number() over (partition by workspace_id order by next_run_at, id) as rn
      from travados
    ) t
    where t.rn <= p_per_workspace
    order by t.next_run_at, t.id
    limit p_limit
  )
  update manywolf.jobs j
  set status = 'running', locked_at = now(), attempts = j.attempts + 1,
      claim_token = gen_random_uuid(), updated_at = now()
  from escolhidos e
  where j.id = e.id
  returning j.*;
end
$function$;

create or replace function manywolf.open_wa_link_by_name(p_slug text, p_name text, p_bot boolean)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_code text;
begin
  if p_bot is null then
    return null;
  end if;
  -- B42: nome com o formato do código antigo (10 letras e dígitos): o código primeiro
  if p_name ~ '^[A-Za-z0-9]{10}$' and exists (select 1 from manywolf.wa_tracked_links t where t.code = p_name) then
    return manywolf.open_wa_link(p_name, p_bot);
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
$function$;

create or replace function manywolf.public_name_free(p_kind text, p_workspace_id uuid, p_base text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_base text := coalesce(manywolf.public_name(p_base), 'link');
  v_try text := v_base;
  n int := 1;
begin
  -- B42: o nome com o formato de código antigo (10 ou 12 letras e dígitos) não é usado: vai com -2
  while manywolf.public_name_reserved(v_try) or exists (select 1 from manywolf.public_links l
                where l.kind = p_kind and l.workspace_id = p_workspace_id and l.name = v_try) loop
    n := n + 1;
    v_try := btrim(left(v_base, 40 - char_length(n::text) - 1), '-') || '-' || n;
  end loop;
  return v_try;
end
$function$;

create or replace function manywolf.public_link_rename(p_kind text, p_id uuid, p_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_cur manywolf.public_links%rowtype;
  v_ws uuid;
  v_base text := manywolf.public_name(p_name);
  v_alias manywolf.public_links%rowtype;
  v_new text;
  v_target text;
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
  -- B42: o formato do código antigo é reservado
  if manywolf.public_name_reserved(v_base) then
    raise exception 'Este nome tem o formato de um código de link. Use outro nome.'
      using errcode = '22023', hint = 'nome_reservado';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_public_links:' || p_kind || ':' || v_ws::text, 0));
  select * into v_cur from manywolf.public_links l where l.id = v_cur.id for update;
  if v_base <> v_cur.name then
    -- B42: no máximo 5 renomes por dia por link
    v_target := p_kind || ':' || coalesce(v_cur.rotation_id::text, v_cur.broadcast_id::text || ':' || v_cur.position);
    if (select count(*) from manywolf.public_name_changes c
        where c.target = v_target and c.created_at > now() - interval '24 hours') >= 5 then
      raise exception 'Limite de 5 trocas de nome por dia neste link. Tente de novo amanhã.'
        using errcode = '53400', hint = 'limite_trocas';
    end if;
    insert into manywolf.public_name_changes (workspace_id, target) values (v_ws, v_target);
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
$function$;

create or replace function manywolf.workspace_slug_set(p_workspace_id uuid, p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  -- B42: no máximo 3 trocas do endereço em 30 dias (o mesmo de agora não conta)
  if not exists (select 1 from manywolf.workspace_slugs s
                 where s.workspace_id = p_workspace_id and s.is_current and s.slug = v_new) then
    if (select count(*) from manywolf.public_name_changes c
        where c.target = 'slug:' || p_workspace_id::text and c.created_at > now() - interval '30 days') >= 3 then
      raise exception 'Limite de 3 trocas do endereço em 30 dias. Tente de novo mais tarde.'
        using errcode = '53400', hint = 'limite_trocas';
    end if;
    insert into manywolf.public_name_changes (workspace_id, target) values (p_workspace_id, 'slug:' || p_workspace_id::text);
  end if;
  update manywolf.workspace_slugs s set is_current = false
  where s.workspace_id = p_workspace_id and s.is_current and s.slug <> v_new;
  insert into manywolf.workspace_slugs (slug, workspace_id) values (v_new, p_workspace_id)
  on conflict (slug) do update set is_current = true;
  return jsonb_build_object('slug', v_new);
end
$function$;

create or replace function manywolf.public_link_paths(p_kind text, p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  elsif p_kind = 'r' then
    -- B42: o link do relatório pelo id do link; o código não fica guardado (só sai na criação): o caminho vem sem ele
    -- e a tela acrescenta #<código> quando tiver
    select k.workspace_id into v_ws from manywolf.wa_results_links k where k.id = p_id;
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Link não encontrado.' using errcode = 'P0002';
    end if;
    return coalesce((
      select jsonb_agg(jsonb_build_object('id', l.id, 'nome', l.name,
        'caminho', 'r/' || manywolf.workspace_slug(v_ws) || '/' || l.name, 'formato', 'r/<slug>/<nome>#<código>'))
      from manywolf.public_links l
      where l.kind = 'r' and l.results_link_id = p_id and l.workspace_id = v_ws and l.is_current), '[]'::jsonb);
  end if;
  raise exception 'Tipo de link inválido.' using errcode = '22023';
end
$function$;

create or replace function manywolf.wa_results_link_create(p_campaign_id uuid, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  -- B39: o caminho do link público (o código só sai aqui). B42: o código depois do # (não vai para servidor nenhum)
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires,
    'caminho', manywolf.public_results_path(v_id) || '#' || v_token);
end
$function$;

create or replace function manywolf.wa_client_report_create(p_workspace_id uuid, p_group_ids uuid[], p_campaign_ids uuid[], p_from date, p_to date, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  -- B39: o caminho do link público (o código só sai aqui). B42: o código depois do # (não vai para servidor nenhum)
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires,
    'caminho', manywolf.public_results_path(v_id) || '#' || v_token);
end
$function$;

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
  -- B39: o caminho do link público (o código só sai aqui). B42: o código depois do # (não vai para servidor nenhum)
  return jsonb_build_object('id', v_id, 'token', v_token, 'expires_at', v_expires,
    'caminho', manywolf.public_results_path(v_id) || '#' || v_token);
end
$function$;


-- k) grants das novas: a tela chama staff_block; as Edges (service_role) o acesso e os links; as internas sem grant
revoke execute on function manywolf.wolf_staff_user_ok(uuid), manywolf.staff_block(uuid, text),
  manywolf.ct_equal(text, text), manywolf.workspace_archived_guard(uuid, uuid),
  manywolf.actor_workspace_access(uuid, uuid), manywolf.public_link_guard(text, text), manywolf.public_link_miss(text),
  manywolf.public_name_reserved(text)
  from public, anon, authenticated;
grant execute on function manywolf.staff_block(uuid, text) to authenticated, service_role;
grant execute on function manywolf.actor_workspace_access(uuid, uuid), manywolf.public_link_guard(text, text),
  manywolf.public_link_miss(text) to service_role;

-- l) W087: limpeza dos cliques por IP e dos não encontrados (a cada 30 min, direto no banco)
select cron.schedule('mw-public-link-prune', '17,47 * * * *', $$
  delete from manywolf.public_link_hits h where h.bucket < now() - interval '1 hour';
  delete from manywolf.public_link_misses x where x.at < now() - interval '1 hour';
$$);

commit;
