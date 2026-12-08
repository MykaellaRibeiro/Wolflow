begin;

-- B19c: campanhas da B9 nos grupos automáticos (levantamento de 04/11; ok do tech lead e da dona em 05/11: vínculo
-- explícito escolhido no formulário da campanha e só os grupos current e full).
-- 1) wa_group_campaigns.rotation_id (opcional; do workspace; apagar o grupo automático só limpa o vínculo).
-- 2) wa_group_campaign_save_as: payload rotation_id (nulo ou ausente: sem vínculo); de outro workspace ou inexistente
--    P0002 "Grupo automático não encontrado."; de outro número 22023 "O grupo automático precisa ser do mesmo número da
--    campanha.". A pública (wa_group_campaign_save) e a IA (create_ai_wa_campaign) a chamam e ficam como estão.
-- 3) run_wa_group_campaigns: ao criar o disparo de uma etapa, junta à lista salva os grupos do grupo automático em
--    current e full (do número da campanha) que não estão nela, pela posição; teto de 50 grupos com aviso ao admin
--    (wa_campaign_group_limit). Só as próximas etapas: etapa que já tem disparo não muda; group_ids não muda.
-- 4) wa_group_campaign_report: devolve rotation_id.
-- create or replace com as mesmas assinaturas, atributos e grants (corpos de hoje mais os trechos B19c).

-- a) guarda: nada da B19c; as 3 funções numa versão cada, com o md5 (LF) de hoje
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'manywolf' and table_name = 'wa_group_campaigns' and column_name = 'rotation_id')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'run_wa_group_campaigns' and p.prosrc like '%B19c%') then
    raise exception 'A B19c já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('wa_group_campaign_save_as', 'run_wa_group_campaigns', 'wa_group_campaign_report')) <> 3
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and (p.proname, md5(replace(p.prosrc, E'\r\n', E'\n'))) in (
           ('wa_group_campaign_save_as', '85226ef8add7e3d4208190ec5d00252c'),
           ('run_wa_group_campaigns', 'aa8889c8cc088d42b1faaba2d197046e'),
           ('wa_group_campaign_report', 'b43884f9e750edd0f5050343455887c1'))) <> 3 then
    raise exception 'wa_group_campaign_save_as, run_wa_group_campaigns ou wa_group_campaign_report diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) o vínculo (lido pelo membro como o resto da tabela; escrito só pela save_as)
alter table manywolf.wa_group_campaigns
  add column rotation_id uuid,
  add constraint wa_group_campaigns_rotation_fkey foreign key (rotation_id, workspace_id)
    references manywolf.wa_rotations (id, workspace_id) on delete set null (rotation_id);
create index wa_group_campaigns_rotation_idx on manywolf.wa_group_campaigns (rotation_id) where rotation_id is not null;

-- c) save_as: o corpo da B9b com o rotation_id
create or replace function manywolf.wa_group_campaign_save_as(p_actor uuid, p_campaign_id uuid, p_payload jsonb, p_draft_revision int)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- B9b: até 80 etapas (eram 30)
  c_max_steps constant int := 80;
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
  -- B19c: grupo automático vinculado (opcional)
  v_rot uuid;
  v_rot_acc uuid;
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
  -- B19c: rotation_id opcional (nulo ou ausente: sem vínculo); do workspace (senão P0002) e do mesmo número da campanha
  -- (senão 22023). Os grupos novos dele entram nas próximas mensagens pelo run_wa_group_campaigns
  if p_payload->>'rotation_id' is not null then
    begin
      v_rot := (p_payload->>'rotation_id')::uuid;
    exception when others then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end;
    select r.wa_account_id into v_rot_acc from manywolf.wa_rotations r where r.id = v_rot and r.workspace_id = v_ws;
    if not found then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end if;
    if v_rot_acc is distinct from v_acc then
      raise exception 'O grupo automático precisa ser do mesmo número da campanha.' using errcode = '22023';
    end if;
  end if;
  if jsonb_typeof(coalesce(p_payload->'steps', '[]'::jsonb)) <> 'array' then
    raise exception 'Campanha fora do formato.' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_payload->'steps', '[]'::jsonb)) > c_max_steps then
    raise exception 'A campanha pode ter até 80 mensagens.' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_array_elements(coalesce(p_payload->'steps', '[]'::jsonb)) x
             where x->>'id' is not null group by x->>'id' having count(*) > 1) then
    raise exception 'Mensagem repetida na campanha.' using errcode = '22023';
  end if;

  if p_campaign_id is null then
    insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids, rotation_id, created_by)
    values (v_ws, v_acc, v_name, v_groups, v_rot, p_actor)
    returning id, draft_revision into v_id, v_rev;
  else
    v_id := p_campaign_id;
    update manywolf.wa_group_campaigns c
    set wa_account_id = v_acc, name = v_name, group_ids = v_groups, rotation_id = v_rot,
        draft_revision = c.draft_revision + 1,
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

