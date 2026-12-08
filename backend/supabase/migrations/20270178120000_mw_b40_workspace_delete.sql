begin;

-- B40 · apagar cliente de vez (continuação da B38; pedido da dona, 23/11).
-- 1) workspace_delete_request(p_id, p_confirm_name) (authenticated): só equipe Wolf verificada (42501), só empresa
--    arquivada (22023), o nome digitado igual ao da empresa sem caixa e sem os espaços das pontas (22023). A empresa da
--    Wolf (com autorização de raiz reservada em email_domain_root_grants ou com domínio de envio numa raiz reservada,
--    wolfgestao.com e wolfaceleradora.com) nunca é apagada (22023). Não apaga nada na hora: marca
--    workspaces.delete_requested_at e põe a empresa na fila workspace_deletions. Pedido repetido devolve o mesmo
--    registro; o que falhou volta para a fila (nova rodada de 5 tentativas).
-- 2) A fila é a própria tabela de auditoria workspace_deletions: sem FK para o workspace nem para auth.users, sobrevive à
--    exclusão; guarda só o id e o nome da empresa, o id de quem pediu, as datas e o resultado de cada passo (contagens e
--    códigos de erro, nunca e-mail, telefone, nome de pessoa ou texto do provedor).
-- 3) A limpeza roda na Edge mw-workspace-purge (cron mw-workspace-purge a cada minuto, que só chama a Edge quando há
--    empresa na vez), um passo por vez e nesta ordem; passo feito fica 'ok' e não roda de novo:
--    a) whatsapp: logout e exclusão da instância na Evolution de cada número (Edge);
--    b) instagram: o que a disconnect_ig_account (B27) faz, sem os 30 dias: token fora do Vault na hora e conta
--       disconnected; do purge, o que a cascata não leva (os eventos do webhook da conta, também os da marca purged:)
--       (workspace_deletion_instagram);
--    c) email: o domínio no Resend (Edge); domínio numa raiz reservada é recusado e para tudo;
--    d) storage: os arquivos da empresa nos buckets mw-email-assets, mw-flow-assets, mw-group-pictures e
--       mw-contact-imports (Edge, pela API do Storage);
--    e) database: segredos do Vault que sobraram (Meta, fontes de vendas), eventos do webhook da Evolution e das vendas
--       da empresa, a fila de limpeza das importações e, por fim, a linha do workspace com tudo em cascata
--       (workspace_deletion_finish, que recusa se algum passo antes não estiver 'ok').
--    Falha transitória volta para a fila (1, 4, 9 e 16 min); na 5ª tentativa, ou em falha que não é transitória, fica
--    'failed', a equipe é avisada (e-mail a quem pediu e o estado na tela) e o banco não é apagado.
-- 4) Marcada, a empresa some de workspaces_list (das arquivadas também), não volta por workspace_restore nem muda de
--    nome por workspace_rename (22023). workspace_deletions_list (equipe Wolf) mostra as que estão "apagando" ou que
--    "falhou".
-- As 3 funções da B38 (workspaces_list, workspace_restore, workspace_rename): create or replace com o corpo de hoje e só
-- os trechos "B40"; mesma assinatura, atributos e grants.

-- a) guarda: a B40 já no banco recusa; a B38 no banco; as 3 funções numa versão, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if to_regclass('manywolf.workspace_deletions') is not null
     or exists (select 1 from cron.job c
                where c.jobname = 'mw-workspace-purge' or c.command ilike '%/functions/v1/mw-workspace-purge%') then
    raise exception 'A B40 já está no banco; nada foi aplicado.';
  end if;
  if to_regclass('manywolf.wolf_staff') is null then
    raise exception 'A B38 (20270176120000) não está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('workspaces_list', '22956e9d0a3329c973418ac19658b32b'),
      ('workspace_restore', '4575951fcc872fb2ced63fd544267381'),
      ('workspace_rename', 'fd8acf83c95a0c3a4bf1d6492446e400') loop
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

-- b) a marca no workspace: só a arquivada é marcada
alter table manywolf.workspaces
  add column delete_requested_at timestamptz,
  add constraint workspaces_delete_requested_check check (delete_requested_at is null or archived_at is not null);

