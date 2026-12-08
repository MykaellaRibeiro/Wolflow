begin;

-- B18c-1: IA de lançamento do grupo VIP, parte 1 (levantamento de 05/11; as 5 decisões aceitas pela dona e pelo tech
-- lead em 05/11). A equipe pede a campanha de lançamento com o material (briefing, transcrição da reunião de oferta,
-- PDF), as mídias já enviadas com descrição, as datas e os links; a mw-flow-ai monta em etapas, seguindo o manual de
-- disparos da Wolf. Nada é agendado nem enviado pela IA. Nesta parte: o manual, o pedido e a volta do job para a fila
-- entre etapas; a geração por fase e a gravação da campanha são da parte 2.
-- 1) wa_launch_manuals: o manual de disparos, GLOBAL da Wolf (sem workspace_id: exceção registrada no b10f_isolation),
--    sem dado de cliente; versões que não mudam nem são apagadas (body até 30.000 e params validados pela
--    launch_manual_params_problem); uma ativa só. Sem privilégio para anon e authenticated: só pelas RPCs.
-- 2) launch_manual_editor: admin do workspace da Wolf, cujo id fica no Vault (mw_wolf_workspace_id); sem o secret, ou
--    com lixo, ninguém edita. wa_launch_manual_save, wa_launch_manual_activate e wa_launch_manuals_list só para ele.
-- 3) request_ai_wa_launch (admin e editor): sem manual ativo 22023 "Cadastre o manual de disparos antes de gerar a
--    campanha."; número, grupos (1 a 50) e o grupo automático opcional como na B18 e na B19c; briefing até 8.000;
--    transcrição (texto, .txt, .vtt ou .srt) limpa pela launch_transcript_clean e até 60.000; PDF já enviado até 10 MB;
--    até 20 mídias (imagem, vídeo ou áudio já enviados, com descrição de 1 a 200); a live entre amanhã e daqui a 60 dias
--    e o grupo criado até o dia dela, no fuso do workspace; o fim da oferta depois do início da live, com o padrão no
--    dia seguinte às 21:00; do início da campanha ao fim da oferta até 30 dias; link da live obrigatório e da oferta
--    opcional (https, até 2048); o tom da B18; o manual ativo congelado no pedido; o teto da B18 (conta como 1).
--    Grava o rascunho de origem wa_launch (o briefing em source_text; o resto em input) e o job ai_flow_draft.
-- 4) ai_flow_draft_next_stage (só service_role): com o job dono (running e o claim_token), o rascunho wa_launch em
--    geração volta para a fila na hora, sem gastar tentativa (attempts - 1: a próxima claim soma de novo).
-- Ordem no ar: a mw-flow-ai que conhece wa_launch antes deste apply (a anterior trataria o rascunho como roteiro).
-- Guarda: nada da B18c-1; o check de origem do ai_flow_drafts é o da B18.

-- a) guarda
do $$
begin
  if to_regclass('manywolf.wa_launch_manuals') is not null
     or exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'manywolf' and p.proname in ('request_ai_wa_launch', 'ai_flow_draft_next_stage')) then
    raise exception 'A B18c-1 já está no banco; nada foi aplicado.';
  end if;
  if (select pg_catalog.pg_get_constraintdef(c.oid) from pg_catalog.pg_constraint c
      where c.conrelid = 'manywolf.ai_flow_drafts'::regclass and c.conname = 'ai_flow_drafts_source_type_check')
     is distinct from 'CHECK ((source_type = ANY (ARRAY[''post''::text, ''roteiro''::text, ''wa_campaign''::text])))' then
    raise exception 'ai_flow_drafts_source_type_check diferente do esperado; nada foi aplicado.';
  end if;
end
$$;

