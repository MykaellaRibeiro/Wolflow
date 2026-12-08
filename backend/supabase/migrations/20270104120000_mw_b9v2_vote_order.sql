begin;

-- B9v2: a troca de voto mais recente sempre vale, mesmo dentro do mesmo segundo (prova de 23/10: a troca de A para B da
-- mesma pessoa no mesmo segundo ficou stale e foi perdida). Decisão da dona: a ordem é o horário mais preciso que o
-- evento traz (milissegundos; o mw-wa-webhook passa a ler o senderTimestampMs também no formato Long da Evolution
-- 2.3.7) e, em empate exato, vale o que chegou por último. Um voto realmente mais velho chegando depois continua stale.
-- Só a apply_wa_poll_vote muda (o < vira <=); mesma assinatura, resposta, atributos e grants.

-- a) guarda: a apply_wa_poll_vote da B9v numa versão só, pelo md5 de pg_get_functiondef com CRLF em LF
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote') <> 1
     or (select md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))
         from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'apply_wa_poll_vote') is distinct from '9bae26f4f116ac101c81763ec691c359' then
    raise exception 'A apply_wa_poll_vote do banco não é a da B9v (20261230120000); nada foi aplicado.';
  end if;
end
$$;

-- b) o corpo da B9v com o empate exato para o que chegou por último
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
  v_at timestamptz;
  v_send record;
  v_opts text[];
  v_n int;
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
  insert into manywolf.wa_group_poll_votes as pv (workspace_id, send_id, broadcast_id, group_id, voter_hash, options,
    voted_at)
  values (p_workspace_id, v_send.id, v_send.broadcast_id, v_send.group_id, v_hash, v_opts, v_at)
  on conflict (send_id, voter_hash) do update
    set options = excluded.options, voted_at = excluded.voted_at, updated_at = now()
    -- B9v2: em empate exato (o mesmo at), vale o que chegou por último
    where pv.voted_at <= excluded.voted_at;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return 'stale';
  end if;
  return case when cardinality(v_opts) = 0 then 'removed' else 'counted' end;
end
$$;

commit;
