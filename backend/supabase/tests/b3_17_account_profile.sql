-- Foto da conta renovada (B3.17): reserva da renovação do dia (1ª passa; falha libera nova tentativa só depois de 1 h;
-- sucesso bloqueia até o dia seguinte; sucesso de ontem libera; conta fora de connected e token trocado não passam);
-- gravação só de link https da Meta (outro host, http, usuário, porta, # em qualquer lugar (B3.17b), rótulo com hífen
-- na ponta, vazio ou acima de 63 (B3.17b), _, ponto no fim ou
-- acento no host e 2049 caracteres dão 22023 e o link antigo fica; maiúsculas, host sem caminho, ? logo depois do
-- host e 2048 caracteres gravam); token trocado não grava; 190 pelo fail_ig_token_refresh vira needs_reconnect com o link intacto;
-- P0002 e 22023 dos argumentos; colunas novas ocultas para authenticated; uma versão de cada, atributos e só
-- service_role executando. Cada chamada guarda o resultado; a leitura vem no comando seguinte.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_w uuid;
  v_acc uuid;
  v_issued timestamptz := now() - interval '2 days';
  v_old_url text := 'https://scontent-gru2-1.cdninstagram.com/v/antigo.jpg?oe=6710A2B3';
  v_new_url text := 'https://scontent-gru2-1.cdninstagram.com/v/t51.2885-19/novo.jpg?_nc_ht=x&oe=6712C4D5';
  v_ok boolean;
  v_url text;
  v_synced timestamptz;
  v_attempt timestamptz;
  v_status text;
  v_e jsonb := '{}'::jsonb;
  v_bad text;
  v_n int;
  v_code text;
