begin;

-- Correções da B1.11 (B1.11b) sobre 20260930140000_mw_b1_11_tags_failed_jobs.sql, mesmas assinaturas e retornos:
-- a) job_failure_text: kind que envia à Meta (send_manual_message, run_flow) nunca diz que a mensagem não saiu;
-- b) create_tag e rename_tag aparam com a classe de espaço do envio manual
--    (20260930130000_mw_b3_3b_manual_send_fixes.sql:48) e juntam espaços internos num só, em tag_name_normalize;
-- c) delete_tag só bloqueia pela referência real do grafo (flow_graph_uses_tag): ação add_tag/remove_tag com o tag_id
--    e regra de condição sobre tag (_shared/flow-graph.ts:26-35,472,504-505), com o lower(btrim) do motor
--    (20260929120000_mw_b2_8_nodes.sql:56,121);
-- d) regra única de erro nas 7 RPCs, nesta ordem: objeto ou workspace inexistente, de outro workspace ou usuário
--    não-membro → P0002 "não encontrado"; membro com papel sem permissão → 42501; depois as validações de negócio.

-- guarda: as 8 funções do banco têm de ser as da B1.11. Corpo comparado pelo md5 do prosrc; assinatura e search_path
-- por igualdade
do $$
declare
  v_expected constant text[] := array[
    ['create_tag', 'p_workspace_id uuid, p_name text', 'f533952cc3412ab53b621ce925f73e92'],
    ['rename_tag', 'p_tag_id uuid, p_name text', 'f50e8f2d3586ebd09ca5b61e150909e6'],
    ['delete_tag', 'p_tag_id uuid', 'f6758bedfe1302a34f9162d0a3c7bc89'],
    ['add_contact_tag', 'p_contact_id uuid, p_tag_id uuid', 'd643e1a9fe8c8cf7258e4476ca2c0460'],
    ['remove_contact_tag', 'p_contact_id uuid, p_tag_id uuid', '7a6e2569ea1f5b60fc08ca4b82eb0b48'],
    ['job_failure_text', 'p_kind text, p_last_error text', 'c53245bcda443de3bc42d1afab51396c'],
    ['list_failed_jobs', 'p_workspace_id uuid', '485aca51fe09d1f86807130c7dffe786'],
    ['retry_job', 'p_job_id bigint', '43d7f511b32fa7ffde3aaba05ff9b11d']];
  i int;
begin
  for i in 1 .. array_length(v_expected, 1) loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_expected[i][1]) <> 1
       or not exists (
         select 1
         from pg_catalog.pg_proc p
         join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = v_expected[i][1]
           and pg_catalog.pg_get_function_identity_arguments(p.oid) = v_expected[i][2]
           and p.proconfig = array['search_path=""']
           and md5(p.prosrc) = v_expected[i][3]) then
      raise exception 'A % do banco não é a da B1.11 (20260930140000); nada foi aplicado.', v_expected[i][1];
    end if;
  end loop;
end
$$;

-- b) nome de tag: apara nas pontas e junta num espaço só cada sequência interna da classe de espaço do envio manual
-- (20260930130000_mw_b3_3b_manual_send_fixes.sql:48; unificar as duas é pendência). Só espaço vira ''
create function manywolf.tag_name_normalize(p_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(
    regexp_replace(coalesce(p_name, ''),
      '^[\t\n\v\f\r    -     　﻿]+|[\t\n\v\f\r    -     　﻿]+$',
      '', 'g'),
    '[\t\n\v\f\r    -     　﻿]+', ' ', 'g')
$$;

-- c) referência real de tag no grafo: nó action add_tag/remove_tag com o tag_id, ou regra de condição com field tag.
-- Grafo fora do formato (rascunho não é validado) conta como sem referência. Mesma comparação do motor
create function manywolf.flow_graph_uses_tag(p_graph jsonb, p_tag_id uuid)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select exists (
    select 1
    from jsonb_array_elements(case when jsonb_typeof(p_graph->'nodes') = 'array' then p_graph->'nodes'
                                   else '[]'::jsonb end) n
    where (n->>'type' = 'action' and n->'data'->>'kind' in ('add_tag', 'remove_tag')
           and lower(btrim(n->'data'->>'tag_id')) = p_tag_id::text)
       or (n->>'type' = 'condition' and exists (
             select 1
             from jsonb_array_elements(case when jsonb_typeof(n->'data'->'rules') = 'array' then n->'data'->'rules'
                                            else '[]'::jsonb end) r
             where r->>'field' = 'tag' and lower(btrim(r->>'value')) = p_tag_id::text)))
$$;

