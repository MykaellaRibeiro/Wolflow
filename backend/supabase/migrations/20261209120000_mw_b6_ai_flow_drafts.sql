begin;

-- B6 (docs/06-PLANO.md): rascunho de fluxo por IA a partir de um post do Instagram ou de um roteiro colado. Tabela
-- ai_flow_drafts (docs/05-BACKEND.md › Novo na v1), leitura por membro, escrita só pelas RPCs abaixo e pela Edge
-- mw-flow-ai (service_role). O pedido grava o draft pending e o job ai_flow_draft na mesma transação; a mw-flow-ai pega
-- o job pela claim_jobs (cron mw-flow-ai, 10 s) ou pela claim_ai_flow_draft (chamada direta do front, só aquele draft),
-- chama a IA, valida o grafo com o validador do mw-flow-save e cria o fluxo em rascunho pela create_ai_draft_flow.
-- Nenhuma RPC daqui publica: o fluxo nasce em draft, sem versão; publicar continua só pela mw-flow-publish.
-- Nada existente muda: claim_jobs, finish_job e a tabela jobs ficam como estão.

-- guarda: nada da B6 existe ainda (o 2º apply é recusado sem mudar nada)
do $$
begin
  if to_regclass('manywolf.ai_flow_drafts') is not null
     or exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname in ('request_ai_flow_draft', 'set_ai_flow_draft_status',
         'claim_ai_flow_draft', 'create_ai_draft_flow'))
     or exists (select 1 from cron.job c where c.jobname = 'mw-flow-ai' or c.command ilike '%/functions/v1/mw-flow-ai%') then
    raise exception 'A B6 já foi aplicada (ai_flow_drafts, RPCs ou cron mw-flow-ai); nada foi aplicado.';
  end if;
end
$$;

create table manywolf.ai_flow_drafts (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  source_type text not null,
  media_id text,
  source_text text,
  flow_id uuid references manywolf.flows(id) on delete set null,
  status text not null default 'pending',
  error_message text,
  tokens_in integer,
  tokens_out integer,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  constraint ai_flow_drafts_source_type_check check (source_type in ('post', 'roteiro')),
  constraint ai_flow_drafts_status_check
    check (status in ('pending', 'running', 'done', 'failed', 'discarded', 'accepted')),
  -- post: só o media_id (a legenda vem da ig_media); roteiro: só o texto, de 1 a 8.000 caracteres
  constraint ai_flow_drafts_source_check check (
    (source_type = 'post' and media_id is not null and source_text is null)
    or (source_type = 'roteiro' and media_id is null and source_text is not null
        and char_length(source_text) between 1 and 8000)
  ),
  constraint ai_flow_drafts_error_message_check check (error_message is null or char_length(error_message) <= 200),
  constraint ai_flow_drafts_tokens_check check (coalesce(tokens_in, 0) >= 0 and coalesce(tokens_out, 0) >= 0)
);
create index ai_flow_drafts_workspace_idx on manywolf.ai_flow_drafts (workspace_id, created_at desc);
create index ai_flow_drafts_flow_idx on manywolf.ai_flow_drafts (flow_id) where flow_id is not null;
create index ai_flow_drafts_created_by_idx on manywolf.ai_flow_drafts (created_by);

alter table manywolf.ai_flow_drafts enable row level security;
create policy ai_flow_drafts_select_member on manywolf.ai_flow_drafts for select to authenticated
  using (workspace_id in (select manywolf.current_workspace_ids()));
grant select on manywolf.ai_flow_drafts to authenticated;
grant all on manywolf.ai_flow_drafts to service_role;

-- a) pedido (admin e editor): o draft pending e o job ai_flow_draft na mesma transação. Workspace de que não é membro:
-- P0002; agent e viewer: 42501; origem inválida (tipo, post sem media_id, post de outro workspace, roteiro vazio ou
-- acima de 8.000): 22023 ou P0002 para o post que não existe no workspace
create function manywolf.request_ai_flow_draft(p_workspace_id uuid, p_source_type text, p_media_id text,
  p_source_text text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text;
  v_text text;
  v_id uuid;
begin
  select m.role into v_role
  from manywolf.memberships m
  where m.workspace_id = p_workspace_id and m.user_id = auth.uid();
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

  insert into manywolf.ai_flow_drafts (workspace_id, source_type, media_id, source_text, created_by)
  values (p_workspace_id, p_source_type, case when p_source_type = 'post' then p_media_id end, v_text, auth.uid())
  returning id into v_id;

  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'ai_flow_draft', jsonb_build_object('draft_id', v_id), 'ai_flow_draft:' || v_id);
  return v_id;
end
$$;