begin
  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status, token_issued_at, profile_picture_url)
  values (v_w, v_tag || '_ig', 'connected', v_issued, v_old_url) returning id into v_acc;

  -- 1. 1ª reserva passa e grava a tentativa; a 2ª logo depois não passa (falha só libera depois de 1 h)
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  select a.profile_attempt_at, a.profile_synced_at into v_attempt, v_synced from manywolf.ig_accounts a where a.id = v_acc;
  if v_ok is distinct from true or v_attempt is distinct from now() or v_synced is not null then
    raise exception 'FALHOU 1: 1ª reserva % (tentativa %, sucesso %)', v_ok, v_attempt, v_synced;
  end if;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  if v_ok is distinct from false then raise exception 'FALHOU 1: 2ª reserva antes de 1 h passou'; end if;
  update manywolf.ig_accounts set profile_attempt_at = now() - interval '59 minutes' where id = v_acc;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  if v_ok is distinct from false then raise exception 'FALHOU 1: reserva 59 min depois da falha passou'; end if;

  -- 2. falha transitória (nada gravado): 1 h depois a reserva passa de novo
  update manywolf.ig_accounts set profile_attempt_at = now() - interval '61 minutes' where id = v_acc;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  select a.profile_picture_url into v_url from manywolf.ig_accounts a where a.id = v_acc;
  if v_ok is distinct from true or v_url is distinct from v_old_url then
    raise exception 'FALHOU 2: reserva 1 h depois da falha % (link %)', v_ok, v_url;
  end if;

  -- 3. sucesso grava link e profile_synced_at e bloqueia até o dia seguinte, mesmo com a tentativa velha
  v_ok := manywolf.save_ig_account_picture(v_acc, v_new_url, v_issued);
  select a.profile_picture_url, a.profile_synced_at into v_url, v_synced from manywolf.ig_accounts a where a.id = v_acc;
  if v_ok is distinct from true or v_url is distinct from v_new_url or v_synced is distinct from now() then
    raise exception 'FALHOU 3: gravação % (link igual ao novo: %, sucesso %)', v_ok, v_url = v_new_url, v_synced;
  end if;
  update manywolf.ig_accounts set profile_attempt_at = now() - interval '5 hours' where id = v_acc;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  if v_ok is distinct from false then raise exception 'FALHOU 3: reserva no dia do sucesso passou'; end if;

  -- 4. sucesso de ontem (antes do início do dia UTC) libera
  update manywolf.ig_accounts
  set profile_synced_at = (date_trunc('day', now() at time zone 'UTC') at time zone 'UTC') - interval '1 minute',
      profile_attempt_at = now() - interval '5 hours'
  where id = v_acc;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  if v_ok is distinct from true then raise exception 'FALHOU 4: reserva com sucesso de ontem não passou'; end if;

  -- 5. token trocado e conta fora de connected: a reserva não passa e a gravação não muda o link
  update manywolf.ig_accounts set profile_attempt_at = null, profile_synced_at = null where id = v_acc;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued + interval '1 second');
  if v_ok is distinct from false then raise exception 'FALHOU 5: reserva com token trocado passou'; end if;
  v_ok := manywolf.save_ig_account_picture(v_acc, v_old_url, v_issued + interval '1 second');
  select a.profile_picture_url into v_url from manywolf.ig_accounts a where a.id = v_acc;
  if v_ok is distinct from false or v_url is distinct from v_new_url then
    raise exception 'FALHOU 5: gravação com token trocado % (link mudou: %)', v_ok, v_url <> v_new_url;
  end if;
  update manywolf.ig_accounts set status = 'needs_reconnect' where id = v_acc;
  v_ok := manywolf.claim_ig_account_profile_refresh(v_acc, v_issued);
  if v_ok is distinct from false then raise exception 'FALHOU 5: reserva com needs_reconnect passou'; end if;
  v_ok := manywolf.save_ig_account_picture(v_acc, v_old_url, v_issued);
  select a.profile_picture_url into v_url from manywolf.ig_accounts a where a.id = v_acc;
  if v_ok is distinct from false or v_url is distinct from v_new_url then
    raise exception 'FALHOU 5: gravação com needs_reconnect %', v_ok;
  end if;
  update manywolf.ig_accounts set status = 'connected' where id = v_acc;

  -- 6. só link https da Meta: outro host, http, usuário, porta, nulo e longo dão 22023 e o link fica
  for v_bad in select x from unnest(array[
      'https://evil.com/foto.jpg',
      'http://scontent.cdninstagram.com/foto.jpg',
      'https://cdninstagram.com.evil.com/foto.jpg',
      'https://scontent.cdninstagram.com.evil.com/foto.jpg',
      'https://evil.com@scontent.cdninstagram.com/foto.jpg',
      'https://scontent.cdninstagram.com:8443/foto.jpg',
      'https://scontent.cdninstagram.com:443/foto.jpg',
      'https://scontent.cdninstagram.com#foto',
      'https://scon_tent.cdninstagram.com/foto.jpg',
      'https://scontent.cdninstagram.com./foto.jpg',
      'https://scontént.cdninstagram.com/foto.jpg',
      'https://cdninstagram.com/foto.jpg',
      'https://scontent.cdninstagram.com/' || repeat('a', 2048),
      rpad('https://scontent.cdninstagram.com/', 2049, 'a'),
      -- B3.17b: # no fim do caminho e depois da query, rótulo com hífen no começo e no fim, rótulo vazio e de 64
      'https://scontent.cdninstagram.com/foto.jpg#',
      'https://scontent.cdninstagram.com/foto.jpg?oe=1#x',
      'https://-scontent.cdninstagram.com/foto.jpg',
      'https://scontent-.cdninstagram.com/foto.jpg',
      'https://scontent.-xx.fbcdn.net/foto.jpg',
      'https://scontent..cdninstagram.com/foto.jpg',
      'https://' || repeat('a', 64) || '.cdninstagram.com/foto.jpg']) x loop
    begin
      perform manywolf.save_ig_account_picture(v_acc, v_bad, v_issued);
      v_e := v_e || jsonb_build_object(left(v_bad, 50) || ' (' || char_length(v_bad) || ')', 'aceitou');
    exception when others then
      if sqlstate <> '22023' then
        v_e := v_e || jsonb_build_object(left(v_bad, 50) || ' (' || char_length(v_bad) || ')', sqlstate);
      end if;
    end;
  end loop;
  begin
    perform manywolf.save_ig_account_picture(v_acc, null, v_issued);
    v_e := v_e || '{"nulo": "aceitou"}';
  exception when others then
    if sqlstate <> '22023' then v_e := v_e || jsonb_build_object('nulo', sqlstate); end if;
  end;
  select a.profile_picture_url into v_url from manywolf.ig_accounts a where a.id = v_acc;
  if v_e <> '{}'::jsonb or v_url is distinct from v_new_url then
    raise exception 'FALHOU 6: links fora do formato %, link mudou: %', v_e, v_url <> v_new_url;
  end if;
  -- bordas aceitas pela mesma regex: cada uma grava
  for v_bad in select x from unnest(array[
      'HTTPS://SCONTENT.CDNINSTAGRAM.COM/FOTO.JPG',
      'https://scontent.cdninstagram.com',
      'https://scontent.cdninstagram.com?oe=6712C4D5',
      rpad('https://scontent.cdninstagram.com/', 2048, 'a'),
      -- B3.17b: rótulo de 63 e as formas de link que a Meta usa continuam gravando
      'https://' || repeat('a', 63) || '.cdninstagram.com/foto.jpg',
      'https://scontent-gru2-1.cdninstagram.com/v/t51.2885-19/foto.jpg?stp=dst-jpg_s150x150&_nc_ht=x',
      'https://instagram.fgru5-1.fna.fbcdn.net/v/foto.jpg']) x loop
    v_ok := manywolf.save_ig_account_picture(v_acc, v_bad, v_issued);
    select a.profile_picture_url into v_url from manywolf.ig_accounts a where a.id = v_acc;
    if v_ok is distinct from true or v_url is distinct from v_bad then
      raise exception 'FALHOU 6: borda aceita % (%) devolveu %', left(v_bad, 50), char_length(v_bad), v_ok;
    end if;
  end loop;
  v_ok := manywolf.save_ig_account_picture(v_acc, 'https://scontent.xx.fbcdn.net/v/foto.jpg', v_issued);
  select a.profile_picture_url into v_url from manywolf.ig_accounts a where a.id = v_acc;
  if v_ok is distinct from true or v_url is distinct from 'https://scontent.xx.fbcdn.net/v/foto.jpg' then
    raise exception 'FALHOU 6: link do fbcdn.net % %', v_ok, v_url;
  end if;

  -- 7. 190 pelo caminho atual: needs_reconnect e o link intacto
  v_status := manywolf.fail_ig_token_refresh(v_acc, true, v_issued);
  select a.status, a.profile_picture_url into v_code, v_url from manywolf.ig_accounts a where a.id = v_acc;
  if v_status is distinct from 'needs_reconnect' or v_code is distinct from 'needs_reconnect'
     or v_url is distinct from 'https://scontent.xx.fbcdn.net/v/foto.jpg' then
    raise exception 'FALHOU 7: 190 devolveu %, conta %, link mudou', v_status, v_code;
  end if;

  -- 8. argumentos: conta inexistente P0002; conta ou emissão nula 22023
  v_e := '{}'::jsonb;
  begin perform manywolf.claim_ig_account_profile_refresh(gen_random_uuid(), v_issued); v_e := v_e || '{"reserva_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reserva_inexistente', sqlstate); end;
  begin perform manywolf.claim_ig_account_profile_refresh(v_acc, null); v_e := v_e || '{"reserva_nula": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reserva_nula', sqlstate); end;
  begin perform manywolf.save_ig_account_picture(gen_random_uuid(), v_new_url, v_issued); v_e := v_e || '{"grava_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('grava_inexistente', sqlstate); end;
  begin perform manywolf.save_ig_account_picture(null, v_new_url, v_issued); v_e := v_e || '{"grava_nula": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('grava_nula', sqlstate); end;
  if v_e is distinct from '{"reserva_inexistente": "P0002", "reserva_nula": "22023", "grava_inexistente": "P0002",
      "grava_nula": "22023"}'::jsonb then
    raise exception 'FALHOU 8: erros %', v_e;
  end if;

  -- 9. colunas novas ocultas; a do link continua legível
  if has_column_privilege('authenticated', 'manywolf.ig_accounts', 'profile_synced_at', 'select')
     or has_column_privilege('authenticated', 'manywolf.ig_accounts', 'profile_attempt_at', 'select')
     or not has_column_privilege('authenticated', 'manywolf.ig_accounts', 'profile_picture_url', 'select') then
    raise exception 'FALHOU 9: grants de coluna em ig_accounts';
  end if;

  -- 10. uma versão de cada, atributos e só service_role executando
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname in ('claim_ig_account_profile_refresh', 'save_ig_account_picture')
    and p.prosecdef and p.proconfig = array['search_path=""'] and p.prorettype = 'boolean'::regtype;
  if v_n <> 2 or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'manywolf'
                    and p.proname in ('claim_ig_account_profile_refresh', 'save_ig_account_picture')) <> 2 then
    raise exception 'FALHOU 10: versões ou atributos (%)', v_n;
  end if;
  select string_agg(f || ':' || r || '=' || has_function_privilege(r, f, 'execute'), ', ' order by f, r) into v_code
  from unnest(array['manywolf.claim_ig_account_profile_refresh(uuid, timestamptz, uuid)',
                    'manywolf.save_ig_account_picture(uuid, text, timestamptz, uuid)']) f,
       unnest(array['anon', 'authenticated', 'service_role']) r;
  if v_code <> 'manywolf.claim_ig_account_profile_refresh(uuid, timestamptz, uuid):anon=false, '
      || 'manywolf.claim_ig_account_profile_refresh(uuid, timestamptz, uuid):authenticated=false, '
      || 'manywolf.claim_ig_account_profile_refresh(uuid, timestamptz, uuid):service_role=true, '
      || 'manywolf.save_ig_account_picture(uuid, text, timestamptz, uuid):anon=false, '
      || 'manywolf.save_ig_account_picture(uuid, text, timestamptz, uuid):authenticated=false, '
      || 'manywolf.save_ig_account_picture(uuid, text, timestamptz, uuid):service_role=true' then
    raise exception 'FALHOU 10: grants %', v_code;
  end if;

  raise exception 'OK: 1ª reserva do dia passou, 2ª e a de 59 min não, a de 61 min depois da falha passou, sucesso gravou o link e bloqueou o dia, sucesso de ontem liberou, token trocado e needs_reconnect não reservaram nem gravaram, outro host, http, usuário, porta 8443 e 443, # logo depois do host, _, ponto no fim e acento no host, domínio sem subdomínio, nulo e 2049 caracteres deram 22023 com o link intacto, maiúsculas, host sem caminho, ? logo depois do host, 2048 caracteres e fbcdn.net aceitos, 190 virou needs_reconnect com o link intacto, P0002 e 22023 dos argumentos, colunas novas ocultas, uma versão de cada e só service_role executando passaram  (rollback proposital); B3.17b: # no caminho, hífen na ponta, rótulo vazio e de 64 caracteres dão 22023 com o link anterior intacto, rótulo de 63 e as formas de link da Meta gravam';
end
$$;
