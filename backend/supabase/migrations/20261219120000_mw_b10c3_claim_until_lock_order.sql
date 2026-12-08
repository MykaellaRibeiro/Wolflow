begin;

-- B10c3 (Codex da B10c2, c1a1248): recria só a claim_outbound_send_until, mesma assinatura e resposta.
-- a) [BUG] o prazo era conferido com now() (início fixo da transação) antes dos locks: uma chamada iniciada no prazo
--    podia esperar no run ou no contador, atravessar o limite e ainda marcar sending. Agora o prazo é conferido de
--    novo com clock_timestamp() depois dos locks e logo antes de confirmar; vencido, o bloco inteiro é desfeito
--    (claim e reserva) e volta deadline.
-- b) [IMPORTANT] a reserva da vaga (contador) vinha antes do claim (run): ordem inversa da apply_send_outcome (run,
--    depois contador), com risco de 40P01. Agora o claim vem primeiro e a reserva depois, no mesmo bloco de exceção;
--    hora cheia desfaz o claim.
-- A claim_outbound_send(uuid, bigint, uuid) não muda.

-- guarda: a claim_outbound_send_until é a da B10c2 (md5 com LF) numa versão só
do $$
declare
  v_n int;
  v_md5 text;
begin
  select count(*), max(md5(replace(p.prosrc, E'\r\n', E'\n'))) into v_n, v_md5
  from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until';
  if v_n = 1 and exists (
    select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'manywolf' and p.proname = 'claim_outbound_send_until' and p.prosrc like '%clock_timestamp()%'
  ) then
    raise exception 'A B10c3 já foi aplicada (claim_outbound_send_until com clock_timestamp); nada foi aplicado.';
  end if;
  if v_n <> 1 or v_md5 is distinct from '8d2263e52340e2752249c5ab5cfa0d0a' then
    raise exception 'A claim_outbound_send_until não é a versão esperada da B10c2 (% versões); nada foi aplicado.', v_n;
  end if;
end
$$;

create or replace function manywolf.claim_outbound_send_until(p_message_id uuid, p_not_after timestamptz,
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
  -- prazo já vencido: nada muda; a Edge fecha pela conferência inicial, sem envio
  if clock_timestamp() >= p_not_after then
    return jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null);
  end if;

  -- claim (run e mensagem) e depois a vaga (contador), a mesma ordem da apply_send_outcome; qualquer recusa desfaz o
  -- bloco inteiro
  begin
    if not manywolf.claim_outbound_send(p_message_id, p_job_id, p_claim_token) then
      raise exception 'A mensagem não pôde ser reservada para envio.' using errcode = 'MWNOC';
    end if;
    if p_slot_ig_account_id is not null then
      v_slot := manywolf.reserve_private_reply_slot(p_slot_ig_account_id);
      if v_slot is null then
        raise exception 'Limite de respostas privadas por hora atingido.' using errcode = 'MW750';
      end if;
    end if;
    -- o prazo de novo, no relógio real, depois de obter os locks e logo antes de confirmar
    if clock_timestamp() >= p_not_after then
      raise exception 'O prazo do envio venceu.' using errcode = 'MWDLN';
    end if;
  exception
    when sqlstate 'MWNOC' then
      return jsonb_build_object('claimed', false, 'reason', 'not_claimed', 'slot_window_start', null);
    when sqlstate 'MW750' then
      return jsonb_build_object('claimed', false, 'reason', 'slots_full', 'slot_window_start', null);
    when sqlstate 'MWDLN' then
      return jsonb_build_object('claimed', false, 'reason', 'deadline', 'slot_window_start', null);
  end;
  return jsonb_build_object('claimed', true, 'reason', null, 'slot_window_start', v_slot);
end
$$;

revoke execute on function manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid)
  from public, anon, authenticated;
grant execute on function manywolf.claim_outbound_send_until(uuid, timestamptz, uuid, bigint, uuid) to service_role;

commit;
