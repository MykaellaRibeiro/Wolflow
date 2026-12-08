begin;

-- B6b (correção do Codex na B6, aca3d9b), só acréscimo: nenhuma função, policy ou grant existente muda.
-- a) ai_flow_drafts.ai_plan: o plano que a IA devolveu, gravado pela mw-flow-ai (service_role) antes de criar o fluxo.
--    Falha passageira ao criar o fluxo retenta pela fila só a gravação, sem chamar a IA de novo.
-- b) fail_orphan_ai_flow_drafts (só service_role, chamada pelo cron mw-flow-ai depois da claim_jobs, que é quem vira
--    dead o job esgotado preso em running): draft pending ou running cujo job ai_flow_draft está dead ou não existe
--    vira failed com o texto fixo. Devolve quantos mudaram.

-- guarda: a B6 aplicada e nada da B6b ainda (o 2º apply é recusado sem mudar nada)
do $$
begin
  if to_regclass('manywolf.ai_flow_drafts') is null then
    raise exception 'A B6 (20261209120000) não está aplicada; nada foi aplicado.';
  end if;
  if exists (select 1 from information_schema.columns c
             where c.table_schema = 'manywolf' and c.table_name = 'ai_flow_drafts' and c.column_name = 'ai_plan')
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'fail_orphan_ai_flow_drafts') then
    raise exception 'A B6b já foi aplicada (ai_plan ou fail_orphan_ai_flow_drafts); nada foi aplicado.';
  end if;
end
$$;

alter table manywolf.ai_flow_drafts add column ai_plan jsonb;
create index ai_flow_drafts_open_idx on manywolf.ai_flow_drafts (id) where status in ('pending', 'running');

create function manywolf.fail_orphan_ai_flow_drafts()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  update manywolf.ai_flow_drafts d
  set status = 'failed', error_message = 'Não foi possível gerar o rascunho. Tente de novo.', finished_at = now()
  where d.status in ('pending', 'running')
    and not exists (
      select 1 from manywolf.jobs j
      where j.dedupe_key = 'ai_flow_draft:' || d.id::text and j.kind = 'ai_flow_draft' and j.status <> 'dead'
    );
  get diagnostics v_n = row_count;
  return v_n;
end
$$;

revoke execute on function manywolf.fail_orphan_ai_flow_drafts() from public, anon, authenticated;
grant execute on function manywolf.fail_orphan_ai_flow_drafts() to service_role;

commit;
