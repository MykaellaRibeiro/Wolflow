begin;

-- B9a: arquivar campanha de grupo (decisões da dona de 27/10: o "Apagar campanha" do front arquiva; nada é apagado).
-- - wa_group_campaigns ganha archived_at (timestamptz, null), legível por authenticated como as outras colunas (o
--   grant de select é da tabela inteira) e levada pelo Realtime.
-- - wa_group_campaign_archive(p_campaign_id) (admin e editor): trava a campanha, grava archived_at = now() e soma 1 ao
--   draft_revision; o status não muda. Vale em draft, done e canceled; em scheduled, running ou paused, 22023 "Cancele
--   a campanha antes de apagar.". Repetir em arquivada devolve o status e o draft_revision atuais, sem somar. Erros:
--   P0002 → 42501 → 22023. Devolve {status, draft_revision}.
-- - save, schedule e control: o corpo da B9 (20261228120000:199-431, :435-483 e :491-602) com a arquivada como
--   inexistente: P0002 "Campanha não encontrada." antes de qualquer outra checagem, e de novo depois da trava (arquivada
--   entre a 1ª leitura e a trava). Mesmos parâmetros, retorno e grants: create or replace, sem overload.
-- - Sem mudança: wa_group_campaign_report, etapas, disparos, votos e o cron. run_wa_group_campaigns só cria disparo em
--   campanha scheduled ou running (20261228120000:685); a arquivada está em draft, done ou canceled e não sai mais
--   delas, porque schedule e control recusam.

-- a) guarda: as 3 funções numa versão só, com o corpo da B9 (md5 de pg_get_functiondef com CRLF em LF); nada da B9a
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_schedule', 'wa_group_campaign_control')) <> 3
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf'
                  and p.proname in ('wa_group_campaign_save', 'wa_group_campaign_schedule', 'wa_group_campaign_control')
                  and (p.proname, md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))) not in (
                    ('wa_group_campaign_save', '0b7cbd0a55a9d0694437dcad66cabd41'),
                    ('wa_group_campaign_schedule', 'ed316ed023a43643a4ff8dcad5f3adf0'),
                    ('wa_group_campaign_control', '1b1cc431ffd129d81d8b47ff004efe0f')))
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'wa_group_campaign_archive')
     or exists (select 1 from information_schema.columns c
                where c.table_schema = 'manywolf' and c.table_name = 'wa_group_campaigns'
                  and c.column_name = 'archived_at') then
    raise exception 'A B9a já foi aplicada, ou as funções da campanha não estão como a B9 deixou; nada foi aplicado.';
  end if;
end
$$;

-- b) a coluna
alter table manywolf.wa_group_campaigns add column archived_at timestamptz;

