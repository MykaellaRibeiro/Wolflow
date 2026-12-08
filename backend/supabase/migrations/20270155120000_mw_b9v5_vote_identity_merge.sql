begin;

-- B9v5: correções do Codex no pedido 25 (ok do tech lead, 12/11). MÉDIO: na fusão de 2 linhas da mesma pessoa
-- (B9v4, 20270148120000:114-120), o ramo do voto só com o LID apagava a linha absorvida sem levar o nome (o ramo do
-- número levava só o nome). Agora os 2 ramos levam a identidade da linha absorvida para a que fica com a mesma regra:
-- nome, número e jid por coalesce (o valor conhecido da que fica vale; nulo nunca apaga um valor). O resto da função é
-- o da B9v4 (o voto pela ordem da B9v3, o lock da parte poll, a resposta). create or replace com o corpo de hoje e só
-- este trecho; mesma assinatura, resposta, atributos e grants. Nenhuma Edge muda. A prova de corrida com 2 conexões
-- está em scripts/prova-corrida-b9v5.ts (fora do db.ts e do PGlite, que usam 1 conexão).

-- a) guarda: B9v5 já no banco recusa; a apply_wa_poll_vote numa versão, com o md5 (LF) de hoje (B9v4)
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosrc like '%B9v5%') then
    raise exception 'A B9v5 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote' and p.prosecdef
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '4637c9f5b5812677f0b89632249599cb') then
    raise exception 'apply_wa_poll_vote diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) apply_wa_poll_vote: a da B9v4 com a identidade da linha absorvida nos 2 ramos da fusão
