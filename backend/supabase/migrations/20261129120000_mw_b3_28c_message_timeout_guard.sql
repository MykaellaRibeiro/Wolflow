begin;

-- B3.28c: achados do Codex na revisão da B3.28 (ee3e17f).
-- a) O tempo sem resposta do nó de mensagem (timeout_minutes, inteiro de 1 a 1380) só era conferido pelo validador da
--    Edge (supabase/functions/_shared/flow-graph.ts:784): a save_flow_draft e a publish_flow_version chamadas direto
--    gravavam 0, 1381 e 1,5. Agora as duas recusam com 22023 ("O tempo sem resposta do nó de mensagem precisa ser um
--    número inteiro de 1 a 1380 minutos."), pela auxiliar flow_message_timeouts_ok (sem grant). O resto dos corpos é o
--    da B3.11b, com o PT409 no conflito; create or replace mantém os grants.
-- a2) Achado do Codex na B3.20d/e (a71a095, 729c239): quantidade e combinação dos anexos só no TypeScript
--    (supabase/functions/mw-flow-publish/handler.ts:66); a publish_flow_version direta publicava 11 imagens e imagem +
--    vídeo. Agora recusa com 22023 ("A mensagem pode ter de 1 a 10 imagens ou um único vídeo, áudio ou PDF."), depois da
--    conferência dos arquivos da B3.20c.
-- b) Toque no botão e prazo do nó de mensagem: vencia quem o worker processasse primeiro, não quem chegou antes
--    (engine.ts:384). Nova advance_message_wait, chamada pelo motor no lugar da advance_run quando um nó de mensagem com
--    timeout_minutes é retomado por toque ou por prazo: sob o lock do run e depois o lock da conversa (a mesma chave da
--    ingest e da mark_message_sent; os RPCs do motor pegam o run antes da conversa, e a ingest só pega a conversa),
--    lê o horário do toque gravado pela ingest (messages.sent_at, o horário da Meta, como a enqueue_flow_resume já
--    compara, 20260928190000_mw_b2_7b_resume_fix.sql:88-93) e decide na mesma transação do avanço: toque com horário até
--    o prazo, inclusive igual, ganha do prazo; depois do prazo, o prazo ganha; qualquer que seja a ordem da fila. O job
--    que chama (o do toque ou o do prazo) move o run para o destino de quem ganha, então o resultado não depende de qual
--    dos dois é o dono naquela hora. Toque que a ingest grava depois dessa decisão não é arbitrado (chegou depois). O
--    avanço é o da advance_run (mesmo dono, mesmo compare-and-set). Só service_role.

-- guarda: save e publish são as da B3.11b, uma versão de cada, corpo pelo md5 do prosrc com CRLF convertido em LF e
-- recusado se sobrar \r; assinatura, retorno e atributos por igualdade; as funções novas ainda não existem
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname in ('flow_message_timeouts_ok', 'advance_message_wait')) then
    raise exception 'A flow_message_timeouts_ok ou a advance_message_wait já existe; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'save_flow_draft') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'save_flow_draft'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_flow_id uuid, p_graph jsonb, p_expected_revision bigint'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(updated_at timestamp with time zone, draft_revision bigint)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'a99b33c559d5fb0d9f7dbad3409280c4') then
    raise exception 'A save_flow_draft do banco não é a da B3.11b (20261121120000); nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'publish_flow_version') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'publish_flow_version'
         and pg_catalog.pg_get_function_identity_arguments(p.oid)
           = 'p_flow_id uuid, p_user_id uuid, p_graph jsonb, p_expected_revision bigint'
         and pg_catalog.pg_get_function_result(p.oid) = 'TABLE(version_id uuid, version integer)'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '04ee8d57d4ff55a2fe2754ca61ff9ebe') then
    raise exception 'A publish_flow_version do banco não é a da B3.11b (20261121120000); nada foi aplicado.';
  end if;
end
$$;

