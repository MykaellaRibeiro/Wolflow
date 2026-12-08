begin;

-- B2: agendar, pausar, retomar e cancelar (06-PLANO B2; 02-TRD "pausa automática com mais de 20% de falha no lote";
-- decisões da dona de 21/10). Lote = grupo: o grupo que já está saindo termina, inclusive a 2ª parte; nenhum grupo
-- novo começa (o claim só pega disparo em sending, sem mudança aqui).
-- - enqueue_wa_group_sends: a varredura de partes presas (sending há mais de 2 min vira unknown, not_confirmed) passa a
--   incluir disparos paused e canceled, só para essas partes; o resto da função não muda (pausado e cancelado não
--   começam, não vão a done nem ganham job).
-- - apply_wa_group_send_outcome: depois de gravar o resultado, com o disparo ainda em sending, os últimos 10 grupos
--   concluídos do disparo (status do grupo sent ou failed pelas partes; unknown, skipped e canceled não contam), no
--   mínimo 5 e failed/concluídos > 0,20, pausam o disparo com failure_rate. O resultado devolvido não muda.
-- - pause_reason ganha failure_rate (check) e o aviso do sino ganha o texto dele (o gatilho já avisa toda pausa com
--   motivo diferente de user). Retomar funciona como hoje.
-- Mesma assinatura, owner, security definer, search_path e grants (create or replace sem mudar a assinatura).

-- a) guarda: uma versão de cada, com o corpo de antes (md5 de pg_get_functiondef com CRLF em LF), e o check sem
-- failure_rate
do $$
begin
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf'
        and p.proname in ('enqueue_wa_group_sends', 'apply_wa_group_send_outcome', 'wa_group_broadcast_paused_notify')) <> 3
     or (select md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))
         from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'enqueue_wa_group_sends') is distinct from 'af833aa88b87a533cc51c145e407af96'
     or (select md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))
         from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'apply_wa_group_send_outcome') is distinct from '47b70ad978ca695e422899ef13348810'
     or (select md5(replace(pg_catalog.pg_get_functiondef(p.oid), E'\r\n', E'\n'))
         from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname = 'wa_group_broadcast_paused_notify') is distinct from '1977ecb8553ff5e5cce675d47285b8c4'
     or not exists (select 1 from pg_catalog.pg_constraint c
                    where c.conrelid = 'manywolf.wa_group_broadcasts'::regclass
                      and c.conname = 'wa_group_broadcasts_pause_check'
                      and position('failure_rate' in pg_catalog.pg_get_constraintdef(c.oid)) = 0) then
    raise exception 'A B2 já foi aplicada, ou as funções do disparo em grupo não estão como a B4.2e3 e a B1 deixaram; nada foi aplicado.';
  end if;
end
$$;

-- b) motivo novo de pausa
alter table manywolf.wa_group_broadcasts
  drop constraint wa_group_broadcasts_pause_check,
  add constraint wa_group_broadcasts_pause_check check (
    (status = 'paused') = (pause_reason is not null)
    and (pause_reason is null
      or pause_reason in ('user', 'account_disconnected', 'provider_error', 'media_invalid', 'number_changed',
        'failure_rate')));

-- c) worker: no começo de cada invocação, uma conta por vez (travas na ordem): sending há mais de 2 min vira unknown
-- (not_confirmed; nunca volta a pending), também em disparo paused ou canceled (B2); scheduled que passou 60 min sem
-- sair vira failed (late) com os pending canceled; scheduled vencido vai a sending; disparo sem pending nem sending vai
-- a done; e 1 job wa_group_send por conta com pending de disparo sending e group_send_next_at vencido (enqueue_wa_job:
-- não duplica job aberto nem na janela de 1 min). Devolve as contagens
create or replace function manywolf.enqueue_wa_group_sends()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_acc record;
  v_b record;
  v_unknown int := 0;
  v_late int := 0;
  v_started int := 0;
  v_done int := 0;
  v_jobs int := 0;
  v_n int;
