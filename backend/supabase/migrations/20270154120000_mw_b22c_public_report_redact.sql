begin;

-- B22c: correções do Codex no pedido 24 (ok do tech lead, 12/11). ALTO: a wa_results_campaign_view (B22b,
-- 20270150120000:106-128) copiava para a resposta pública o nome da campanha, o texto, a pergunta e as opções. Agora todo
-- campo livre da projeção pública passa pela redact_contact (nova, interna, sem grant): o contato vira "[oculto]".
-- Campos: na campanha (link 'campaign' da B22 e as campanhas do relatório da B22b) o nome, os nomes dos grupos, o texto
-- de cada etapa, a pergunta e cada opção da enquete (no item de cada opção) e o link dos cliques; no relatório, o nome de
-- cada grupo. As contas (votos pela opção original, cliques, movimento) não mudam; datas, fuso e números não são campo
-- livre. Regras: as MESMAS do detector da B18c-6 (supabase/functions/mw-flow-ai/contact.ts), citadas uma a uma, mais o
-- jid (@s.whatsapp.net, @g.us, @lid), pedido aqui. Testes: supabase/tests/b22c_public_report_redact.sql com a lista de
-- iscas da B18c-6 (supabase/functions/mw-flow-ai/contact-baits.ts; scripts/b22c-redact-baits.test.ts confere que é a
-- mesma). create or replace com a guarda pelo md5 (LF) de hoje; mesma assinatura, atributos e privilégios.

-- a) guarda: B22c no banco recusa; as 2 funções numa versão cada, com o md5 (LF) de hoje
do $$
declare
  v_fn text;
  v_md5 text;
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'redact_contact') then
    raise exception 'A B22c já está no banco; nada foi aplicado.';
  end if;
  for v_fn, v_md5 in values
      ('wa_results_campaign_view', 'c4ee1f10b87c258ff5763ed5bed31e66'),
      ('wa_client_report_view', 'c6a308c96a3327f6e41cc52daee61cfb') loop
    if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'manywolf' and p.proname = v_fn) <> 1
       or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'manywolf' and p.proname = v_fn and p.prosecdef
                        and md5(replace(p.prosrc, E'\r\n', E'\n')) = v_md5) then
      raise exception '% diferente do esperado; nada foi aplicado.', v_fn;
    end if;
  end loop;
end
$$;

