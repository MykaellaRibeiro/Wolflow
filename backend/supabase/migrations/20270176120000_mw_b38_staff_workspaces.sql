begin;

-- B38 · equipe Wolf e contas de clientes (pedido da dona, 19/11).
-- 1) Equipe Wolf = login com e-mail @wolfgestao.com (lido de auth.users só por SECURITY DEFINER) E verificado pelo
--    WolFlow em manywolf.wolf_staff (verified_at, sem blocked_at). O Auth do projeto confirma o e-mail na hora, então
--    email_confirmed_at não prova nada: o código de 6 dígitos sai pela Edge mw-staff-verify (wolf_staff_code_issue e
--    wolf_staff_code_confirm, só service_role). Só o hash do código fica gravado; 10 min; 5 tentativas; 3 por hora.
-- 2) Contas de clientes: workspaces_list, workspace_create, workspace_enter, workspace_rename, workspace_archive e
--    workspace_restore (equipe Wolf; a lista também para membro comum, só com os workspaces dele). Tudo no
--    workspace_access_log. memberships.source: 'direct' (as de hoje) ou 'staff' (criada pela equipe ao criar ou entrar).
-- 3) Arquivar para tudo: workspace_archive pausa disparos e campanhas de WhatsApp (motivo 'archived'), campanhas de
--    e-mail (motivo 'archived'), grupos automáticos e fluxos do Instagram (gatilhos desligados); encerra as execuções
--    em andamento e as mensagens e respostas públicas na fila não saem. Restaurar não religa nada. Além disso, workspace
--    arquivado: has_role, actor_has_role e current_workspace_ids não dão acesso (RLS e RPCs); claim_jobs não pega job
--    dele (menos o wa_process_event, que só recebe); os crons run_wa_group_campaigns, run_wa_rotations,
--    email_sender_next, enqueue_ig_media_sync e enqueue_ig_token_refresh pulam; email_send_allowed devolve 'archived'
--    (campanha e teste); publish_flow_version recusa; o link de entrada fica indisponível e o link público do cliente dá
--    o mesmo 404 do desligado.
-- 4) Os 6 workspaces de hoje ficam com created_by nulo e as memberships de hoje com source 'direct'.
-- As 15 funções de hoje: create or replace com o corpo de hoje (md5 com CRLF trocado por LF) e só os trechos "B38";
-- mesma assinatura, atributos e grants.

-- a) guarda: a B38 já no banco recusa; as 15 funções numa versão, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if to_regclass('manywolf.wolf_staff') is not null then
    raise exception 'A B38 já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('has_role', 'af22970335ad9a2f286157e87a5f6164'),
      ('current_workspace_ids', '76da654e025cee1c37128841707af83e'),
      ('actor_has_role', 'bbed36bd5b39ee046072dff9e8d01bac'),
      ('claim_jobs', '4621796e7fff6b3c5a1b7bda595c90fc'),
      ('run_wa_group_campaigns', '1fa8b48ff2c183fbec2ba17a416591c9'),
      ('run_wa_rotations', '02cb9c1e0c83eda5e00102e5c09cbfdb'),
      ('email_sender_next', 'dda473967b09acc8fee78591439a5201'),
      ('email_send_allowed', '22d7b518fc77be91fd4df7b975ccb663'),
      ('email_campaign_claim_batch', '4a6e7ec74ace0be8e79bf434cddffaa3'),
      ('open_wa_entry_link', '9bc9b650c7e83e2193a6a80652701d8c'),
      ('wa_results_link_open', '10ffda60fb10554d984d5c07ca19408c'),
      ('publish_flow_version', 'b7acc4fc29fae1e05857f1e6ae4fe8ca'),
      ('wa_group_broadcast_paused_notify', 'a7c331498d46dda94639d2f86c7f0063'),
      ('enqueue_ig_media_sync', 'f7643bae6a6bb4c6cc3d400f9fdb7029'),
      ('enqueue_ig_token_refresh', 'ecba19ea53ab3d35ceb0d5eac8e7c1da') loop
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

-- b) workspaces e memberships
alter table manywolf.workspaces
  add column created_by uuid references auth.users(id) on delete set null,
  add column archived_at timestamptz;
alter table manywolf.memberships
  add column source text not null default 'direct',
  add constraint memberships_source_check check (source in ('direct', 'staff'));

-- c) motivo 'archived' nas pausas
alter table manywolf.wa_group_broadcasts
  drop constraint wa_group_broadcasts_pause_check,
  add constraint wa_group_broadcasts_pause_check check (
    (status = 'paused') = (pause_reason is not null)
    and (pause_reason is null or pause_reason in ('user', 'account_disconnected', 'provider_error', 'media_invalid',
                                                  'number_changed', 'failure_rate', 'archived')));
alter table manywolf.email_campaigns
  drop constraint email_campaigns_pause_check,
  add constraint email_campaigns_pause_check check (
    (status = 'paused') = (pause_reason is not null)
    and (pause_reason is null
         or pause_reason in ('manual', 'domain_unverified', 'quota', 'not_released', 'reputation', 'rejected',
                             'archived')));

-- d) equipe Wolf: e-mail @wolfgestao.com e verificação própria
create function manywolf.wolf_staff_email_ok(p_email text)
returns boolean language sql immutable set search_path = ''
as $$ select coalesce(lower(btrim(p_email)) ~ '^[^@[:space:]]+@wolfgestao\.com$', false) $$;

create table manywolf.wolf_staff (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  verified_at timestamptz,
  blocked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint wolf_staff_email_check check (email = lower(btrim(email)) and manywolf.wolf_staff_email_ok(email))
);
-- só o hash do código (sha256 de user_id:código); o código nunca é gravado
create table manywolf.wolf_staff_codes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  code_hash text not null,
  expires_at timestamptz not null,
  attempts int not null default 0,
  used_at timestamptz,
  created_at timestamptz not null default now(),
  constraint wolf_staff_codes_hash_check check (code_hash ~ '^[0-9a-f]{64}$'),
  constraint wolf_staff_codes_attempts_check check (attempts between 0 and 5)
);
create index wolf_staff_codes_user_idx on manywolf.wolf_staff_codes (user_id, created_at desc);

