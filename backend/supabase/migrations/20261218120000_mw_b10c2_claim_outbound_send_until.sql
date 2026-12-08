begin;

-- B10c2 (BUG do Codex na B10c em mw-job-worker/engine.ts:713 e manual-send.ts:111): a conferência da janela depois
-- do claim deixava a mensagem em sending sem POST quando o fechamento falhava; a próxima execução virava "envio sem
-- confirmação" e, na private reply, a vaga de 750/h ficava presa. claim_outbound_send_until confere o prazo (janela
-- de 24 h na DM e no manual, 7 dias na private reply, calculado pela Edge), reserva a vaga de 750/h quando pedida
-- (p_slot_ig_account_id) e marca sending, numa transação só. Prazo vencido, hora cheia ou claim recusado: nada muda
-- (mensagem segue pending, nenhuma vaga presa). O POST sai logo depois, sem outra chamada ao banco no meio.
-- A claim_outbound_send(uuid, bigint, uuid) não muda (a Edge anterior continua funcionando) e fica sem uso depois do
-- deploy: remoção registrada para a B10f.

-- guarda: a função nova ainda não existe; a claim antiga e a reserva de vaga existem numa versão só
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until') then
    raise exception 'A B10c2 já foi aplicada (claim_outbound_send_until); nada foi aplicado.';
  end if;
  if to_regprocedure('manywolf.claim_outbound_send(uuid, bigint, uuid)') is null
     or to_regprocedure('manywolf.reserve_private_reply_slot(uuid)') is null then
    raise exception 'claim_outbound_send ou reserve_private_reply_slot fora da versão esperada; nada foi aplicado.';
  end if;
end
$$;

create function manywolf.claim_outbound_send_until(p_message_id uuid, p_not_after timestamptz,
  p_slot_ig_account_id uuid, p_job_id bigint, p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slot timestamptz;
begin
  if p_not_after is null then
    raise exception 'O prazo do envio é obrigatório.' using errcode = '22023';
  end if;
  -- prazo vencido: nada muda; a Edge fecha pela conferência inicial, sem envio
  if now() >= p_not_after then
    return jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null);
  end if;

  -- vaga e claim juntos: hora cheia ou claim recusado desfazem o bloco inteiro
  begin
    if p_slot_ig_account_id is not null then
      v_slot := manywolf.reserve_private_reply_slot(p_slot_ig_account_id);
      if v_slot is null then
        raise exception 'Limite de respostas privadas por hora atingido.' using errcode = 'MW750';
      end if;
    end if;
    if not manywolf.claim_outbound_send(p_message_id, p_job_id, p_claim_token) then
      raise exception 'A mensagem não pôde ser reservada para envio.' using errcode = 'MWNOC';
    end if;
  exception
    when sqlstate 'MW750' then
      return jsonb_build_object('claimed', false, 'reason', 'slots_full', 'slot_window_start', null);
    when sqlstate 'MWNOC' then
      return jsonb_build_object('claimed', false, 'reason', 'not_claimed', 'slot_window_start', null);
  end;
  return jsonb_build_object('claimed', true, 'reason', null, 'slot_window_start', v_slot);
end
$$;

revoke execute on function manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid) to service_role;

commit;
