begin;

-- B3.28d: último achado do Codex na B3.28, pela revisão da B3.28c (f76637c). O fallback da advance_message_wait
-- (20261129120000_mw_b3_28c_message_timeout_guard.sql:384) aceitava a resposta do próprio job antes do prazo mesmo com
-- um toque gravado depois do prazo, se o relógio do banco ainda não tinha vencido (prazo now() + 1 s e toque com horário
-- da Meta now() + 2 s davam moved true e decided reply). Agora, com toque válido gravado depois do prazo e o prazo ainda
-- não vencido no banco, a função não decide: devolve {moved: false, aguardar: true}, o run segue em espera e o job do
-- prazo, quando vencer, decide pelo prazo. Toque até o prazo, inclusive igual, continua ganhando em qualquer ordem; sem
-- toque gravado, o toque do próprio job antes do prazo vale como antes. O motor já trata o moved false (o job termina
-- sem mover o run, supabase/functions/mw-job-worker/engine.ts:276); não muda. Mesma assinatura, create or replace
-- (grants mantidos: só service_role).

-- guarda: a advance_message_wait do banco é a da B3.28c, uma versão só, corpo pelo md5 do prosrc com CRLF convertido em
-- LF (50405a9ced806b962148e38083d94261) e recusado se sobrar \r; assinatura, retorno e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'advance_message_wait') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'advance_message_wait'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_run_id uuid, p_node_id text, p_targets jsonb, p_input text, p_mark text, p_job_id bigint, p_claim_token uuid'
         and pg_catalog.pg_get_function_result(p.oid) = 'jsonb'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '50405a9ced806b962148e38083d94261') then
    raise exception 'A advance_message_wait do banco não é a da B3.28c (20261129120000); nada foi aplicado.';
  end if;
end
$$;

-- igual à B3.28c, menos o fallback com toque gravado depois do prazo
create or replace function manywolf.advance_message_wait(p_run_id uuid, p_node_id text, p_targets jsonb, p_input text,
  p_mark text, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_contact_id uuid;
  v_status text;
  v_current text;
  v_until timestamptz;
  v_account_id uuid;
  v_entered_at timestamptz;
  v_reply_at timestamptz;
  v_reply_mark text;
  v_decided text;
  v_target text;
  v_moved boolean;
begin
  if p_input is null or p_input not in ('reply', 'timeout') or jsonb_typeof(p_targets) is distinct from 'object' then
    raise exception 'Retomada inválida.' using errcode = '22023';
  end if;

  -- 1º lock: run (a ordem dos RPCs do motor)
  select r.workspace_id, r.contact_id, r.status, r.current_node_id, r.waiting_until
    into v_workspace_id, v_contact_id, v_status, v_current, v_until
  from manywolf.flow_runs r
  where r.id = p_run_id
  for update;
  if not found then
    raise exception 'Execução não encontrada.' using errcode = 'P0002';
  end if;
  if not manywolf.is_run_owner(p_run_id, p_job_id, p_claim_token)
     or v_status <> 'waiting_input' or v_current is distinct from p_node_id or v_until is null then
    return jsonb_build_object('moved', false);
  end if;

  -- 2º lock: a conversa (conta + contato), a mesma chave da ingest; o toque que a ingest está gravando entra antes
  -- desta leitura ou depois desta decisão
  select t.ig_account_id into v_account_id
  from manywolf.flow_runs r
  join manywolf.flow_triggers t on t.id = r.trigger_id and t.workspace_id = r.workspace_id
  where r.id = p_run_id;
  perform pg_advisory_xact_lock(hashtextextended(v_account_id::text || ':' || v_contact_id::text, 0));

  -- o toque vale da entrada na espera atual em diante (a mesma regra da enqueue_flow_resume)
  select max(s.created_at) into v_entered_at
  from manywolf.flow_run_steps s
  where s.run_id = p_run_id and s.workspace_id = v_workspace_id and s.node_id = p_node_id and s.status = 'entered';
  -- o 1º toque numa escolha deste nó (marca de p_targets; a chave 'timeout' não é marca: as marcas são "p" + 20 hex)
  select m.sent_at,
         coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
    into v_reply_at, v_reply_mark
  from manywolf.messages m
  join manywolf.conversations c on c.id = m.conversation_id and c.workspace_id = m.workspace_id
  where c.workspace_id = v_workspace_id and c.ig_account_id = v_account_id and c.contact_id = v_contact_id
    and m.direction = 'inbound' and m.sent_at is not null
    and (v_entered_at is null or m.sent_at >= v_entered_at)
    and coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
        ~ '^p[0-9a-f]{20}$'
    and p_targets ? coalesce(m.raw_payload -> 'postback' ->> 'payload', m.raw_payload -> 'message' -> 'quick_reply' ->> 'payload')
  order by m.sent_at, m.id
  limit 1;

  -- toque até o prazo (inclusive) ganha; com o prazo vencido e sem toque a tempo, o prazo ganha; antes do prazo, o
  -- toque do próprio job vale só sem toque gravado (como antes); B3.28d: com toque gravado depois do prazo e o relógio
  -- do banco ainda antes dele (diferença entre o relógio da Meta e o nosso), não decide pela resposta: aguarda o job do
  -- prazo, que decide pelo prazo
  if v_reply_at is not null and v_reply_at <= v_until then
    v_decided := 'reply';
    v_target := p_targets ->> v_reply_mark;
  elsif v_until <= now() then
    v_decided := 'timeout';
    v_target := p_targets ->> 'timeout';
  elsif v_reply_at is not null then
    return jsonb_build_object('moved', false, 'aguardar', true);
  elsif p_input = 'reply' and p_mark is not null and p_targets ? p_mark then
    v_decided := 'reply';
    v_target := p_targets ->> p_mark;
  end if;
  if v_target is null then
    return jsonb_build_object('moved', false);
  end if;

  v_moved := manywolf.advance_run(p_run_id, p_node_id, 'completed', v_target, 'running', null, null, null,
    p_job_id, p_claim_token);
  if not v_moved then
    return jsonb_build_object('moved', false);
  end if;
  return jsonb_build_object('moved', true, 'decided', v_decided, 'next_node_id', v_target);
end
$$;

commit;