create or replace function manywolf.apply_wa_poll_vote(p_workspace_id uuid, p_account_id uuid, p_data jsonb,
  p_received_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_poll text := p_data->>'poll_id';
  v_group text := p_data->>'group_jid';
  v_hash text := p_data->>'voter_hash';
  -- B9v3: o id do webhook_events do voto (a ingest_wa_event o acrescenta; nunca vem do mw-wa-webhook)
  v_event bigint := case when jsonb_typeof(p_data->'webhook_event_id') = 'number'
                          then (p_data->>'webhook_event_id')::bigint end;
  v_at timestamptz;
  v_send record;
  v_opts text[];
  v_n int;
  -- B17: quem votou (o hash continua sendo a identidade e a chave da contagem); o jid nunca sai nas RPCs
  v_vjid text := nullif(left(btrim(coalesce(p_data->>'voter_jid', '')), 128), '');
  v_vphone text := substring(coalesce(p_data->>'voter_phone', '') from '^([0-9]{8,15})$');
  v_vname text := nullif(left(btrim(coalesce(p_data->>'voter_name', '')), 100), '');
  -- B9v4: a mesma pessoa pelo LID e pelo número (wa_group_participants da sincronização)
  v_lid text;
  v_pphone text;
  v_other manywolf.wa_group_poll_votes%rowtype;
  v_mine manywolf.wa_group_poll_votes%rowtype;
begin
  if v_poll is null or v_poll = '' or v_group is null or v_group !~ '@g\.us$' or v_hash is null
     or v_hash !~ '^[0-9a-f]{64}$' or jsonb_typeof(p_data->'options') is distinct from 'array' then
    return 'bad_vote';
  end if;
  v_at := case when jsonb_typeof(p_data->'at') = 'number' and (p_data->>'at')::numeric > 0
               then to_timestamp((p_data->>'at')::numeric / 1000) else p_received_at end;
  select s.id, s.broadcast_id, s.group_id, b.poll_options into v_send
  from manywolf.wa_group_broadcast_sends s
  join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id and b.workspace_id = s.workspace_id
  join manywolf.wa_groups g on g.id = s.group_id and g.workspace_id = s.workspace_id
  where s.workspace_id = p_workspace_id and b.wa_account_id = p_account_id and s.part = 'poll'
    and s.provider_message_id = v_poll and g.group_jid = v_group
  limit 1;
  if not found then
    return 'not_ours';
  end if;
  v_opts := array(select distinct o from jsonb_array_elements_text(p_data->'options') o
                  where o = any (v_send.poll_options) order by o);
  if jsonb_array_length(p_data->'options') > 0 and cardinality(v_opts) = 0 then
    return 'unknown_option';
  end if;
  -- B9v4: a mesma pessoa vem ora só pelo LID, ora pelo número (hashes diferentes). A sincronização guarda o LID e o
  -- número de cada participante do grupo: o voto vai para a linha que essa pessoa já tem nesta enquete com o outro hash.
  -- Com o número no voto, a linha dela converge para o hash do número; só com o LID, o voto entra na linha que já existe
  -- (a do número, quando há). Duas linhas já duplicadas viram uma, com o voto mais novo pela mesma ordem da B9v3. Um voto
  -- por vez em cada enquete (o lock da parte poll)
  perform pg_advisory_xact_lock(hashtextextended('mw_wa_vote:' || v_send.id::text, 0));
  if v_vjid like '%@lid' then
    v_lid := v_vjid;
    select p.phone into v_pphone from manywolf.wa_group_participants p
    where p.group_id = v_send.group_id and p.participant_jid = v_vjid and p.phone is not null;
  elsif v_vphone is not null then
    v_pphone := v_vphone;
    select p.participant_jid into v_lid from manywolf.wa_group_participants p
    where p.group_id = v_send.group_id and p.phone = v_vphone and p.participant_jid like '%@lid'
    order by p.changed_at desc limit 1;
  end if;
  if v_pphone is not null or v_lid is not null then
    select pv.* into v_other from manywolf.wa_group_poll_votes pv
    where pv.send_id = v_send.id and pv.voter_hash <> v_hash
      and ((v_pphone is not null and pv.voter_phone = v_pphone) or (v_lid is not null and pv.voter_jid = v_lid))
    order by (pv.voter_phone is not null) desc, pv.id
    limit 1
    for update;
  end if;
  if v_other.id is not null then
    select pv.* into v_mine from manywolf.wa_group_poll_votes pv
    where pv.send_id = v_send.id and pv.voter_hash = v_hash
    for update;
    if v_vphone is null then
      -- só o LID: o voto entra na linha da outra; a do LID que já existia (duplicada) é absorvida por ela
      if v_mine.id is not null then
        update manywolf.wa_group_poll_votes pv
        set options = v_mine.options, voted_at = v_mine.voted_at, received_at = v_mine.received_at,
            webhook_event_id = v_mine.webhook_event_id, updated_at = now()
        where pv.id = v_other.id
          and (pv.voted_at, coalesce(pv.received_at, '-infinity'::timestamptz), coalesce(pv.webhook_event_id, 0))
            < (v_mine.voted_at, coalesce(v_mine.received_at, '-infinity'::timestamptz), coalesce(v_mine.webhook_event_id, 0));
        -- B9v5: a identidade da linha absorvida passa para a que fica (valor conhecido nunca vira nulo)
        update manywolf.wa_group_poll_votes pv
        set voter_name = coalesce(pv.voter_name, v_mine.voter_name),
            voter_phone = coalesce(pv.voter_phone, v_mine.voter_phone),
            voter_jid = coalesce(pv.voter_jid, v_mine.voter_jid)
        where pv.id = v_other.id;
        delete from manywolf.wa_group_poll_votes pv where pv.id = v_mine.id;
      end if;
      v_hash := v_other.voter_hash;
    elsif v_mine.id is not null then
      -- com o número e as 2 linhas já existentes: a outra é absorvida pela do número
      update manywolf.wa_group_poll_votes pv
      set options = v_other.options, voted_at = v_other.voted_at, received_at = v_other.received_at,
          webhook_event_id = v_other.webhook_event_id, updated_at = now()
      where pv.id = v_mine.id
        and (pv.voted_at, coalesce(pv.received_at, '-infinity'::timestamptz), coalesce(pv.webhook_event_id, 0))
          < (v_other.voted_at, coalesce(v_other.received_at, '-infinity'::timestamptz), coalesce(v_other.webhook_event_id, 0));
      -- B9v5: a mesma regra do outro ramo (nome, número e jid; valor conhecido nunca vira nulo)
      update manywolf.wa_group_poll_votes pv
      set voter_name = coalesce(pv.voter_name, v_other.voter_name),
          voter_phone = coalesce(pv.voter_phone, v_other.voter_phone),
          voter_jid = coalesce(pv.voter_jid, v_other.voter_jid)
      where pv.id = v_mine.id;
      delete from manywolf.wa_group_poll_votes pv where pv.id = v_other.id;
    else
      -- com o número: a linha do LID passa para o hash do número
      update manywolf.wa_group_poll_votes pv
      set voter_hash = v_hash, voter_phone = coalesce(pv.voter_phone, v_vphone)
      where pv.id = v_other.id;
    end if;
  end if;
  insert into manywolf.wa_group_poll_votes as pv (workspace_id, send_id, broadcast_id, group_id, voter_hash, options,
    voted_at, received_at, webhook_event_id, voter_jid, voter_phone, voter_name)
  values (p_workspace_id, v_send.id, v_send.broadcast_id, v_send.group_id, v_hash, v_opts, v_at, p_received_at, v_event,
    v_vjid, v_vphone, v_vname)
  on conflict (send_id, voter_hash) do update
    set options = excluded.options, voted_at = excluded.voted_at, received_at = excluded.received_at,
        webhook_event_id = excluded.webhook_event_id, updated_at = now(),
        -- B17: quem votou, sem apagar o que já se sabia
        voter_jid = coalesce(excluded.voter_jid, pv.voter_jid), voter_phone = coalesce(excluded.voter_phone, pv.voter_phone),
        voter_name = coalesce(excluded.voter_name, pv.voter_name)
    -- B9v3: vale o mais novo pelo at e, em empate exato, o que chegou por último pela chegada gravada (received_at e o
    -- id do evento), não o que o banco processou por último; o voto gravado antes da B9v3 (sem os 2) perde no empate
    where (pv.voted_at, coalesce(pv.received_at, '-infinity'::timestamptz), coalesce(pv.webhook_event_id, 0))
      < (excluded.voted_at, coalesce(excluded.received_at, '-infinity'::timestamptz), coalesce(excluded.webhook_event_id, 0));
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return 'stale';
  end if;
  return case when cardinality(v_opts) = 0 then 'removed' else 'counted' end;
end
$$;

commit;
