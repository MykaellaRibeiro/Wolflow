begin;

-- B11f: BUG do Codex na B11e (39d62f7, aprovada com ressalvas; decisão do tech lead de 30/10). A B11e trata toda linha
-- de wa_group_participants com changed_pos nulo (gravada antes dela) como a sincronização; se a última mudança dessa
-- linha veio de um webhook e outro webhook do mesmo received_at, com id maior, ficou pendente, o pendente perde para a
-- posição máxima e o estado diverge do histórico. Backfill da posição das linhas nulas, pela última mudança que bate
-- com a linha: o evento de wa_group_events da mesma pessoa, no mesmo instante (occurred_at = changed_at) e com a ação
-- do estado atual (add se presente, remove se fora):
-- - veio de webhook (webhook_event_id) → esse id;
-- - veio da sincronização (webhook_event_id nulo) → a posição máxima (c_sync_pos);
-- - sem evento que bata (linha base da 1ª sincronização, ou mudança sem evento) → a posição máxima.
-- Com mais de um evento que bate, vale o último na ordem total (o maior, com a sincronização no máximo).
-- As funções da B11e não mudam: o coalesce(changed_pos, c_sync_pos) fica como rede de segurança.
-- wa_changed_pos_backfill() é interna (sem grant): a migration a chama uma vez; o teste a chama sobre linhas nulas
-- criadas por ele. Só mexe em linha nula, então chamar de novo não muda nada.

-- a) guarda: nada da B11f; a B11e no banco (coluna e as 2 funções com o md5 em LF dela, numa versão cada)
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'wa_changed_pos_backfill') then
    raise exception 'A B11f já está no banco; nada foi aplicado.';
  end if;
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'manywolf' and table_name = 'wa_group_participants' and column_name = 'changed_pos')
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event') <> 1
     or (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'ingest_wa_event'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '84f29b3a9ec29b14dab1f8c03c6005e2')
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_members'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = 'ad2930de66e76cce354cc72788d6ea0a') then
    raise exception 'A B11e não está no banco como foi aplicada; nada foi aplicado.';
  end if;
end
$$;

-- b) backfill da posição nas linhas nulas; devolve quantas mudou
create function manywolf.wa_changed_pos_backfill()
returns int
language plpgsql
set search_path = ''
as $$
declare
  c_sync_pos constant bigint := 9223372036854775807;
  v_n int;
begin
  update manywolf.wa_group_participants gp
  set changed_pos = coalesce(
    (select max(coalesce(e.webhook_event_id, c_sync_pos))
     from manywolf.wa_group_events e
     where e.group_id = gp.group_id and e.workspace_id = gp.workspace_id and e.participant_jid = gp.participant_jid
       and e.occurred_at = gp.changed_at
       and e.action = case when gp.left_at is null then 'add' else 'remove' end),
    c_sync_pos)
  where gp.changed_pos is null;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;
revoke execute on function manywolf.wa_changed_pos_backfill() from public, anon, authenticated, service_role;

do $$
begin
  perform manywolf.wa_changed_pos_backfill();
end
$$;

comment on column manywolf.wa_group_participants.changed_pos is
  'B11e: posição da última mudança de entrada ou saída na ordem (changed_at, changed_pos): webhook_event_id do webhook; '
  'na sincronização, 9223372036854775807 (depois de todo webhook do mesmo instante). B11f: as linhas de antes da B11e '
  'ganharam a posição do evento que bate com a última mudança (ou o máximo, sem evento de webhook); nulo não deve mais '
  'aparecer e, se aparecer, vale como a sincronização.';

commit;