-- c) arquivar (admin e editor): draft, done ou canceled → archived_at; repetida devolve o atual
create function manywolf.wa_group_campaign_archive(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_status text;
  v_rev int;
  v_archived timestamptz;
begin
  select c.workspace_id into v_ws from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 0: campanha
  select c.status, c.draft_revision, c.archived_at into v_status, v_rev, v_archived
  from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws for update;
  if v_archived is not null then
    return jsonb_build_object('status', v_status, 'draft_revision', v_rev);
  end if;
  if v_status not in ('draft', 'done', 'canceled') then
    raise exception 'Cancele a campanha antes de apagar.' using errcode = '22023';
  end if;
  update manywolf.wa_group_campaigns c
  set archived_at = now(), draft_revision = c.draft_revision + 1, updated_at = now()
  where c.id = p_campaign_id and c.workspace_id = v_ws
  returning c.draft_revision into v_rev;
  return jsonb_build_object('status', v_status, 'draft_revision', v_rev);
end
$$;

-- d) salvar: o corpo da B9 com a arquivada como inexistente
create or replace function manywolf.wa_group_campaign_save(p_campaign_id uuid, p_payload jsonb, p_draft_revision int)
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
begin
  -- arquivada (B9a): P0002 antes de qualquer outra checagem
  if p_campaign_id is not null and exists (select 1 from manywolf.wa_group_campaigns c
                                         where c.id = p_campaign_id and c.archived_at is not null) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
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
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Workspace não encontrado.' using errcode = 'P0002';
    end if;
    if not manywolf.has_role(v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
  else
    select c.workspace_id into v_ws from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
    if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
      raise exception 'Campanha não encontrada.' using errcode = 'P0002';
    end if;
    if not manywolf.has_role(v_ws, array['admin', 'editor']) then
      raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
    end if;
    -- trava 0: campanha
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
    values (v_ws, v_acc, v_name, v_groups, auth.uid())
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

-- e) agendar: o corpo da B9 com a arquivada como inexistente
create or replace function manywolf.wa_group_campaign_schedule(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_status text;
  v_rev int;
  v_acc uuid;
  v_groups uuid[];
begin
  select c.workspace_id into v_ws from manywolf.wa_group_campaigns c
  where c.id = p_campaign_id and c.archived_at is null;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  -- trava 0: campanha
  select c.status, c.draft_revision, c.wa_account_id, c.group_ids into v_status, v_rev, v_acc, v_groups
  from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws
    and c.archived_at is null for update;
  if not found then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if v_status = 'scheduled' then
    return jsonb_build_object('status', 'scheduled', 'draft_revision', v_rev);
  end if;
  if v_status <> 'draft' then
    raise exception 'Só dá para agendar campanha em rascunho.' using errcode = '22023';
  end if;
  if not exists (select 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws
                   and a.status = 'connected' and a.phone is not null and a.removed_at is null) then
    raise exception 'Conecte o número antes de agendar o disparo.' using errcode = '22023';
  end if;
  if cardinality(v_groups) = 0 or not exists (select 1 from manywolf.wa_group_campaign_steps st
                                              where st.campaign_id = p_campaign_id and st.workspace_id = v_ws) then
    raise exception 'Escolha pelo menos um grupo e uma mensagem.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_group_campaign_steps st
             where st.campaign_id = p_campaign_id and st.workspace_id = v_ws
               and st.send_at < now() + interval '2 minutes') then
    raise exception 'Horário já passou.' using errcode = '22023';
  end if;
  update manywolf.wa_group_campaigns c
  set status = 'scheduled', draft_revision = c.draft_revision + 1, updated_at = now()
  where c.id = p_campaign_id and c.workspace_id = v_ws
  returning c.draft_revision into v_rev;
  return jsonb_build_object('status', 'scheduled', 'draft_revision', v_rev);
end
$$;

