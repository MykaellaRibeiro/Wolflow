begin;

-- B18: IA nos disparos do WhatsApp (item 6 da dona, 30/10; decisões do tech lead de 03/11). A dona manda o briefing do
-- grupo VIP, o link da página de captura (opcional), quantas mensagens quer, o início, o período, o tom, o número e os
-- grupos; a mw-flow-ai gera uma campanha do WhatsApp em RASCUNHO. Nada é agendado nem enviado pela IA.
-- Reaproveita o caminho da B6 (B6b, B10f, B10f2): a mesma tabela ai_flow_drafts (origem wa_campaign, input, a campanha
-- criada e se a página foi lida), o mesmo tipo de job ai_flow_draft (a recuperação da claim_jobs da B10f e a
-- fail_orphan_ai_flow_drafts valem igual) e a mesma claim_ai_flow_draft da chamada direta.
-- 1) wa_group_campaign_save_as(p_actor, ...) (interna, só service_role e as funções do banco): o corpo da
--    wa_group_campaign_save da B9a2 com o ator explícito no lugar de auth.uid() (o papel pela actor_has_role, a mesma
--    regra da has_role). A wa_group_campaign_save pública passa a chamá-la com auth.uid(): mesma assinatura, resposta,
--    atributos e grants (create or replace).
-- 2) request_ai_wa_campaign (admin e editor): grava o rascunho e o job; teto por workspace de 10 rascunhos por IA na
--    última hora e 30 nas últimas 24 h, somando Instagram e WhatsApp, também na request_ai_flow_draft (o resto dela
--    igual). Os 2 pedidos travam o workspace (advisory) para a contagem não passar do teto em pedidos simultâneos.
-- 3) create_ai_wa_campaign (só service_role): o job travado e conferido como na B10f2; o papel de hoje de quem pediu
--    (created_by do rascunho, nunca do corpo); a campanha pela wa_group_campaign_save_as com o número e os grupos do
--    pedido; rascunho done com a campanha, os tokens e o page_status; job done, tudo na mesma transação.
-- 4) set_ai_flow_draft_status: aceitar com o fluxo ou com a campanha; descartar um rascunho do WhatsApp arquiva a
--    campanha criada se ela ainda estiver em draft (wa_group_campaign_archive); o descarte do Instagram fica igual.
-- Guarda: nada da B18; wa_group_campaign_save, request_ai_flow_draft e set_ai_flow_draft_status numa versão cada, com
-- o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'manywolf' and table_name = 'ai_flow_drafts' and column_name = 'wa_campaign_id') then
    raise exception 'A B18 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('wa_group_campaign_save', 'b8888a6f8073f364231290ef07d539cf'),
                             ('request_ai_flow_draft', 'bef14612a0e09d2201a034a1f1457199'),
                             ('set_ai_flow_draft_status', '4814c73617cfdaa2e99de25498a28cc3') loop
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

-- b) ai_flow_drafts: a origem wa_campaign (o briefing em source_text; o resto do pedido em input), a campanha criada e
-- se a página foi lida
alter table manywolf.ai_flow_drafts
  add column input jsonb,
  add column wa_campaign_id uuid references manywolf.wa_group_campaigns (id) on delete set null,
  add column page_status text constraint ai_flow_drafts_page_status_check check (page_status in ('lida', 'nao_lida'));
alter table manywolf.ai_flow_drafts drop constraint ai_flow_drafts_source_type_check;
alter table manywolf.ai_flow_drafts add constraint ai_flow_drafts_source_type_check
  check (source_type in ('post', 'roteiro', 'wa_campaign'));
alter table manywolf.ai_flow_drafts drop constraint ai_flow_drafts_source_check;
alter table manywolf.ai_flow_drafts add constraint ai_flow_drafts_source_check check (
  (source_type = 'post' and media_id is not null and source_text is null and input is null)
  or (source_type = 'roteiro' and media_id is null and source_text is not null
      and char_length(source_text) between 1 and 8000 and input is null)
  or (source_type = 'wa_campaign' and media_id is null and source_text is not null
      and char_length(source_text) between 1 and 8000 and jsonb_typeof(input) = 'object')
);
create index ai_flow_drafts_wa_campaign_idx on manywolf.ai_flow_drafts (wa_campaign_id) where wa_campaign_id is not null;

-- c) papel de um ator explícito: a mesma regra da has_role, com o usuário dado no lugar de auth.uid()
create function manywolf.actor_has_role(p_actor uuid, p_workspace_id uuid, p_roles text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from manywolf.memberships m
                 where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role = any (p_roles))
