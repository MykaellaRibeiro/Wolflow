begin;

-- Tags e jobs com falha para o painel (B1.11).
-- Tags: escrita só por RPC (a RLS de tags e contact_tags é só select de membro, 20260924182200_mw_b1_6_core.sql:230-233;
-- a lista vem dela). Criar, renomear e apagar: admin ou editor, como o fluxo. Aplicar e remover em contato: admin ou
-- agent, como o envio manual. As instruções de contact_tags são as do nó add_tag/remove_tag
-- (20260929120000_mw_b2_8_nodes.sql:125-130). Tag em uso por fluxo não é apagada.
-- Jobs: lista e reprocessamento só para admin; last_error e payload nunca saem. Reprocessa só ig_token_refresh e
-- ig_media_sync (não enviam nada ao contato), com a conta connected; run_flow e send_manual_message nunca: o envio
-- pode ter chegado ao contato. Nenhuma função daqui altera mensagem ou run.

-- a) nome repetido sem diferença de maiúsculas no mesmo workspace. Guarda: repetido já gravado para tudo antes
do $$
begin
  if exists (select 1 from manywolf.tags t group by t.workspace_id, lower(t.name) having count(*) > 1) then
    raise exception 'Há tags com o mesmo nome (sem diferença de maiúsculas) no mesmo workspace; nada foi aplicado.';
  end if;
end
$$;
create unique index tags_workspace_lower_name_key on manywolf.tags (workspace_id, lower(name));

-- b) cria tag; só admin ou editor do workspace
create function manywolf.create_tag(p_workspace_id uuid, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_id uuid;
begin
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

-- c) renomeia; o motor e a inbox leem a tag pelo id, nada muda para eles
create function manywolf.rename_tag(p_tag_id uuid, p_name text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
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

-- d) apaga a tag e as associações (FK com cascade); contatos ficam. Recusa se o id aparece no rascunho ou na versão
-- ativa de fluxo não arquivado, ou na versão de run ainda vivo. Busca no texto do grafo em minúsculas, como o
-- lower(btrim) do nó (20260929120000_mw_b2_8_nodes.sql:121)
create function manywolf.delete_tag(p_tag_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_needle text := p_tag_id::text;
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
          and (strpos(lower(f.draft_graph::text), v_needle) > 0
               or exists (select 1 from manywolf.flow_versions v
                          where v.id = f.active_version_id and v.workspace_id = f.workspace_id
                            and strpos(lower(v.graph::text), v_needle) > 0)))
         or exists (select 1 from manywolf.flow_runs r
                    join manywolf.flow_versions v on v.id = r.flow_version_id and v.workspace_id = r.workspace_id
                    where v.flow_id = f.id and r.workspace_id = f.workspace_id
                      and r.status in ('running', 'waiting_input', 'waiting_delay')
                      and strpos(lower(v.graph::text), v_needle) > 0))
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

-- e) aplica tag em contato; só admin ou agent. Devolve true se aplicou, false se o contato já tinha a tag
create function manywolf.add_contact_tag(p_contact_id uuid, p_tag_id uuid)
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
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite marcar contatos.' using errcode = '42501';
  end if;
  -- tag do workspace do contato; for share segura a tag contra um delete_tag simultâneo
  perform 1
  from manywolf.tags t
  where t.id = p_tag_id and t.workspace_id = v_workspace_id
  for share;
  if not found then
    raise exception 'Tag não encontrada.' using errcode = 'P0002';
  end if;

  insert into manywolf.contact_tags (workspace_id, contact_id, tag_id)
  values (v_workspace_id, p_contact_id, p_tag_id)
  on conflict (contact_id, tag_id) do nothing;
  return found;
end
$$;

-- f) remove tag do contato; só admin ou agent. Devolve true se removeu, false se o contato não tinha a tag
create function manywolf.remove_contact_tag(p_contact_id uuid, p_tag_id uuid)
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
  if not manywolf.has_role(v_workspace_id, array['admin', 'agent']) then
    raise exception 'Seu papel neste workspace não permite marcar contatos.' using errcode = '42501';
  end if;

  delete from manywolf.contact_tags ct
  where ct.workspace_id = v_workspace_id and ct.contact_id = p_contact_id and ct.tag_id = p_tag_id;
  return found;
end
$$;

-- g) motivo legível do job com falha: só textos fixos, nunca o last_error. Reconhece o preso esgotado
-- (20260924195257_mw_b1_8a2_fix_review.sql:23) e os erros da Meta e de rede do token e dos posts
-- (mw-job-worker/token-refresh.ts:82,100, media-sync.ts:97,109); o resto vira o texto do kind
create function manywolf.job_failure_text(p_kind text, p_last_error text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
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
    when p_kind = 'run_flow' then 'O fluxo não pôde continuar para este contato.'
    when p_kind = 'send_manual_message' then 'A mensagem do atendente não foi enviada.'
    else 'A tarefa falhou.'
  end
$$;

-- h) jobs com falha do workspace, 100 mais recentes; só admin. Colunas fechadas: sem payload, last_error, dedupe_key
-- nem token. can_retry: kind reprocessável e conta connected
create function manywolf.list_failed_jobs(p_workspace_id uuid)
returns table (id bigint, kind text, status text, attempts int, failed_at timestamptz, reason text, can_retry boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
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

-- i) reprocessa a mesma linha (dedupe_key intacto): volta a pending com exatamente uma tentativa a mais; o claim_jobs
-- só pega attempts < max_attempts e o finish_job devolve a dead ao atingir (20260924195257_mw_b1_8a2_fix_review.sql:36,97).
-- Job fora de dead ou failed: sem efeito. O cron pega no minuto seguinte
create function manywolf.retry_job(p_job_id bigint)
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
  -- job inexistente, sem workspace (process_event), de outro workspace ou de quem não é admin: a mesma resposta
  if v_workspace_id is null or not manywolf.has_role(v_workspace_id, array['admin']) then
    raise exception 'Tarefa não encontrada.' using errcode = 'P0002';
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

revoke execute on function manywolf.create_tag(uuid, text) from public, anon;
revoke execute on function manywolf.rename_tag(uuid, text) from public, anon;
revoke execute on function manywolf.delete_tag(uuid) from public, anon;
revoke execute on function manywolf.add_contact_tag(uuid, uuid) from public, anon;
revoke execute on function manywolf.remove_contact_tag(uuid, uuid) from public, anon;
revoke execute on function manywolf.job_failure_text(text, text) from public, anon, authenticated;
revoke execute on function manywolf.list_failed_jobs(uuid) from public, anon;
revoke execute on function manywolf.retry_job(bigint) from public, anon;
grant execute on function manywolf.create_tag(uuid, text) to authenticated, service_role;
grant execute on function manywolf.rename_tag(uuid, text) to authenticated, service_role;
grant execute on function manywolf.delete_tag(uuid) to authenticated, service_role;
grant execute on function manywolf.add_contact_tag(uuid, uuid) to authenticated, service_role;
grant execute on function manywolf.remove_contact_tag(uuid, uuid) to authenticated, service_role;
grant execute on function manywolf.list_failed_jobs(uuid) to authenticated, service_role;
grant execute on function manywolf.retry_job(bigint) to authenticated, service_role;

commit;