-- e) registro de acesso às contas de clientes
create table manywolf.workspace_access_log (
  id bigint generated always as identity primary key,
  workspace_id uuid not null references manywolf.workspaces(id) on delete cascade,
  user_id uuid references auth.users(id) on delete set null,
  action text not null,
  at timestamptz not null default now(),
  constraint workspace_access_log_action_check check (action in ('create', 'enter', 'rename', 'archive', 'restore'))
);
create index workspace_access_log_workspace_idx on manywolf.workspace_access_log (workspace_id, at desc);

alter table manywolf.wolf_staff enable row level security;
alter table manywolf.wolf_staff_codes enable row level security;
alter table manywolf.workspace_access_log enable row level security;
revoke all on manywolf.wolf_staff, manywolf.wolf_staff_codes, manywolf.workspace_access_log
  from public, anon, authenticated;
grant all on manywolf.wolf_staff, manywolf.wolf_staff_codes, manywolf.workspace_access_log to service_role;

-- f) as 15 funções de hoje, com os trechos B38

CREATE OR REPLACE FUNCTION manywolf.has_role(p_workspace_id uuid, p_roles text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ select exists (select 1 from manywolf.memberships m
       where m.workspace_id = p_workspace_id and m.user_id = auth.uid() and m.role = any (p_roles)
         -- B38: workspace arquivado não dá acesso a ninguém
         and not exists (select 1 from manywolf.workspaces w where w.id = m.workspace_id and w.archived_at is not null)) $function$;

CREATE OR REPLACE FUNCTION manywolf.current_workspace_ids()
 RETURNS SETOF uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ select m.workspace_id from manywolf.memberships m where m.user_id = auth.uid()
  -- B38: workspace arquivado não dá acesso a ninguém
  and not exists (select 1 from manywolf.workspaces w where w.id = m.workspace_id and w.archived_at is not null) $function$;

CREATE OR REPLACE FUNCTION manywolf.actor_has_role(p_actor uuid, p_workspace_id uuid, p_roles text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (select 1 from manywolf.memberships m
                 where m.workspace_id = p_workspace_id and m.user_id = p_actor and m.role = any (p_roles)
                   -- B38: workspace arquivado não dá acesso a ninguém
                   and not exists (select 1 from manywolf.workspaces w where w.id = m.workspace_id and w.archived_at is not null))
$function$;

CREATE OR REPLACE FUNCTION manywolf.claim_jobs(p_kinds text[], p_limit integer DEFAULT 20, p_per_workspace integer DEFAULT 5)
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
      -- (wa_process_event, só recebe) segue
      and (j.workspace_id is null or j.kind = 'wa_process_event'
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

CREATE OR REPLACE FUNCTION manywolf.run_wa_group_campaigns()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      -- B38: campanha de workspace arquivado fica fora do cron
      and not exists (select 1 from manywolf.workspaces w where w.id = c.workspace_id and w.archived_at is not null)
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
$function$;

CREATE OR REPLACE FUNCTION manywolf.run_wa_rotations()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid;
  v_r manywolf.wa_rotations%rowtype;
  v_u manywolf.wa_rotation_groups%rowtype;
  v_g uuid;
  v_seen timestamptz;
  v_gate text;
  v_n int := 0;
begin
  -- retenção dos cliques do link de entrada: 12 meses (decisão do tech lead, 04/11)
  delete from manywolf.wa_entry_link_clicks k where k.clicked_at < now() - interval '12 months';
  select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
  -- B19f: o avulso só entra com a criação pendente (creating ou unknown); o pronto e o que falhou não são lidos nem
  -- travados (Codex da B19e)
  for v_id in select r.id from manywolf.wa_rotations r
    where r.kind = 'rotation' or exists (select 1 from manywolf.wa_rotation_groups rg
      where rg.rotation_id = r.id and rg.state in ('creating', 'unknown'))
    order by r.id loop
    -- B38: grupo automático de workspace arquivado fica fora do cron (antes da trava)
    continue when exists (select 1 from manywolf.wa_rotations r join manywolf.workspaces w on w.id = r.workspace_id
                          where r.id = v_id and w.archived_at is not null);
    select * into v_r from manywolf.wa_rotations r where r.id = v_id for update;
    for v_u in select * from manywolf.wa_rotation_groups rg where rg.rotation_id = v_id and rg.state = 'unknown'
      order by rg.position for update loop
      -- adoção pelo nome exato, grupo visto depois da tentativa e fora de outro grupo automático
      select g.id into v_g from manywolf.wa_groups g
      where g.wa_account_id = v_u.wa_account_id and g.workspace_id = v_u.workspace_id and g.subject = v_u.subject
        and g.created_at >= v_u.attempt_at - interval '5 minutes'
        and not exists (select 1 from manywolf.wa_rotation_groups x where x.group_id = g.id)
      order by g.created_at limit 1;
      if v_g is not null then
        update manywolf.wa_rotation_groups rg
        set group_id = v_g, state = 'creating', unknown_syncs = 0, updated_at = now()
        where rg.id = v_u.id;
        -- auditoria 14/11: o telefone de apoio digitado do avulso sai quando a criação termina
        update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_id and r.kind = 'avulso' and r.support_phone is not null;
      else
        select max(g.synced_at) into v_seen from manywolf.wa_groups g where g.wa_account_id = v_u.wa_account_id;
        if v_seen is not null and v_seen > coalesce(v_u.sync_seen_at, v_u.attempt_at) then
          if v_u.unknown_syncs + 1 >= 2 then
            update manywolf.wa_rotation_groups rg
            set state = 'failed', unknown_syncs = rg.unknown_syncs + 1, sync_seen_at = v_seen,
                error_code = 'sem_grupo', updated_at = now()
            where rg.id = v_u.id;
            -- B19f: o aviso do grupo avulso tem tipo e texto próprios
            if v_r.kind = 'avulso' then
              -- auditoria 14/11: o telefone de apoio digitado do avulso sai quando a criação termina
              update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_id and r.kind = 'avulso' and r.support_phone is not null;
              perform manywolf.notify_workspace(v_u.workspace_id, 'wa_group_create_failed',
                'Não foi possível criar o grupo "' || v_u.subject
                || '". Confira o número e o número de apoio e tente de novo.');
            else
              perform manywolf.notify_workspace(v_u.workspace_id, 'wa_rotation_create_failed',
                'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
            end if;
          else
            update manywolf.wa_rotation_groups rg
            set unknown_syncs = rg.unknown_syncs + 1, sync_seen_at = v_seen, updated_at = now()
            where rg.id = v_u.id;
          end if;
        end if;
        perform manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_sync', v_u.wa_account_id,
          jsonb_build_object('wa_account_id', v_u.wa_account_id), interval '30 minutes');
      end if;
      v_g := null;
    end loop;

    -- auditoria 14/11: o avulso com o grupo criado e sem convite (o inviteCode dá 404 quando o número não é admin)
    -- falha quando a sincronização viu o número fora do admin ou 24 h depois da tentativa; não fica tentando
    if v_r.kind = 'avulso' then
      for v_u in select rg.* from manywolf.wa_rotation_groups rg
        join manywolf.wa_groups g on g.id = rg.group_id
        where rg.rotation_id = v_id and rg.state = 'creating' and rg.invite_code is null
          and (g.self_is_admin is false or rg.attempt_at < now() - interval '24 hours')
        order by rg.position for update of rg
      loop
        update manywolf.wa_rotation_groups rg set state = 'failed', error_code = 'sem_convite', updated_at = now()
        where rg.id = v_u.id;
        update manywolf.wa_rotations r set support_phone = null, updated_at = now()
      where r.id = v_id and r.kind = 'avulso' and r.support_phone is not null;
        perform manywolf.notify_workspace(v_u.workspace_id, 'wa_group_create_failed',
          'Não foi possível criar o grupo "' || v_u.subject
          || '". Confira o número e o número de apoio e tente de novo.');
      end loop;
    end if;

    -- criação (só com a trava aberta e o grupo automático ativo) e etapas que faltam
    for v_u in select * from manywolf.wa_rotation_groups rg
      where rg.rotation_id = v_id and rg.state = 'creating'
        and (rg.group_id is not null or (coalesce(v_gate, 'closed') <> 'closed' and v_r.status in ('active', 'full')))
    loop
      v_n := v_n + manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_create', v_u.id,
        jsonb_build_object('wa_account_id', v_u.wa_account_id, 'rotation_group_id', v_u.id), interval '5 minutes')::int;
    end loop;
    -- B19e: o grupo avulso só passa pela adoção do unknown e pelas etapas que faltam (acima); convite de 30 min,
    -- contagem e virada são do grupo automático
    if v_r.kind = 'rotation' then
    -- convite de 30 min e foto que falta, nos grupos prontos e no da vez
    for v_u in select * from manywolf.wa_rotation_groups rg
      where rg.rotation_id = v_id and rg.state in ('ready', 'current') and rg.group_id is not null
        and (rg.invite_checked_at is null or rg.invite_checked_at < now() - interval '30 minutes'
             or (v_r.picture_asset_id is not null and rg.picture_done_at is null and rg.picture_tries < 3))
    loop
      v_n := v_n + manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_create', v_u.id,
        jsonb_build_object('wa_account_id', v_u.wa_account_id, 'rotation_group_id', v_u.id), interval '30 minutes')::int;
    end loop;
    -- contagem do grupo da vez e do que está sendo montado (o mesmo job de membros da sincronização; ela atualiza o
    -- número no grupo e como admin, de onde sai o broken)
    for v_u in select * from manywolf.wa_rotation_groups rg
      where rg.rotation_id = v_id and rg.state in ('current', 'creating') and rg.group_id is not null
    loop
      v_n := v_n + manywolf.enqueue_wa_job(v_u.workspace_id, 'wa_group_members', v_u.group_id,
        jsonb_build_object('wa_account_id', v_u.wa_account_id, 'group_id', v_u.group_id), interval '5 minutes')::int;
    end loop;
    perform manywolf.wa_rotation_advance(v_id);
    end if;
  end loop;
  return v_n;
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.email_sender_next(p_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_out jsonb;
begin
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'email_sender_next: entrada inválida' using errcode = '22023';
  end if;
  with live as (
    select c.id, c.workspace_id, c.status, c.scheduled_at, w.name as workspace_name,
      (select max(b.claimed_at) from manywolf.email_campaign_batches b where b.campaign_id = c.id) as last_batch
    from manywolf.email_campaigns c
    join manywolf.workspaces w on w.id = c.workspace_id
    where ((c.status = 'scheduled' and c.scheduled_at <= now())
       or c.status = 'sending'
       or (c.status = 'paused' and c.pause_reason = 'quota'
           and (c.paused_at at time zone w.timezone)::date < (now() at time zone w.timezone)::date))
      -- B38: campanha de workspace arquivado fica fora
      and w.archived_at is null
  ), ranked as (
    select l.*, row_number() over (partition by l.workspace_id
      order by l.last_batch asc nulls first, l.scheduled_at, l.id) as rn
    from live l
  ), picked as (
    select r.* from ranked r where r.rn = 1
    order by r.last_batch asc nulls first, r.scheduled_at, r.id
    limit p_limit
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'campaign_id', p.id,
      'action', case when p.status = 'scheduled' then 'start' else 'claim' end,
      'workspace_name', p.workspace_name)
    order by p.last_batch asc nulls first, p.scheduled_at, p.id), '[]'::jsonb)
  into v_out
  from picked p;
  return v_out;
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.email_send_allowed(p_workspace_id uuid, p_test boolean)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_gate text;
  v_rel manywolf.email_send_releases;