-- b, d) cria tag: workspace inexistente ou não-membro → P0002; papel sem admin ou editor → 42501; depois o nome
create or replace function manywolf.create_tag(p_workspace_id uuid, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := manywolf.tag_name_normalize(p_name);
  v_id uuid;
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para criar tag neste workspace.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 1 and 50 then
    raise exception 'O nome da tag precisa ter de 1 a 50 caracteres.' using errcode = '22023';
  end if;

  begin
    insert into manywolf.tags (workspace_id, name)
    values (p_workspace_id, v_name)
    returning id into v_id;
  exception when unique_violation then
    raise exception 'Já existe uma tag com esse nome.' using errcode = '23505';
  end;
  return v_id;
end
$$;

-- b) renomeia com o mesmo nome normalizado; a ordem de erro já era a da regra
create or replace function manywolf.rename_tag(p_tag_id uuid, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := manywolf.tag_name_normalize(p_name);
  v_workspace_id uuid;
begin
  select t.workspace_id into v_workspace_id
  from manywolf.tags t
  where t.id = p_tag_id
  for update;
  -- tag inexistente, de outro workspace ou de quem não é membro: a mesma resposta
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite editar tags.' using errcode = '42501';
  end if;
  if char_length(v_name) not between 1 and 50 then
    raise exception 'O nome da tag precisa ter de 1 a 50 caracteres.' using errcode = '22023';
  end if;

  begin
    update manywolf.tags t
    set name = v_name
    where t.id = p_tag_id and t.workspace_id = v_workspace_id;
  exception when unique_violation then
    raise exception 'Já existe uma tag com esse nome.' using errcode = '23505';
  end;
  return p_tag_id;
end
$$;

-- c) apaga a tag e as associações (FK com cascade); contatos ficam. Recusa se a tag é referência real no rascunho ou
-- na versão ativa de fluxo não arquivado, ou na versão de run ainda vivo
create or replace function manywolf.delete_tag(p_tag_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_flow_name text;
begin
  select t.workspace_id into v_workspace_id
  from manywolf.tags t
  where t.id = p_tag_id
  for update;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite editar tags.' using errcode = '42501';
  end if;

  select f.name into v_flow_name
  from manywolf.flows f
  where f.workspace_id = v_workspace_id
    and ((f.status <> 'archived'
          and (manywolf.flow_graph_uses_tag(f.draft_graph, p_tag_id)
               or exists (select 1 from manywolf.flow_versions v
                          where v.id = f.active_version_id and v.workspace_id = f.workspace_id
                            and manywolf.flow_graph_uses_tag(v.graph, p_tag_id))))
         or exists (select 1 from manywolf.flow_runs r
                    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
                    where v.flow_id = f.id and r.workspace_id = f.workspace_id
                      and r.status in ('running', 'waiting_input', 'waiting_delay')
                      and manywolf.flow_graph_uses_tag(v.graph, p_tag_id)))
  order by f.name, f.id
  limit 1;
  if found then
    raise exception 'Esta tag é usada no fluxo "%". Tire a tag do fluxo antes de apagar.', v_flow_name
      using errcode = '22023';
  end if;

  delete from manywolf.tags t
  where t.id = p_tag_id and t.workspace_id = v_workspace_id;
  return p_tag_id;
end
$$;

-- d) aplica tag em contato: contato e tag do workspace antes do papel. Devolve true se aplicou, false se já tinha
create or replace function manywolf.add_contact_tag(p_contact_id uuid, p_tag_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select c.workspace_id into v_workspace_id
  from manywolf.contacts c
  where c.id = p_contact_id;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;
  -- tag do workspace do contato; for share segura a tag contra um delete_tag simultâneo
  perform 1
  from manywolf.tags t
  where t.id = p_tag_id and t.workspace_id = v_workspace_id
  for share;
  if not found then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite marcar contatos.' using errcode = '42501';
  end if;

  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id)
  values (v_workspace_id, p_contact_id, p_tag_id)
  on conflict (contact_id, tag_id) do nothing;
  return found;
end
$$;