$$;

-- d) o corpo da wa_group_campaign_save (B9a2) com o ator explícito; mesma ordem de erros e mesmas validações
create function manywolf.wa_group_campaign_save_as(p_actor uuid, p_campaign_id uuid, p_payload jsonb, p_draft_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_steps constant int := 30;
  v_ws uuid;
  v_status text := 'draft';
  v_rev int;
  v_acc uuid;
  v_old_acc uuid;
  v_name text;
  v_groups uuid[];
  v_id uuid;
  v_x jsonb;
  v_step record;
  v_send_at timestamptz;
  v_kind text;
  v_body text;
  v_asset uuid;
  v_question text;
  v_options text[];
  v_multi boolean;
  v_mention boolean;
  v_type text;
  v_keep uuid[] := '{}';
  v_archived timestamptz;
begin
  -- B9a2 (SECURITY do Codex na B9a): com p_campaign_id, a campanha e o membro antes de tudo; quem não é membro do
  -- workspace dela recebe o mesmo P0002 para arquivada, não arquivada e inexistente, com qualquer payload. Depois: a
  -- arquivada (P0002), o papel (42501) e o payload (22023). Criar (p_campaign_id nulo) fica como antes.
  if p_campaign_id is not null then
    select c.workspace_id, c.archived_at into v_ws, v_archived from manywolf.wa_group_campaigns c
    where c.id = p_campaign_id;
    if v_ws is null or not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if v_archived is not null then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if p_campaign_id is null then
    begin
      v_ws := (p_payload->>'workspace_id')::uuid;
    exception when others then
      v_ws := null;
    end;
    if v_ws is null or not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if not manywolf.actor_has_role(p_actor, v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
  else
    -- trava 0: campanha (a arquivada entre a 1ª leitura e a trava também dá P0002)
    select c.status, c.draft_revision, c.wa_account_id into v_status, v_rev, v_old_acc
    from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws
      and c.archived_at is null for update;
    if not found then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if v_rev is distinct from p_draft_revision then
      raise exception 'A campanha foi alterada por outra pessoa. Recarregue.' using errcode = 'PT409';
    end if;
    if v_status in ('done', 'canceled') then
      raise exception 'A campanha já terminou e não pode ser editada.' using errcode = '22023';
    end if;
  end if;

  begin
    v_acc := (p_payload->>'wa_account_id')::uuid;
  exception when others then
    v_acc := null;
  end;
  if v_acc is null or not exists (select 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws
                                    and a.provider = 'evolution' and a.removed_at is null) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if v_status <> 'draft' and v_acc is distinct from v_old_acc then
    raise exception 'O número só pode ser trocado em rascunho.' using errcode = '22023';
  end if;
  v_name := p_payload->>'name';
  if v_name is null or btrim(v_name) = '' or char_length(v_name) > 120 then
    raise exception 'O nome precisa ter de 1 a 120 caracteres.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_payload->'group_ids') is distinct from 'array' then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  begin
    select coalesce(array_agg(x::uuid order by o), '{}') into v_groups
    from jsonb_array_elements_text(p_payload->'group_ids') with ordinality g(x, o);
  exception when others then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end;
  if exists (select 1 from unnest(v_groups) gid
             where gid is null or not exists (select 1 from manywolf.wa_groups g
               where g.id = gid and g.wa_account_id = v_acc and g.workspace_id = v_ws)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if cardinality(v_groups) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(v_groups) gid) <> cardinality(v_groups) then
    raise exception 'Grupo repetido na campanha.' using errcode = '22023';
  end if;
  if jsonb_typeof(coalesce(p_payload->'steps', '[]'::jsonb)) <> 'array' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_payload->'steps', '[]'::jsonb)) > c_max_steps then
    raise exception 'A campanha pode ter até 30 mensagens.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x
             where x->>'id' is not null group by x->>'id' having count(*) > 1) then
    raise exception 'Mensagem repetida na campanha.' using errcode = '22023';
  end if;

  if p_campaign_id is null then
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, created_by)
    values (v_ws, v_acc, v_name, v_groups, p_actor)
    returning id, draft_revision into v_id, v_rev;
  else
    v_id := p_campaign_id;
    update manywolf.wa_group_campaigns c
    set wa_account_id = v_acc, name = v_name, group_ids = v_groups, draft_revision = c.draft_revision + 1,
        updated_at = now()
    where c.id = v_id and c.workspace_id = v_ws
    returning c.draft_revision into v_rev;
  end if;

  -- etapas travadas: têm de vir iguais
  for v_step in
    select st.* from manywolf.wa_group_campaign_steps st
    where st.campaign_id = v_id and st.workspace_id = v_ws and (st.broadcast_id is not null or st.status <> 'pending')
    for update
  loop
    select x into v_x from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x
    where x->>'id' = v_step.id::text;
    if v_x is null
       or (v_x->>'send_at')::timestamptz is distinct from v_step.send_at
       or v_x->>'kind' is distinct from v_step.kind
       or nullif(v_x->>'body', '') is distinct from v_step.body
       or (v_x->>'media_asset_id')::uuid is distinct from v_step.media_asset_id
       or v_x->>'poll_question' is distinct from v_step.poll_question
       or (case when jsonb_typeof(v_x->'poll_options') = 'array'
             then array(select jsonb_array_elements_text(v_x->'poll_options')) end) is distinct from v_step.poll_options
       or coalesce((v_x->>'poll_multi')::boolean, false) is distinct from v_step.poll_multi
       or coalesce((v_x->>'mention_all')::boolean, false) is distinct from v_step.mention_all then
      raise exception 'Mensagem já enviada não pode ser editada.' using errcode = '22023';
    end if;
    v_keep := v_keep || v_step.id;
  end loop;
  -- as outras são refeitas
  delete from manywolf.wa_group_campaign_steps st
  where st.campaign_id = v_id and st.workspace_id = v_ws and st.broadcast_id is null and st.status = 'pending'
    and not (st.id = any (v_keep));
  for v_x in select x from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x loop
    if jsonb_typeof(v_x) <> 'object' then
      raise exception 'Campanha fora do formato.' using errcode = '22023';
    end if;
    continue when v_x->>'id' is not null and v_x->>'id' = any (v_keep::text[]);
    begin
      v_send_at := (v_x->>'send_at')::timestamptz;
      v_asset := (v_x->>'media_asset_id')::uuid;
    exception when others then
      raise exception 'Informe o dia e o horário de cada mensagem.' using errcode = '22023';
    end;
    if v_send_at is null then
      raise exception 'Informe o dia e o horário de cada mensagem.' using errcode = '22023';
    end if;
    if v_status <> 'draft' and v_send_at < now() + interval '2 minutes' then
      raise exception 'Horário já passou.' using errcode = '22023';
    end if;
    v_kind := v_x->>'kind';
    if v_kind is null or v_kind not in ('text', 'image', 'video', 'audio', 'poll') then
      raise exception 'Tipo de mensagem inválido.' using errcode = '22023';
    end if;
    v_body := case when btrim(coalesce(v_x->>'body', '')) = '' then null else v_x->>'body' end;
    v_mention := coalesce((v_x->>'mention_all')::boolean, false);
    v_multi := coalesce((v_x->>'poll_multi')::boolean, false);
    v_question := null;
    v_options := null;
    if v_kind = 'text' then
      if v_body is null or char_length(v_body) > 4096 then
        raise exception 'O texto precisa ter de 1 a 4096 caracteres.' using errcode = '22023';
      end if;
      if v_mention and strpos(v_body, '@all') = 0 and char_length(v_body) > 4091 then
        raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
          using errcode = '22023';
      end if;
      v_asset := null;
    elsif v_kind = 'poll' then
      v_question := v_x->>'poll_question';
      if jsonb_typeof(v_x->'poll_options') = 'array' then
        v_options := array(select jsonb_array_elements_text(v_x->'poll_options'));
      end if;
      if manywolf.wa_group_poll_problem(v_question, v_options) is not null then
        raise exception 'A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.'
          using errcode = '22023';
      end if;
      v_body := null;
      v_asset := null;
    else
      if v_asset is null then
        raise exception 'Escolha o arquivo da mensagem.' using errcode = '22023';
      end if;
      if not exists (select 1 from manywolf.flow_assets a where a.id = v_asset and a.workspace_id = v_ws) then
        raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
      end if;
      v_type := manywolf.wa_group_media_check(v_ws, v_asset, v_body);
      if v_type is distinct from v_kind then
        raise exception 'O arquivo não combina com o tipo da mensagem.' using errcode = '22023';
      end if;
      if v_mention and v_body is not null and strpos(v_body, '@all') = 0 and v_kind <> 'audio'
         and char_length(v_body) > 1019 then
        raise exception 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema '
          'acrescenta " @all" no fim).' using errcode = '22023';
      end if;
      if v_kind = 'audio' and v_body is not null and v_mention and strpos(v_body, '@all') = 0
         and char_length(v_body) > 4091 then
        raise exception 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).'
          using errcode = '22023';
      end if;
    end if;
    if v_x->>'id' is not null and exists (select 1 from manywolf.wa_group_campaign_steps st
                                          where st.id::text = v_x->>'id') then
      raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
    end if;
    begin
      insert into manywolf.wa_group_campaign_steps (id, workspace_id, campaign_id, send_at, kind, body, media_asset_id,
        poll_question, poll_options, poll_multi, mention_all)
      values (coalesce((v_x->>'id')::uuid, gen_random_uuid()), v_ws, v_id, v_send_at, v_kind, v_body, v_asset,
        v_question, v_options, v_multi, v_mention);
    exception when invalid_text_representation then
      raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
    end;
  end loop;
  return jsonb_build_object('campaign_id', v_id, 'draft_revision', v_rev);