-- b) ai_flow_drafts: a origem wa_launch (o briefing em source_text; o resto do pedido em input)
alter table manywolf.ai_flow_drafts drop constraint ai_flow_drafts_source_type_check;
alter table manywolf.ai_flow_drafts add constraint ai_flow_drafts_source_type_check
  check (source_type in ('post', 'roteiro', 'wa_campaign', 'wa_launch'));
alter table manywolf.ai_flow_drafts drop constraint ai_flow_drafts_source_check;
alter table manywolf.ai_flow_drafts add constraint ai_flow_drafts_source_check check (
  (source_type = 'post' and media_id is not null and source_text is null and input is null)
  or (source_type = 'roteiro' and media_id is null and source_text is not null
      and char_length(source_text) between 1 and 8000 and input is null)
  or (source_type in ('wa_campaign', 'wa_launch') and media_id is null and source_text is not null
      and char_length(source_text) between 1 and 8000 and jsonb_typeof(input) = 'object')
);

-- c) parâmetros do manual: nulo quando estão no formato; senão o campo com problema. Formato (todas as chaves, nenhuma
-- a mais): janela {inicio, fim} HH:MM com inicio < fim; fases {aquecimento, antes_da_live, dia_da_live, oferta}, cada
-- uma {mensagens 0 a 80, enquetes_min 0 a mensagens}, somando de 1 a 80; antes_da_live_dias 1 a 7; contagem_min: até 6
-- minutos diferentes de 5 a 720, no máximo as mensagens do dia da live; marcar_todos_max 0 a 5
create function manywolf.launch_manual_params_problem(p_params jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  c_fases constant text[] := array['aquecimento', 'antes_da_live', 'dia_da_live', 'oferta'];
  v_fase text;
  v_x jsonb;
  v_total int := 0;
begin
  if p_params is null or jsonb_typeof(p_params) <> 'object' then
    return 'formato';
  end if;
  if (select array_agg(k order by k) from jsonb_object_keys(p_params) k)
     is distinct from array['antes_da_live_dias', 'contagem_min', 'fases', 'janela', 'marcar_todos_max'] then
    return 'chaves';
  end if;
  v_x := p_params->'janela';
  if jsonb_typeof(v_x) <> 'object'
     or (select array_agg(k order by k) from jsonb_object_keys(v_x) k) is distinct from array['fim', 'inicio']
     or jsonb_typeof(v_x->'inicio') <> 'string' or jsonb_typeof(v_x->'fim') <> 'string'
     or v_x->>'inicio' !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or v_x->>'fim' !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
     or v_x->>'inicio' >= v_x->>'fim' then
    return 'janela';
  end if;
  v_x := p_params->'fases';
  if jsonb_typeof(v_x) <> 'object'
     or (select array_agg(k order by k) from jsonb_object_keys(v_x) k)
        is distinct from array['antes_da_live', 'aquecimento', 'dia_da_live', 'oferta'] then
    return 'fases';
  end if;
  foreach v_fase in array c_fases loop
    if jsonb_typeof(v_x->v_fase) <> 'object'
       or (select array_agg(k order by k) from jsonb_object_keys(v_x->v_fase) k)
          is distinct from array['enquetes_min', 'mensagens']
       or jsonb_typeof(v_x->v_fase->'mensagens') <> 'number' or jsonb_typeof(v_x->v_fase->'enquetes_min') <> 'number'
       or (v_x->v_fase->>'mensagens')::numeric not in (select generate_series(0, 80))
       or (v_x->v_fase->>'enquetes_min')::numeric not in (select generate_series(0, 80))
       or (v_x->v_fase->>'enquetes_min')::numeric > (v_x->v_fase->>'mensagens')::numeric then
      return 'fases.' || v_fase;
    end if;
    v_total := v_total + (v_x->v_fase->>'mensagens')::int;
  end loop;
  if v_total not between 1 and 80 then
    return 'total de mensagens';
  end if;
  if jsonb_typeof(p_params->'antes_da_live_dias') <> 'number'
     or (p_params->>'antes_da_live_dias')::numeric not in (select generate_series(1, 7)) then
    return 'antes_da_live_dias';
  end if;
  v_x := p_params->'contagem_min';
  if jsonb_typeof(v_x) <> 'array' or jsonb_array_length(v_x) > 6
     or exists (select 1 from jsonb_array_elements(v_x) e
                where jsonb_typeof(e) <> 'number' or (e #>> '{}')::numeric not in (select generate_series(5, 720)))
     or (select count(distinct e #>> '{}') from jsonb_array_elements(v_x) e) <> jsonb_array_length(v_x)
     or jsonb_array_length(v_x) > (p_params->'fases'->'dia_da_live'->>'mensagens')::int then
    return 'contagem_min';
  end if;
  if jsonb_typeof(p_params->'marcar_todos_max') <> 'number'
     or (p_params->>'marcar_todos_max')::numeric not in (select generate_series(0, 5)) then
    return 'marcar_todos_max';
  end if;
  return null;
end
$$;

-- d) o manual: global da Wolf, sem dado de cliente; versões que não mudam; uma ativa só
create table manywolf.wa_launch_manuals (
  id uuid primary key default gen_random_uuid(),
  version int not null constraint wa_launch_manuals_version_key unique,
  body text not null constraint wa_launch_manuals_body_check check (char_length(body) between 1 and 30000),
  params jsonb not null constraint wa_launch_manuals_params_check
    check (manywolf.launch_manual_params_problem(params) is null),
  is_active boolean not null default false,
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  activated_at timestamptz,
  constraint wa_launch_manuals_version_check check (version >= 1)
);
create unique index wa_launch_manuals_active_idx on manywolf.wa_launch_manuals ((true)) where is_active;
alter table manywolf.wa_launch_manuals enable row level security;
revoke all on table manywolf.wa_launch_manuals from public, anon, authenticated;

-- versão não muda (só a ativação e o created_by apagado com o usuário) e não é apagada
create function manywolf.wa_launch_manuals_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Uma versão do manual não é apagada.' using errcode = '22023';
  end if;
  if new.id is distinct from old.id or new.version is distinct from old.version or new.body is distinct from old.body
     or new.params is distinct from old.params or new.created_at is distinct from old.created_at
     or (new.created_by is distinct from old.created_by and new.created_by is not null) then
    raise exception 'Uma versão do manual não muda; salve uma nova.' using errcode = '22023';
  end if;
  return new;
end
$$;
create trigger wa_launch_manuals_immutable before update or delete on manywolf.wa_launch_manuals
  for each row execute function manywolf.wa_launch_manuals_immutable();

-- e) quem edita: admin do workspace da Wolf (o id no Vault); sem o secret ou com lixo, ninguém
create function manywolf.launch_manual_editor()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_raw text;
begin
  select btrim(s.decrypted_secret) into v_raw from vault.decrypted_secrets s where s.name = 'mw_wolf_workspace_id';
  if v_raw is null or v_raw !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  return coalesce(manywolf.has_role(v_raw::uuid, array['admin']), false);
end
$$;

-- f) salvar uma versão nova (não ativa); devolve {id, version}
create function manywolf.wa_launch_manual_save(p_body text, p_params jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_body text := btrim(coalesce(p_body, ''));
  v_problem text;
  v_version int;
  v_id uuid;
begin
  if not manywolf.launch_manual_editor() then
    raise exception 'Só os admins da Wolf podem editar o manual de disparos.' using errcode = '42501';
  end if;
  if v_body = '' or char_length(v_body) > 30000 then
    raise exception 'O manual precisa ter de 1 a 30.000 caracteres.' using errcode = '22023';
  end if;
  v_problem := manywolf.launch_manual_params_problem(p_params);
  if v_problem is not null then
    raise exception 'Parâmetros do manual inválidos: %.', v_problem using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_launch_manual', 0));
  select coalesce(max(m.version), 0) + 1 into v_version from manywolf.wa_launch_manuals m;
  insert into manywolf.wa_launch_manuals (version, body, params, created_by)
  values (v_version, v_body, p_params, auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'version', v_version);
end
$$;

-- g) ativar uma versão (a ativa de antes deixa de ser); false quando ela já é a ativa
create function manywolf.wa_launch_manual_activate(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not manywolf.launch_manual_editor() then
    raise exception 'Só os admins da Wolf podem editar o manual de disparos.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mw_launch_manual', 0));
  if not exists (select 1 from manywolf.wa_launch_manuals m where m.id = p_id) then
    raise exception 'Versão do manual não encontrada.' using errcode = 'P0002';
  end if;
  if exists (select 1 from manywolf.wa_launch_manuals m where m.id = p_id and m.is_active) then
    return false;
  end if;
  update manywolf.wa_launch_manuals m set is_active = false where m.is_active;
  update manywolf.wa_launch_manuals m set is_active = true, activated_at = now() where m.id = p_id;
  return true;
end
$$;

-- h) as versões, da mais nova para a mais antiga (até 50), com o corpo e os parâmetros
create function manywolf.wa_launch_manuals_list()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not manywolf.launch_manual_editor() then
    raise exception 'Só os admins da Wolf podem editar o manual de disparos.' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x.id, 'version', x.version, 'is_active', x.is_active, 'body', x.body,
      'params', x.params, 'created_at', x.created_at, 'activated_at', x.activated_at) order by x.version desc)
    from (select m.id, m.version, m.is_active, m.body, m.params, m.created_at, m.activated_at
          from manywolf.wa_launch_manuals m order by m.version desc limit 50) x), '[]'::jsonb);
