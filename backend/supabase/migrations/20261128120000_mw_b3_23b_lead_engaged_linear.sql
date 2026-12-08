begin;

-- B3.23b: achado do Codex na revisão da B3.23 (eb49d12). A refresh_lead_engaged da B3.23
-- (20261117120000_mw_b3_23_lead_engaged_both_sides.sql:69-108) achava a marca com um EXISTS que, para cada mensagem do
-- contato, procurava entre todas as nossas: quando nenhuma satisfazia a regra (conversa ainda sem engajamento), eram
-- recebidas × enviadas comparações, de novo a cada chamada enquanto a marca fosse nula, sob o lock da conversa (3.000 ×
-- 3.000 = 9 milhões de pares, 2.625 ms no PGlite). Agora calcula uma vez a 1ª nossa enviada (min sent_at) e faz duas
-- buscas, cada uma passando uma vez pelas mensagens da conversa: (1) mensagem do contato depois da 1ª nossa enviada, ou
-- toque num botão nosso (postback com o payload do motor, "p" + 20 hexadecimais) ou quick reply, que só contam se
-- houver nossa enviada; (2) resposta que cita uma nossa enviada (reply_to.mid igual ao provider_message_id): o
-- conjunto dos provider_message_id das nossas enviadas é montado uma vez num objeto jsonb e cada citação é procurada
-- nele pela chave (busca binária), sem depender do plano (um semi-join sem estatísticas vira laço aninhado, de novo
-- recebidas × enviadas). É a mesma regra: "existe nossa enviada antes" é o mesmo que "depois da 1ª nossa enviada", e os
-- dois toques e a citação seguem pedindo uma nossa enviada. Mesma assinatura e retorno, create or replace sem overload,
-- sem grant (como antes: só as funções do banco chamam), SECURITY INVOKER e search_path vazio; a ingest_ig_event e a
-- mark_message_sent não mudam e seguem chamando sob o lock da conversa. Sem índice novo.

-- guarda: a refresh_lead_engaged do banco é a da B3.23, uma versão só, corpo pelo md5 do prosrc com CRLF convertido em
-- LF (09d8b3cf43dc34045601a8328afe89c2) e recusado se sobrar \r; assinatura, retorno e atributos por igualdade
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged') <> 1
     or not exists (
       select 1
       from pg_catalog.pg_proc p
       join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       join pg_catalog.pg_language l on l.oid = p.prolang
       where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_conversation_id uuid, p_workspace_id uuid'
         and pg_catalog.pg_get_function_result(p.oid) = 'boolean'
         and l.lanname = 'plpgsql' and p.provolatile = 'v' and not p.prosecdef
         and p.proconfig = array['search_path=""']
         and position(E'\r' in replace(p.prosrc, E'\r\n', E'\n')) = 0
         and md5(replace(p.prosrc, E'\r\n', E'\n')) = '09d8b3cf43dc34045601a8328afe89c2') then
    raise exception 'A refresh_lead_engaged do banco não é a da B3.23 (20261117120000); nada foi aplicado.';
  end if;
end
$$;

-- quando o contato engajou, recalculado pela conversa inteira; true = gravou a marca agora
create or replace function manywolf.refresh_lead_engaged(p_conversation_id uuid, p_workspace_id uuid)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_first timestamptz;
  v_sent jsonb;
  v_at timestamptz;
begin
  if not exists (
    select 1 from manywolf.conversations c
    where c.id = p_conversation_id and c.workspace_id = p_workspace_id and c.channel = 'instagram'
      and c.lead_engaged_at is null
  ) then
    return false;
  end if;

  -- B3.23b: a 1ª nossa enviada, uma vez; sem nenhuma, nada conta (as 4 regras pedem uma nossa enviada)
  select min(o.sent_at) into v_first
  from manywolf.messages o
  where o.conversation_id = p_conversation_id and o.workspace_id = p_workspace_id
    and o.direction = 'outbound' and o.sent_at is not null;
  if v_first is null then
    return false;
  end if;

  -- o conjunto dos ids das nossas enviadas, uma vez (chaves de um objeto jsonb: a busca por chave é binária)
  select jsonb_object_agg(o.provider_message_id, true) into v_sent
  from manywolf.messages o
  where o.conversation_id = p_conversation_id and o.workspace_id = p_workspace_id
    and o.direction = 'outbound' and o.sent_at is not null and o.provider_message_id is not null;

  -- (1) depois da 1ª nossa enviada, botão nosso ou quick reply; (2) citação de uma nossa enviada, pelo conjunto
  select least(
    (select min(i.sent_at)
     from manywolf.messages i
     where i.conversation_id = p_conversation_id and i.workspace_id = p_workspace_id
       and i.direction = 'inbound' and i.sent_at is not null
       and (i.sent_at > v_first
            or (i.raw_payload -> 'postback' ->> 'payload') ~ '^p[0-9a-f]{20}$'
            or (i.raw_payload -> 'message') ? 'quick_reply')),
    (select min(i.sent_at)
     from manywolf.messages i
     where v_sent is not null
       and i.conversation_id = p_conversation_id and i.workspace_id = p_workspace_id
       and i.direction = 'inbound' and i.sent_at is not null
       and v_sent ? (i.raw_payload -> 'message' -> 'reply_to' ->> 'mid')))
  into v_at;
  if v_at is null then
    return false;
  end if;

  update manywolf.conversations c
  set lead_engaged_at = v_at
  where c.id = p_conversation_id and c.workspace_id = p_workspace_id and c.channel = 'instagram'
    and c.lead_engaged_at is null;
  return found;
end
$$;

commit;