end
$$;

-- a pública: a mesma, pelo usuário da sessão
create or replace function manywolf.wa_group_campaign_save(p_campaign_id uuid, p_payload jsonb, p_draft_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- B18: o corpo da B9a2 está na wa_group_campaign_save_as; aqui o ator é quem está na sessão
  return manywolf.wa_group_campaign_save_as(auth.uid(), p_campaign_id, p_payload, p_draft_revision);
end
$$;

-- e) teto dos rascunhos por IA (Instagram e WhatsApp somados), com o workspace travado
create function manywolf.ai_draft_quota_check(p_workspace_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('mw_ai_draft_quota:' || p_workspace_id::text, 0));
  if (select count(*) from manywolf.ai_flow_drafts d
      where d.workspace_id = p_workspace_id and d.created_at > now() - interval '1 hour') >= 10
     or (select count(*) from manywolf.ai_flow_drafts d
         where d.workspace_id = p_workspace_id and d.created_at > now() - interval '24 hours') >= 30 then
    raise exception 'Limite de rascunhos por IA atingido. Tente de novo mais tarde.' using errcode = '22023';
  end if;
end
$$;

-- f) o pedido do Instagram: o da B6 com o teto antes de gravar
create or replace function manywolf.request_ai_flow_draft(p_workspace_id uuid, p_source_type text, p_media_id text,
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
  -- B18: 10 por hora e 30 por dia por workspace, somando Instagram e WhatsApp
  perform manywolf.ai_draft_quota_check(p_workspace_id);

  insert into manywolf.ai_flow_drafts (workspace_id, source_type, media_id, source_text, created_by)
  values (p_workspace_id, p_source_type, case when p_source_type = 'post' then p_media_id end, v_text, auth.uid())
  returning id into v_id;

  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'ai_flow_draft', jsonb_build_object('draft_id', v_id), 'ai_flow_draft:' || v_id);
  return v_id;