end
$$;

-- i) transcrição: CRLF vira LF e o BOM sai; com marcação de tempo (.vtt ou .srt: alguma linha com -->), saem o
-- cabeçalho WEBVTT, as linhas de tempo, os números das falas, NOTE/STYLE/REGION, as tags <...> e as linhas vazias; texto
-- comum só é aparado. Vazio vira nulo
create function manywolf.launch_transcript_clean(p_text text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text;
begin
  if p_text is null then
    return null;
  end if;
  v := replace(replace(replace(p_text, chr(65279), ''), E'\r\n', E'\n'), E'\r', E'\n');
  if v ~ '-->' then
    select string_agg(btrim(regexp_replace(l, '<[^>]*>', '', 'g')), E'\n' order by n) into v
    from unnest(string_to_array(v, E'\n')) with ordinality as t(l, n)
    where l !~ '-->' and l !~ '^\s*WEBVTT' and l !~ '^\s*[0-9]+\s*$' and l !~ '^\s*(NOTE|STYLE|REGION)\y'
      and btrim(regexp_replace(l, '<[^>]*>', '', 'g')) <> '';
  end if;
  return nullif(btrim(v, E' \n\t'), '');
end
$$;

-- j) o pedido (admin e editor): grava o rascunho wa_launch e o job; nada é gerado aqui
create function manywolf.request_ai_wa_launch(p_workspace_id uuid, p_wa_account_id uuid, p_group_ids uuid[],
  p_briefing text, p_group_created_on date, p_live_at timestamp, p_live_url text, p_tone text,
  p_rotation_id uuid default null, p_transcript text default null, p_pdf_asset_id uuid default null,
  p_media jsonb default null, p_offer_url text default null, p_offer_ends_at timestamp default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_manual uuid;
  v_manual_version int;
  v_tz text;
  v_today date;
  v_text text := btrim(coalesce(p_briefing, ''));
  v_transcript text;
  v_media jsonb := coalesce(p_media, '[]'::jsonb);
  v_out jsonb := '[]'::jsonb;
  v_x jsonb;
  v_asset uuid;
  v_desc text;
  v_type text;
  v_problem text;
  v_rot_acc uuid;
  v_ends timestamp;
  v_a record;
  v_id uuid;
begin
  if p_workspace_id is null or not manywolf.has_role(p_workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Workspace não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(p_workspace_id, array['admin', 'editor']) then
    raise exception 'Seu papel neste workspace não permite gerar rascunho por IA.' using errcode = '42501';
  end if;
  select m.id, m.version into v_manual, v_manual_version from manywolf.wa_launch_manuals m where m.is_active;
  if v_manual is null then
    raise exception 'Cadastre o manual de disparos antes de gerar a campanha.' using errcode = '22023';
  end if;
  -- número, grupos e grupo automático: as regras da B18 e da B19c
  if p_wa_account_id is null or not exists (select 1 from manywolf.wa_accounts a
                                            where a.id = p_wa_account_id and a.workspace_id = p_workspace_id
                                              and a.provider = 'evolution' and a.removed_at is null) then
    raise exception 'Número de WhatsApp não encontrado.' using errcode = 'P0002';
  end if;
  if exists (select 1 from unnest(coalesce(p_group_ids, '{}')) gid
             where gid is null or not exists (select 1 from manywolf.wa_groups g
               where g.id = gid and g.wa_account_id = p_wa_account_id and g.workspace_id = p_workspace_id)) then
    raise exception 'Grupo não encontrado.' using errcode = 'P0002';
  end if;
  if p_rotation_id is not null then
    select r.wa_account_id into v_rot_acc from manywolf.wa_rotations r
    where r.id = p_rotation_id and r.workspace_id = p_workspace_id;
    if not found then
      raise exception 'Grupo automático não encontrado.' using errcode = 'P0002';
    end if;
    if v_rot_acc is distinct from p_wa_account_id then
      raise exception 'O grupo automático precisa ser do mesmo número da campanha.' using errcode = '22023';
    end if;
  end if;
  if coalesce(cardinality(p_group_ids), 0) not between 1 and 50 then
    raise exception 'Escolha de 1 a 50 grupos.' using errcode = '22023';
  end if;
  if (select count(distinct gid) from unnest(p_group_ids) gid) <> cardinality(p_group_ids) then
    raise exception 'Grupo repetido na campanha.' using errcode = '22023';
  end if;
  -- material
  if v_text = '' or char_length(v_text) > 8000 then
    raise exception 'O briefing precisa ter de 1 a 8.000 caracteres.' using errcode = '22023';
  end if;
  if char_length(p_transcript) > 1000000 then
    raise exception 'A transcrição pode ter até 60.000 caracteres.' using errcode = '22023';
  end if;
  v_transcript := manywolf.launch_transcript_clean(p_transcript);
  if char_length(v_transcript) > 60000 then
    raise exception 'A transcrição pode ter até 60.000 caracteres.' using errcode = '22023';
  end if;
  if p_pdf_asset_id is not null then
    select a.kind, a.mime, a.size_bytes, a.uploaded_at into v_a
    from manywolf.flow_assets a where a.id = p_pdf_asset_id and a.workspace_id = p_workspace_id;
    if not found then
      raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
    end if;
    if v_a.uploaded_at is null then
      raise exception 'O arquivo ainda não terminou de enviar.' using errcode = '22023';
    end if;
    if v_a.kind <> 'file' or v_a.mime <> 'application/pdf' then
      raise exception 'O material precisa ser um PDF.' using errcode = '22023';
    end if;
    if v_a.size_bytes > 10000000 then
      raise exception 'O PDF pode ter até 10 MB.' using errcode = '22023';
    end if;
  end if;
  -- mídias já enviadas: imagem, vídeo ou áudio que podem sair no WhatsApp, cada uma com a descrição
  if jsonb_typeof(v_media) <> 'array' then
    raise exception 'Mídias fora do formato.' using errcode = '22023';
  end if;
  if jsonb_array_length(v_media) > 20 then
    raise exception 'Escolha até 20 mídias.' using errcode = '22023';
  end if;
  for v_x in select e from jsonb_array_elements(v_media) e loop
    if jsonb_typeof(v_x) <> 'object' or jsonb_typeof(v_x->'asset_id') <> 'string'
       or jsonb_typeof(v_x->'description') <> 'string'
       or v_x->>'asset_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'Mídias fora do formato.' using errcode = '22023';
    end if;
    v_asset := (v_x->>'asset_id')::uuid;
    v_desc := btrim(v_x->>'description');
    if v_desc = '' or char_length(v_desc) > 200 then
      raise exception 'Cada mídia precisa de uma descrição de 1 a 200 caracteres.' using errcode = '22023';
    end if;
    v_problem := manywolf.wa_group_media_problem(p_workspace_id, v_asset);
    if v_problem = 'missing' then
      raise exception 'Arquivo não encontrado.' using errcode = 'P0002';
    end if;
    if v_problem = 'not_uploaded' then
      raise exception 'O arquivo ainda não terminou de enviar.' using errcode = '22023';
    end if;
    select manywolf.wa_group_media_type(a.kind, a.mime) into v_type
    from manywolf.flow_assets a where a.id = v_asset and a.workspace_id = p_workspace_id;
    if v_problem = 'type' or v_type is null or v_type not in ('image', 'video', 'audio') then
      raise exception 'As mídias precisam ser imagem, vídeo ou áudio.' using errcode = '22023';
    end if;
    if v_problem = 'size' then
      raise exception 'A imagem pode ter até 5 MB; vídeo, áudio e PDF, até 16 MB.' using errcode = '22023';
    end if;
    if exists (select 1 from jsonb_array_elements(v_out) o where o->>'asset_id' = v_asset::text) then
      raise exception 'Mídia repetida.' using errcode = '22023';
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('asset_id', v_asset, 'kind', v_type, 'description', v_desc));
  end loop;
  -- datas no fuso do workspace; o fim da oferta padrão: o dia seguinte ao da live, às 21:00
  select w.timezone into v_tz from manywolf.workspaces w where w.id = p_workspace_id;
  v_today := (now() at time zone v_tz)::date;
  if p_live_at is null or p_live_at::date not between v_today + 1 and v_today + 60 then
    raise exception 'Escolha a live entre amanhã e daqui a 60 dias.' using errcode = '22023';
  end if;
  if p_group_created_on is null or p_group_created_on > p_live_at::date then
    raise exception 'O grupo precisa ser criado até o dia da live.' using errcode = '22023';
  end if;
  v_ends := coalesce(date_trunc('minute', p_offer_ends_at), (p_live_at::date + 1) + time '21:00');
  if v_ends <= p_live_at then
    raise exception 'O fim da oferta precisa ser depois do início da live.' using errcode = '22023';
  end if;
  if v_ends::date - greatest(p_group_created_on, v_today) + 1 > 30 then
    raise exception 'Do início da campanha ao fim da oferta, o período pode ter até 30 dias.' using errcode = '22023';
  end if;
  -- links
  if p_live_url is null or char_length(p_live_url) > 2048 or p_live_url !~* '^https://[^[:space:]/?#]+'
     or p_live_url ~ '[[:space:][:cntrl:]]' then
    raise exception 'O link da live precisa começar com https:// e ter até 2048 caracteres.' using errcode = '22023';
  end if;
  if p_offer_url is not null and (char_length(p_offer_url) > 2048 or p_offer_url !~* '^https://[^[:space:]/?#]+'
                                  or p_offer_url ~ '[[:space:][:cntrl:]]') then
    raise exception 'O link da oferta precisa começar com https:// e ter até 2048 caracteres.' using errcode = '22023';
  end if;
  if p_tone is null or p_tone not in ('direto', 'animado', 'formal') then
    raise exception 'Escolha o tom: direto, animado ou formal.' using errcode = '22023';
  end if;
  -- B18: 10 por hora e 30 por dia por workspace, somando todos os rascunhos por IA
  perform manywolf.ai_draft_quota_check(p_workspace_id);

  insert into manywolf.ai_flow_drafts (workspace_id, source_type, source_text, input, created_by)
  values (p_workspace_id, 'wa_launch', v_text, jsonb_build_object('wa_account_id', p_wa_account_id,
    'group_ids', to_jsonb(p_group_ids), 'rotation_id', p_rotation_id, 'transcript', v_transcript,
    'pdf_asset_id', p_pdf_asset_id, 'media', v_out, 'group_created_on', to_char(p_group_created_on, 'YYYY-MM-DD'),
    'live_at', to_char(p_live_at, 'YYYY-MM-DD"T"HH24:MI'), 'live_url', p_live_url, 'offer_url', p_offer_url,
    'offer_ends_at', to_char(v_ends, 'YYYY-MM-DD"T"HH24:MI'), 'tone', p_tone, 'timezone', v_tz,
    'manual_id', v_manual, 'manual_version', v_manual_version), auth.uid())
  returning id into v_id;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key)
  values (p_workspace_id, 'ai_flow_draft', jsonb_build_object('draft_id', v_id), 'ai_flow_draft:' || v_id);
  return v_id;