-- b) redact_contact: o contato no texto vira "[oculto]"; o resto do texto fica igual. Cada regra com a de
-- supabase/functions/mw-flow-ai/contact.ts (JavaScript) ao lado; \d, \s e \w viram classes POSIX; a ordem só muda o
-- que é trocado primeiro (o resultado é o mesmo: todo trecho achado lá é trocado aqui)
create function manywolf.redact_contact(p_text text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := p_text;
  v_m text;
begin
  if v is null or v = '' then
    return v;
  end if;
  -- jid (só aqui, pedido na B22c): [0-9a-z._:-]+@(s.whatsapp.net|g.us|lid)
  v := regexp_replace(v, '[0-9a-z._:-]+@(s\.whatsapp\.net|g\.us|lid)(?![0-9a-z])', '[oculto]', 'gi');
  -- WHATSAPP: /(?<![\w.-])(?:https?:\/\/)?(?:www\.)?(?:wa\.me|(?:api|web|chat)\.whatsapp\.com|whatsapp\.com)\/?[^\s<>"'`]*/gi
  v := regexp_replace(v,
    '(?<![[:alnum:]_.-])(https?://)?(www\.)?(wa\.me|(api|web|chat)\.whatsapp\.com|whatsapp\.com)/?[^[:space:]<>"''`]*',
    '[oculto]', 'gi');
  -- SCHEME: /\b(?:tel|mailto|whatsapp|sms):[^\s<>"'`]+/gi
  v := regexp_replace(v, '\m(tel|mailto|whatsapp|sms):[^[:space:]<>"''`]+', '[oculto]', 'gi');
  -- EMAIL: /[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}/gi
  v := regexp_replace(v, '[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}', '[oculto]', 'gi');
  -- PHONE_PLUS: /(?<![\w+])\+\d[\d\s().-]{5,22}\d(?!\d)/g, de 8 a 15 dígitos e não THOUSANDS /^\+\d{1,3}(?:\.\d{3})+$/;
  -- antes do PHONE_BR, para o +44 20 7946 0958 sair inteiro (como na união dos trechos do contact.ts)
  for v_m in
    select m[1] from regexp_matches(v, '(?<![[:alnum:]_+])(\+[0-9][0-9[:space:]().-]{5,22}[0-9])(?![0-9])', 'g') m
  loop
    if char_length(regexp_replace(v_m, '[^0-9]', '', 'g')) between 8 and 15
       and v_m !~ '^\+[0-9]{1,3}(\.[0-9]{3})+$' then
      v := replace(v, v_m, '[oculto]');
    end if;
  end loop;
  -- PHONE_BR: /(?<![\d+])(?:\+?55[\s.-]?)?\(?\d{2}\)?[\s.-]?9?\d{4}[\s.-]?\d{4}(?!\d)/g
  v := regexp_replace(v,
    '(?<![0-9+])(\+?55[[:space:].-]?)?\(?[0-9]{2}\)?[[:space:].-]?9?[0-9]{4}[[:space:].-]?[0-9]{4}(?![0-9])',
    '[oculto]', 'g');
  -- PHONE_LOCAL: /(?<![\d+])(?:9\d{4}[\s-]\d{4}|0[3589]00[\s.-]?\d{3}[\s.-]?\d{4})(?!\d)/g
  v := regexp_replace(v,
    '(?<![0-9+])(9[0-9]{4}[[:space:]-][0-9]{4}|0[3589]00[[:space:].-]?[0-9]{3}[[:space:].-]?[0-9]{4})(?![0-9])',
    '[oculto]', 'g');
  return v;
end
$$;

-- c) a campanha como o cliente vê: a da B22b com os campos livres pela redact_contact
create or replace function manywolf.wa_results_campaign_view(p_workspace_id uuid, p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_c manywolf.wa_group_campaigns;
  v_tz text;
  v_first timestamptz;
  v_last timestamptz;
  v_end timestamptz;
  v_mov jsonb;
  c_fmt constant text := 'YYYY-MM-DD"T"HH24:MI';
begin
  select * into v_c from manywolf.wa_group_campaigns c where c.id = p_campaign_id and c.workspace_id = p_workspace_id;
  if not found then
    return null;
  end if;
  select w.timezone into v_tz from manywolf.workspaces w where w.id = v_c.workspace_id;
  -- o período: do 1º envio da campanha até agora, ou até o último envio + 7 dias, o que vier antes
  select min(s.sent_at), max(s.sent_at) into v_first, v_last
  from manywolf.wa_group_campaign_steps st
  join manywolf.wa_group_broadcast_sends s on s.broadcast_id = st.broadcast_id and s.workspace_id = st.workspace_id
  where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and s.status = 'sent' and s.sent_at is not null;
  v_end := least(now(), v_last + interval '7 days');
  if v_first is not null and v_end > v_first then
    v_mov := manywolf.wa_group_results_core(v_c.workspace_id, v_c.group_ids, v_first, v_end);
  end if;

  return jsonb_build_object(
    -- B22c: todo campo livre passa pela redact_contact (o contato vira [oculto])
    'campanha', jsonb_build_object('nome', manywolf.redact_contact(v_c.name), 'fuso', v_tz),
    'periodo', case when v_first is null then null else jsonb_build_object(
      'de', to_char(v_first at time zone v_tz, c_fmt), 'ate', to_char(v_end at time zone v_tz, c_fmt)) end,
    'grupos', coalesce((select jsonb_agg(manywolf.redact_contact(coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome'))
                          order by g.subject)
                        from manywolf.wa_groups g
                        where g.id = any (v_c.group_ids) and g.workspace_id = v_c.workspace_id), '[]'::jsonb),
    'etapas', coalesce((
      select jsonb_agg(jsonb_build_object(
          'quando', to_char(st.send_at at time zone v_tz, c_fmt),
          'tipo', case st.kind when 'text' then 'texto' when 'image' then 'imagem' when 'video' then 'vídeo'
                    when 'audio' then 'áudio' when 'poll' then 'enquete' else 'documento' end,
          'texto', case when st.kind = 'poll' then null else manywolf.redact_contact(st.body) end,
          'enquete', case when st.kind = 'poll' then jsonb_build_object(
            'pergunta', manywolf.redact_contact(st.poll_question),
            'opcoes', (select coalesce(jsonb_agg(jsonb_build_object('opcao', manywolf.redact_contact(o.opt), 'votos', (
                  select count(*) from manywolf.wa_group_poll_votes v
                  where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id and o.opt = any (v.options))::int)
                order by o.ord), '[]'::jsonb)
              from unnest(st.poll_options) with ordinality o(opt, ord)),
            'votantes', (select count(*) from manywolf.wa_group_poll_votes v
              where v.broadcast_id = st.broadcast_id and v.workspace_id = v_c.workspace_id
                and cardinality(v.options) > 0)::int) end)
        order by st.send_at, st.id)
      from manywolf.wa_group_campaign_steps st
      where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id and st.status in ('sent', 'partial')),
      '[]'::jsonb),
    'cliques', coalesce((
      select jsonb_agg(jsonb_build_object('link', manywolf.redact_contact(x.link), 'cliques', x.n) order by x.n desc, x.link)
      from (
        select manywolf.wa_results_link_display(l.target_url) as link,
          coalesce(sum(k.clicks) filter (where not k.is_bot), 0)::int as n
        from manywolf.wa_group_campaign_steps st
        join manywolf.wa_tracked_links l on l.broadcast_id = st.broadcast_id and l.workspace_id = st.workspace_id
        left join manywolf.wa_link_clicks k on k.code = l.code and k.workspace_id = l.workspace_id
        where st.campaign_id = v_c.id and st.workspace_id = v_c.workspace_id
        group by 1) x
      where x.link is not null), '[]'::jsonb),
    'grupos_movimento', case when v_mov is null then null else jsonb_build_object(
      'entradas', v_mov->'entradas', 'saidas', v_mov->'saidas', 'tempo_medio_segundos', v_mov->'tempo_medio_segundos') end);
end
$$;

-- d) o relatório como o cliente vê: a da B22b com o nome de cada grupo pela redact_contact
create or replace function manywolf.wa_client_report_view(p_workspace_id uuid, p_group_ids uuid[], p_campaign_ids uuid[],
  p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start timestamptz;
  v_end timestamptz;
  v_groups uuid[];
begin
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_start := p_from::timestamp at time zone v_tz;
  v_end := (p_to + 1)::timestamp at time zone v_tz;
  select array_agg(g.id) into v_groups
  from manywolf.wa_groups g where g.workspace_id = p_workspace_id and g.id = any (p_group_ids);

  return jsonb_build_object(
    'tipo', 'relatorio',
    'fuso', v_tz,
    'periodo', jsonb_build_object('de', to_char(p_from, 'YYYY-MM-DD'), 'ate', to_char(p_to, 'YYYY-MM-DD')),
    'grupos', coalesce((
      -- B22c: o nome do grupo passa pela redact_contact
      select jsonb_agg(jsonb_build_object('nome', manywolf.redact_contact(x.nome)) || manywolf.wa_client_report_numbers(x.n)
        order by x.nome, x.id)
      from (select g.id, coalesce(nullif(btrim(g.subject), ''), 'Grupo sem nome') as nome,
              manywolf.wa_group_results_core(p_workspace_id, array[g.id], v_start, v_end) as n
            from manywolf.wa_groups g where g.id = any (v_groups)) x), '[]'::jsonb),
    'total', case when v_groups is null then null else manywolf.wa_client_report_numbers(
      manywolf.wa_group_results_core(p_workspace_id, v_groups, v_start, v_end)) end,
    'campanhas', coalesce((
      select jsonb_agg(manywolf.wa_results_campaign_view(p_workspace_id, c.id) order by c.name, c.id)
      from manywolf.wa_group_campaigns c
      where c.workspace_id = p_workspace_id and c.id = any (p_campaign_ids) and c.archived_at is null), '[]'::jsonb));
end
$$;

-- e) privilégios: a redact_contact sem ninguém (as 2 funções a chamam como dona); as 2 seguem sem ninguém (create or
-- replace mantém)
revoke execute on function manywolf.redact_contact(text) from public, anon, authenticated, service_role;

commit;