begin
  for v_acc in
    select distinct a.id, a.workspace_id
    from manywolf.wa_accounts a
    join manywolf.wa_group_broadcasts b on b.wa_account_id = a.id and b.workspace_id = a.workspace_id
    where b.status in ('scheduled', 'sending')
       or (b.status in ('paused', 'canceled') and exists (
             select 1 from manywolf.wa_group_broadcast_sends s
             where s.broadcast_id = b.id and s.status = 'sending' and s.sending_at < now() - interval '2 minutes'))
    order by a.id
  loop
    -- trava 2: conta, for update
    perform 1 from manywolf.wa_accounts a where a.id = v_acc.id and a.workspace_id = v_acc.workspace_id for update;
    -- trava 3: disparos da conta
    for v_b in
      select b.id, b.status, b.scheduled_at from manywolf.wa_group_broadcasts b
      where b.wa_account_id = v_acc.id and b.workspace_id = v_acc.workspace_id
        and (b.status in ('scheduled', 'sending')
          or (b.status in ('paused', 'canceled') and exists (
                select 1 from manywolf.wa_group_broadcast_sends s
                where s.broadcast_id = b.id and s.status = 'sending' and s.sending_at < now() - interval '2 minutes')))
      order by b.id
      for update of b
    loop
      if v_b.status in ('sending', 'paused', 'canceled') then
        -- trava 4: envios
        update manywolf.wa_group_broadcast_sends s
        set status = 'unknown', error_code = 'not_confirmed', updated_at = now()
        where s.broadcast_id = v_b.id and s.status = 'sending' and s.sending_at < now() - interval '2 minutes';
        get diagnostics v_n = row_count;
        v_unknown := v_unknown + v_n;
        if v_b.status = 'sending' and manywolf.finish_wa_group_broadcast_if_done(v_b.id) then
          v_done := v_done + 1;
        end if;
      elsif v_b.scheduled_at <= now() - interval '60 minutes' then
        update manywolf.wa_group_broadcasts b
        set status = 'failed', failed_reason = 'late', finished_at = now(), updated_at = now()
        where b.id = v_b.id;
        update manywolf.wa_group_broadcast_sends s
        set status = 'canceled', error_code = 'canceled', updated_at = now()
        where s.broadcast_id = v_b.id and s.status = 'pending';
        v_late := v_late + 1;
      elsif v_b.scheduled_at <= now() then
        update manywolf.wa_group_broadcasts b
        set status = 'sending', started_at = coalesce(b.started_at, now()), updated_at = now()
        where b.id = v_b.id;
        v_started := v_started + 1;
      end if;
    end loop;
    if exists (select 1 from manywolf.wa_accounts a
               join manywolf.wa_group_broadcasts b on b.wa_account_id = a.id and b.status = 'sending'
               join manywolf.wa_group_broadcast_sends s on s.broadcast_id = b.id and s.status = 'pending'
               where a.id = v_acc.id and a.status = 'connected'
                 and (a.group_send_next_at is null or a.group_send_next_at <= now())) then
      if manywolf.enqueue_wa_job(v_acc.workspace_id, 'wa_group_send', v_acc.id,
           jsonb_build_object('wa_account_id', v_acc.id), interval '1 minute') then
        v_jobs := v_jobs + 1;
      end if;
    end if;
  end loop;
  return jsonb_build_object('unknown', v_unknown, 'late', v_late, 'started', v_started, 'done', v_done, 'jobs', v_jobs);
end
$$;