-- f) pausar, retomar e cancelar: o corpo da B9 com a arquivada como inexistente
create or replace function manywolf.wa_group_campaign_control(p_campaign_id uuid, p_action text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_status text;
  v_rev int;
  v_acc_status text;
  v_phone text;
  v_new text;
  v_b record;
begin
  select c.workspace_id, c.wa_account_id into v_ws, v_acc from manywolf.wa_group_campaigns c
  where c.id = p_campaign_id and c.archived_at is null;
  if v_ws is null or not manywolf.has_role(v_ws, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_ws, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem gerenciar disparos.' using errcode = '42501';
  end if;
  if p_action is null or p_action not in ('pause', 'resume', 'cancel') then
    raise exception 'Ação inválida.' using errcode = '22023';
  end if;
  -- trava 0: campanha
  select c.status, c.draft_revision into v_status, v_rev
  from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = v_ws
    and c.archived_at is null for update;
  if not found then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  -- trava 1: workspace
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_broadcast_ws:' || v_ws::text, 0));
  -- trava 2: conta, for update
  select a.status, a.phone into v_acc_status, v_phone from manywolf.wa_accounts a
  where a.id = v_acc and a.workspace_id = v_ws and a.removed_at is null for update;

  if p_action = 'pause' then
    if v_status = 'paused' then
      return jsonb_build_object('status', 'paused', 'draft_revision', v_rev);
    end if;
    if v_status not in ('scheduled', 'running') then
      raise exception 'Só dá para pausar campanha agendada ou rodando.' using errcode = '22023';
    end if;
    -- trava 3: disparos da campanha
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'user', updated_at = now()
    where b.workspace_id = v_ws and b.status in ('scheduled', 'sending')
      and b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st
                   where st.campaign_id = p_campaign_id and st.workspace_id = v_ws);
    v_new := 'paused';
  elsif p_action = 'resume' then
    if v_status not in ('paused', 'scheduled', 'running')
       or (v_status <> 'paused' and not exists (
             select 1 from manywolf.wa_group_broadcasts b join manywolf.wa_group_campaign_steps st on st.broadcast_id = b.id
             where st.campaign_id = p_campaign_id and st.workspace_id = v_ws and b.status = 'paused')) then
      raise exception 'A campanha não está pausada.' using errcode = '22023';
    end if;
    -- trava 3: disparos da campanha (as regras do resume avulso)
    for v_b in
      select b.id, b.sender_phone, b.started_at, b.scheduled_at from manywolf.wa_group_broadcasts b
      where b.workspace_id = v_ws and b.status = 'paused'
        and b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st
                     where st.campaign_id = p_campaign_id and st.workspace_id = v_ws)
      order by b.id
      for update
    loop
      if v_acc_status is distinct from 'connected' then
        raise exception 'Conecte o número do disparo antes de retomar.' using errcode = '22023';
      end if;
      if v_phone is distinct from v_b.sender_phone then
        raise exception 'O número conectado não é o mesmo do disparo.' using errcode = '22023';
      end if;
      update manywolf.wa_group_broadcasts b
      set status = case when v_b.started_at is null and v_b.scheduled_at > now() then 'scheduled' else 'sending' end,
          pause_reason = null, updated_at = now()
      where b.id = v_b.id;
    end loop;
    v_new := case when v_status <> 'paused' then v_status
                  when exists (select 1 from manywolf.wa_group_campaign_steps st
                               where st.campaign_id = p_campaign_id and st.workspace_id = v_ws
                                 and (st.broadcast_id is not null or st.status <> 'pending')) then 'running'
                  else 'scheduled' end;
  else
    if v_status = 'canceled' then
      return jsonb_build_object('status', 'canceled', 'draft_revision', v_rev);
    end if;
    if v_status not in ('draft', 'scheduled', 'running', 'paused') then
      raise exception 'A campanha já terminou.' using errcode = '22023';
    end if;
    -- trava 3: disparos da campanha; trava 4: envios
    with b as (
      update manywolf.wa_group_broadcasts b
      set status = 'canceled', pause_reason = null, canceled_at = now(), finished_at = now(), updated_at = now()
      where b.workspace_id = v_ws and b.status in ('scheduled', 'sending', 'paused')
        and b.id in (select st.broadcast_id from manywolf.wa_group_campaign_steps st
                     where st.campaign_id = p_campaign_id and st.workspace_id = v_ws)
      returning b.id
    )
    update manywolf.wa_group_broadcast_sends s
    set status = 'canceled', error_code = 'canceled', updated_at = now()
    where s.broadcast_id in (select b.id from b) and s.workspace_id = v_ws and s.status = 'pending';
    update manywolf.wa_group_campaign_steps st
    set status = 'skipped', updated_at = now()
    where st.campaign_id = p_campaign_id and st.workspace_id = v_ws and st.broadcast_id is null and st.status = 'pending';
    v_new := 'canceled';
  end if;
  update manywolf.wa_group_campaigns c
  set status = v_new, draft_revision = c.draft_revision + 1, updated_at = now()
  where c.id = p_campaign_id and c.workspace_id = v_ws
  returning c.draft_revision into v_rev;
  return jsonb_build_object('status', v_new, 'draft_revision', v_rev);
end
$$;

-- g) permissões: arquivar para authenticated (anon não); as 3 alteradas mantêm as de antes (create or replace)
revoke execute on function manywolf.wa_group_campaign_archive(uuid) from public, anon, service_role;
grant execute on function manywolf.wa_group_campaign_archive(uuid) to authenticated;

commit;