-- a) tempos sem resposta do grafo: todo nó send_message com timeout_minutes tem um número inteiro de 1 a 1380 (o JSON
-- 1.0 vale 1, como no validador); o cast só roda com o tipo number
create function manywolf.flow_message_timeouts_ok(p_graph jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select not exists (
    select 1
    from jsonb_array_elements(
      case when jsonb_typeof(p_graph -> 'nodes') = 'array' then p_graph -> 'nodes' else '[]'::jsonb end
    ) n
    where n ->> 'type' = 'send_message' and jsonb_typeof(n -> 'data') = 'object' and (n -> 'data') ? 'timeout_minutes'
      and not coalesce(
        case when jsonb_typeof(n -> 'data' -> 'timeout_minutes') = 'number'
             then (n -> 'data' ->> 'timeout_minutes')::numeric between 1 and 1380
                  and (n -> 'data' ->> 'timeout_minutes')::numeric % 1 = 0
        end, false)
  );
$$;

revoke execute on function manywolf.flow_message_timeouts_ok(jsonb) from public, anon, authenticated, service_role;

-- save: igual à B3.11b, mais o tempo sem resposta
create or replace function manywolf.save_flow_draft(p_flow_id uuid, p_graph jsonb, p_expected_revision bigint default null)
returns table (updated_at timestamptz, draft_revision bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_workspace_id uuid;
  v_status text;
  v_updated_at timestamptz;
  v_revision bigint;
  v_current bigint;
begin
  select f.workspace_id, f.status, f.draft_revision into v_workspace_id, v_status, v_current
  from manywolf.flows f
  where f.id = p_flow_id
  for update;

  -- fluxo inexistente e sem permissão respondem igual: não revela o que existe em outro workspace
  if not found or not manywolf.has_role(v_workspace_id, array['admin', 'editor']) then
    raise exception 'Sem permissão para este fluxo.' using errcode = '42501';
  end if;
  if v_status = 'archived' then
    raise exception 'Fluxo arquivado não pode ser editado.' using errcode = '22023';
  end if;
  if jsonb_typeof(p_graph) is distinct from 'object' or octet_length(p_graph::text) > 1048576 then
    raise exception 'O rascunho precisa ser um objeto de até 1 MB.' using errcode = '22023';
  end if;
  -- B3.28c: tempo sem resposta do nó de mensagem, inteiro de 1 a 1380, também no banco (o validador da Edge não é o
  -- único caminho de escrita)
  if not manywolf.flow_message_timeouts_ok(p_graph) then
    raise exception 'O tempo sem resposta do nó de mensagem precisa ser um número inteiro de 1 a 1380 minutos.'
      using errcode = '22023';
  end if;
  -- B3.11: com a revisão que o editor tem, só grava se ninguém salvou depois (outra aba ou outra pessoa); comparada sob
  -- o lock da linha, acima. Nula: grava como antes (o front ainda não manda; L.42 torna obrigatória)
  if p_expected_revision is not null and p_expected_revision is distinct from v_current then
    raise exception 'O rascunho foi alterado em outra aba ou por outra pessoa.' using errcode = 'PT409';
  end if;

  update manywolf.flows f
  set draft_graph = p_graph, draft_revision = f.draft_revision + 1, updated_at = now()
  where f.id = p_flow_id and f.workspace_id = v_workspace_id
  returning f.updated_at, f.draft_revision into v_updated_at, v_revision;
  return query select v_updated_at, v_revision;
end
$$;

-- publish: igual à B3.11b, mais o tempo sem resposta
create or replace function manywolf.publish_flow_version(p_flow_id uuid, p_user_id uuid, p_graph jsonb,
  p_expected_revision bigint)
returns table (version_id uuid, version int)
language plpgsql
security definer
set search_path = ''
as $$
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
$$;

-- b) retomada do nó de mensagem com timeout_minutes, arbitrada pelo horário do toque. p_targets (montado pelo motor
-- a partir do grafo do run): a marca de cada escolha do nó → o nó de destino, e 'timeout' → o destino do lembrete.
-- p_input: 'reply' (o job do toque; p_mark = a marca dele) ou 'timeout' (o job do prazo). Quem chama move o run para o
-- destino de QUEM GANHA, não para o próprio: o job do prazo, se o toque chegou a tempo, segue o botão tocado; o do
-- toque, se o toque veio depois do prazo vencido, segue o lembrete. Assim o resultado não depende de qual dos dois
-- jobs é o dono quando chama (a acquire_run dá o run ao último que o pega). moved true: avançou (passo completed, run
-- running, pela advance_run), com decided e next_node_id; moved false: não é dono, o run saiu da espera, não é este
-- nó, ou o prazo ainda não venceu sem toque gravado (o mesmo false da advance_run)
create function manywolf.advance_message_wait(p_run_id uuid, p_node_id text, p_targets jsonb, p_input text,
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
  -- toque do próprio job vale mesmo sem a mensagem gravada (como antes)
  if v_reply_at is not null and v_reply_at <= v_until then
    v_decided := 'reply';
    v_target := p_targets ->> v_reply_mark;
  elsif v_until <= now() then
    v_decided := 'timeout';
    v_target := p_targets ->> 'timeout';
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

revoke execute on function manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.advance_message_wait(uuid, text, jsonb, text, text, bigint, uuid) to service_role;

commit;