-- d) remove tag do contato: contato e tag do workspace antes do papel. false só quando o contato não tinha a tag
create or replace function manywolf.remove_contact_tag(p_contact_id uuid, p_tag_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
begin
  select c.workspace_id into v_workspace_id
  from manywolf.contacts c
  where c.id = p_contact_id;
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Contato não encontrado.' using errcode = 'P0002';
  end if;
  if not exists (select 1 from manywolf.tags t where t.id = p_tag_id and t.workspace_id = v_workspace_id) then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite marcar contatos.' using errcode = '42501';
  end if;

  delete from manywolf.contact_tags ct
  where ct.workspace_id = v_workspace_id and ct.contact_id = p_contact_id and ct.tag_id = p_tag_id;
  return found;
end
$$;

-- a) motivo legível do job com falha: só textos fixos, nunca o last_error. Kind que envia à Meta sempre com o texto
-- cauteloso: o envio pode ter chegado ao contato. Os outros como na B1.11
create or replace function manywolf.job_failure_text(p_kind text, p_last_error text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_kind in ('send_manual_message', 'run_flow')
      then 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.'
    when p_last_error = 'tentativas esgotadas: worker não finalizou'
      then 'O processamento travou e as tentativas acabaram.'
    when p_last_error like 'a Meta recusou%código 190)'
      then 'O acesso ao Instagram expirou. Reconecte a conta.'
    when p_last_error like 'a Meta recusou%'
      then 'O Instagram recusou o pedido.'
    when p_last_error like 'falha de rede:%'
      then 'Não conseguimos falar com o Instagram.'
    when p_kind = 'ig_token_refresh' then 'Não foi possível renovar o acesso ao Instagram.'
    when p_kind = 'ig_media_sync' then 'Não foi possível atualizar os posts do Instagram.'
    else 'A tarefa falhou.'
  end
$$;

-- d) jobs com falha do workspace: workspace inexistente ou não-membro → P0002; papel sem admin → 42501
create or replace function manywolf.list_failed_jobs(p_workspace_id uuid)
returns table (id bigint, kind text, status text, attempts int, failed_at timestamptz, reason text, can_retry boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin']) then
    raise exception 'Sem permissão para ver as tarefas deste workspace.' using errcode = '42501';
  end if;

  return query
  select j.id, j.kind, j.status, j.attempts, j.updated_at,
         manywolf.job_failure_text(j.kind, j.last_error),
         (j.kind in ('ig_token_refresh', 'ig_media_sync') and exists (
            select 1 from manywolf.ig_accounts a
            where a.id::text = j.payload->>'ig_account_id' and a.workspace_id = j.workspace_id
              and a.status = 'connected'))
  from manywolf.jobs j
  where j.workspace_id = p_workspace_id and j.status in ('dead', 'failed')
  order by j.updated_at desc, j.id desc
  limit 100;
end
$$;

-- d) reprocessa: job inexistente, sem workspace, de outro workspace ou não-membro → P0002; papel sem admin → 42501.
-- O resto como na B1.11: a mesma linha volta a pending com uma tentativa a mais; fora de dead ou failed, sem efeito
create or replace function manywolf.retry_job(p_job_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_kind text;
  v_status text;
  v_payload jsonb;
begin
  select j.workspace_id into v_workspace_id
  from manywolf.jobs j
  where j.id = p_job_id;
  if v_workspace_id is null or not manywolf.has_role(v_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Tarefa não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_workspace_id, array['admin']) then
    raise exception 'Seu papel neste workspace não permite reprocessar tarefas.' using errcode = '42501';
  end if;

  select j.kind, j.status, j.payload into v_kind, v_status, v_payload
  from manywolf.jobs j
  where j.id = p_job_id and j.workspace_id = v_workspace_id
  for update;
  if v_status not in ('dead', 'failed') then
    return jsonb_build_object('job_id', p_job_id, 'requeued', false);
  end if;
  if v_kind in ('run_flow', 'send_manual_message') then
    raise exception 'Esta tarefa envia mensagem ao contato e não é reprocessada: a mensagem pode ter chegado. Confira a conversa e, se precisar, envie de novo.'
      using errcode = '22023';
  end if;
  if v_kind not in ('ig_token_refresh', 'ig_media_sync') then
    raise exception 'Esta tarefa não pode ser reprocessada.' using errcode = '22023';
  end if;
  if not exists (select 1 from manywolf.ig_accounts a
                 where a.id::text = v_payload->>'ig_account_id' and a.workspace_id = v_workspace_id
                   and a.status = 'connected') then
    raise exception 'A conta do Instagram precisa ser reconectada antes de reprocessar.' using errcode = '22023';
  end if;

  update manywolf.jobs j
  set status = 'pending', max_attempts = j.attempts + 1, next_run_at = now(), locked_at = null, claim_token = null,
      updated_at = now()
  where j.id = p_job_id and j.workspace_id = v_workspace_id;
  return jsonb_build_object('job_id', p_job_id, 'requeued', true);
end
$$;

-- funções internas novas: só chamadas de dentro das RPCs (security definer); create or replace mantém as permissões
-- das 7 RPCs e de job_failure_text
revoke execute on function manywolf.tag_name_normalize(text) from public, anon, authenticated;
revoke execute on function manywolf.flow_graph_uses_tag(jsonb, uuid) from public, anon, authenticated;

commit;
