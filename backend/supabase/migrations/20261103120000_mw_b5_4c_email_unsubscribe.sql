begin;

-- B5.4c: descadastro (decisões da dona de 14/10). A Edge pública mw-email-unsubscribe (sem JWT, só POST) recebe o token
-- na query ?t=, calcula o sha256 dele e chama email_unsubscribe(p_token_hash), só service_role:
-- - acha o destinatário pelo unsubscribe_token_hash (B5.4a: o token é o HMAC-SHA256 do id do destinatário com a chave
--   mw_email_unsubscribe_key do Vault; só o sha256 fica gravado);
-- - grava (workspace, e-mail do destinatário, 'unsubscribed') na email_suppressions com on conflict do nothing (a lista
--   é imutável desde a B5.4a: repetir não muda nada, nem o motivo de quem já estava bloqueado por outro motivo);
-- - marca email_campaign_recipients.unsubscribed_at (coluna nova; o status não muda: o check de lote e os contadores da
--   B5.4a ficam iguais);
-- - devolve { resultado: ok | already | invalid, from_name }: ok quando este pedido pôs o e-mail na lista; already
--   quando ele já estava (por descadastro ou outro motivo); invalid para hash nulo, fora do formato ou desconhecido.
--   from_name (do snapshot da campanha) só em ok e already. Nunca devolve o e-mail.
-- O claim da B5.4a (20261031120000:929-930) já pula quem está na lista (skipped_suppressed); um lote já montado e
-- repetido sai com a mesma chave e o mesmo payload: o descadastro vale do próximo lote em diante.
-- Concorrência: for update na linha do destinatário (2 pedidos com o mesmo token em série) e a PK (workspace_id, email)
-- da lista (2 tokens do mesmo e-mail: um ok e um already).
-- Nenhuma função existente é trocada.

-- a) guarda: a B5.4a está no banco (destinatários com o hash do token, snapshot e a lista imutável); nada da B5.4c existe
do $$
begin
  if to_regclass('manywolf.email_campaign_recipients') is null
     or to_regclass('manywolf.email_campaign_snapshots') is null
     or not exists (select 1 from pg_catalog.pg_attribute a
                    where a.attrelid = 'manywolf.email_campaign_recipients'::regclass
                      and a.attname = 'unsubscribe_token_hash' and not a.attisdropped)
     or (select count(*) from pg_catalog.pg_trigger t where t.tgrelid = 'manywolf.email_suppressions'::regclass
         and not t.tgisinternal and t.tgenabled = 'A') <> 2 then
    raise exception 'A B5.4a não está no banco; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_attribute a
             where a.attrelid = 'manywolf.email_campaign_recipients'::regclass
               and a.attname = 'unsubscribed_at' and not a.attisdropped)
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname = 'email_unsubscribe') then
    raise exception 'A B5.4c já está (em parte) no banco; nada foi aplicado.';
  end if;
end
$$;

-- b) quando o destinatário se descadastrou (sem grant: o front não lê destinatários)
alter table manywolf.email_campaign_recipients add column unsubscribed_at timestamptz;

-- c) descadastro pelo sha256 do token
create function manywolf.email_unsubscribe(p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_ws uuid;
  v_email text;
  v_at timestamptz;
  v_from text;
  v_new int;
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('resultado', 'invalid');
  end if;
  select r.id, r.workspace_id, r.email, r.unsubscribed_at, s.from_name
    into v_id, v_ws, v_email, v_at, v_from
  from manywolf.email_campaign_recipients r
  left join manywolf.email_campaign_snapshots s on s.campaign_id = r.campaign_id and s.workspace_id = r.workspace_id
  where r.unsubscribe_token_hash = p_token_hash
  for update of r;
  if not found then
    return jsonb_build_object('resultado', 'invalid');
  end if;
  insert into manywolf.email_suppressions (workspace_id, email, reason)
  values (v_ws, v_email, 'unsubscribed')
  on conflict (workspace_id, email) do nothing;
  get diagnostics v_new = row_count;
  if v_at is null then
    update manywolf.email_campaign_recipients r set unsubscribed_at = now(), updated_at = now() where r.id = v_id;
  end if;
  -- o snapshot existe para todo destinatário (o start só materializa campanha agendada, e agendar cria o snapshot);
  -- sem ele, o descadastro vale do mesmo jeito e from_name não vai
  return jsonb_strip_nulls(jsonb_build_object('resultado', case when v_new = 1 then 'ok' else 'already' end,
    'from_name', v_from));
end
$$;

revoke execute on function manywolf.email_unsubscribe(text) from public, anon, authenticated;
grant execute on function manywolf.email_unsubscribe(text) to service_role;

commit;