-- c) fila e auditoria (sem FK: sobrevive à exclusão do workspace e de quem pediu)
create table manywolf.workspace_deletions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  workspace_name text not null,
  requested_by uuid not null,
  requested_at timestamptz not null default now(),
  requests int not null default 1,
  status text not null default 'pending',
  steps jsonb not null default '{}'::jsonb,
  attempts int not null default 0,
  next_run_at timestamptz not null default now(),
  claim_token uuid,
  locked_at timestamptz,
  last_error text,
  notified_at timestamptz,
  finished_at timestamptz,
  updated_at timestamptz not null default now(),
  constraint workspace_deletions_workspace_key unique (workspace_id),
  constraint workspace_deletions_status_check check (status in ('pending', 'running', 'failed', 'done')),
  constraint workspace_deletions_steps_check check (jsonb_typeof(steps) = 'object'),
  constraint workspace_deletions_attempts_check check (attempts between 0 and 5),
  constraint workspace_deletions_error_check check (last_error is null or last_error ~ '^[a-z0-9_]{1,40}$'),
  constraint workspace_deletions_done_check check ((status = 'done') = (finished_at is not null)),
  constraint workspace_deletions_lock_check check ((status = 'running') = (claim_token is not null and locked_at is not null))
);
create index workspace_deletions_due_idx on manywolf.workspace_deletions (next_run_at)
  where status in ('pending', 'running');

alter table manywolf.workspace_deletions enable row level security;
revoke all on manywolf.workspace_deletions from public, anon, authenticated;
grant all on manywolf.workspace_deletions to service_role;

-- d) raiz reservada da Wolf: a raiz ou um subdomínio dela (o mesmo critério da email_domain_reserve, B23c)
create function manywolf.email_domain_reserved_name(p_name text)
returns boolean language sql immutable set search_path = ''
as $$
  select exists (select 1 from unnest(array['wolfgestao.com', 'wolfaceleradora.com']) r(root)
                 where lower(btrim(rtrim(btrim(coalesce(p_name, '')), '.'))) = r.root
                    or lower(btrim(rtrim(btrim(coalesce(p_name, '')), '.'))) like '%.' || r.root)
$$;

-- a empresa da Wolf: autorizada a uma raiz reservada ou com domínio de envio numa delas
create function manywolf.workspace_delete_protected(p_workspace_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from manywolf.email_domain_root_grants g where g.workspace_id = p_workspace_id)
      or exists (select 1 from manywolf.email_domains d
                 where d.workspace_id = p_workspace_id and manywolf.email_domain_reserved_name(d.name))
$$;

