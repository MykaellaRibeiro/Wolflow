begin;

-- B19f: os 3 achados do Codex da B19e (f7db64b, APROVADO COM RESSALVAS; decisão do tech lead de 10/11).
-- 1) [BUG] wa_group_create_now pega o lock do número (mw_wa_group_create:<conta>) antes de conferir conta, apoio e
--    trava: com outra criação segurando o lock, quem espera confere tudo depois, com o que ela gravou (antes, a conta, o
--    apoio e a trava eram conferidos antes de esperar e a chamada podia gravar o avulso com a conta desconectada ou a
--    trava fechada na espera).
-- 2) [SUGGESTION] run_wa_rotations só lê e trava o grupo automático e o avulso com a criação pendente (creating ou
--    unknown): o avulso pronto ou que falhou não entra mais no laço a cada 5 min.
-- 3) [NIT] o aviso de falha do avulso tem tipo e texto próprios, na apply_wa_group_created e no run_wa_rotations:
--    wa_group_create_failed "Não foi possível criar o grupo "<nome>". Confira o número e o número de apoio e tente de
--    novo." (tipo próprio: o aviso de mesmo tipo não lido em 24 h não duplica, e o do grupo automático não esconde o
--    do avulso). O aviso do telefone de apoio recusado (http_400, B19d) continua o mesmo para os dois.
-- create or replace das 3 funções com o corpo de hoje (md5 com CRLF trocado por LF) e só os trechos marcados B19f;
-- mesmas assinaturas, respostas, atributos e grants. Nenhuma Edge muda.

-- a) guarda: B19f já no banco recusa; as 3 funções numa versão cada, com o md5 (LF) de hoje
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'wa_group_create_now'
                  and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'b4d9ee4904ea288512dc5b3b230e06e5') then
    raise exception 'A B19f já está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('wa_group_create_now', 'run_wa_rotations', 'apply_wa_group_created')
             group by p.proname having count(*) <> 1)
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'wa_group_create_now'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'b4281289685b6f0f432d988000cb3342')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'run_wa_rotations'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'd80f4c1a820feb5aaa6d4d8fe26f17db')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_created'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '6641db3f0373c2f0f35d026279433939') then
    raise exception 'wa_group_create_now, run_wa_rotations ou apply_wa_group_created diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) as 3 funções de hoje com os trechos B19f