begin
  -- B38: workspace arquivado não envia nada (nem teste); os chamadores levam ao texto de envio desligado
  if exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id and w.archived_at is not null) then
    return 'archived';
  end if;
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  if v_gate is null or v_gate = 'closed' then
    return 'gate_closed';
  end if;
  -- auditoria 15/11 (B23): o envio de teste (p_test) segue a mesma regra da campanha: no test, só o workspace de
  -- prova; no released, liberado e sem pausa por reputação
  if v_gate = 'test' then
    return case when exists (select 1 from manywolf.workspaces w where w.id = p_workspace_id
                             and w.name like 'mw-prova-email-%') then 'ok' else 'gate_test_refused' end;
  end if;
  select * into v_rel from manywolf.email_send_releases r where r.workspace_id = p_workspace_id;
  if not found or v_rel.revoked_at is not null then
    return 'not_released';
  end if;
  if v_rel.reputation_paused_at is not null then
    return 'reputation';
  end if;
  return 'ok';
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.email_campaign_claim_batch(p_campaign_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row manywolf.email_campaigns;
  v_snap manywolf.email_campaign_snapshots;
  v_domain manywolf.email_domains;
  v_gate text;
  v_allowed text;
  v_reason text;
  v_ws_name text;
  v_tz text;
  v_batch manywolf.email_campaign_batches;
  v_cap int;
  v_used int;
  v_take int;
  v_ids uuid[];
  v_no int;
  v_keep uuid[] := '{}';
  v_vars jsonb[] := '{}';
  v_id uuid;
  v_v jsonb;
  v_base bigint;
  v_size bigint;
  v_sum bigint := 0;
begin
  perform pg_advisory_xact_lock(hashtextextended('mw_email_send_team', 0));
  select * into v_row from manywolf.email_campaigns c where c.id = p_campaign_id for update;
  if not found then
    return jsonb_build_object('status', 'gone');
  end if;
  select w.name, w.timezone into v_ws_name, v_tz from manywolf.workspaces w where w.id = v_row.workspace_id;

  -- pausa por teto: volta sozinha no dia seguinte do fuso
  if v_row.status = 'paused' and v_row.pause_reason = 'quota'
     and (v_row.paused_at at time zone v_tz)::date < (now() at time zone v_tz)::date then
    update manywolf.email_campaigns c
    set status = 'sending', pause_reason = null, paused_at = null, revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id
    returning * into v_row;
  end if;
  if v_row.status <> 'sending' then
    return jsonb_build_object('status', v_row.status);
  end if;

  -- B23: a trava pela email_send_allowed; no released, a reputação do dia antes de qualquer lote
  select g.mode into v_gate from manywolf.email_send_gate g where g.id;
  v_allowed := manywolf.email_send_allowed(v_row.workspace_id, false);
  if v_allowed = 'ok' and v_gate = 'released' then
    v_reason := manywolf.email_reputation_trip(v_row.workspace_id);
    if v_reason is not null then
      v_allowed := 'reputation';
    end if;
  end if;
  -- B38: workspace arquivado: a campanha pausa com o motivo archived, sem aviso (o workspace não é visto por ninguém)
  if v_allowed = 'archived' then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = 'archived', paused_at = now(), revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id;
    return jsonb_build_object('status', 'paused', 'reason', 'archived');
  end if;
  if v_allowed in ('gate_closed', 'gate_test_refused') then
    return jsonb_build_object('status', v_allowed);
  end if;
  if v_allowed in ('not_released', 'reputation') then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = v_allowed, paused_at = now(), revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id;
    if v_allowed = 'not_released' then
      perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_paused_not_released',
        'A campanha ' || v_row.name || ' foi pausada: o envio de e-mail deste workspace está em liberação pela Wolf.');
    else
      perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_paused_reputation',
        'A campanha ' || v_row.name || ' foi pausada pela Wolf: devoluções ou reclamações acima do limite hoje. '
        || 'A Wolf confere antes de liberar de novo.');
    end if;
    return jsonb_build_object('status', 'paused', 'reason', v_allowed);
  end if;

  select * into v_snap from manywolf.email_campaign_snapshots s where s.campaign_id = v_row.id;
  select * into v_domain from manywolf.email_domains d where d.id = v_snap.email_domain_id for update;
  if found and v_domain.removing_at <= now() - interval '10 minutes' then
    update manywolf.email_domains d set removing_at = null where d.id = v_domain.id;
    v_domain.removing_at := null;
  end if;
  if v_domain.id is null or v_domain.status <> 'verified' or v_domain.removing_at is not null then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = 'domain_unverified', paused_at = now(), revision = c.revision + 1,
        updated_at = now()
    where c.id = v_row.id;
    perform manywolf.notify_workspace(v_row.workspace_id, 'email_campaign_paused_domain',
      'A campanha ' || v_row.name || ' foi pausada porque o domínio de envio não está verificado.');
    return jsonb_build_object('status', 'paused', 'reason', 'domain_unverified');
  end if;

  -- lote em aberto: retry vencido ou sem resposta há mais de 2 min sai de novo; passou de 5 tentativas ou de 24 h do
  -- 1º envio vira unknown e nunca é reenviado
  for v_batch in
    select * from manywolf.email_campaign_batches b
    where b.campaign_id = v_row.id and b.state in ('sending', 'retry')
    order by b.batch_no
    for update
  loop
    if v_batch.attempts >= 5 or now() > v_batch.first_sent_at + interval '24 hours' then
      update manywolf.email_campaign_batches b set state = 'unknown', updated_at = now()
      where b.campaign_id = v_row.id and b.batch_no = v_batch.batch_no;
      update manywolf.email_campaign_recipients r set status = 'unknown', updated_at = now()
      where r.campaign_id = v_row.id and r.batch_no = v_batch.batch_no and r.status = 'sending';
      perform manywolf.email_campaign_refresh_counts(v_row.id);
      continue;
    end if;
    if (v_batch.state = 'retry' and v_batch.next_attempt_at <= now())
       or (v_batch.state = 'sending' and v_batch.claimed_at < now() - interval '2 minutes') then
      update manywolf.email_campaign_batches b
      set state = 'sending', claimed_at = now(), next_attempt_at = null, updated_at = now()
      where b.campaign_id = v_row.id and b.batch_no = v_batch.batch_no;
      -- lote montado antes da B5.4b2 (sem variáveis gravadas): congela agora; as próximas repetições usam estas
      update manywolf.email_campaign_recipients r
      set variables = manywolf.email_recipient_variables(r.contact_id, r.workspace_id, v_snap.variables), updated_at = now()
      where r.campaign_id = v_row.id and r.batch_no = v_batch.batch_no and r.variables is null;
      return manywolf.email_campaign_batch_payload(v_row.id, v_batch.batch_no, 'retry');
    end if;
    return jsonb_build_object('status', 'wait', 'batch_no', v_batch.batch_no,
      'next_attempt_at', coalesce(v_batch.next_attempt_at, v_batch.claimed_at + interval '2 minutes'));
  end loop;

  -- teto do dia
  select q.cap, q.used_today into v_cap, v_used from manywolf.email_daily_quota(v_row.workspace_id) q;
  if v_used >= v_cap then
    update manywolf.email_campaigns c
    set status = 'paused', pause_reason = 'quota', paused_at = now(), revision = c.revision + 1, updated_at = now()
    where c.id = v_row.id;
    return jsonb_build_object('status', 'paused', 'reason', 'quota', 'daily_cap', v_cap);
  end if;
  v_take := least(100, v_cap - v_used);

  -- confere de novo cada destinatário da fila, na ordem, até completar o lote
  -- B30: e-mail inválido ou de domínio reservado vira skipped_invalid; o marcado um a um vem primeiro e sai sozinho
  with q as (
    select r.id, r.email, r.contact_id, r.send_alone,
      case
        when not manywolf.email_is_valid(r.email) or manywolf.email_is_reserved(r.email) then 'skipped_invalid'
        when exists (select 1 from manywolf.email_suppressions s where s.workspace_id = r.workspace_id and s.email = r.email)
          then 'skipped_suppressed'
        when exists (select 1 from manywolf.contacts c where c.id = r.contact_id and c.email_review_at is not null)
          then 'skipped_review'
        when not exists (select 1 from manywolf.contacts c
                         join manywolf.contact_email_consents x on x.contact_id = c.id and x.workspace_id = c.workspace_id
                           and x.email = c.email
                         where c.id = r.contact_id and c.email = r.email)
          then 'skipped_consent'
        else 'ok'
      end as verdict
    from manywolf.email_campaign_recipients r
    where r.campaign_id = v_row.id and r.status = 'queued'
    order by r.send_alone desc, r.id
    limit 100
    for update of r
  ), skip as (
    update manywolf.email_campaign_recipients r set status = q.verdict, updated_at = now()
    from q where r.id = q.id and q.verdict <> 'ok'
    returning r.id
  )
  select array_agg(q.id order by q.id) into v_ids
  from (select q.id, row_number() over (order by q.send_alone desc, q.id) as rn, bool_or(q.send_alone) over () as alone
        from q where q.verdict = 'ok') q
  where q.rn <= case when q.alone then 1 else v_take end;

  if v_ids is null then
    perform manywolf.email_campaign_refresh_counts(v_row.id);
    if exists (select 1 from manywolf.email_campaign_recipients r where r.campaign_id = v_row.id and r.status = 'queued') then
      return jsonb_build_object('status', 'skipped_only');
    end if;
    return jsonb_build_object('status', 'empty');
  end if;
  if v_gate = 'test' and exists (select 1 from manywolf.email_campaign_recipients r
                                 where r.id = any (v_ids) and r.email not like '%@resend.dev') then
    return jsonb_build_object('status', 'gate_test_refused');
  end if;

  -- variáveis do contato congeladas agora (desenho §3.1: toda repetição do lote usa estas) e o tamanho estimado de cada
  -- e-mail (HTML e texto do snapshot, 4000 bytes de rodapé e cabeçalhos, as variáveis): o lote para antes de passar de
  -- 25 MB, com pelo menos 1 (o teto do dia já limitou a quantidade acima; este corte só a diminui)
  v_base := octet_length(v_snap.html) + octet_length(v_snap.text) + 4000;
  for v_id, v_v in
    select x.id, manywolf.email_recipient_variables(r.contact_id, r.workspace_id, v_snap.variables)
    from unnest(v_ids) with ordinality as x(id, ordinality)
    join manywolf.email_campaign_recipients r on r.id = x.id
    order by x.ordinality
  loop
    v_size := v_base + coalesce(octet_length(v_v::text), 0);
    exit when cardinality(v_keep) > 0 and v_sum + v_size > 25000000;
    v_keep := array_append(v_keep, v_id);
    v_vars := array_append(v_vars, v_v);
    v_sum := v_sum + v_size;
  end loop;

  select coalesce(max(b.batch_no), 0) + 1 into v_no from manywolf.email_campaign_batches b where b.campaign_id = v_row.id;
  insert into manywolf.email_campaign_batches (campaign_id, batch_no, workspace_id, idempotency_key)
  values (v_row.id, v_no, v_row.workspace_id, 'mw-camp-' || v_row.id::text || '-' || v_no::text);
  update manywolf.email_campaign_recipients r
  set status = 'sending', batch_no = v_no, position = p.position, variables = p.vars, claimed_at = now(), updated_at = now()
  from (select x.id, x.vars, x.ordinality::int - 1 as position
        from unnest(v_keep, v_vars) with ordinality as x(id, vars, ordinality)) p
  where r.id = p.id;
  perform manywolf.email_campaign_refresh_counts(v_row.id);
  return manywolf.email_campaign_batch_payload(v_row.id, v_no, 'claimed');
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.open_wa_entry_link(p_code text, p_bot boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c_whatsapp_max constant int := 1024;
  v_r manywolf.wa_rotations%rowtype;
  v_cur manywolf.wa_rotation_groups%rowtype;
begin
  if p_code is null or p_bot is null or p_code !~ '^[A-Za-z0-9]{12}$' then
    return jsonb_build_object('result', 'not_found');
  end if;
  -- B19e: o grupo avulso não tem link de entrada
  select * into v_r from manywolf.wa_rotations r where r.entry_code = p_code and r.kind = 'rotation' for update;
  if not found then
    return jsonb_build_object('result', 'not_found');
  end if;
  -- B38: workspace arquivado: indisponível, sem contar o clique nem virar o grupo
  if exists (select 1 from manywolf.workspaces w where w.id = v_r.workspace_id and w.archived_at is not null) then
    return jsonb_build_object('result', 'unavailable');
  end if;
  select * into v_cur from manywolf.wa_rotation_groups rg where rg.rotation_id = v_r.id and rg.state = 'current';
  if found then
    insert into manywolf.wa_entry_link_clicks as k (workspace_id, rotation_id, group_id, is_bot, clicked_at, clicks)
    values (v_r.workspace_id, v_r.id, v_cur.group_id, p_bot, manywolf.wa_link_bucket(now()), 1)
    on conflict on constraint wa_entry_link_clicks_bucket_key do update set clicks = k.clicks + 1
      where k.clicks < 250;
    -- robô é redirecionado e fica fora da estimativa
    if not p_bot then
      update manywolf.wa_rotation_groups rg set human_clicks = rg.human_clicks + 1 where rg.id = v_cur.id;
    end if;
  end if;
  perform manywolf.wa_rotation_advance(v_r.id);
  select * into v_cur from manywolf.wa_rotation_groups rg where rg.rotation_id = v_r.id and rg.state = 'current';
  if not found or v_cur.invite_code is null then
    return jsonb_build_object('result', 'unavailable');
  end if;
  if coalesce(v_cur.members, 0) + v_cur.human_clicks >= c_whatsapp_max then
    return jsonb_build_object('result', 'full');
  end if;
  return jsonb_build_object('result', 'redirect', 'url', 'https://chat.whatsapp.com/' || v_cur.invite_code);
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.wa_results_link_open(p_token_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c_limit constant int := 60;
  v_l manywolf.wa_results_links;
  v_c manywolf.wa_group_campaigns;
  v_tz text;
  v_hits int;
  v_first timestamptz;
  v_last timestamptz;
  c_fmt constant text := 'YYYY-MM-DD"T"HH24:MI';
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return null;
  end if;
  select * into v_l from manywolf.wa_results_links l where l.token_hash = p_token_hash;
  if not found or v_l.revoked_at is not null or v_l.expires_at <= now() then
    return null;
  end if;
  -- B38: workspace arquivado: o mesmo 404 do link desligado (o link não é desligado: volta a abrir ao restaurar)
  if exists (select 1 from manywolf.workspaces w where w.id = v_l.workspace_id and w.archived_at is not null) then
    return null;
  end if;
  if v_l.kind = 'campaign' then
    select * into v_c from manywolf.wa_group_campaigns c where c.id = v_l.campaign_id and c.workspace_id = v_l.workspace_id;
    if not found or v_c.archived_at is not null then
      return null;
    end if;
  end if;
  insert into manywolf.wa_results_link_hits as h (link_id, minute, hits)
  values (v_l.id, date_trunc('minute', now()), 1)
  on conflict (link_id, minute) do update set hits = h.hits + 1
  returning h.hits into v_hits;
  delete from manywolf.wa_results_link_hits h where h.link_id = v_l.id and h.minute < date_trunc('minute', now()) - interval '5 minutes';
  if v_hits > c_limit then
    return '{"status": "limite"}'::jsonb;
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_l.workspace_id;

  if v_l.kind = 'report' then
    return jsonb_build_object('status', 'ok', 'resultado',
      manywolf.wa_client_report_view(v_l.workspace_id, v_l.report_group_ids, v_l.report_campaign_ids, v_l.report_from,
        v_l.report_to)
      || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt)));
  end if;
  -- B32: a campanha de e-mail como o cliente vê
  if v_l.kind = 'email' then
    return jsonb_build_object('status', 'ok', 'resultado',
      manywolf.email_client_report_view(v_l.workspace_id, v_l.email_campaign_id)
      || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt)));
  end if;

  -- B22e: a campanha pelo painel do relatório, só com ela, no período da B22 em dias no fuso (sem envio: hoje)
  select min(s.sent_at), max(s.sent_at) into v_first, v_last
  from manywolf.wa_group_campaign_steps st
  join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.workspace_id = st.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and s.status = 'sent' and s.sent_at is not null;
  return jsonb_build_object('status', 'ok', 'resultado',
    manywolf.wa_client_report_view(v_c.workspace_id, '{}'::uuid[], array[v_c.id],
      (coalesce(v_first, now()) at time zone v_tz)::date,
      (least(now(), v_last + interval '7 days') at time zone v_tz)::date)
    || jsonb_build_object('vence_em', to_char(v_l.expires_at at time zone v_tz, c_fmt)));
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.publish_flow_version(p_flow_id uuid, p_user_id uuid, p_graph jsonb, p_expected_revision bigint)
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
  if not found or not exists (
    select 1 from manywolf.memberships m
    where m.workspace_id = v_workspace_id and m.user_id = p_user_id and m.role in ('admin', 'editor')
  ) or exists (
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

CREATE OR REPLACE FUNCTION manywolf.wa_group_broadcast_paused_notify()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_when text;
begin
  select to_char(new.scheduled_at at time zone w.timezone, 'DD/MM "às" HH24:MI') into v_when
  from manywolf.workspaces w where w.id = new.workspace_id;
  insert into manywolf.notifications (workspace_id, kind, body)
  values (new.workspace_id, 'wa_group_broadcast_paused', 'O disparo em grupo de ' || v_when || ' foi pausado '
    || case new.pause_reason
         when 'account_disconnected' then 'porque o número de WhatsApp desconectou. Reconecte o número e retome o disparo.'
         when 'number_changed' then 'porque o número conectado não é o mesmo do disparo. Conecte o número do disparo e retome.'
         when 'media_invalid' then 'porque o arquivo não pode ser enviado. Troque o arquivo e retome o disparo.'
         when 'failure_rate' then 'porque mais de 20% dos grupos falharam. Confira o número antes de retomar.'
         -- B38
         when 'archived' then 'porque a empresa foi arquivada. Depois de restaurar, retome o disparo.'
         else 'porque o WhatsApp não respondeu. Retome o disparo mais tarde.' end);
  return null;
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.enqueue_ig_media_sync()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_n int;
begin
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  select a.workspace_id, 'ig_media_sync', jsonb_build_object('ig_account_id', a.id),
    'ig_media_sync:' || a.id::text || ':'
      || to_char(date_bin('30 minutes', now() at time zone 'UTC', timestamp '2000-01-01'), 'YYYY-MM-DD"T"HH24:MI')
  from manywolf.ig_accounts a
  where a.status = 'connected'
    -- B38: conta de workspace arquivado fica fora do cron
    and not exists (select 1 from manywolf.workspaces w where w.id = a.workspace_id and w.archived_at is not null)
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$function$;

CREATE OR REPLACE FUNCTION manywolf.enqueue_ig_token_refresh()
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
    -- B38: conta de workspace arquivado fica fora do cron
    and not exists (select 1 from manywolf.workspaces w where w.id = a.workspace_id and w.archived_at is not null)
    and a.token_expires_at <= now() + interval '10 days'
    and a.token_expires_at > now()
    and a.token_issued_at <= now() - interval '24 hours'
  on conflict (dedupe_key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end
$function$;

-- g) quem é equipe Wolf: o e-mail de hoje do login (auth.users) @wolfgestao.com, verificado com esse mesmo e-mail e
-- sem bloqueio
create function manywolf.is_wolf_staff()
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from auth.users u
    join manywolf.wolf_staff s on s.user_id = u.id
    where u.id = auth.uid() and manywolf.wolf_staff_email_ok(u.email)
      and s.email = lower(btrim(u.email)) and s.verified_at is not null and s.blocked_at is null)
