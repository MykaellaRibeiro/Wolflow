begin;

-- B4: importação do Figma por link (06-PLANO B4; 01-PRD R11; 02-TRD; 03-FLUXO §9; 05-BACKEND). O usuário cola o link
-- de um frame; a leitura usa o token da Wolf (MW_FIGMA_TOKEN, só na Edge). Padrão da B6: pedido e job na mesma
-- transação, Edge mw-email-figma pela fila (cron de 10 s e chamada direta do front), finalização que não duplica.
-- 1) email_template_imports: pedido por link, status pending → running → done | failed, template_id (some se o
--    modelo for apagado), fallback_layers (camadas que viraram imagem), error_message (lista fechada da Edge). O membro
--    lê; ninguém grava direto (só as RPCs e a Edge com service_role).
-- 2) request_figma_import(p_workspace_id, p_figma_url) (authenticated): P0002 "Workspace não encontrado." → 42501
--    "Só admin e editor podem editar modelos de e-mail." → 22023 "Link do Figma inválido. Copie o link do frame." (só
--    https://figma.com ou www.figma.com, /design/ ou /file/, chave de 10 a 128 letras e dígitos, node-id com - : ou
--    %3A, sem espaço, até 2.048) → 53400 (20 pedidos por hora por workspace, sob lock); grava o pedido e o job
--    figma_import (dedupe figma_import:<id>) juntos.
-- 3) claim_figma_import(p_import_id) (service_role): o job pending e vencido DAQUELE pedido, como a claim_jobs pega.
-- 4) finish_figma_import(...) (service_role): só com o job dono (running, claim_token, kind e dedupe); pedido que já tem
--    modelo devolve o mesmo id; senão salva pelo email_template_save (blocks, ator = quem pediu) e marca done na mesma
--    transação.
-- 5) fail_orphan_figma_imports() (service_role): pedido pending ou running com o job dead, ou sem job, vira failed
--    com o texto genérico.
-- 6) cron mw-email-figma a cada 10 s, com o segredo do Vault (a Edge é publicada ANTES deste apply).
-- Nenhuma função existente muda (o email_template_save é só chamado).

-- a) guarda: nada da B4 existe; email_template_save da B5.3b (uma versão, md5 do prosrc com CRLF em LF); segredo do cron
do $$
begin
  if to_regclass('manywolf.email_template_imports') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('request_figma_import', 'claim_figma_import', 'finish_figma_import',
                                    'fail_orphan_figma_imports'))
     or exists (select 1 from cron.job c
                where c.jobname = 'mw-email-figma' or c.command like '%/functions/v1/mw-email-figma%') then
    raise exception 'A B4 já está (em parte) no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_template_save') <> 1
     or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_template_save'
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'af3c4cd308eadd62f72aa1bd2023b2d4') then
    raise exception 'O email_template_save do banco não é o da B5.3b (20261018120000); nada foi aplicado.';
  end if;
  if not exists (select 1 from vault.secrets s where s.name = 'mw_cron_secret') then
    raise exception 'Segredo mw_cron_secret ausente no Vault; nada foi aplicado.';
  end if;
end
$$;

-- b) pedidos de importação
create table manywolf.email_template_imports (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  figma_url text not null,
  file_key text not null,
  node_id text not null,
  status text not null default 'pending',
  template_id uuid,
  fallback_layers jsonb not null default '[]'::jsonb,
  error_message text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  constraint email_template_imports_template_fkey foreign key (template_id, workspace_id)
    references manywolf.email_templates (id, workspace_id) on delete set null (template_id),
  constraint email_template_imports_status_check check (status in ('pending', 'running', 'done', 'failed')),
  constraint email_template_imports_url_check check (char_length(figma_url) between 1 and 2048),
  constraint email_template_imports_key_check check (file_key ~ '^[A-Za-z0-9]{10,128}$'),
  constraint email_template_imports_node_check check (node_id ~ '^[0-9]{1,12}:[0-9]{1,12}$'),
  constraint email_template_imports_fallback_check check (jsonb_typeof(fallback_layers) = 'array'
    and jsonb_array_length(fallback_layers) <= 200 and octet_length(fallback_layers::text) <= 65536),
  constraint email_template_imports_error_check check (error_message is null or char_length(error_message) <= 200),
  constraint email_template_imports_finished_check check ((status in ('done', 'failed')) = (finished_at is not null))
);
create index email_template_imports_workspace_idx on manywolf.email_template_imports (workspace_id, created_at desc);
create index email_template_imports_open_idx on manywolf.email_template_imports (id) where status in ('pending', 'running');
alter table manywolf.email_template_imports enable row level security;
create policy email_template_imports_select_member on manywolf.email_template_imports for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
revoke all on table manywolf.email_template_imports from public, anon, authenticated;
grant select on table manywolf.email_template_imports to authenticated;
grant all on table manywolf.email_template_imports to service_role;

