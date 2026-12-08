begin;

-- B11g: link direto com UTM no WhatsApp (dona, 13/11: o link trocado pelo mw-link foi reprovado). Até aqui o
-- mw-wa-worker trocava cada link do texto (ou da legenda) por <SUPABASE_URL>/functions/v1/mw-link/<código>, pela
-- register_wa_links, que congelava o destino com a UTM em wa_tracked_links.redirect_url (B16, 20270122120000:281-283).
-- Agora a mensagem sai com o link original do cliente com a UTM da B16/B16b embutida, sem redirecionamento:
-- wa_direct_links(envio, token, links) confere a tentativa como a register_wa_links (o envio da parte text ou media em
-- sending com o attempt_token; senão 42501) e devolve cada link com utm_apply(link, utm_wa_for_broadcast(disparo),
-- posição): utm_id w- da campanha ou d- do avulso; link que já tem utm_* (do cliente) não muda; hosts pulados
-- (wa.me, convite de grupo, encurtadores) e /functions/v1/ (o link de entrada dos grupos automáticos, B19, e os mw-link
-- antigos) não mudam; acima de 2048, o original. Nada é gravado: sem linha em wa_tracked_links, logo sem clique
-- contado para os links novos. Calculado na hora do envio: vale também para mensagens já agendadas. A
-- register_wa_links, a open_wa_link e a mw-link ficam como estão (os links já enviados continuam redirecionando).
-- Nenhuma função existente muda; a Edge antiga continua chamando a register_wa_links até o deploy.
-- Guarda: nada da B11g; utm_apply e utm_wa_for_broadcast numa versão cada, com o md5 (LF) de hoje.

-- a) guarda
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'wa_direct_links') then
    raise exception 'A B11g já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values ('utm_apply', 'e4ebf61dc7467d95d4ea60dc04e810ed'),
                             ('utm_wa_for_broadcast', 'e470f99cd4576ae5d1318d4c89ecdbf3') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) os links do envio com a UTM do disparo, na ordem; só leitura
create function manywolf.wa_direct_links(p_send_id bigint, p_attempt_token uuid, p_urls text[])
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_broadcast uuid;
  v_utm jsonb;
  v_out text[] := '{}';
  i int;
begin
  if p_send_id is null or p_attempt_token is null or p_urls is null or cardinality(p_urls) not between 1 and 5 then
    raise exception 'wa_direct_links: envio, token e de 1 a 5 links obrigatórios' using errcode = '22023';
  end if;
  for i in 1 .. cardinality(p_urls) loop
    if p_urls[i] is null or char_length(p_urls[i]) > 2048 or p_urls[i] !~* '^https?://[^[:space:]/?#]+'
       or p_urls[i] ~ '[[:space:][:cntrl:]]' then
      raise exception 'wa_direct_links: link fora do formato' using errcode = '22023';
    end if;
  end loop;
  select s.broadcast_id into v_broadcast
  from manywolf.wa_group_broadcast_sends s
  where s.id = p_send_id and s.status = 'sending' and s.attempt_token = p_attempt_token and s.part in ('text', 'media');
  if not found then
    raise exception 'O envio não é desta tentativa.' using errcode = '42501';
  end if;
  v_utm := manywolf.utm_wa_for_broadcast(v_broadcast);
  for i in 1 .. cardinality(p_urls) loop
    v_out := v_out || coalesce(manywolf.utm_apply(p_urls[i], v_utm, i), p_urls[i]);
  end loop;
  return v_out;
end
$$;

revoke execute on function manywolf.wa_direct_links(bigint, uuid, text[]) from public, anon, authenticated;
grant execute on function manywolf.wa_direct_links(bigint, uuid, text[]) to service_role;

commit;