$$;

create function manywolf.wolf_staff_code_hash(p_user_id uuid, p_code text)
returns text language sql immutable set search_path = ''
as $$ select encode(sha256(convert_to(p_user_id::text || ':' || p_code, 'UTF8')), 'hex') $$;

-- h) código de verificação (só service_role, pela mw-staff-verify; o usuário vem do JWT conferido na Edge e o e-mail
-- de auth.users, nunca do pedido). Devolve o código para a Edge mandar por e-mail; só o hash fica gravado
create function manywolf.wolf_staff_code_issue(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_code text;
  v_exp timestamptz;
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
  if (select count(*) from manywolf.wolf_staff_codes c
      where c.user_id = p_user_id and c.created_at > now() - interval '1 hour') >= 3 then
    raise exception 'Limite de 3 códigos por hora atingido. Tente de novo mais tarde.' using errcode = '53400';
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
  -- 32 bits aleatórios do gen_random_uuid (gerador forte do Postgres) em 6 dígitos
  v_code := lpad((('x' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))::bit(32)::bigint % 1000000)::text,
    6, '0');
  v_exp := now() + interval '10 minutes';
  insert into manywolf.wolf_staff_codes (user_id, code_hash, expires_at, created_at)
  values (p_user_id, manywolf.wolf_staff_code_hash(p_user_id, v_code), v_exp, clock_timestamp());
  return jsonb_build_object('status', 'sent', 'code', v_code, 'email', v_email, 'expires_at', v_exp);
