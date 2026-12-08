begin;

-- B4.2a2c: timeout do cron mw-wa-worker de 55 s para 150 s. A invocação que pega o wa_group_sync (só como 1º job, e o
-- laço para depois dele) pode durar até ~142 s: connectionState 5 s + fetchAllGroups 120 s (a Evolution 2.3.7 busca a
-- foto de cada grupo em sequência) + 2 RPCs no statement_timeout de 8 s + ~1 s. 150 s é o limite da Edge no plano Free
-- (wall clock e request idle timeout). Só o timeout muda: agenda, URL, cabeçalhos e o segredo lido do Vault ficam como
-- a B4.2d deixou. Nenhum outro cron é lido além do mw-wa-worker, nem alterado.

-- guarda: exatamente 1 cron mw-wa-worker, a cada 1 min, ativo, com o comando exato da B4.2d (20261027120000)
do $$
declare
  v_n int;
  v_id bigint;
  v_cmd text;
  c_b42d constant text := $cmd$
  select net.http_post(
    url := 'https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-wa-worker',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-mw-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'mw_cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 55000)
$cmd$;
begin
  select count(*) into v_n from cron.job c
  where c.jobname = 'mw-wa-worker' or c.command ilike '%/functions/v1/mw-wa-worker%';
  if v_n <> 1 then
    raise exception 'Esperado exatamente 1 cron mw-wa-worker; nada foi aplicado.';
  end if;
  select c.jobid, c.command into v_id, v_cmd from cron.job c
  where c.jobname = 'mw-wa-worker' and c.schedule = '* * * * *' and c.active;
  if v_id is null or replace(v_cmd, E'\r\n', E'\n') is distinct from replace(c_b42d, E'\r\n', E'\n') then
    raise exception 'O cron mw-wa-worker não é o da B4.2d (comando, agenda ou ativo); nada foi aplicado.';
  end if;
  -- só o timeout: o resto do comando fica byte a byte igual
  perform cron.alter_job(job_id := v_id,
    command := replace(v_cmd, 'timeout_milliseconds := 55000)', 'timeout_milliseconds := 150000)'));
end
$$;

commit;