-- wa_group_create_now: a de 20270145120000, com o trecho B19f
create or replace function manywolf.wa_group_create_now(p_workspace_id uuid, p_wa_account_id uuid, p_name text,
  p_description text, p_picture_asset_id uuid, p_only_admins_send boolean, p_only_admins_edit boolean,
  p_support_account_id uuid, p_support_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_max_groups constant int := 500;
  c_daily_max constant int := 5;
  v_name text := btrim(coalesce(p_name, ''));
  v_desc text := nullif(btrim(coalesce(p_description, '')), '');
  v_tel text := nullif(regexp_replace(coalesce(p_support_phone, ''), '[[:space:]().-]', '', 'g'), '');
  v_phone text;
  v_status text;
  v_gate text;
  v_code text;
  v_id uuid;
  v_rg uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor criam grupos.' using errcode = '42501';
  end if;
  -- B19f: o lock do número vem antes de conferir conta, apoio e trava (Codex da B19e): com outra criação
  -- segurando o lock, quem espera confere tudo depois, com o que ela gravou
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_group_create:' || coalesce(p_wa_account_id::text, ''), 0));
  select a.status into v_status from manywolf.wa_accounts a
  where a.id = p_wa_account_id and a.workspace_id = p_workspace_id and a.provider = 'evolution'
    and a.removed_at is null;
  if not found then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if char_length(v_name) not between 1 and 90 then
    raise exception 'O nome tem de 1 a 90 caracteres.' using errcode = '22023';
  end if;
  if v_desc is not null and char_length(v_desc) > 2048 then
    raise exception 'A descrição tem até 2048 caracteres.' using errcode = '22023';
  end if;
  if v_status is distinct from 'connected' then
    raise exception 'O número precisa estar conectado.' using errcode = '22023';
  end if;
  -- o apoio, como na B19b e na B19d: um número conectado do workspace ou o telefone de alguém da equipe, nunca os dois
  if p_support_account_id is not null and v_tel is not null then
    raise exception 'Escolha só um número de apoio: um número conectado ou um telefone.' using errcode = '22023';
  end if;
  if v_tel is not null then
    if v_tel !~ '^\+55[1-9]{2}9?[0-9]{8}$' then
      raise exception 'Digite o telefone de apoio com +55, DDD e número, por exemplo +55 11 91234-5678.' using errcode = '22023';
    end if;
    v_phone := substr(v_tel, 2);
    if exists (select 1 from manywolf.wa_accounts a where a.id = p_wa_account_id
               and regexp_replace(coalesce(a.phone, ''), '[^0-9]', '', 'g') = v_phone) then
      raise exception 'O telefone de apoio precisa ser diferente do número que cria o grupo.' using errcode = '22023';
    end if;
  elsif p_support_account_id is null or p_support_account_id = p_wa_account_id or not exists (
      select 1 from manywolf.wa_accounts a where a.id = p_support_account_id and a.workspace_id = p_workspace_id
        and a.status = 'connected' and a.removed_at is null and a.phone is not null) then
    raise exception 'Escolha um 2º número conectado para entrar nos grupos novos como admin.' using errcode = '22023';
  end if;
  if p_picture_asset_id is not null and not exists (
      select 1 from manywolf.flow_assets a where a.id = p_picture_asset_id and a.workspace_id = p_workspace_id
        and a.kind = 'image' and a.mime in ('image/png', 'image/jpeg') and a.uploaded_at is not null) then
    raise exception 'Use uma imagem PNG ou JPG já enviada.' using errcode = '22023';
  end if;
  -- a mesma trava do grupo automático (closed, test, open)
  select g.mode into v_gate from manywolf.wa_group_create_gate g where g.id;
  if coalesce(v_gate, 'closed') = 'closed' then
    raise exception 'A criação de grupos pelo WolFlow está desligada pela Wolf.' using errcode = '22023';
  end if;
  if v_gate = 'test' and left(v_name, 8) <> 'MW teste' then
    raise exception 'Com a criação em teste, o nome do grupo precisa começar com "MW teste".' using errcode = '22023';
  end if;
  -- por número, somando automáticos e avulsos (sob o lock do número, pego acima): uma criação por vez, 60 min entre
  -- tentativas e até 5 em 24 h
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = p_wa_account_id and rg.group_id is null
               and rg.state in ('creating', 'unknown')) then
    raise exception 'Este número já está criando um grupo. Espere ele ficar pronto.' using errcode = '22023';
  end if;
  if exists (select 1 from manywolf.wa_rotation_groups rg
             where rg.wa_account_id = p_wa_account_id and rg.attempt_at > now() - interval '60 minutes') then
    raise exception 'Espere 60 minutos entre um grupo novo e outro neste número.' using errcode = '22023';
  end if;
  if (select count(*) from manywolf.wa_rotation_groups rg
      where rg.wa_account_id = p_wa_account_id and rg.attempt_at > now() - interval '24 hours') >= c_daily_max then
    raise exception 'Este número já criou 5 grupos nas últimas 24 horas. Tente de novo amanhã.' using errcode = '22023';
  end if;
  if (select count(*) from manywolf.wa_groups g
      where g.wa_account_id = p_wa_account_id and g.self_is_member) >= c_max_groups then
    raise exception 'Este número chegou a 500 grupos ativos.' using errcode = '22023';
  end if;

  loop
    v_code := manywolf.wa_rotation_code();
    begin
      insert into manywolf.wa_rotations (workspace_id, wa_account_id, support_account_id, support_phone, name_base,
        description, picture_asset_id, only_admins_send, only_admins_edit, entry_code, created_by, kind)
      values (p_workspace_id, p_wa_account_id, case when v_phone is null then p_support_account_id end, v_phone, v_name,
        v_desc, p_picture_asset_id, coalesce(p_only_admins_send, true), coalesce(p_only_admins_edit, true), v_code,
        auth.uid(), 'avulso')
      returning id into v_id;
      exit;
    exception when unique_violation then
      -- código repetido (raríssimo): sorteia outro
      null;
    end;
  end loop;
  -- o nome exato, sem numeração
  insert into manywolf.wa_rotation_groups (workspace_id, rotation_id, wa_account_id, position, subject, state,
    create_token)
  values (p_workspace_id, v_id, p_wa_account_id, 1, v_name, 'creating', gen_random_uuid())
  returning id into v_rg;
  perform manywolf.enqueue_wa_job(p_workspace_id, 'wa_group_create', v_rg,
    jsonb_build_object('wa_account_id', p_wa_account_id, 'rotation_group_id', v_rg), interval '1 minute');
  return jsonb_build_object('id', v_id);