end
$$;

-- confere o código mais novo ainda não usado; errado soma 1 tentativa (na 5ª, bloqueado); certo grava verified_at.
-- Devolve o resultado (não levanta) para a tentativa errada ficar gravada
create function manywolf.wolf_staff_code_confirm(p_user_id uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_email text;
  v_staff manywolf.wolf_staff;
  v_c manywolf.wolf_staff_codes;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_user_id;
  if p_user_id is null or v_email is null or not manywolf.wolf_staff_email_ok(v_email) then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  if p_code is null or p_code !~ '^[0-9]{6}$' then
    raise exception 'Digite os 6 números do código.' using errcode = '22023';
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
  if v_c.code_hash <> manywolf.wolf_staff_code_hash(p_user_id, p_code) then
    update manywolf.wolf_staff_codes c set attempts = c.attempts + 1 where c.id = v_c.id;
    return jsonb_build_object('status', case when v_c.attempts + 1 >= 5 then 'locked' else 'wrong' end,
      'restantes', 5 - (v_c.attempts + 1));
  end if;
  update manywolf.wolf_staff_codes c set used_at = now() where c.id = v_c.id;
  update manywolf.wolf_staff s set email = v_email, verified_at = now(), updated_at = now() where s.user_id = p_user_id;
  return jsonb_build_object('status', 'verified');
end
$$;

-- i) contas de clientes
create function manywolf.workspace_name_check(p_name text)
returns text language plpgsql immutable set search_path = ''
as $$
declare
  v_name text := btrim(p_name);
