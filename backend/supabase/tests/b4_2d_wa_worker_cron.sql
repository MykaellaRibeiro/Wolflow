-- Cron do mw-wa-worker (B4.2d): exatamente um, ativo, a cada 1 min, URL do projeto de construção e segredo lido do
-- Vault. A chamada enfileirada e a leitura são comandos separados; a transação é desfeita no OK final (o pg_net só
-- envia depois do commit, então nada sai). Do cron.job, só lê os jobs mw- (os do WolfOS não são lidos). Antes da
-- 20261027120000 (nenhum cron mw-wa-worker): OK sem conferir nada.
do $$
declare
  v_command text;
  v_request_id bigint;
  v_secret text;
  v_before jsonb;
  v_after jsonb;
  v_n int;
begin
  -- a 20261027120000 só cria este cron: sem nenhum (nem pelo nome nem pela URL), ela ainda não foi aplicada
  select count(*) into v_n from cron.job c
  where c.jobname = 'mw-wa-worker' or c.command ilike '%/functions/v1/mw-wa-worker%';
  if v_n = 0 then
    raise exception 'OK: cron do mw-wa-worker ainda não aplicado (antes da 20261027120000)';
  end if;

  select jsonb_agg(to_jsonb(c) order by c.jobid) into v_before from cron.job c where c.jobname like 'mw-%';

  if v_n <> 1 then
    raise exception 'FALHOU 1: esperado exatamente 1 cron mw-wa-worker';
  end if;

  select c.command into v_command
  from cron.job c
  where c.jobname = 'mw-wa-worker' and c.schedule = '* * * * *' and c.active
    and position('https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-wa-worker' in c.command) > 0
    and position('''x-mw-cron-secret''' in c.command) > 0
    and position('vault.decrypted_secrets where name = ''mw_cron_secret''' in c.command) > 0;
  if v_command is null then
    raise exception 'FALHOU 1: configuração do cron mw-wa-worker diferente do esperado';
  end if;

  select s.decrypted_secret into v_secret from vault.decrypted_secrets s where s.name = 'mw_cron_secret';
  if v_secret is null or position(v_secret in v_command) > 0 then
    raise exception 'FALHOU 1: segredo ausente no Vault ou gravado literalmente no comando';
  end if;

  execute v_command into v_request_id;

  select count(*) into v_n
  from net.http_request_queue q
  where q.id = v_request_id
    and q.url = 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-wa-worker'
    and q.method::text = 'POST' and q.timeout_milliseconds in (55000, 150000) -- 150000 depois da 20261111120000
    and q.headers->>'Content-Type' = 'application/json'
    and q.headers->>'x-mw-cron-secret' = v_secret
    -- body no pg_net é bytea (o net.http_post grava o jsonb em texto UTF-8); bytea = jsonb daria 42883
    and convert_from(q.body, 'UTF8')::jsonb = '{}'::jsonb;
  if v_n <> 1 then
    raise exception 'FALHOU 2: chamada do cron não entrou na fila no formato esperado';
  end if;

  select jsonb_agg(to_jsonb(c) order by c.jobid) into v_after from cron.job c where c.jobname like 'mw-%';
  if v_after is distinct from v_before then
    raise exception 'FALHOU 3: a chamada criou ou alterou outro cron mw-';
  end if;

  raise exception 'OK: B4.2d: exatamente 1 cron mw-wa-worker, ativo, a cada 1 min, URL certa, segredo lido do Vault sem valor literal, chamada e leitura separadas e nenhum outro cron mw- criado ou alterado (rollback proposital)';
end
$$;