-- e) as 3 funções da B38, com os trechos B40
create or replace function manywolf.workspaces_list(p_search text default null, p_archived boolean default false)
returns table (id uuid, name text, label text, archived_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_q text := nullif(btrim(coalesce(p_search, '')), '');
  v_arch boolean := coalesce(p_archived, false);
begin
  if char_length(v_q) > 100 then
    raise exception 'A busca aceita até 100 caracteres.' using errcode = '22023';
  end if;
  -- B40: a marcada para apagar não aparece (nem nas arquivadas); ela vem pela workspace_deletions_list
  if manywolf.is_wolf_staff() then
    return query
    select w.id, w.name, case when w.created_by = auth.uid() then 'DONO' else 'EQUIPE WOLF' end, w.archived_at
    from manywolf.workspaces w
    where (w.archived_at is not null) = v_arch and w.delete_requested_at is null
      and (v_q is null or strpos(manywolf.search_fold(w.name), manywolf.search_fold(v_q)) > 0)
    order by manywolf.search_fold(w.name), w.id;
    return;
  end if;
  -- membro comum: só os workspaces dele, com o papel
  return query
  select w.id, w.name, m.role, w.archived_at
  from manywolf.memberships m
  join manywolf.workspaces w on w.id = m.workspace_id
  where m.user_id = auth.uid() and (w.archived_at is not null) = v_arch and w.delete_requested_at is null
    and (v_q is null or strpos(manywolf.search_fold(w.name), manywolf.search_fold(v_q)) > 0)
  order by manywolf.search_fold(w.name), w.id;
end
$$;

create or replace function manywolf.workspace_restore(p_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_ws manywolf.workspaces;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = p_id for update;
  if not found then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;
  -- B40: marcada para apagar não volta
  if v_ws.delete_requested_at is not null then
    raise exception 'Esta empresa está sendo apagada e não pode ser restaurada.' using errcode = '22023';
  end if;
  if v_ws.archived_at is null then
    return jsonb_build_object('id', p_id, 'name', v_ws.name);
  end if;
  if manywolf.workspace_name_taken(v_ws.name, p_id) then
    raise exception 'Já existe uma empresa ativa com esse nome. Renomeie esta antes de restaurar.' using errcode = '23505';
  end if;
  update manywolf.workspaces w set archived_at = null where w.id = p_id;
  insert into manywolf.workspace_access_log (workspace_id, user_id, action) values (p_id, auth.uid(), 'restore');
  return jsonb_build_object('id', p_id, 'name', v_ws.name);
end
$$;

create or replace function manywolf.workspace_rename(p_id uuid, p_name text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_ws manywolf.workspaces;
  v_name text;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  v_name := manywolf.workspace_name_check(p_name);
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = p_id for update;
  if not found then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;
  -- B40: o nome da marcada para apagar fica como foi pedido (é o que vai para a auditoria)
  if v_ws.delete_requested_at is not null then
    raise exception 'Esta empresa está sendo apagada.' using errcode = '22023';
  end if;
  if v_ws.name = v_name then
    return jsonb_build_object('id', v_ws.id, 'name', v_ws.name);
  end if;
  -- o nome só não repete entre os ativos; a arquivada confere ao restaurar
  if v_ws.archived_at is null and manywolf.workspace_name_taken(v_name, p_id) then
    raise exception 'Já existe uma empresa ativa com esse nome.' using errcode = '23505';
  end if;
  update manywolf.workspaces w set name = v_name where w.id = p_id;
  insert into manywolf.workspace_access_log (workspace_id, user_id, action) values (p_id, auth.uid(), 'rename');
  return jsonb_build_object('id', p_id, 'name', v_name);
end
$$;

-- f) o pedido (a tela): marca e põe na fila; nada é apagado aqui
create function manywolf.workspace_delete_request(p_id uuid, p_confirm_name text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_ws manywolf.workspaces;
  v_d manywolf.workspace_deletions;
  v_at timestamptz := now();
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  -- a mesma trava de restaurar e renomear: nenhum dos dois corre junto com o pedido
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = p_id for update;
  if not found then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;
  if v_ws.archived_at is null then
    raise exception 'Arquive a empresa antes de apagar.' using errcode = '22023';
  end if;
  if p_confirm_name is null or lower(btrim(p_confirm_name)) <> lower(btrim(v_ws.name)) then
    raise exception 'Digite o nome da empresa para confirmar.' using errcode = '22023';
  end if;
  if manywolf.workspace_delete_protected(p_id) then
    raise exception 'Esta empresa é da Wolf e não pode ser apagada.' using errcode = '22023';
  end if;

  select * into v_d from manywolf.workspace_deletions d where d.workspace_id = p_id for update;
  if not found then
    insert into manywolf.workspace_deletions (workspace_id, workspace_name, requested_by, requested_at)
    values (p_id, v_ws.name, auth.uid(), v_at)
    returning * into v_d;
  elsif v_d.status = 'failed' then
    -- o que falhou volta para a fila: os passos 'ok' ficam e não rodam de novo; nova rodada de 5 tentativas
    update manywolf.workspace_deletions d
    set status = 'pending', attempts = 0, next_run_at = v_at, last_error = null, notified_at = null,
        requests = d.requests + 1, updated_at = v_at
    where d.id = v_d.id
    returning * into v_d;
  end if;
  if v_ws.delete_requested_at is null then
    update manywolf.workspaces w set delete_requested_at = v_at where w.id = p_id;
  end if;
  return jsonb_build_object('id', v_d.id, 'workspace_id', p_id, 'name', v_d.workspace_name, 'status', 'apagando',
    'requested_at', v_d.requested_at);
end
$$;

-- g) o estado na tela: as que estão sendo apagadas e as que falharam (a concluída some)
create function manywolf.workspace_deletions_list()
returns table (id uuid, workspace_id uuid, name text, status text, failed_step text, requested_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  return query
  select d.id, d.workspace_id, d.workspace_name,
    case when d.status = 'failed' then 'falhou' else 'apagando' end,
    case when d.status = 'failed' then
      (select k.key from jsonb_each(d.steps) k where k.value ->> 'status' = 'failed' order by k.key limit 1)
    end,
    d.requested_at
  from manywolf.workspace_deletions d
  where d.status in ('pending', 'running', 'failed')
  order by d.requested_at desc, d.id;
end
$$;

-- h) o worker (só service_role, pela mw-workspace-purge)
-- a vez de uma empresa: pendente vencida, ou em execução com a trava de mais de 10 min (Edge que caiu). Na 5ª
-- tentativa já gasta, fica 'failed' (timeout) e volta { kind: 'notify' } para a Edge avisar. Senão, { kind: 'run' } com o
-- que a Edge precisa: números (instância mw-), domínios, arquivos e prefixos dos buckets
create function manywolf.workspace_deletion_claim()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_ws uuid;
  v_token uuid := gen_random_uuid();
begin
  select * into v_d from manywolf.workspace_deletions d
  where (d.status = 'pending' and d.next_run_at <= now())
     or (d.status = 'running' and d.locked_at < now() - interval '10 minutes')
  order by d.next_run_at, d.id
  limit 1
  for update skip locked;
  if not found then
    return null;
  end if;
  v_ws := v_d.workspace_id;

  if v_d.attempts >= 5 then
    update manywolf.workspace_deletions d
    set status = 'failed', claim_token = null, locked_at = null, last_error = 'timeout', notified_at = now(),
        updated_at = now()
    where d.id = v_d.id;
    return manywolf.workspace_deletion_notice(v_d.id) || jsonb_build_object('kind', 'notify');
  end if;

  -- a empresa já não existe (apagada no passo e e a marca de concluída perdida): conclui
  if not exists (select 1 from manywolf.workspaces w where w.id = v_ws) then
    update manywolf.workspace_deletions d
    set status = 'done', claim_token = null, locked_at = null, finished_at = coalesce(d.finished_at, now()),
        steps = d.steps || jsonb_build_object('database', coalesce(d.steps -> 'database',
          jsonb_build_object('status', 'ok', 'at', now()))),
        updated_at = now()
    where d.id = v_d.id;
    return jsonb_build_object('kind', 'done', 'id', v_d.id);
  end if;

  update manywolf.workspace_deletions d
  set status = 'running', claim_token = v_token, locked_at = now(), attempts = d.attempts + 1, updated_at = now()
  where d.id = v_d.id;

  return jsonb_build_object(
    'kind', 'run',
    'id', v_d.id,
    'token', v_token,
    'workspace_id', v_ws,
    'attempt', v_d.attempts + 1,
    'steps', v_d.steps,
    'protected', manywolf.workspace_delete_protected(v_ws),
    'whatsapp', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'instance', a.evolution_instance)
                                           order by a.created_at, a.id)
                          from manywolf.wa_accounts a
                          where a.workspace_id = v_ws and a.evolution_instance like 'mw-%'
                            and a.evolution_deleted_at is null), '[]'::jsonb),
    'domains', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
                                            'resend_domain_id', d.resend_domain_id) order by d.created_at, d.id)
                         from manywolf.email_domains d where d.workspace_id = v_ws), '[]'::jsonb),
    -- arquivo citado também por outro workspace fica (a mesma foto de grupo nos dois, por exemplo)
    'files', jsonb_build_array(
      jsonb_build_object('bucket', 'mw-email-assets', 'paths', coalesce((
        select jsonb_agg(distinct e.path) from manywolf.email_assets e
        where e.workspace_id = v_ws
          and not exists (select 1 from manywolf.email_assets o where o.path = e.path and o.workspace_id <> v_ws)),
        '[]'::jsonb)),
      jsonb_build_object('bucket', 'mw-flow-assets', 'paths', coalesce((
        select jsonb_agg(distinct f.path) from manywolf.flow_assets f where f.workspace_id = v_ws), '[]'::jsonb)),
      jsonb_build_object('bucket', 'mw-group-pictures', 'paths', coalesce((
        select jsonb_agg(distinct g.picture_path) from manywolf.wa_groups g
        where g.workspace_id = v_ws and g.picture_path is not null
          and not exists (select 1 from manywolf.wa_groups o
                          where o.picture_path = g.picture_path and o.workspace_id <> v_ws)), '[]'::jsonb)),
      jsonb_build_object('bucket', 'mw-contact-imports', 'paths', coalesce((
        select jsonb_agg(v_ws::text || '/' || i.id::text || '/source.csv') from manywolf.contact_imports i
        where i.workspace_id = v_ws), '[]'::jsonb))),
    -- o que sobrou sem linha no banco: tudo debaixo de <workspace>/ nos 2 buckets com o workspace no caminho
    'prefixes', jsonb_build_array(
      jsonb_build_object('bucket', 'mw-flow-assets', 'prefix', v_ws::text || '/'),
      jsonb_build_object('bucket', 'mw-contact-imports', 'prefix', v_ws::text || '/')));
