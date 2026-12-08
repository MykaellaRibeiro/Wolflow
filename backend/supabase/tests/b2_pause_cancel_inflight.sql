-- Pausa e cancelamento com o grupo já reservado (B2, regressão; passa antes e depois da 20261224120000). Lote = grupo:
-- o grupo que já está saindo termina, inclusive a 2ª parte (mídia e texto); nenhum grupo novo começa. Casos: pausa com
-- o grupo 1 reservado (só texto) e o resultado sent depois: o disparo continua paused (nunca done), o grupo 2 continua
-- pending e o claim seguinte devolve empty; o mesmo com cancelamento (continua canceled, o grupo 2 canceled); pausa com
-- as 2 partes reservadas (áudio e texto): as 2 gravam sent e o disparo continua paused; retomar volta a sending e o
-- claim pega o grupo 2. Gate em test dentro da transação. Nada chama a Evolution; a transação é desfeita no OK final.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text;
  v_user uuid;
  v_w uuid;
  v_a uuid;
  v_g1 uuid; v_g2 uuid;
  v_m4a uuid := gen_random_uuid();
  v_job bigint;
  v_jtok uuid := gen_random_uuid();
  v_b uuid;
  v_res jsonb;
  v_tok uuid;
  v_txt text;
  v_case text;
  v_send record;
begin
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  loop
    v_phone := '5500' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
    exit when not exists (select 1 from manywolf.wa_accounts a where a.phone = v_phone);
  end loop;
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w, v_user, 'admin');
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', v_phone, now(), now()) returning id into v_a;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '1@g.us', 'MW teste 1', true, true, false) returning id into v_g1;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member, self_is_admin, announce)
  values (v_w, v_a, v_tag || '2@g.us', 'MW teste 2', true, true, false) returning id into v_g2;
  insert into manywolf.flow_assets (id, workspace_id, kind, mime, size_bytes, sha256, original_name, path, created_by,
    uploaded_at)
  values (v_m4a, v_w, 'audio', 'audio/mp4', 1000, md5(random()::text) || md5(random()::text), 'audio.m4a',
    v_w::text || '/' || v_m4a::text || '.' || manywolf.flow_asset_ext('audio', 'audio/mp4'), v_user, now());
  insert into manywolf.jobs (workspace_id, kind, payload, status, claim_token)
  values (v_w, 'wa_group_send', jsonb_build_object('wa_account_id', v_a), 'running', v_jtok) returning id into v_job;
  perform manywolf.set_wa_group_send_gate('test');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);

  foreach v_case in array array['pause', 'cancel', 'pause_media'] loop
    set local role authenticated;
    v_b := manywolf.create_wa_group_broadcast(p_workspace_id => v_w, p_wa_account_id => v_a,
      p_group_ids => array[v_g1, v_g2], p_scheduled_at => now() + interval '10 minutes',
      p_text => 'Oi', p_mention_all => false,
      p_media_asset_id => case when v_case = 'pause_media' then v_m4a end);
    reset role;
    update manywolf.wa_group_broadcasts b set status = 'sending', started_at = now() where b.id = v_b;
    update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;

    -- 1) o claim reserva o grupo 1 (todas as partes dele)
    v_res := manywolf.claim_wa_group_send(v_a, v_job, v_jtok);
    v_tok := (v_res->>'attempt_token')::uuid;
    if v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g1
       or jsonb_array_length(v_res->'parts') <> (case when v_case = 'pause_media' then 2 else 1 end) then
      raise exception 'FALHOU 1 (%): claim do grupo 1 %', v_case, v_res->>'result';
    end if;

    -- 2) pausa ou cancela com a reserva feita
    set local role authenticated;
    v_txt := case when v_case = 'cancel' then manywolf.cancel_wa_group_broadcast(v_b)
                  else manywolf.pause_wa_group_broadcast(v_b) end;
    reset role;

    -- 3) o grupo 1 termina com o resultado real (todas as partes, inclusive a 2ª)
    for v_send in
      select s.id from manywolf.wa_group_broadcast_sends s
      where s.broadcast_id = v_b and s.group_id = v_g1 order by s.part = 'text'
    loop
      if manywolf.apply_wa_group_send_outcome(v_send.id, v_tok, 'sent', 'ABC' || v_send.id, null, null) <> 'sent' then
        raise exception 'FALHOU 3 (%): resultado da parte do grupo 1 não gravou', v_case;
      end if;
    end loop;

    -- 4) o disparo continua como o usuário deixou (nunca done); grupo 1 sent; grupo 2 sem sair; o claim seguinte não
    -- pega nada, mesmo com o intervalo vencido
    update manywolf.wa_accounts a set group_send_next_at = null where a.id = v_a;
    v_res := manywolf.claim_wa_group_send(v_a, v_job, v_jtok);
    if (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b)
         <> (case when v_case = 'cancel' then 'canceled' else 'paused' end)
       or (select string_agg(s.status, ',' order by s.position, s.part = 'text')
           from manywolf.wa_group_broadcast_sends s where s.broadcast_id = v_b)
         <> (case v_case when 'cancel' then 'sent,canceled' when 'pause' then 'sent,pending'
              else 'sent,sent,pending,pending' end)
       or v_res->>'result' <> 'empty' then
      raise exception 'FALHOU 4 (%): depois do resultado, disparo %, claim %', v_case,
        (select b.status from manywolf.wa_group_broadcasts b where b.id = v_b), v_res->>'result';
    end if;

    -- 5) pausado: retomar volta a sending e o claim pega o grupo 2; depois o disparo sai da frente dos próximos casos
    if v_case <> 'cancel' then
      set local role authenticated;
      v_txt := manywolf.resume_wa_group_broadcast(v_b);
      reset role;
      v_res := manywolf.claim_wa_group_send(v_a, v_job, v_jtok);
      if v_txt <> 'sending' or v_res->>'result' <> 'claimed' or (v_res->>'group_id')::uuid <> v_g2 then
        raise exception 'FALHOU 5 (%): retomar %, claim %', v_case, v_txt, v_res->>'result';
      end if;
      set local role authenticated;
      perform manywolf.cancel_wa_group_broadcast(v_b);
      reset role;
    end if;
  end loop;

  raise exception 'OK: B2: pausa e cancelamento com o grupo reservado: o grupo termina com o resultado real (inclusive a 2ª parte), o disparo continua paused ou canceled (nunca done), o grupo seguinte não sai e o claim devolve empty; retomar volta a sending e pega o grupo seguinte (rollback proposital)';
end
$$;