-- d) cron: o corpo da B9 com os grupos do grupo automático
create or replace function manywolf.run_wa_group_campaigns()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c record;
  v_st record;
  v_phone text;
  v_groups uuid[];
  v_b uuid;
  v_created int := 0;
  v_late int := 0;
  v_failed int := 0;
  v_final int := 0;
  v_done int := 0;
  v_n int;
  -- B19c: grupos do grupo automático que entram na etapa; teto de grupos por disparo
  c_max_groups constant int := 50;
  v_extra uuid[];
begin
  for v_c in
    select c.id, c.workspace_id, c.wa_account_id, c.group_ids, c.rotation_id, c.status, c.created_by
    from manywolf.wa_group_campaigns c
    where c.status in ('scheduled', 'running', 'paused', 'canceled')
      and exists (select 1 from manywolf.wa_group_campaign_steps st
                  where st.campaign_id = c.id and st.status = 'pending'
                    and (st.broadcast_id is not null or (c.status in ('scheduled', 'running')
                      and st.send_at <= now() + interval '2 minutes')))
    order by c.id
    for update of c skip locked
  loop
    if v_c.status in ('scheduled', 'running') then
      for v_st in
        select st.* from manywolf.wa_group_campaign_steps st
        where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and st.status = 'pending'
          and st.broadcast_id is null and st.send_at <= now() + interval '2 minutes'
        order by st.send_at, st.id
        for update of st
      loop
        if v_st.send_at < now() - interval '60 minutes' then
          update manywolf.wa_group_campaign_steps st set status = 'skipped', updated_at = now() where st.id = v_st.id;
          v_late := v_late + 1;
          continue;
        end if;
        select a.phone into v_phone from manywolf.wa_accounts a
        where a.id = v_c.wa_account_id and a.workspace_id = v_c.workspace_id and a.removed_at is null;
        continue when v_phone is null;
        select coalesce(array_agg(g.gid order by g.pos), '{}') into v_groups
        from unnest(v_c.group_ids) with ordinality g(gid, pos)
        where exists (select 1 from manywolf.wa_groups w
                      where w.id = g.gid and w.wa_account_id = v_c.wa_account_id and w.workspace_id = v_c.workspace_id);
        -- B19c: com grupo automático vinculado, os grupos dele em current e full (do número da campanha) que não estão
        -- na lista entram depois dela, pela posição; a lista salva não muda e etapa que já tem disparo não muda. Acima de
        -- 50 grupos, os que passam ficam de fora e o admin é avisado (wa_campaign_group_limit, 1 por 24 h)
        if v_c.rotation_id is not null then
          select coalesce(array_agg(rg.group_id order by rg.position), '{}') into v_extra
          from manywolf.wa_rotation_groups rg
          join manywolf.wa_rotations r on r.id = rg.rotation_id and r.workspace_id = v_c.workspace_id
          where rg.rotation_id = v_c.rotation_id and rg.workspace_id = v_c.workspace_id
            and rg.state in ('current', 'full') and rg.group_id is not null and not (rg.group_id = any (v_groups))
            and r.wa_account_id = v_c.wa_account_id
            and exists (select 1 from manywolf.wa_groups w
                        where w.id = rg.group_id and w.wa_account_id = v_c.wa_account_id
                          and w.workspace_id = v_c.workspace_id);
          if cardinality(v_groups) + cardinality(v_extra) > c_max_groups then
            v_extra := v_extra[1:greatest(c_max_groups - cardinality(v_groups), 0)];
            perform manywolf.notify_workspace(v_c.workspace_id, 'wa_campaign_group_limit',
              'Uma campanha com grupo automático chegou a 50 grupos: os grupos novos ficam fora das próximas mensagens dela.');
          end if;
          v_groups := v_groups || v_extra;
        end if;
        if cardinality(v_groups) = 0 then
          update manywolf.wa_group_campaign_steps st set status = 'failed', updated_at = now() where st.id = v_st.id;
          v_failed := v_failed + 1;
          continue;
        end if;
        insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, scheduled_at, text,
          mention_all, media_asset_id, poll_question, poll_options, poll_multi, group_count, created_by)
        values (v_c.workspace_id, v_c.wa_account_id, v_phone, v_st.send_at,
          case when v_st.kind = 'poll' then null else v_st.body end, v_st.mention_all, v_st.media_asset_id,
          v_st.poll_question, v_st.poll_options, v_st.poll_multi, cardinality(v_groups), v_c.created_by)
        returning id into v_b;
        insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position)
        select v_c.workspace_id, v_b, g.gid, pt.part, g.pos
        from unnest(v_groups) with ordinality g(gid, pos)
        cross join unnest(manywolf.wa_group_step_parts(v_st.kind, v_st.body is not null, v_st.mention_all)) pt(part);
        update manywolf.wa_group_campaign_steps st set broadcast_id = v_b, updated_at = now()
        where st.id = v_st.id and st.broadcast_id is null;
        get diagnostics v_n = row_count;
        if v_n <> 1 then
          raise exception 'run_wa_group_campaigns: etapa já tinha disparo';
        end if;
        v_created := v_created + 1;
      end loop;
      if v_c.status = 'scheduled' and exists (select 1 from manywolf.wa_group_campaign_steps st
          where st.campaign_id = v_c.id and (st.broadcast_id is not null or st.status <> 'pending')) then
        update manywolf.wa_group_campaigns c set status = 'running', updated_at = now() where c.id = v_c.id;
      end if;
    end if;
    -- etapas com disparo terminado
    with fin as (
      select st.id, b.status as bstatus,
        (select count(*) from (select manywolf.wa_group_send_rollup(array_agg(s.status)) as gs
                               from manywolf.wa_group_broadcast_sends s where s.broadcast_id = b.id
                               group by s.group_id) g where g.gs = 'sent')::int as sent,
        b.group_count
      from manywolf.wa_group_campaign_steps st
      join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id
      where st.campaign_id = v_c.id and st.status = 'pending' and b.status in ('done', 'failed', 'canceled')
        and not exists (select 1 from manywolf.wa_group_broadcast_sends s
                        where s.broadcast_id = b.id and s.status in ('pending', 'sending'))
    )
    update manywolf.wa_group_campaign_steps st
    set status = case when fin.sent = fin.group_count then 'sent' when fin.sent > 0 then 'partial'
                      when fin.bstatus = 'canceled' then 'skipped' else 'failed' end,
        updated_at = now()
    from fin where st.id = fin.id;
    get diagnostics v_n = row_count;
    v_final := v_final + v_n;
    update manywolf.wa_group_campaigns c set status = 'done', updated_at = now()
    where c.id = v_c.id and c.status in ('scheduled', 'running')
      and not exists (select 1 from manywolf.wa_group_campaign_steps st where st.campaign_id = c.id and st.status = 'pending');
    get diagnostics v_n = row_count;
    v_done := v_done + v_n;
  end loop;
  return jsonb_build_object('created', v_created, 'late', v_late, 'failed', v_failed, 'finished', v_final,
    'done', v_done);