end
$$;

-- o aviso de falha: nome da empresa, passo, código e o e-mail de hoje de quem pediu (lido de auth.users na hora, só se
-- for @wolfgestao.com; nunca gravado)
create function manywolf.workspace_deletion_notice(p_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', d.id, 'name', d.workspace_name, 'error', d.last_error,
    'step', (select k.key from jsonb_each(d.steps) k where k.value ->> 'status' = 'failed' order by k.key limit 1),
    'email', (select lower(btrim(u.email)) from auth.users u
              where u.id = d.requested_by and manywolf.wolf_staff_email_ok(u.email)))
  from manywolf.workspace_deletions d where d.id = p_id
$$;

-- a trava é de quem pegou: token diferente ou já fora de execução = 'PT409'
create function manywolf.workspace_deletion_locked(p_id uuid, p_token uuid)
returns manywolf.workspace_deletions language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
begin
  select * into v_d from manywolf.workspace_deletions d where d.id = p_id for update;
  if not found or v_d.status <> 'running' or v_d.claim_token is distinct from p_token then
    raise exception 'workspace_deletion: a vez desta empresa não é mais desta execução' using errcode = 'PT409';
  end if;
  return v_d;
end
$$;

-- passo feito pela Edge (whatsapp, email, storage): 'ok' com as contagens
create function manywolf.workspace_deletion_step(p_id uuid, p_token uuid, p_step text, p_counts jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_counts jsonb := coalesce(p_counts, '{}'::jsonb);
begin
  if p_step is null or p_step not in ('whatsapp', 'email', 'storage') then
    raise exception 'workspace_deletion_step: passo inválido' using errcode = '22023';
  end if;
  if jsonb_typeof(v_counts) <> 'object' or exists (select 1 from jsonb_each(v_counts) e
                                                   where jsonb_typeof(e.value) <> 'number' or e.key !~ '^[a-z_]{1,30}$') then
    raise exception 'workspace_deletion_step: só contagens' using errcode = '22023';
  end if;
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  update manywolf.workspace_deletions d
  set steps = d.steps || jsonb_build_object(p_step, v_counts || jsonb_build_object('status', 'ok', 'at', now())),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', p_step, 'status', 'ok');
end
$$;

-- b) Instagram: como a disconnect_ig_account (sob os mesmos locks da save_ig_connection), sem os 30 dias: token fora do
-- Vault e conta disconnected; do purge, os eventos do webhook da conta (pelo id e pela marca purged:). Conversas,
-- comentários, runs, posts e contatos saem na cascata do passo e
create function manywolf.workspace_deletion_instagram(p_id uuid, p_token uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_acc record;
  v_accounts int := 0;
  v_tokens int := 0;
  v_events int := 0;
  v_n int;
  v_secret uuid;
begin
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  if (v_d.steps -> 'whatsapp' ->> 'status') is distinct from 'ok' then
    raise exception 'workspace_deletion_instagram: o WhatsApp ainda não saiu' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_ig_workspace_accounts:' || v_d.workspace_id::text, 0));
  for v_acc in
    select a.id, a.ig_user_id from manywolf.ig_accounts a where a.workspace_id = v_d.workspace_id order by a.id
  loop
    if v_acc.ig_user_id not like 'purged:%' then
      perform pg_advisory_xact_lock(hashtextextended('mw_ig_connection:' || v_acc.ig_user_id, 0));
    end if;
    select a.vault_secret_id into v_secret from manywolf.ig_accounts a where a.id = v_acc.id for update;
    if v_secret is not null then
      delete from vault.secrets v where v.id = v_secret;
      v_tokens := v_tokens + 1;
    end if;
    update manywolf.ig_accounts a
    set status = 'disconnected', disconnected_at = coalesce(a.disconnected_at, now()), vault_secret_id = null,
        token_expires_at = null, webhook_subscribed = false, updated_at = now()
    where a.id = v_acc.id;
    if v_acc.ig_user_id like 'purged:%' then
      with d as (delete from manywolf.webhook_events e
                 where e.provider = 'instagram' and md5(e.payload ->> 'entry_id') = split_part(v_acc.ig_user_id, ':', 2)
                 returning 1)
      select count(*) into v_n from d;
    else
      with d as (delete from manywolf.webhook_events e
                 where e.provider = 'instagram' and e.payload ->> 'entry_id' = v_acc.ig_user_id
                 returning 1)
      select count(*) into v_n from d;
    end if;
    v_events := v_events + v_n;
    v_accounts := v_accounts + 1;
  end loop;
  update manywolf.workspace_deletions d
  set steps = d.steps || jsonb_build_object('instagram', jsonb_build_object('status', 'ok', 'at', now(),
        'contas', v_accounts, 'tokens', v_tokens, 'eventos', v_events)),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', 'instagram', 'status', 'ok', 'contas', v_accounts, 'tokens', v_tokens,
    'eventos', v_events);