-- d) worker: resultado de uma parte (corpo da B4.2e2 com a pausa por falhas no fim)
create or replace function manywolf.apply_wa_group_send_outcome(p_send_id bigint, p_attempt_token uuid, p_outcome text,
  p_provider_message_id text, p_error_code text, p_error_detail text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ws uuid;
  v_acc uuid;
  v_broadcast uuid;
  v_group uuid;
  v_status text;
  v_token uuid;
  v_concluded int;
  v_failed int;
begin
  if p_outcome is null or p_outcome not in ('sent', 'failed', 'unknown')
     or (p_outcome = 'sent' and p_error_code is not null)
     or (p_outcome <> 'sent' and (p_error_code is null or p_error_code not in ('not_member', 'not_admin',
       'media_invalid', 'account_disconnected', 'provider_error', 'not_confirmed'))) then
    raise exception 'apply_wa_group_send_outcome: resultado sent, failed ou unknown com código da lista'
      using errcode = '22023';
  end if;
  select s.workspace_id, b.wa_account_id, s.broadcast_id, s.group_id into v_ws, v_acc, v_broadcast, v_group
  from manywolf.wa_group_broadcast_sends s join manywolf.wa_group_broadcasts b on b.id = s.broadcast_id
  where s.id = p_send_id;
  if v_ws is null then
    return 'not_owner';
  end if;
  -- trava 2: conta, for update
  perform 1 from manywolf.wa_accounts a where a.id = v_acc and a.workspace_id = v_ws for update;
  -- trava 3: disparo
  perform 1 from manywolf.wa_group_broadcasts b where b.id = v_broadcast and b.workspace_id = v_ws for update;
  -- trava 4: envio
  select s.status, s.attempt_token into v_status, v_token
  from manywolf.wa_group_broadcast_sends s where s.id = p_send_id and s.workspace_id = v_ws for update;
  if v_status <> 'sending' or v_token is distinct from p_attempt_token or p_attempt_token is null then
    return 'not_owner';
  end if;
  update manywolf.wa_group_broadcast_sends s
  set status = p_outcome, sent_at = case when p_outcome = 'sent' then now() end,
      provider_message_id = case when p_outcome = 'sent' then left(p_provider_message_id, 200) end,
      error_code = p_error_code, error_detail = left(p_error_detail, 500), updated_at = now()
  where s.id = p_send_id and s.workspace_id = v_ws;
  -- trava 5: grupo
  if p_outcome = 'failed' and p_error_code = 'not_member' then
    update manywolf.wa_groups g set self_is_member = false, self_is_admin = false, updated_at = now()
    where g.id = v_group and g.workspace_id = v_ws;
  elsif p_outcome = 'failed' and p_error_code = 'not_admin' then
    update manywolf.wa_groups g set self_is_admin = false, updated_at = now()
    where g.id = v_group and g.workspace_id = v_ws;
  end if;
  if p_outcome = 'failed' and p_error_code = 'media_invalid' then
    update manywolf.wa_group_broadcasts b
    set status = 'paused', pause_reason = 'media_invalid', updated_at = now()
    where b.id = v_broadcast and b.workspace_id = v_ws and b.status = 'sending';
  end if;
  perform manywolf.finish_wa_group_broadcast_if_done(v_broadcast);
  -- B2: pausa por falhas. Com o disparo ainda em sending, os últimos 10 grupos concluídos (sent ou failed pelas partes,
  -- do resultado mais novo ao mais antigo): no mínimo 5 e failed/concluídos > 0,20 pausam com failure_rate
  if exists (select 1 from manywolf.wa_group_broadcasts b
             where b.id = v_broadcast and b.workspace_id = v_ws and b.status = 'sending') then
    select count(*)::int, count(*) filter (where x.st = 'failed')::int into v_concluded, v_failed
    from (select g.st from (
            select manywolf.wa_group_send_rollup(array_agg(s.status)) as st, max(s.updated_at) as at,
              min(s.position) as pos
            from manywolf.wa_group_broadcast_sends s
            where s.broadcast_id = v_broadcast and s.workspace_id = v_ws
            group by s.group_id) g
          where g.st in ('sent', 'failed')
          order by g.at desc, g.pos desc
          limit 10) x;
    if v_concluded >= 5 and v_failed::numeric / v_concluded > 0.20 then
      update manywolf.wa_group_broadcasts b
      set status = 'paused', pause_reason = 'failure_rate', updated_at = now()
      where b.id = v_broadcast and b.workspace_id = v_ws and b.status = 'sending';
    end if;
  end if;
  return p_outcome;
end
$$;

-- e) aviso de pausado: um por passagem a paused com motivo do sistema; data e hora do agendamento no fuso do workspace
-- (corpo da B4.2e3 com o texto do failure_rate)
create or replace function manywolf.wa_group_broadcast_paused_notify()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_when text;
begin
  select to_char(new.scheduled_at at time zone w.timezone, 'DD/MM "às" HH24:MI') into v_when
  from manywolf.workspaces w where w.id = new.workspace_id;
  insert into manywolf.notifications (workspace_id, kind, body)
  values (new.workspace_id, 'wa_group_broadcast_paused', 'O disparo em grupo de ' || v_when || ' foi pausado '
    || case new.pause_reason
         when 'account_disconnected' then 'porque o número de WhatsApp desconectou. Reconecte o número e retome o disparo.'
         when 'number_changed' then 'porque o número conectado não é o mesmo do disparo. Conecte o número do disparo e retome.'
         when 'media_invalid' then 'porque o arquivo não pode ser enviado. Troque o arquivo e retome o disparo.'
         when 'failure_rate' then 'porque mais de 20% dos grupos falharam. Confira o número antes de retomar.'
         else 'porque o WhatsApp não respondeu. Retome o disparo mais tarde.' end);
  return null;
end
$$;

commit;
