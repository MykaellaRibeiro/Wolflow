-- refresh_lead_engaged linear (B3.23b, 20261128120000). Antes dela: PENDENTE. Depois: (a) a mesma marca da regra da
-- B3.23 (o EXISTS de 20261117120000_mw_b3_23_lead_engaged_both_sides.sql:85-97, copiado aqui como pg_temp.mw_old) em
-- 150 conversas com históricos aleatórios (texto solto antes e depois da nossa, botão nosso e de fora, quick reply,
-- citação de mensagem nossa enviada, não enviada e de mid desconhecido, nossa sem sent_at, recebida sem sent_at), a
-- marca gravada sem mudar e as outras conversas sem efeito; os casos do teste da B3.23 rodam no próprio b3_23 contra a
-- função nova; (b) histórico crescente sem engajamento (N recebidas antes de N enviadas, N = 100 e 400): sem marca nos
-- dois, e o trabalho (linhas lidas de manywolf.messages pela transação, pg_stat_xact_user_tables) cresce na proporção
-- das linhas, não de recebidas × enviadas; com uma resposta depois da 1ª nossa, marca no horário dela; (c) uma versão,
-- atributos e grants de antes, e a ingest_ig_event e a mark_message_sent sem mudança. Tudo num bloco que termina em
-- raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w1 uuid;
  v_w2 uuid;
  v_acc uuid;
  v_t0 timestamptz := '2026-10-01 12:00:00+00';
  v_c uuid;
  v_ca uuid;
  v_cb uuid;
  v_i int;
  v_j int;
  v_k int;
  v_old timestamptz;
  v_new timestamptz;
  v_ok boolean;
  v_kind int;
  v_pmids text[];
  v_marked int := 0;
  v_reads_a bigint;
  v_reads_b bigint;
  v_before bigint;
  v_n int;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged'
                   and position('v_first' in p.prosrc) > 0) then
    raise exception 'PENDENTE: refresh_lead_engaged linear ainda não aplicada (antes da 20261128120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig') returning id into v_acc;

  -- a regra da B3.23, sem gravar: a menor sent_at das recebidas com uma nossa enviada antes, ou toque num botão nosso,
  -- quick reply ou citação de uma nossa enviada
  create function pg_temp.mw_old(p_conversation_id uuid, p_workspace_id uuid) returns timestamptz language sql as $f$
    select min(i.sent_at)
    from manywolf.messages i
    where i.conversation_id = p_conversation_id and i.workspace_id = p_workspace_id
      and i.direction = 'inbound' and i.sent_at is not null
      and exists (
        select 1 from manywolf.messages o
        where o.conversation_id = i.conversation_id and o.workspace_id = i.workspace_id
          and o.direction = 'outbound' and o.sent_at is not null
          and (o.sent_at < i.sent_at
               or (i.raw_payload -> 'postback' ->> 'payload') ~ '^p[0-9a-f]{20}$'
               or (i.raw_payload -> 'message') ? 'quick_reply'
               or (o.provider_message_id is not null
                   and o.provider_message_id = i.raw_payload -> 'message' -> 'reply_to' ->> 'mid')))
  $f$;
  create function pg_temp.mw_conv(p_w uuid, p_acc uuid, p_ext text) returns uuid language plpgsql as $f$
  begin
    return manywolf.upsert_ig_conversation(p_w, p_acc, manywolf.upsert_ig_contact(p_w, p_ext, null));
  end $f$;
  create function pg_temp.mw_msg(p_w uuid, p_c uuid, p_dir text, p_mid text, p_at timestamptz, p_raw jsonb)
  returns void language sql as $f$
    insert into manywolf.messages (workspace_id, conversation_id, direction, body, status, provider, provider_message_id,
      sent_at, raw_payload)
    values (p_w, p_c, p_dir, 'x', case when p_dir = 'outbound' then case when p_at is null then 'sending' else 'sent' end
      else 'received' end, 'instagram', p_mid, p_at, p_raw)
  $f$;
  create function pg_temp.mw_reads() returns bigint language sql as $f$
    select coalesce(sum(coalesce(t.seq_tup_read, 0) + coalesce(t.idx_tup_fetch, 0)), 0)::bigint
    from pg_catalog.pg_stat_xact_user_tables t where t.schemaname = 'manywolf' and t.relname = 'messages'
  $f$;

  -- (a) 150 conversas com históricos aleatórios (semente fixa: o mesmo sorteio em toda execução)
  perform setseed(0.2311);
  for v_i in 1..150 loop
    v_c := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_a' || v_i);
    v_pmids := array[]::text[];
    -- de 0 a 4 nossas: 1 em 4 sem sent_at (ainda sending)
    for v_j in 1..floor(random() * 5)::int loop
      perform pg_temp.mw_msg(v_w1, v_c, 'outbound', v_tag || '_o' || v_i || '_' || v_j,
        case when random() < 0.25 then null else v_t0 + make_interval(secs => floor(random() * 6000)) end, '{}'::jsonb);
      v_pmids := v_pmids || (v_tag || '_o' || v_i || '_' || v_j);
    end loop;
    -- de 0 a 5 do contato, de 7 tipos; 1 em 10 sem sent_at
    for v_j in 1..floor(random() * 6)::int loop
      v_kind := floor(random() * 7)::int;
      perform pg_temp.mw_msg(v_w1, v_c, 'inbound', v_tag || '_i' || v_i || '_' || v_j,
        case when random() < 0.1 then null else v_t0 + make_interval(secs => floor(random() * 6000)) end,
        case v_kind
          when 0 then jsonb_build_object('message', jsonb_build_object('text', 'oi'))
          when 1 then jsonb_build_object('postback', jsonb_build_object('payload', 'p' || substr(md5(random()::text), 1, 20)))
          when 2 then jsonb_build_object('postback', jsonb_build_object('payload', 'ICE_BREAKER_PRECO'))
          when 3 then jsonb_build_object('message', jsonb_build_object('text', 'sim', 'quick_reply', jsonb_build_object('payload', 'q')))
          when 4 then jsonb_build_object('message', jsonb_build_object('text', 'esse', 'reply_to', jsonb_build_object('mid',
            coalesce(v_pmids[1 + floor(random() * greatest(cardinality(v_pmids), 1))::int], 'sem_nossa'))))
          when 5 then jsonb_build_object('message', jsonb_build_object('text', 'esse', 'reply_to', jsonb_build_object('mid', 'mid_desconhecido')))
          else jsonb_build_object('postback', jsonb_build_object('payload', 'P0123456789ABCDEF0123'))
        end);
    end loop;
    v_old := pg_temp.mw_old(v_c, v_w1);
    v_ok := manywolf.refresh_lead_engaged(v_c, v_w1);
    select c.lead_engaged_at into v_new from manywolf.conversations c where c.id = v_c;
    if v_new is distinct from v_old or v_ok is distinct from (v_old is not null) then
      raise exception 'FALHOU a: conversa % marcou % (a regra da B3.23 dá %), devolveu %', v_i, v_new, v_old, v_ok;
    end if;
    if v_old is not null then v_marked := v_marked + 1; end if;
    -- marca gravada não muda, e a mesma conversa com outro workspace não é tocada
    if manywolf.refresh_lead_engaged(v_c, v_w1) or manywolf.refresh_lead_engaged(v_c, v_w2) then
      raise exception 'FALHOU a: conversa % devolveu true de novo ou com outro workspace', v_i;
    end if;
  end loop;
  -- o sorteio cobriu os dois lados (com e sem marca)
  if v_marked < 20 or v_marked > 130 then raise exception 'FALHOU a: sorteio sem cobertura (% marcadas de 150)', v_marked; end if;

  -- (b) histórico crescente sem engajamento: N recebidas (texto solto) antes de N nossas enviadas
  v_ca := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_ga');
  v_cb := pg_temp.mw_conv(v_w1, v_acc, v_tag || '_gb');
  for v_k in 1..2 loop
    for v_j in 1..(case v_k when 1 then 100 else 400 end) loop
      perform pg_temp.mw_msg(v_w1, case v_k when 1 then v_ca else v_cb end, 'inbound', v_tag || '_g' || v_k || 'i' || v_j,
        v_t0 + make_interval(secs => v_j), jsonb_build_object('message', jsonb_build_object('text', 'oi')));
      perform pg_temp.mw_msg(v_w1, case v_k when 1 then v_ca else v_cb end, 'outbound', v_tag || '_g' || v_k || 'o' || v_j,
        v_t0 + interval '1 hour' + make_interval(secs => v_j), '{}'::jsonb);
    end loop;
  end loop;
  v_before := pg_temp.mw_reads();
  v_ok := manywolf.refresh_lead_engaged(v_ca, v_w1);
  v_reads_a := pg_temp.mw_reads() - v_before;
  if v_ok or (select c.lead_engaged_at from manywolf.conversations c where c.id = v_ca) is not null then
    raise exception 'FALHOU b: N = 100 sem engajamento marcou';
  end if;
  v_before := pg_temp.mw_reads();
  v_ok := manywolf.refresh_lead_engaged(v_cb, v_w1);
  v_reads_b := pg_temp.mw_reads() - v_before;
  if v_ok or (select c.lead_engaged_at from manywolf.conversations c where c.id = v_cb) is not null then
    raise exception 'FALHOU b: N = 400 sem engajamento marcou';
  end if;
  -- de N = 100 (200 linhas) para N = 400 (800 linhas): no máximo 20 leituras a mais por linha a mais (linear); o EXISTS
  -- cruzado lê da ordem de recebidas × enviadas (300.000 a mais)
  if v_reads_b - v_reads_a > 20 * 600 then
    raise exception 'FALHOU b: trabalho cresceu demais: % leituras com N = 100 e % com N = 400', v_reads_a, v_reads_b;
  end if;
  -- uma resposta depois da 1ª nossa enviada: marca no horário dela
  perform pg_temp.mw_msg(v_w1, v_cb, 'inbound', v_tag || '_gbr', v_t0 + interval '2 hours',
    jsonb_build_object('message', jsonb_build_object('text', 'agora sim')));
  v_ok := manywolf.refresh_lead_engaged(v_cb, v_w1);
  select c.lead_engaged_at into v_new from manywolf.conversations c where c.id = v_cb;
  if not v_ok or v_new is distinct from v_t0 + interval '2 hours' then
    raise exception 'FALHOU b: a resposta depois da nossa não marcou no horário dela (devolveu %, marca %)', v_ok, v_new;
  end if;

  -- (c) uma versão, atributos e grants de antes; a ingest e a mark_message_sent sem mudança (md5 da B3.23; a ingest
  -- também com o da B27b, 20270160120000, que só acrescenta o desvio da conta desconectada no começo)
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged';
  if v_n <> 1 or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'refresh_lead_engaged'
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_conversation_id uuid, p_workspace_id uuid'
         and pg_catalog.pg_get_function_result(p.oid) = 'boolean'
         and not p.prosecdef and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU c: versões ou atributos (% versões)', v_n;
  end if;
  if has_function_privilege('anon', 'manywolf.refresh_lead_engaged(uuid, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.refresh_lead_engaged(uuid, uuid)', 'execute')
     or has_function_privilege('service_role', 'manywolf.refresh_lead_engaged(uuid, uuid)', 'execute') then
    raise exception 'FALHOU c: grants';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and ((p.proname = 'ingest_ig_event' and md5(replace(p.prosrc, E'\r\n', E'\n'))
                in ('acbc75776b57d5665cbc93f3def09e3b', 'c31b5eb89732085e514c22357c26f79e',
                     '31c2fbac86db828262f899b50793819c'))
          or (p.proname = 'mark_message_sent' and md5(replace(p.prosrc, E'\r\n', E'\n')) = '5dab3174bc54d092d620a0c95ba9da64'))) <> 2 then
    raise exception 'FALHOU c: a ingest_ig_event ou a mark_message_sent mudou';
  end if;

  raise exception 'OK: B3.23b: a mesma marca da regra da B3.23 em 150 conversas aleatórias (% marcadas), marca gravada sem mudar, outro workspace sem efeito; histórico crescente sem engajamento sem marca e com trabalho linear (% e % leituras com N = 100 e 400), resposta depois da nossa marcando; versão, atributos, grants, ingest e mark_message_sent iguais (rollback proposital)', v_marked, v_reads_a, v_reads_b;
end
$$;