end
$$;

-- falha de um passo: transitória volta para a fila (1, 4, 9 e 16 min; 'prazo' = a execução acabou o tempo, volta já e
-- não gasta tentativa); na 5ª tentativa, ou não transitória, 'failed' e volta notify com o aviso. O banco não é apagado
create function manywolf.workspace_deletion_fail(p_id uuid, p_token uuid, p_step text, p_code text, p_transient boolean)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_code text := coalesce(p_code, 'desconhecido');
begin
  if p_step is null or p_step not in ('whatsapp', 'instagram', 'email', 'storage', 'database') then
    raise exception 'workspace_deletion_fail: passo inválido' using errcode = '22023';
  end if;
  if v_code !~ '^[a-z0-9_]{1,40}$' then
    v_code := 'desconhecido';
  end if;
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  if v_code = 'prazo' then
    update manywolf.workspace_deletions d
    set status = 'pending', claim_token = null, locked_at = null, attempts = greatest(d.attempts - 1, 0),
        next_run_at = now(), updated_at = now()
    where d.id = p_id;
    return jsonb_build_object('notify', false, 'status', 'pending');
  end if;
  if coalesce(p_transient, false) and v_d.attempts < 5 then
    update manywolf.workspace_deletions d
    set status = 'pending', claim_token = null, locked_at = null, last_error = v_code,
        next_run_at = now() + make_interval(mins => d.attempts * d.attempts),
        steps = d.steps || jsonb_build_object(p_step, jsonb_build_object('status', 'retry', 'at', now(),
          'erro', v_code)),
        updated_at = now()
    where d.id = p_id;
    return jsonb_build_object('notify', false, 'status', 'pending');
  end if;
  update manywolf.workspace_deletions d
  set status = 'failed', claim_token = null, locked_at = null, last_error = v_code, notified_at = now(),
      steps = d.steps || jsonb_build_object(p_step, jsonb_build_object('status', 'failed', 'at', now(), 'erro', v_code)),
      updated_at = now()
  where d.id = p_id;
  return manywolf.workspace_deletion_notice(p_id) || jsonb_build_object('notify', true, 'status', 'failed');