end
$$;

-- k) próxima etapa (só service_role): o job dono volta para a fila na hora, sem gastar tentativa
create function manywolf.ai_flow_draft_next_stage(p_draft_id uuid, p_job_id bigint, p_claim_token uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_status text;
begin
  perform 1 from manywolf.jobs j
  where j.id = p_job_id and j.kind = 'ai_flow_draft' and j.dedupe_key = 'ai_flow_draft:' || p_draft_id::text
    and j.status = 'running' and j.claim_token = p_claim_token
  for update of j;
  if not found then
    raise exception 'O job não é o dono deste rascunho.' using errcode = '42501';
  end if;
  select d.source_type, d.status into v_source, v_status from manywolf.ai_flow_drafts d where d.id = p_draft_id for update;
  if not found then
    raise exception 'Rascunho não encontrado.' using errcode = 'P0002';
  end if;
  if v_source <> 'wa_launch' then
    raise exception 'Este rascunho não tem etapas.' using errcode = '22023';
  end if;
  if v_status <> 'running' then
    raise exception 'O rascunho não está em geração.' using errcode = '22023';
  end if;
  update manywolf.jobs j
  set status = 'pending', attempts = greatest(j.attempts - 1, 0), next_run_at = now(), locked_at = null,
      claim_token = null, last_error = null, updated_at = now()
  where j.id = p_job_id;
  return 'fila';
end
$$;

-- l) privilégios: o pedido e o manual, authenticated; a próxima etapa, só service_role; as internas, ninguém de fora
revoke execute on function manywolf.launch_manual_params_problem(jsonb), manywolf.wa_launch_manuals_immutable(),
  manywolf.launch_manual_editor(), manywolf.launch_transcript_clean(text),
  manywolf.ai_flow_draft_next_stage(uuid, bigint, uuid) from public, anon, authenticated;
grant execute on function manywolf.ai_flow_draft_next_stage(uuid, bigint, uuid) to service_role;
revoke execute on function manywolf.wa_launch_manual_save(text, jsonb), manywolf.wa_launch_manual_activate(uuid),
  manywolf.wa_launch_manuals_list(),
  manywolf.request_ai_wa_launch(uuid, uuid, uuid[], text, date, timestamp, text, text, uuid, text, uuid, jsonb, text,
    timestamp) from public, anon;
grant execute on function manywolf.wa_launch_manual_save(text, jsonb), manywolf.wa_launch_manual_activate(uuid),
  manywolf.wa_launch_manuals_list(),
  manywolf.request_ai_wa_launch(uuid, uuid, uuid[], text, date, timestamp, text, text, uuid, text, uuid, jsonb, text,
    timestamp) to authenticated;

commit;
