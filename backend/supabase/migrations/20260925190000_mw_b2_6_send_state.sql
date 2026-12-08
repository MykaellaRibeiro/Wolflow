begin;

-- a) reserva 1 vaga de private reply na hora corrente (750 por hora por conta)
-- regra: docs/instagram-integracao.md › Envio e retry
create function manywolf.reserve_private_reply_slot(p_ig_account_id uuid)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_window timestamptz;
begin
  insert into manywolf.ig_rate_counters as r (ig_account_id, window_start, count)
  values (p_ig_account_id, date_trunc('hour', now()), 1)
  on conflict (ig_account_id, window_start) do update
    set count = r.count + 1
    where r.count < 750
  returning r.window_start into v_window;
  -- sem linha devolvida = limite atingido: null
  return v_window;
end
$$;

-- b) devolve a vaga quando o envio falhou antes de sair; nunca fica negativo
create function manywolf.release_private_reply_slot(p_ig_account_id uuid, p_window_start timestamptz)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.ig_rate_counters r
  set count = r.count - 1
  where r.ig_account_id = p_ig_account_id and r.window_start = p_window_start and r.count > 0;
end
$$;

-- c) grava o mid da mensagem enviada e aplica o que chegou antes dele:
-- pending_message_states do mid (deleted vence read) e o watermark de leitura da conversa.
-- Mesmos locks e mesma ordem do ingest_ig_event: conversa (conta + contato), depois mid.
create function manywolf.mark_message_sent(p_message_id uuid, p_provider_message_id text, p_sent_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_conversation_id uuid;
  v_ig_account_id uuid;
  v_contact_id uuid;
  v_direction text;
  v_status text;
  v_mid text;
  v_body text;
  v_states text[];
  v_watermark timestamptz;
  v_final text;
begin
  if p_provider_message_id is null or btrim(p_provider_message_id) = '' or p_sent_at is null then
    raise exception 'O id da mensagem no Instagram e o horário de envio são obrigatórios.' using errcode = '22023';
  end if;

  select m.workspace_id, m.conversation_id into v_workspace_id, v_conversation_id
  from manywolf.messages m
  where m.id = p_message_id;
  if not found then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;

  select c.ig_account_id, c.contact_id into v_ig_account_id, v_contact_id
  from manywolf.conversations c
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;
  if v_ig_account_id is null then
    raise exception 'A mensagem não é de uma conversa do Instagram.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_ig_account_id::text || ':' || v_contact_id::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('message:instagram:' || p_provider_message_id, 0));

  select m.direction, m.status, m.provider_message_id, m.body into v_direction, v_status, v_mid, v_body
  from manywolf.messages m
  where m.id = p_message_id and m.workspace_id = v_workspace_id
  for update;

  -- repetir a mesma chamada devolve o status atual
  if v_mid = p_provider_message_id then
    return v_status;
  end if;
  if v_direction <> 'outbound' or v_status not in ('pending', 'sending') or v_mid is not null then
    raise exception 'A mensagem não está aguardando envio.' using errcode = '22023';
  end if;

  with consumidos as (
    delete from manywolf.pending_message_states p
    where p.workspace_id = v_workspace_id and p.provider = 'instagram' and p.provider_message_id = p_provider_message_id
    returning p.state
  )
  select array_agg(state) into v_states from consumidos;

  select c.last_read_watermark into v_watermark
  from manywolf.conversations c
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

  v_final := case
    when 'deleted' = any (v_states) then 'deleted'
    when 'read' = any (v_states) or p_sent_at <= v_watermark then 'read'
    else 'sent'
  end;

  update manywolf.messages m
  set status = v_final, provider = 'instagram', provider_message_id = p_provider_message_id, sent_at = p_sent_at
  where m.id = p_message_id and m.workspace_id = v_workspace_id;

  -- preview só muda se a mensagem não for mais antiga que a última
  update manywolf.conversations c
  set last_message_at = greatest(c.last_message_at, p_sent_at),
      last_message_preview = case when c.last_message_at is null or p_sent_at >= c.last_message_at
                                  then left(v_body, 120) else c.last_message_preview end
  where c.id = v_conversation_id and c.workspace_id = v_workspace_id;

  return v_final;
end
$$;

-- d) grava a falha; mensagem já enviada, lida ou apagada não muda
create function manywolf.mark_message_failed(p_message_id uuid, p_error_code text, p_error_message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update manywolf.messages m
  set status = 'failed', error_code = p_error_code, error_message = p_error_message
  where m.id = p_message_id and m.status in ('pending', 'sending', 'failed');

  if not found and not exists (select 1 from manywolf.messages m where m.id = p_message_id) then
    raise exception 'Mensagem não encontrada.' using errcode = 'P0002';
  end if;
end
$$;

revoke execute on function manywolf.reserve_private_reply_slot(uuid) from public, anon, authenticated;
revoke execute on function manywolf.release_private_reply_slot(uuid, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.mark_message_sent(uuid, text, timestamptz) from public, anon, authenticated;
revoke execute on function manywolf.mark_message_failed(uuid, text, text) from public, anon, authenticated;
grant execute on function manywolf.reserve_private_reply_slot(uuid) to service_role;
grant execute on function manywolf.release_private_reply_slot(uuid, timestamptz) to service_role;
grant execute on function manywolf.mark_message_sent(uuid, text, timestamptz) to service_role;
grant execute on function manywolf.mark_message_failed(uuid, text, text) to service_role;

commit;