end
$$;

-- e) relatório: o corpo da B9v com o rotation_id
create or replace function manywolf.wa_group_campaign_report(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c manywolf.wa_group_campaigns;
  v_steps jsonb;
  -- B19c: devolve também o rotation_id (grupo automático vinculado, ou null)
begin
  select * into v_c from manywolf.wa_group_campaigns c where c.id = p_campaign_id;
  if not found or not manywolf.has_role(v_c.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', st.id, 'send_at', st.send_at, 'kind', st.kind, 'body', st.body,
      'media_asset_id', st.media_asset_id, 'poll_question', st.poll_question, 'poll_options', st.poll_options,
      'poll_multi', st.poll_multi, 'mention_all', st.mention_all, 'status', st.status, 'broadcast_id', st.broadcast_id,
      'broadcast', case when b.id is null then null else jsonb_build_object('status', b.status,
        'pause_reason', b.pause_reason, 'failed_reason', b.failed_reason, 'started_at', b.started_at,
        'finished_at', b.finished_at) end,
      'groups', coalesce((select jsonb_agg(jsonb_build_object('group_id', x.group_id, 'subject', g.subject,
          'status', x.st, 'parts', x.parts) order by x.pos)
        from (select s.group_id, min(s.position) as pos, manywolf.wa_group_send_rollup(array_agg(s.status)) as st,
                jsonb_agg(jsonb_build_object('part', s.part, 'status', s.status, 'error_code', s.error_code,
                  'sent_at', s.sent_at) order by s.part = 'text') as parts
              from manywolf.wa_group_broadcast_sends s
              where s.broadcast_id = st.broadcast_id and s.workspace_id = v_c.workspace_id
              group by s.group_id) x
        join manywolf.wa_groups g on g.id = x.group_id and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
      'votos', case when st.kind = 'poll' then (
        select coalesce(jsonb_agg(jsonb_build_object('opcao', o.opt, 'total', (
            select count(*) from manywolf.wa_group_poll_votes v
            where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and o.opt = any (v.options))::int)
          order by o.ord), '[]'::jsonb)
        from unnest(st.poll_options) with ordinality o(opt, ord)) end,
      'votantes', case when st.kind = 'poll' then (
        select count(*) from manywolf.wa_group_poll_votes v
        where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and cardinality(v.options) > 0)::int end,
      'leitura', case when st.kind = 'poll' then 'ativa' end)
      order by st.send_at, st.id), '[]'::jsonb)
  into v_steps
  from manywolf.wa_group_campaign_steps st
  left join manywolf.wa_group_broadcasts b on b.id = st.broadcast_id and b.workspace_id = v_c.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id;
  return jsonb_build_object('id', v_c.id, 'workspace_id', v_c.workspace_id, 'wa_account_id', v_c.wa_account_id,
    'name', v_c.name, 'group_ids', v_c.group_ids, 'rotation_id', v_c.rotation_id, 'status', v_c.status, 'draft_revision', v_c.draft_revision,
    'created_by', v_c.created_by, 'created_at', v_c.created_at, 'updated_at', v_c.updated_at, 'steps', v_steps);
end
$$;

commit;