end
$$;

-- g) o pedido do WhatsApp: P0002 (workspace) → 42501 → P0002 (número, grupo) → 22023 (formato) → teto
create function manywolf.request_ai_wa_campaign(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_briefing text, p_page_url text, p_steps int, p_start_date date, p_days int, p_tone text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_today date;
  v_text text := btrim(coalesce(p_briefing, ''));
  v_id uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite gerar rascunho por IA.' using errcode = '42501';
  end if;
  if p_wa_account_id is null or not exists (select 1 from manywolf.wa_accounts a
                                            where a.id = p_wa_account_id and a.workspace_id = p_workspace_id
                                              and a.provider = 'evolution' and a.removed_at is null) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(coalesce(p_group_ids, '{}')) gid
             where gid is null or not exists (select 1 from manywolf.wa_groups g
               where g.id = gid and g.wa_account_id = p_wa_account_id and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if coalesce(cardinality(p_group_ids), 0) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(p_group_ids) gid) <> cardinality(p_group_ids) then
    raise exception 'Grupo repetido na campanha.' using errcode = '22023';
  end if;
  if v_text = '' or char_length(v_text) > 8000 then
    raise exception 'O briefing precisa ter de 1 a 8.000 caracteres.' using errcode = '22023';
  end if;
  if p_page_url is not null and (char_length(p_page_url) > 2048 or p_page_url !~* '^https://[^[:space:]/?#]+'
                                 or p_page_url ~ '[[:space:][:cntrl:]]') then
    raise exception 'O link da página precisa começar com https:// e ter até 2048 caracteres.' using errcode = '22023';
  end if;
  if p_steps is null or p_steps not between 1 and 30 then
    raise exception 'Escolha de 1 a 30 mensagens.' using errcode = '22023';
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_today := (now() at time zone v_tz)::date;
  if p_start_date is null or p_start_date < v_today or p_start_date > v_today + 30 then
    raise exception 'Escolha o início entre hoje e daqui a 30 dias.' using errcode = '22023';
  end if;
  if p_days is null or p_days not between 1 and 30 then
    raise exception 'O período precisa ter de 1 a 30 dias.' using errcode = '22023';
  end if;
  if p_tone is null or p_tone not in ('direto', 'animado', 'formal') then
    raise exception 'Escolha o tom: direto, animado ou formal.' using errcode = '22023';
  end if;
  perform manywolf.ai_draft_quota_check(p_workspace_id);

  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, created_by)
  values (p_workspace_id, 'wa_campaign', v_text, jsonb_build_object('wa_account_id', p_wa_account_id,
    'group_ids', to_jsonb(p_group_ids), 'page_url', p_page_url, 'steps', p_steps,
    'start_date', to_char(p_start_date, 'YYYY-MM-DD'), 'days', p_days, 'tone', p_tone, 'timezone', v_tz), auth.uid())
  returning id into v_id;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'ai_flow_draft', jsonb_build_object('draft_id', v_id), 'ai_flow_draft:' || v_id);
  return v_id;