-- c) pedido: confere, grava o pedido e o job juntos e devolve o id
create function manywolf.request_figma_import(p_workspace_id uuid, p_figma_url text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_m text[];
  v_id uuid;
  v_n int;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem editar modelos de e-mail.' using errcode = '42501';
  end if;
  -- só o link de um frame do Figma: https, figma.com ou www.figma.com, /design/ ou /file/, chave, node-id; nada mais é
  -- buscado (a Edge chama só a API do Figma com a chave e o nó daqui)
  if p_figma_url is null or char_length(p_figma_url) not between 1 and 2048 or p_figma_url ~ '\s' then
    raise exception 'Link do Figma inválido. Copie o link do frame.' using errcode = '22023';
  end if;
  v_m := regexp_match(p_figma_url,
    '^https://(www\.)?figma\.com/(design|file)/([A-Za-z0-9]{10,128})(/[^?#]*)?\?([^#]*&)?node-id=([0-9]{1,12})(-|:|%3A|%3a)([0-9]{1,12})(&[^#]*)?(#.*)?$');
  if v_m is null then
    raise exception 'Link do Figma inválido. Copie o link do frame.' using errcode = '22023';
  end if;

  -- teto por workspace, em série
  perform pg_advisory_xact_lock(hashtextextended('mw_figma_import:' || p_workspace_id::text, 0));
  select count(*) into v_n from manywolf.email_template_imports i
  where i.workspace_id = p_workspace_id and i.created_at > now() - interval '1 hour';
  if v_n >= 20 then
    raise exception 'Muitas importações nesta hora. Tente de novo mais tarde.' using errcode = '53400';
  end if;

  insert into manywolf.email_template_imports (workspace_id, figma_url, file_key, node_id, created_by)
  values (p_workspace_id, p_figma_url, v_m[3], v_m[6] || ':' || v_m[8], auth.uid())
  returning id into v_id;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'figma_import', jsonb_build_object('import_id', v_id), 'figma_import:' || v_id::text);
  return v_id;
end
$$;

-- d) chamada direta do front (depois de a Edge conferir o JWT e o papel): pega o job pending e vencido DAQUELE pedido,
-- como a claim_jobs pega (attempts + 1, claim_token novo, running); sem job pegável, nada
create function manywolf.claim_figma_import(p_import_id uuid)
returns setof manywolf.jobs
language plpgsql
security definer
set search_path = ''
as $$
begin
  return query
  with alvo as (
    select j.id
    from manywolf.jobs j
    where j.dedupe_key = 'figma_import:' || p_import_id::text
      and j.kind = 'figma_import'
      and j.status = 'pending'
      and j.next_run_at <= now()
      and j.attempts < j.max_attempts
    for update skip locked
  )
  update manywolf.jobs j
  set status = 'running', locked_at = now(), attempts = j.attempts + 1,
      claim_token = gen_random_uuid(), updated_at = now()
  from alvo a
  where j.id = a.id
  returning j.*;
end
$$;

-- e) só com o job dono: salva o modelo (blocks, ator = quem pediu) e marca done na mesma transação; repetir devolve o
-- mesmo modelo
create function manywolf.finish_figma_import(p_import_id uuid, p_job_id bigint, p_claim_token uuid, p_name text,
  p_source text, p_html text, p_text text, p_variables text[], p_fallback jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_imp manywolf.email_template_imports;
  v_saved record;
begin
  if not exists (
    select 1 from manywolf.jobs j
    where j.id = p_job_id and j.status = 'running' and j.claim_token = p_claim_token
      and j.kind = 'figma_import' and j.dedupe_key = 'figma_import:' || p_import_id::text
  ) then
    raise exception 'O job não é o dono desta importação.' using errcode = '42501';
  end if;
  select * into v_imp from manywolf.email_template_imports i where i.id = p_import_id for update;
  if not found then
    raise exception 'Importação não encontrada.' using errcode = 'P0002';
  end if;
  if v_imp.template_id is not null then
    return v_imp.template_id;
  end if;
  if v_imp.status <> 'running' then
    raise exception 'A importação não está em andamento.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_fallback) is distinct from 'array' then
    raise exception 'Camadas inválidas.' using errcode = '22023';
  end if;

  select * into v_saved from manywolf.email_template_save(v_imp.workspace_id, v_imp.created_by, null, null, p_name,
    'blocks', p_source, p_html, p_text, p_variables);
  if v_saved.status is distinct from 'created' or v_saved.id is null then
    raise exception 'O modelo importado não foi criado.' using errcode = '22023';
  end if;
  update manywolf.email_template_imports i
  set status = 'done', template_id = v_saved.id, fallback_layers = p_fallback, error_message = null, finished_at = now()
  where i.id = p_import_id;
  return v_saved.id;
end
$$;

-- f) pedido sem job vivo (dead ou sem job) vira failed com o texto genérico
create function manywolf.fail_orphan_figma_imports()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  update manywolf.email_template_imports i
  set status = 'failed', error_message = 'Não foi possível importar agora. Tente de novo em alguns minutos.',
      finished_at = now()
  where i.status in ('pending', 'running')
    and not exists (
      select 1 from manywolf.jobs j
      where j.dedupe_key = 'figma_import:' || i.id::text and j.kind = 'figma_import' and j.status <> 'dead'
    );
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

-- g) permissões
revoke execute on function manywolf.request_figma_import(uuid, text) from public, anon;
grant execute on function manywolf.request_figma_import(uuid, text) to authenticated;
revoke execute on function manywolf.claim_figma_import(uuid),
  manywolf.finish_figma_import(uuid, bigint, uuid, text, text, text, text, text[], jsonb),
  manywolf.fail_orphan_figma_imports()
  from public, anon, authenticated;
grant execute on function manywolf.claim_figma_import(uuid),
  manywolf.finish_figma_import(uuid, bigint, uuid, text, text, text, text, text[], jsonb),
  manywolf.fail_orphan_figma_imports()
  to service_role;

-- h) cron: a mw-email-figma a cada 10 s, com o segredo do Vault no header
select cron.schedule('mw-email-figma', '10 seconds', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-figma',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000)
$$);

commit;
