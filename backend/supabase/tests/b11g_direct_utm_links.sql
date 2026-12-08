-- Link direto com UTM no WhatsApp (B11g, 20270157120000). Antes dela: PENDENTE. Depois:
-- a) campanha: o link original com a UTM da campanha e utm_id=w-<8 do id>, antes do #; link do cliente com utm_* não
--    muda; o link de entrada dos grupos automáticos (/functions/v1/mw-link/) e o convite (chat.whatsapp.com) não mudam;
-- b) avulso: utm_campaign disparo-AAAA-MM-DD no fuso do workspace e utm_id=d-<8 do id do disparo>;
-- c) nada é gravado (nenhuma linha em wa_tracked_links); envio que já tinha links registrados pela Edge antiga
--    (agendado e tentado antes da mudança) sai com o link direto, não com o mw-link;
-- d) UTM desligada na campanha: os links saem como escritos;
-- e) erros: token de outra tentativa e envio fora de sending: 42501; sem link, mais de 5 e link fora do formato: 22023;
-- f) versões, atributos e privilégios.
-- Montagem como postgres; o raise final desfaz tudo.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  c_q constant text := 'utm_source=whatsapp&utm_medium=grupo-vip';
  v_w uuid; v_wa uuid; v_g uuid;
  v_camp uuid; v_b uuid; v_bav uuid; v_b3 uuid;
  v_t1 uuid := gen_random_uuid(); v_t2 uuid := gen_random_uuid(); v_t3 uuid := gen_random_uuid();
  v_sid bigint; v_savid bigint; v_s3id bigint;
  v_got text[];
  v_codes text[];
  v_n int;
  v_state text;
  c_entry constant text := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-link/AbCdEfGhIj';
  c_invite constant text := 'https://chat.whatsapp.com/AbCdEfGhIjKlMnOpQrStUv';
  c_client constant text := 'https://loja.com.br/x?utm_source=cliente&utm_campaign=dela';
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'wa_direct_links') then
    raise exception 'PENDENTE: link direto com UTM no WhatsApp ainda não aplicado (antes da 20270157120000)';
  end if;

  -- montagem: campanha com etapa no disparo v_b; avulso v_bav (agendado 03/11 01:30 UTC = 02/11 no Recife); v_b3, outra
  -- etapa da campanha, com links já registrados pela Edge antiga
  insert into manywolf.workspaces (name, timezone) values (v_tag || '_w', 'America/Recife') returning id into v_w;
  insert into manywolf.wa_accounts (workspace_id, provider, evolution_instance, status, phone, connected_at, status_event_at)
  values (v_w, 'evolution', 'mw-' || gen_random_uuid(), 'connected', '5581900000041', now(), now()) returning id into v_wa;
  insert into manywolf.wa_groups (workspace_id, wa_account_id, group_jid, subject, self_is_member)
  values (v_w, v_wa, v_tag || '1@g.us', 'G1', true) returning id into v_g;
  insert into manywolf.wa_group_campaigns (workspace_id, wa_account_id, name, group_ids)
  values (v_w, v_wa, 'Black Friday VIP', array[v_g]) returning id into v_camp;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_wa, '5581900000041', 'sending', now(), 'Veja', 1) returning id into v_b;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_w, v_camp, now(), 'text', 'Veja', v_b);
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_wa, '5581900000041', 'sending', '2026-11-03 01:30:00+00', 'Veja', 1) returning id into v_bav;
  insert into manywolf.wa_group_broadcasts (workspace_id, wa_account_id, sender_phone, status, scheduled_at, text, group_count)
  values (v_w, v_wa, '5581900000041', 'sending', now() - interval '1 day', 'Veja', 1) returning id into v_b3;
  insert into manywolf.wa_group_campaign_steps (workspace_id, campaign_id, send_at, kind, body, broadcast_id)
  values (v_w, v_camp, now() - interval '1 day', 'text', 'Veja', v_b3);
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w, v_b, v_g, 'text', 1, 'sending', v_t1, now()) returning id into v_sid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w, v_bav, v_g, 'text', 1, 'sending', v_t2, now()) returning id into v_savid;
  insert into manywolf.wa_group_broadcast_sends (workspace_id, broadcast_id, group_id, part, position, status, attempt_token,
    sending_at)
  values (v_w, v_b3, v_g, 'text', 1, 'sending', v_t3, now()) returning id into v_s3id;

  -- a) campanha
  v_got := manywolf.wa_direct_links(v_sid, v_t1, array['https://loja.com.br/oferta#preco', c_client, c_entry, c_invite,
    'https://loja.com.br/b']);
  if v_got is distinct from array[
       'https://loja.com.br/oferta?' || c_q || '&utm_campaign=black-friday-vip&utm_content=link-1&utm_id=w-'
         || left(v_camp::text, 8) || '#preco',
       c_client, c_entry, c_invite,
       'https://loja.com.br/b?' || c_q || '&utm_campaign=black-friday-vip&utm_content=link-5&utm_id=w-'
         || left(v_camp::text, 8)] then
    raise exception 'FALHOU a: campanha %', v_got;
  end if;
  if exists (select 1 from unnest(v_got) u where u like '%/mw-link/%' and u <> c_entry) then
    raise exception 'FALHOU a: mw-link no texto %', v_got;
  end if;

  -- b) avulso
  v_got := manywolf.wa_direct_links(v_savid, v_t2, array['https://loja.com.br/a']);
  if v_got is distinct from array['https://loja.com.br/a?' || c_q
       || '&utm_campaign=disparo-2026-11-02&utm_content=link-1&utm_id=d-' || left(v_bav::text, 8)] then
    raise exception 'FALHOU b: avulso %', v_got;
  end if;

  -- c) nada gravado; o envio com links já registrados pela Edge antiga sai com o link direto
  if exists (select 1 from manywolf.wa_tracked_links l where l.send_id in (v_sid, v_savid)) then
    raise exception 'FALHOU c: wa_direct_links gravou em wa_tracked_links';
  end if;
  v_codes := manywolf.register_wa_links(v_s3id, v_t3, array['https://loja.com.br/c']);
  select count(*) into v_n from manywolf.wa_tracked_links l where l.send_id = v_s3id;
  v_got := manywolf.wa_direct_links(v_s3id, v_t3, array['https://loja.com.br/c']);
  if v_got is distinct from array['https://loja.com.br/c?' || c_q
       || '&utm_campaign=black-friday-vip&utm_content=link-1&utm_id=w-' || left(v_camp::text, 8)]
     or (select count(*) from manywolf.wa_tracked_links l where l.send_id = v_s3id) <> v_n or v_n <> 1
     or manywolf.open_wa_link(v_codes[1], false) is distinct from v_got[1] then
    raise exception 'FALHOU c: envio já registrado % (linhas %)', v_got, v_n;
  end if;

  -- d) UTM desligada na campanha
  update manywolf.wa_group_campaigns c set utm = '{"enabled": false}' where c.id = v_camp;
  v_got := manywolf.wa_direct_links(v_sid, v_t1, array['https://loja.com.br/oferta#preco']);
  if v_got is distinct from array['https://loja.com.br/oferta#preco'] then
    raise exception 'FALHOU d: UTM desligada %', v_got;
  end if;

  -- e) erros
  foreach v_state in array array['token', 'enviado', 'zero', 'seis', 'formato'] loop
    begin
      if v_state = 'token' then
        perform manywolf.wa_direct_links(v_sid, v_t2, array['https://loja.com.br/a']);
      elsif v_state = 'enviado' then
        update manywolf.wa_group_broadcast_sends s set status = 'sent', sent_at = now() where s.id = v_savid;
        perform manywolf.wa_direct_links(v_savid, v_t2, array['https://loja.com.br/a']);
      elsif v_state = 'zero' then
        perform manywolf.wa_direct_links(v_sid, v_t1, '{}'::text[]);
      elsif v_state = 'seis' then
        perform manywolf.wa_direct_links(v_sid, v_t1, array_fill('https://loja.com.br/a'::text, array[6]));
      else
        perform manywolf.wa_direct_links(v_sid, v_t1, array['ftp://loja.com.br/a']);
      end if;
      raise exception 'FALHOU e: % passou', v_state;
    exception
      when insufficient_privilege then
        if v_state not in ('token', 'enviado') then raise exception 'FALHOU e: % deu 42501', v_state; end if;
      when invalid_parameter_value then
        if v_state in ('token', 'enviado') then raise exception 'FALHOU e: % deu 22023', v_state; end if;
    end;
  end loop;

  -- f) versões, atributos e privilégios
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'wa_direct_links' and p.prosecdef and p.provolatile = 's'
        and p.proconfig = array['search_path=""']
        and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_send_id bigint, p_attempt_token uuid, p_urls text[]'
        and p.prorettype = 'text[]'::regtype) <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'wa_direct_links') <> 1
     or not has_function_privilege('service_role', 'manywolf.wa_direct_links(bigint, uuid, text[])', 'execute')
     or has_function_privilege('authenticated', 'manywolf.wa_direct_links(bigint, uuid, text[])', 'execute')
     or has_function_privilege('anon', 'manywolf.wa_direct_links(bigint, uuid, text[])', 'execute') then
    raise exception 'FALHOU f: versões, atributos ou privilégios';
  end if;

  raise exception 'OK: B11g: link direto com a UTM da campanha (w-) e do avulso (d-), link do cliente com utm_, entrada dos grupos automáticos e convite intactos, nada gravado, envio já registrado sai direto, UTM desligada, erros e privilégios passaram (rollback proposital)';
end
$$;
