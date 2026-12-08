begin;

-- B18c-2: IA de lançamento do grupo VIP, parte 2 (levantamento de 05/11; decisões aceitas pela dona e pelo tech lead em
-- 05/11). A mw-flow-ai, depois da ficha (B18c-1), gera as mensagens fase a fase com o manual congelado no pedido,
-- confere as regras fixas no código, calcula os horários (a contagem ancorada na hora da live) e grava a campanha em
-- RASCUNHO. Nada é agendado nem enviado pela IA.
-- 1) ai_launch_manual (só service_role): o corpo e os parâmetros da versão do manual congelada no pedido (a tabela
--    segue sem grant para ninguém de fora).
-- 2) create_ai_wa_launch (só service_role): como a create_ai_wa_campaign da B18, para o rascunho wa_launch: o job
--    travado e conferido, o papel de hoje de quem pediu, a campanha pela wa_group_campaign_save_as com o número, os
--    grupos e o grupo automático do pedido (nunca do payload); cada mídia das etapas tem de estar nas mídias do pedido
--    (senão 22023 "Campanha fora do formato."; a save_as confere o arquivo e o tipo); rascunho done com a campanha e
--    os tokens; job done; tudo na mesma transação; repetir devolve a mesma campanha.
-- 3) set_ai_flow_draft_status: descartar também o rascunho wa_launch em geração (running: entre etapas, ou parado em
--    "ficha_pronta" pela parte 1); o job pendente dele fecha sem trabalho na próxima rodada (o rascunho não volta para
--    running). O resto igual à B18 (create or replace: mesma assinatura, atributos e grants).
-- Ordem no ar: este apply primeiro, depois o deploy da mw-flow-ai da B18c-2 (a da B18c-1 não chama as funções novas e
-- deixa o rascunho parado em "ficha_pronta"; a da B18c-2 precisa delas).
-- Guarda: a B18c-1 no banco, nada da B18c-2, a set_ai_flow_draft_status numa versão com o md5 (LF) de hoje.

-- a) guarda
do $$
begin
  if to_regclass('manywolf.wa_launch_manuals') is null then
    raise exception 'A B18c-1 ainda não está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('create_ai_wa_launch', 'ai_launch_manual')) then
    raise exception 'A B18c-2 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'set_ai_flow_draft_status') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'set_ai_flow_draft_status' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '2adc037db1ca27a83abb69be0d3a83c3') then
    raise exception 'set_ai_flow_draft_status diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) o manual congelado no pedido (só service_role)
create function manywolf.ai_launch_manual(p_manual_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  select jsonb_build_object('version', m.version, 'body', m.body, 'params', m.params) into v_out
  from manywolf.wa_launch_manuals m where m.id = p_manual_id;
  if v_out is null then
    raise exception 'Versão do manual não encontrada.' using errcode = 'P0002';
  end if;
  return v_out;
end
$$;

-- c) gravação (só service_role): o job dono e travado, o rascunho wa_launch, o papel de hoje de quem pediu, a campanha
-- pela save_as com o número, os grupos e o grupo automático do pedido; p_payload traz só o nome e as etapas
create function manywolf.create_ai_wa_launch(p_draft_id uuid, p_job_id bigint, p_claim_token uuid, p_payload jsonb,
  p_tokens_in int, p_tokens_out int)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job_status text;
  v_ws uuid;
  v_status text;
  v_source text;
  v_campaign uuid;
  v_created_by uuid;
  v_input jsonb;
  v_out jsonb;
  v_rows int;
begin
  select j.status into v_job_status
  from manywolf.jobs j
  where j.id = p_job_id and j.kind = 'ai_flow_draft' and j.dedupe_key = 'ai_flow_draft:' || p_draft_id::text
    and ((j.status = 'running' and j.claim_token = p_claim_token)
         -- o mesmo job já fechado por esta função, com a campanha criada: a repetição devolve a mesma campanha
         or (j.status = 'done' and exists (select 1 from manywolf.ai_flow_drafts d
                                            where d.id = p_draft_id and d.wa_campaign_id is not null)))
  for update of j;
  if not found then
    raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
  end if;
  select d.workspace_id, d.status, d.source_type, d.wa_campaign_id, d.created_by, d.input
    into v_ws, v_status, v_source, v_campaign, v_created_by, v_input
  from manywolf.ai_flow_drafts d
  where d.id = p_draft_id
  for update;
  if not found or v_source <> 'wa_launch' then
    raise exception 'Rascunho não encontrado.' using errcode = 'P0002';
  end if;
  if v_campaign is not null then
    if v_job_status = 'running' then
      update manywolf.jobs j
      set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
      where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running';
      get diagnostics v_rows = row_count;
      if v_rows <> 1 then
        raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
      end if;
    end if;
    return v_campaign;
  end if;
  if v_status <> 'running' then
    raise exception 'O rascunho não está em geração.' using errcode = '22023';
  end if;
  if not manywolf.actor_has_role(v_created_by, v_ws, array['admin', 'editor']) then
    raise exception 'Quem pediu não pode mais criar campanhas neste workspace.' using errcode = '42501';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' or jsonb_typeof(p_payload->'steps') <> 'array'
     or coalesce(p_tokens_in, 0) < 0 or coalesce(p_tokens_out, 0) < 0
     -- mídia só das enviadas no pedido
     or exists (select 1 from jsonb_array_elements(p_payload->'steps') s
                where s->>'media_asset_id' is not null
                  and not exists (select 1 from jsonb_array_elements(coalesce(v_input->'media', '[]'::jsonb)) m
                                  where m->>'asset_id' = s->>'media_asset_id')) then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;

  v_out := manywolf.wa_group_campaign_save_as(v_created_by, null, jsonb_build_object(
    'workspace_id', v_ws, 'wa_account_id', v_input->'wa_account_id', 'group_ids', v_input->'group_ids',
    'rotation_id', v_input->'rotation_id', 'name', p_payload->'name', 'steps', p_payload->'steps'), null);
  v_campaign := (v_out->>'campaign_id')::uuid;

  update manywolf.ai_flow_drafts d
  set wa_campaign_id = v_campaign, status = 'done', error_message = null, tokens_in = p_tokens_in,
      tokens_out = p_tokens_out, finished_at = now()
  where d.id = p_draft_id;
  update manywolf.jobs j
  set status = 'done', locked_at = null, claim_token = null, last_error = null, updated_at = now()
  where j.id = p_job_id and j.claim_token = p_claim_token and j.status = 'running';
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then
    raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
  end if;
  return v_campaign;
end
$$;

-- d) aceitar ou descartar: o da B18, mais o descarte do wa_launch em geração
create or replace function manywolf.set_ai_flow_draft_status(p_draft_id uuid, p_status text)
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
$$;

-- e) privilégios: as 2 novas só service_role; a set_ai_flow_draft_status mantém os grants (create or replace)
revoke execute on function manywolf.ai_launch_manual(uuid),
  manywolf.create_ai_wa_launch(uuid, bigint, uuid, jsonb, integer, integer) from public, anon, authenticated;
grant execute on function manywolf.ai_launch_manual(uuid),
  manywolf.create_ai_wa_launch(uuid, bigint, uuid, jsonb, integer, integer) to service_role;

commit;
