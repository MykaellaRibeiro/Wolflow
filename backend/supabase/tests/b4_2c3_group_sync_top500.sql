-- Saída de grupos pelos 500 mantidos (B4.2c3, 20261023120000). Antes dela: nada a conferir. Depois: 1ª sincronização
-- com 500 grupos; na 2ª, com 501, um grupo novo com mais membros empurra o menor para fora dos 500: ele perde
-- self_is_member e self_is_admin, ficam exatamente 500 ativos, e a resposta traz groups 500, total 501, left 1 e 1 job
-- de membros (só o do grupo novo; os outros já têm job aberto). Nada chama a Evolution.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_phone text := '5593' || lpad((floor(random() * 1e9))::bigint::text, 9, '0');
  v_base text := '15' || lpad((floor(random() * 1e6))::bigint::text, 6, '0');
  v_w uuid;
  v_a uuid;
  v_i text;
  v_e bigint;
  v_res jsonb;
  v_small text;
begin
  if not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_sync'
                   and position('v_kept_jids' in p.prosrc) > 0) then
    raise exception 'OK: saída de grupos pelos 500 mantidos ainda não aplicada (antes da 20261023120000)';
  end if;

  insert into manywolf.workspaces (name) values (v_tag || '_w') returning id into v_w;
  select r.wa_account_id, r.evolution_instance into v_a, v_i from manywolf.start_wa_connection(v_w, null) r;
  insert into manywolf.webhook_events (provider, event_id, payload, received_at)
  values ('evolution', v_tag || ':open', jsonb_build_object('event', 'connection.update', 'instance', v_i,
    'data', jsonb_build_object('state', 'open', 'wuid', v_phone || '@s.whatsapp.net')), now() + interval '1 minute')
  returning id into v_e;
  perform manywolf.ingest_wa_event(v_e);
  v_small := v_base || lpad('1', 6, '0') || '@g.us';

  -- 1) 500 grupos com 2 a 501 membros: todos mantidos
  v_res := manywolf.apply_wa_group_sync(v_a, (
    select jsonb_agg(jsonb_build_object('id', v_base || lpad(i::text, 6, '0') || '@g.us', 'size', i + 1))
    from generate_series(1, 500) i));
  if v_res is distinct from jsonb_build_object('result', 'applied', 'groups', 500, 'total', 500, 'left', 0,
       'member_jobs', 500)
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500 then
    raise exception 'FALHOU 1: 1ª sincronização %', v_res;
  end if;
  update manywolf.wa_groups g set self_is_admin = true where g.wa_account_id = v_a and g.group_jid = v_small;

  -- 2) os mesmos 500 e um novo com 1000 membros: o de 2 membros sai dos 500
  v_res := manywolf.apply_wa_group_sync(v_a, (
    select jsonb_agg(x) from (
      select jsonb_build_object('id', v_base || lpad(i::text, 6, '0') || '@g.us', 'size', i + 1) as x
      from generate_series(1, 500) i
      union all
      select jsonb_build_object('id', v_base || '999999@g.us', 'size', 1000)) s));
  if v_res is distinct from jsonb_build_object('result', 'applied', 'groups', 500, 'total', 501, 'left', 1,
       'member_jobs', 1)
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a) <> 501
     or (select count(*) from manywolf.wa_groups g
         where g.wa_account_id = v_a and g.group_jid = v_small and g.self_is_member = false
           and g.self_is_admin = false and g.synced_at = now()) <> 1
     or (select g.self_is_member from manywolf.wa_groups g
         where g.wa_account_id = v_a and g.group_jid = v_base || '999999@g.us') is distinct from true then
    raise exception 'FALHOU 2: 2ª sincronização com o menor fora dos 500 %', v_res;
  end if;

  -- 3) repetição: nada muda
  v_res := manywolf.apply_wa_group_sync(v_a, (
    select jsonb_agg(x) from (
      select jsonb_build_object('id', v_base || lpad(i::text, 6, '0') || '@g.us', 'size', i + 1) as x
      from generate_series(1, 500) i
      union all
      select jsonb_build_object('id', v_base || '999999@g.us', 'size', 1000)) s));
  if v_res is distinct from jsonb_build_object('result', 'applied', 'groups', 500, 'total', 501, 'left', 0,
       'member_jobs', 0)
     or (select count(*) from manywolf.wa_groups g where g.wa_account_id = v_a and g.self_is_member) <> 500 then
    raise exception 'FALHOU 3: repetição %', v_res;
  end if;

  raise exception 'OK: B4.2c3: 1ª sincronização com 500 ativos; na 2ª, o grupo novo maior empurra o menor para fora dos 500 (self_is_member e self_is_admin false), exatamente 500 ativos, groups 500, total 501, left 1 e 1 job de membros; repetição sem mudança (rollback proposital)';
end
$$;