begin
  if v_name is null or char_length(v_name) not between 1 and 80 or v_name ~ '[[:cntrl:]]' then
    raise exception 'O nome da empresa deve ter de 1 a 80 caracteres.' using errcode = '22023';
  end if;
  return v_name;
end
$$;

-- nome repetido entre os ativos, sem caixa e sem acento (search_fold); quem chama segura a trava dos nomes
create function manywolf.workspace_name_taken(p_name text, p_except uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from manywolf.workspaces w
                 where w.archived_at is null and w.id is distinct from p_except
                   and manywolf.search_fold(btrim(w.name)) = manywolf.search_fold(btrim(p_name)))
$$;

create function manywolf.workspaces_list(p_search text default null, p_archived boolean default false)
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
  if manywolf.is_wolf_staff() then
    return query
    select w.id, w.name, case when w.created_by = auth.uid() then 'DONO' else 'EQUIPE WOLF' end, w.archived_at
    from manywolf.workspaces w
    where (w.archived_at is not null) = v_arch
      and (v_q is null or strpos(manywolf.search_fold(w.name), manywolf.search_fold(v_q)) > 0)
    order by manywolf.search_fold(w.name), w.id;
    return;
  end if;
  -- membro comum: só os workspaces dele, com o papel
  return query
  select w.id, w.name, m.role, w.archived_at
  from manywolf.memberships m
  join manywolf.workspaces w on w.id = m.workspace_id
  where m.user_id = auth.uid() and (w.archived_at is not null) = v_arch
    and (v_q is null or strpos(manywolf.search_fold(w.name), manywolf.search_fold(v_q)) > 0)
  order by manywolf.search_fold(w.name), w.id;