end
$$;

-- e) por fim, o banco: só com os 4 passos antes 'ok' e a empresa ainda arquivada, marcada e sem ser da Wolf
create function manywolf.workspace_deletion_finish(p_id uuid, p_token uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_d manywolf.workspace_deletions;
  v_ws manywolf.workspaces;
  v_out jsonb := '{}'::jsonb;
  v_n int;
begin
  v_d := manywolf.workspace_deletion_locked(p_id, p_token);
  if exists (select 1 from unnest(array['whatsapp', 'instagram', 'email', 'storage']) s(k)
             where (v_d.steps -> s.k ->> 'status') is distinct from 'ok') then
    raise exception 'workspace_deletion_finish: passo anterior sem ok' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  select * into v_ws from manywolf.workspaces w where w.id = v_d.workspace_id for update;
  if found then
    if v_ws.archived_at is null or v_ws.delete_requested_at is null then
      raise exception 'workspace_deletion_finish: a empresa não está marcada para apagar' using errcode = '22023';
    end if;
    if manywolf.workspace_delete_protected(v_ws.id) then
      raise exception 'workspace_deletion_finish: empresa da Wolf' using errcode = '42501';
    end if;

    -- segredos do Vault que a cascata não leva
    with d as (delete from vault.secrets s where s.id in (
                 select a.vault_secret_id from manywolf.ig_accounts a
                 where a.workspace_id = v_ws.id and a.vault_secret_id is not null
                 union all
                 select m.token_vault_id from manywolf.meta_capi_settings m
                 where m.workspace_id = v_ws.id and m.token_vault_id is not null
                 union all
                 select s.secret_vault_id from manywolf.sales_sources s
                 where s.workspace_id = v_ws.id and s.secret_vault_id is not null)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('segredos', v_n);
    -- eventos crus dos webhooks sem workspace_id: Evolution pela instância, vendas pela fonte
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'evolution'
                 and e.payload ->> 'instance' in (select a.evolution_instance from manywolf.wa_accounts a
                                                  where a.workspace_id = v_ws.id and a.evolution_instance is not null)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('eventos_whatsapp', v_n);
    with d as (delete from manywolf.webhook_events e
               where e.provider = 'sales'
                 and split_part(e.event_id, ':', 1) in (select s.id::text from manywolf.sales_sources s
                                                         where s.workspace_id = v_ws.id)
               returning 1)
    select count(*) into v_n from d;
    v_out := v_out || jsonb_build_object('eventos_vendas', v_n);
    delete from manywolf.contact_import_purge p where p.workspace_id = v_ws.id;
    -- os contatos antes (com os grupos, vendas e comentários ainda no banco, o SET NULL do contato nessas linhas não
    -- depende da ordem da cascata) e depois a empresa, com tudo em cascata
    delete from manywolf.contacts c where c.workspace_id = v_ws.id;
    delete from manywolf.workspaces w where w.id = v_ws.id;
    v_out := v_out || jsonb_build_object('workspace', 1);
  else
    v_out := v_out || jsonb_build_object('workspace', 0);
  end if;

  update manywolf.workspace_deletions d
  set status = 'done', claim_token = null, locked_at = null, last_error = null, finished_at = now(),
      steps = d.steps || jsonb_build_object('database', v_out || jsonb_build_object('status', 'ok', 'at', now())),
      updated_at = now()
  where d.id = p_id;
  return jsonb_build_object('step', 'database', 'status', 'ok') || v_out;
end
$$;

-- i) grants: a tela chama o pedido e a lista; o worker só como service_role
revoke execute on function manywolf.email_domain_reserved_name(text), manywolf.workspace_delete_protected(uuid),
  manywolf.workspace_delete_request(uuid, text), manywolf.workspace_deletions_list(),
  manywolf.workspace_deletion_claim(), manywolf.workspace_deletion_notice(uuid),
  manywolf.workspace_deletion_locked(uuid, uuid), manywolf.workspace_deletion_step(uuid, uuid, text, jsonb),
  manywolf.workspace_deletion_instagram(uuid, uuid), manywolf.workspace_deletion_fail(uuid, uuid, text, text, boolean),
  manywolf.workspace_deletion_finish(uuid, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.workspace_delete_request(uuid, text), manywolf.workspace_deletions_list()
  to authenticated, service_role;
grant execute on function manywolf.workspace_deletion_claim(), manywolf.workspace_deletion_step(uuid, uuid, text, jsonb),
  manywolf.workspace_deletion_instagram(uuid, uuid), manywolf.workspace_deletion_fail(uuid, uuid, text, text, boolean),
  manywolf.workspace_deletion_finish(uuid, uuid)
  to service_role;

-- j) cron: a cada minuto, só chama a Edge quando há empresa na vez (segredo do Vault no header, timeout de 55 s)
select cron.schedule('mw-workspace-purge', '* * * * *', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-workspace-purge',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
  where exists (select 1 from manywolf.workspace_deletions d
                where (d.status = 'pending' and d.next_run_at <= now())
                   or (d.status = 'running' and d.locked_at < now() - interval '10 minutes'))
$$);

commit;