end
$$;

-- run_wa_rotations: a de 20270145120000, com o trecho B19f
create or replace function manywolf.run_wa_rotations()
returns int
language plpgsql
security definer
set search_path = ''
as $$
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
$$;

-- apply_wa_group_created: a de 20270135120000, com o trecho B19f
create or replace function manywolf.apply_wa_group_created(p_rotation_group_id uuid, p_workspace_id uuid, p_token uuid,
  p_outcome text, p_group_jid text, p_code text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rot uuid;
  v_rg manywolf.wa_rotation_groups%rowtype;
  v_g uuid;
begin
  if p_outcome is null or p_outcome not in ('created', 'failed', 'unknown') then
    raise exception 'apply_wa_group_created: resultado created, failed ou unknown' using errcode = '22023';
  end if;
  if p_outcome = 'created' and (p_group_jid is null or p_group_jid !~ '^[0-9]+(-[0-9]+)?@g\.us$') then
    raise exception 'apply_wa_group_created: grupo fora do formato' using errcode = '22023';
  end if;
  select rg.rotation_id into v_rot from manywolf.wa_rotation_groups rg
  where rg.id = p_rotation_group_id and rg.workspace_id = p_workspace_id;
  if v_rot is null then
    return 'not_owner';
  end if;
  perform 1 from manywolf.wa_rotations r where r.id = v_rot for update;
  select * into v_rg from manywolf.wa_rotation_groups rg where rg.id = p_rotation_group_id for update;
  if v_rg.state <> 'creating' or v_rg.group_id is not null or v_rg.attempt_at is null
     or v_rg.create_token is distinct from p_token then
    return 'not_owner';
  end if;
  if p_outcome = 'created' then
    insert into manywolf.wa_groups as g (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin)
    values (v_rg.workspace_id, v_rg.wa_account_id, p_group_jid, v_rg.subject, true, true)
    on conflict on constraint wa_groups_account_jid_key do update
      set subject = excluded.subject, self_is_member = true, self_is_admin = true, updated_at = now()
    returning g.id into v_g;
    update manywolf.wa_rotation_groups rg set group_id = v_g, error_code = null, updated_at = now()
    where rg.id = v_rg.id;
    return 'created';
  end if;
  if p_outcome = 'failed' then
    update manywolf.wa_rotation_groups rg
    set state = 'failed', error_code = left(coalesce(p_code, 'recusado'), 40), updated_at = now()
    where rg.id = v_rg.id;
    -- B19d: com o telefone de apoio, a recusa do WhatsApp (http_400: a Evolution descarta número sem WhatsApp e o grupo
    -- fica sem participante) vira um aviso claro; o telefone nunca entra no aviso
    if p_code = 'http_400' and exists (select 1 from manywolf.wa_rotations r where r.id = v_rot
                                       and r.support_phone is not null) then
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_rotation_support_phone',
        'O número de apoio não tem WhatsApp ou recusou o grupo.');
    -- B19f: o aviso do grupo avulso tem tipo e texto próprios (Codex da B19e)
    elsif exists (select 1 from manywolf.wa_rotations r where r.id = v_rot and r.kind = 'avulso') then
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_group_create_failed',
        'Não foi possível criar o grupo "' || v_rg.subject
        || '". Confira o número e o número de apoio e tente de novo.');
    else
      perform manywolf.notify_workspace(v_rg.workspace_id, 'wa_rotation_create_failed',
        'O WolFlow não conseguiu criar o próximo grupo de um grupo automático. Ele tenta de novo depois do intervalo.');
    end if;
    return 'failed';
  end if;
  perform manywolf.wa_rotation_mark_unknown(v_rg.id);
  return 'unknown';
end
$$;

commit;