end
$$;

create function manywolf.workspace_create(p_name text, p_timezone text default 'America/Sao_Paulo')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_name text;
  v_id uuid;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  v_name := manywolf.workspace_name_check(p_name);
  if p_timezone is null or not exists (select 1 from pg_catalog.pg_timezone_names z where z.name = p_timezone) then
    raise exception 'Fuso horário inválido.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_workspace_names', 0));
  if manywolf.workspace_name_taken(v_name, null) then
    raise exception 'Já existe uma empresa ativa com esse nome.' using errcode = '23505';
  end if;
  insert into manywolf.workspaces (name, timezone, created_by) values (v_name, p_timezone, auth.uid())
  returning id into v_id;
  insert into manywolf.memberships (workspace_id, user_id, role, source) values (v_id, auth.uid(), 'admin', 'staff');
  insert into manywolf.workspace_access_log (workspace_id, user_id, action) values (v_id, auth.uid(), 'create');
  return jsonb_build_object('id', v_id, 'name', v_name, 'timezone', p_timezone);
end
$$;

-- entrar: quem não é membro vira admin com source 'staff'; quem já é continua com o papel de hoje. Cada entrada vai
-- para o registro
create function manywolf.workspace_enter(p_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_ws manywolf.workspaces;
  v_role text;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  select * into v_ws from manywolf.workspaces w where w.id = p_id for share;
  if not found then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;
  if v_ws.archived_at is not null then
    raise exception 'Esta empresa está arquivada.' using errcode = 'P0002';
  end if;
  insert into manywolf.memberships (workspace_id, user_id, role, source) values (p_id, auth.uid(), 'admin', 'staff')
  on conflict on constraint memberships_workspace_user_key do nothing;
  select m.role into v_role from manywolf.memberships m where m.workspace_id = p_id and m.user_id = auth.uid();
  insert into manywolf.workspace_access_log (workspace_id, user_id, action) values (p_id, auth.uid(), 'enter');
  return jsonb_build_object('id', v_ws.id, 'name', v_ws.name, 'role', v_role);
end
$$;

create function manywolf.workspace_rename(p_id uuid, p_name text)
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

-- arquivar para tudo do workspace: o que roda pausa (motivo 'archived' onde existe motivo), as execuções em andamento
-- encerram e o que está na fila não sai. Os crons e as claims pulam o arquivado (trechos B38 das funções acima)
create function manywolf.workspace_archive(p_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_ws manywolf.workspaces;
  v_at timestamptz := now();
  v_out jsonb := '{}'::jsonb;
  v_n int;
begin
  if not manywolf.is_wolf_staff() then
    raise exception 'Acesso só para a equipe Wolf.' using errcode = '42501';
  end if;
  select * into v_ws from manywolf.workspaces w where w.id = p_id for update;
  if not found then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002';
  end if;
  if v_ws.archived_at is not null then
    return jsonb_build_object('id', p_id, 'archived_at', v_ws.archived_at, 'ja_arquivada', true);
  end if;
  update manywolf.workspaces w set archived_at = v_at where w.id = p_id;

  -- WhatsApp: disparos (avulsos e de campanha) e campanhas
  update manywolf.wa_group_broadcasts b set status = 'paused', pause_reason = 'archived', updated_at = now()
  where b.workspace_id = p_id and b.status in ('scheduled', 'sending');
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('wa_disparos', v_n);
  update manywolf.wa_group_campaigns c set status = 'paused', draft_revision = c.draft_revision + 1, updated_at = now()
  where c.workspace_id = p_id and c.status in ('scheduled', 'running');
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('wa_campanhas', v_n);
  -- grupos automáticos (e o grupo avulso em criação): o pausado não cria grupo nem vira sozinho
  update manywolf.wa_rotations r set status = 'paused', updated_at = now()
  where r.workspace_id = p_id and r.status in ('active', 'full', 'paused_account');
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('grupos_automaticos', v_n);

  -- e-mail: agendada, enviando e a pausada por teto (que voltaria sozinha no dia seguinte)
  update manywolf.email_campaigns c
  set status = 'paused', pause_reason = 'archived', paused_at = now(), revision = c.revision + 1, updated_at = now()
  where c.workspace_id = p_id
    and (c.status in ('scheduled', 'sending') or (c.status = 'paused' and c.pause_reason = 'quota'));
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('email_campanhas', v_n);

  -- Instagram: fluxos ativos pausam com os gatilhos desligados (como o set_flow_status), execuções em andamento
  -- encerram e mensagens e respostas públicas na fila não saem
  update manywolf.flow_triggers t set active = false where t.workspace_id = p_id and t.active;
  update manywolf.flows f set status = 'paused', updated_at = now() where f.workspace_id = p_id and f.status = 'active';
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('fluxos', v_n);
  update manywolf.flow_runs r
  set status = 'expired', finished_at = now(), next_run_at = null, waiting_until = null,
      last_error = 'Empresa arquivada; o fluxo foi encerrado.', updated_at = now()
  where r.workspace_id = p_id and r.status in ('running', 'waiting_input', 'waiting_delay');
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('execucoes', v_n);
  update manywolf.messages m
  set status = 'failed', error_code = 'workspace_archived', error_message = 'Não enviada: a empresa foi arquivada.'
  where m.workspace_id = p_id and m.direction = 'outbound' and m.status = 'pending' and m.provider_message_id is null;
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('mensagens', v_n);
  update manywolf.public_replies p
  set status = 'failed', error_code = 'workspace_archived', error_message = 'Não enviada: a empresa foi arquivada.'
  where p.workspace_id = p_id and p.status = 'pending' and p.provider_reply_id is null;
  get diagnostics v_n = row_count;
  v_out := v_out || jsonb_build_object('respostas_publicas', v_n);

  insert into manywolf.workspace_access_log (workspace_id, user_id, action) values (p_id, auth.uid(), 'archive');
  return jsonb_build_object('id', p_id, 'archived_at', v_at, 'ja_arquivada', false, 'pausados', v_out);
end
$$;

-- restaurar não religa nada: tudo continua pausado (cada coisa volta pelo botão de retomar de hoje)
create function manywolf.workspace_restore(p_id uuid)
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

-- j) grants: a tela chama a lista, as 5 de conta e is_wolf_staff; o código só pela Edge (service_role)
revoke execute on function manywolf.wolf_staff_email_ok(text), manywolf.is_wolf_staff(),
  manywolf.wolf_staff_code_hash(uuid, text), manywolf.wolf_staff_code_issue(uuid),
  manywolf.wolf_staff_code_confirm(uuid, text), manywolf.workspace_name_check(text),
  manywolf.workspace_name_taken(text, uuid), manywolf.workspaces_list(text, boolean),
  manywolf.workspace_create(text, text), manywolf.workspace_enter(uuid), manywolf.workspace_rename(uuid, text),
  manywolf.workspace_archive(uuid), manywolf.workspace_restore(uuid)
  from public, anon, authenticated;
grant execute on function manywolf.wolf_staff_email_ok(text) to service_role;
grant execute on function manywolf.wolf_staff_code_issue(uuid), manywolf.wolf_staff_code_confirm(uuid, text)
  to service_role;
grant execute on function manywolf.is_wolf_staff(), manywolf.workspaces_list(text, boolean),
  manywolf.workspace_create(text, text), manywolf.workspace_enter(uuid), manywolf.workspace_rename(uuid, text),
  manywolf.workspace_archive(uuid), manywolf.workspace_restore(uuid)
  to authenticated, service_role;

commit;