-- b) aceitar ou descartar (admin e editor): accepted só do done (com fluxo); discarded do pending, failed ou done. Já
-- no estado pedido: false, sem mudar nada; qualquer outra transição: 22023
create function manywolf.set_ai_flow_draft_status(p_draft_id uuid, p_status text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_flow_id uuid;
  v_role text;
begin
  if p_status is null or p_status not in ('accepted', 'discarded') then
    raise exception 'Use accepted ou discarded.' using errcode = '22023';
  end if;
  select d.workspace_id, d.status, d.flow_id into v_workspace_id, v_status, v_flow_id
  from manywolf.ai_flow_drafts d
  where d.id = p_draft_id
  for update;
  if found then
    select m.role into v_role
    from manywolf.memberships m
    where m.workspace_id = v_workspace_id and m.user_id = auth.uid();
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
  if (p_status = 'accepted' and not (v_status = 'done' and v_flow_id is not null))
     or (p_status = 'discarded' and v_status not in ('pending', 'failed', 'done')) then
    raise exception 'Este rascunho não pode mudar para esse estado.' using errcode = '22023';
  end if;
  update manywolf.ai_flow_drafts d
  set status = p_status, finished_at = coalesce(d.finished_at, now())
  where d.id = p_draft_id;
  return true;
end
$$;

-- c) só service_role (chamada direta do front, depois de a Edge conferir o JWT e o papel): pega o job pending e
-- vencido DAQUELE draft, como a claim_jobs pega (attempts + 1, claim_token novo, running); sem job pegável, nada
create function manywolf.claim_ai_flow_draft(p_draft_id uuid)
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
    where j.dedupe_key = 'ai_flow_draft:' || p_draft_id::text
      and j.kind = 'ai_flow_draft'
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

-- d) só service_role: com o job do draft em running e o claim_token dele, cria o fluxo em RASCUNHO (status draft, sem
-- versão, created_by do draft) com o grafo já validado pela Edge e liga o flow_id, numa transação. Draft que já tem
-- fluxo devolve o mesmo id (repetir não cria 2 fluxos). Não publica.
create function manywolf.create_ai_draft_flow(p_draft_id uuid, p_job_id bigint, p_claim_token uuid, p_name text,
  p_graph jsonb, p_tokens_in integer, p_tokens_out integer)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_flow_id uuid;
  v_created_by uuid;
  v_name text := btrim(coalesce(p_name, ''));
begin
  if not exists (
    select 1 from manywolf.jobs j
    where j.id = p_job_id and j.status = 'running' and j.claim_token = p_claim_token
      and j.kind = 'ai_flow_draft' and j.dedupe_key = 'ai_flow_draft:' || p_draft_id::text
  ) then
    raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
  end if;

  select d.workspace_id, d.status, d.flow_id, d.created_by into v_workspace_id, v_status, v_flow_id, v_created_by
  from manywolf.ai_flow_drafts d
  where d.id = p_draft_id
  for update;
  if not found then
    raise exception 'Rascunho não encontrado.' using errcode = 'P0002';
  end if;
  if v_flow_id is not null then
    return v_flow_id;
  end if;
  if v_status <> 'running' then
    raise exception 'O rascunho não está em geração.' using errcode = '22023';
  end if;
  if char_length(v_name) not between 1 and 120 then
    raise exception 'O nome do fluxo precisa ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_graph) is distinct from 'object' then
    raise exception 'Grafo inválido.' using errcode = '22023';
  end if;
  if coalesce(p_tokens_in, 0) < 0 or coalesce(p_tokens_out, 0) < 0 then
    raise exception 'Consumo inválido.' using errcode = '22023';
  end if;

  insert into manywolf.flows (workspace_id, name, created_by, draft_graph)
  values (v_workspace_id, v_name, v_created_by, p_graph)
  returning id into v_flow_id;

  update manywolf.ai_flow_drafts d
  set flow_id = v_flow_id, status = 'done', error_message = null, tokens_in = p_tokens_in,
      tokens_out = p_tokens_out, finished_at = now()
  where d.id = p_draft_id;
  return v_flow_id;
end
$$;

revoke execute on function manywolf.request_ai_flow_draft(uuid, text, text, text) from public, anon;
revoke execute on function manywolf.set_ai_flow_draft_status(uuid, text) from public, anon;
revoke execute on function manywolf.claim_ai_flow_draft(uuid) from public, anon, authenticated;
revoke execute on function manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)
  from public, anon, authenticated;
grant execute on function manywolf.request_ai_flow_draft(uuid, text, text, text) to authenticated;
grant execute on function manywolf.set_ai_flow_draft_status(uuid, text) to authenticated;
grant execute on function manywolf.claim_ai_flow_draft(uuid) to service_role;
grant execute on function manywolf.create_ai_draft_flow(uuid, bigint, uuid, text, jsonb, integer, integer)
  to service_role;

-- cron mw-flow-ai a cada 10 s: o segredo do Vault no header, nunca literal (o mesmo mw_cron_secret dos outros crons)
select cron.schedule('mw-flow-ai', '10 seconds', $$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-flow-ai',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000)
$$);

commit;