end
$$;

-- h) gravação (só service_role): o job dono e travado (B10f2), o rascunho, o papel de hoje de quem pediu, a campanha
-- pela save_as com o número e os grupos do pedido; p_payload traz só o nome e as etapas
create function manywolf.create_ai_wa_campaign(p_draft_id uuid, p_job_id bigint, p_claim_token uuid, p_payload jsonb,
  p_page_status text, p_tokens_in int, p_tokens_out int)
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
  if not found or v_source <> 'wa_campaign' then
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
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' or p_page_status is not null
     and p_page_status not in ('lida', 'nao_lida') or coalesce(p_tokens_in, 0) < 0 or coalesce(p_tokens_out, 0) < 0 then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;

  v_out := manywolf.wa_group_campaign_save_as(v_created_by, null, jsonb_build_object(
    'workspace_id', v_ws, 'wa_account_id', v_input->'wa_account_id', 'group_ids', v_input->'group_ids',
    'name', p_payload->'name', 'steps', coalesce(p_payload->'steps', '[]'::jsonb)), null);
  v_campaign := (v_out->>'campaign_id')::uuid;

  update manywolf.ai_flow_drafts d
  set wa_campaign_id = v_campaign, status = 'done', error_message = null, page_status = p_page_status,
      tokens_in = p_tokens_in, tokens_out = p_tokens_out, finished_at = now()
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

-- i) aceitar ou descartar: o da B6, com a campanha; descartar o do WhatsApp arquiva a campanha em draft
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
begin
  if p_status is null or p_status not in ('accepted', 'discarded') then
    raise exception 'Use accepted ou discarded.' using errcode = '22023';
  end if;
  select d.workspace_id, d.status, d.flow_id, d.wa_campaign_id into v_workspace_id, v_status, v_flow_id, v_campaign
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
     or (p_status = 'discarded' and v_status not in ('pending', 'failed', 'done')) then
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

-- j) privilégios: as internas e a gravação, só service_role; o pedido, authenticated; a save pública e a
-- set_ai_flow_draft_status mantêm os grants (create or replace)
revoke execute on function manywolf.actor_has_role(uuid, uuid, text[]), manywolf.ai_draft_quota_check(uuid),
  manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, integer),
  manywolf.create_ai_wa_campaign(uuid, bigint, uuid, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function manywolf.wa_group_campaign_save_as(uuid, uuid, jsonb, integer),
  manywolf.create_ai_wa_campaign(uuid, bigint, uuid, jsonb, text, integer, integer) to service_role;
revoke execute on function manywolf.request_ai_wa_campaign(uuid, uuid, uuid[], text, text, integer, date, integer, text)
  from public, anon;
grant execute on function manywolf.request_ai_wa_campaign(uuid, uuid, uuid[], text, text, integer, date, integer, text)
  to authenticated;

commit;
