begin;

-- B3.6c: o front não lê o dono do run. authenticated perde o select de owner_job_id e owner_claim_token
-- (20260929130000_mw_b2_8b_run_owner.sql) e mantém as outras 15 colunas. Com grant da tabela inteira
-- (20260925120000_mw_b2_1_flows.sql:149-150) o revoke por coluna não tem efeito: revoga a tabela e concede por coluna.

-- guarda: flow_runs tem exatamente estas 17 colunas; coluna nova não fica escondida sem decisão
do $$
begin
  if (select array_agg(c.column_name::text order by c.column_name)
      from information_schema.columns c
      where c.table_schema = 'manywolf' and c.table_name = 'flow_runs')
     is distinct from array['contact_id', 'created_at', 'current_node_id', 'finished_at', 'flow_version_id', 'id',
       'last_error', 'next_run_at', 'owner_claim_token', 'owner_job_id', 'private_reply_sent_at', 'source_ref', 'status',
       'trigger_id', 'updated_at', 'waiting_until', 'workspace_id'] then
    raise exception 'As colunas de manywolf.flow_runs não são as esperadas; nada foi aplicado.';
  end if;
end
$$;

revoke select on manywolf.flow_runs from authenticated;
grant select (id, workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status, current_node_id,
  next_run_at, waiting_until, last_error, created_at, updated_at, finished_at, private_reply_sent_at)
  on manywolf.flow_runs to authenticated;

commit;
