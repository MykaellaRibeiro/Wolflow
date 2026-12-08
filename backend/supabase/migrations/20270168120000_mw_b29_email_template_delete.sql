begin;

-- B29 (ok do tech lead e da dona, 14/11): apagar modelo de e-mail. A email_template_archive (B5.3b) já arquiva
-- (deleted_at; o modelo some da email_templates_list, que é a lista e a escolha da campanha nova, e do
-- email_template_get), mas o front não tinha o botão. Agora:
-- - modelo em campanha que ainda vai ser enviada (scheduled, sending ou paused) não sai: 22023 "Este modelo está na
--   campanha '<nome>', que ainda vai ser enviada. Troque o modelo dela antes de apagar." (a 1ª pelo agendamento);
--   rascunho, enviada, cancelada e com falha não seguram o modelo;
-- - email_campaign_content(p_id): o conteúdo enviado de uma campanha (assunto, pré-cabeçalho e HTML do snapshot do
--   agendamento), para todo membro; sem envio (sem snapshot), de outro workspace ou de quem não é membro: P0002. A
--   campanha enviada continua mostrando o que saiu mesmo com o modelo apagado (o front lia o HTML pela lista de modelos).
-- email_template_archive: create or replace com o corpo de hoje (md5 com CRLF trocado por LF) e só o trecho "B29";
-- mesma assinatura, atributos e grants.

-- a) guarda: a B29 já no banco recusa; a email_template_archive numa versão, com o md5 (LF) de hoje
do $$
begin
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_template_archive' and p.prosrc like '%B29:%') then
    raise exception 'A B29 já está no banco; nada foi aplicado.';
  end if;
  if (select count(*) from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname = 'email_template_archive') <> 1
     or not exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'email_template_archive'
                      and md5(replace(p.prosrc, E'\r\n', E'\n')) = '8f0c7976ae8c15d6c069130b5eda513d') then
    raise exception 'email_template_archive diferente do esperado; nada foi aplicado.';
  end if;
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_campaign_content') then
    raise exception 'manywolf.email_campaign_content já existe; nada foi aplicado.';
  end if;
end
$$;

-- b) arquivar: true arquivou, false já estava; revisão + 1 (um salvar com a revisão de antes vira conflict)
create or replace function manywolf.email_template_archive(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row manywolf.email_templates;
  v_campaign text;
begin
  select * into v_row from manywolf.email_templates t where t.id = p_id for update;
  if not found or not manywolf.has_role(v_row.workspace_id, array['admin', 'editor', 'agent', 'viewer']) then
    raise exception 'Modelo não encontrado.' using errcode = 'P0002';
  end if;
  if not manywolf.has_role(v_row.workspace_id, array['admin', 'editor']) then
    raise exception 'Só admin e editor podem arquivar modelos de e-mail.' using errcode = '42501';
  end if;
  if v_row.deleted_at is not null then
    return false;
  end if;
  -- B29: o modelo de uma campanha que ainda vai ser enviada não sai
  select c.name into v_campaign
  from manywolf.email_campaigns c
  where c.workspace_id = v_row.workspace_id and c.template_id = v_row.id and c.status in ('scheduled', 'sending', 'paused')
  order by c.scheduled_at, c.id
  limit 1;
  if v_campaign is not null then
    raise exception 'Este modelo está na campanha ''%'', que ainda vai ser enviada. Troque o modelo dela antes de apagar.',
      v_campaign using errcode = '22023';
  end if;
  update manywolf.email_templates t
  set deleted_at = now(), revision = t.revision + 1, updated_by = auth.uid(), updated_at = now()
  where t.id = v_row.id and t.workspace_id = v_row.workspace_id;
  return true;
end
$$;

-- c) o conteúdo enviado de uma campanha (snapshot do agendamento), para todo membro
create function manywolf.email_campaign_content(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  -- B29: a campanha enviada continua legível com o modelo apagado
  select jsonb_build_object('subject', s.subject, 'preheader', s.preheader, 'html', s.html) into v_out
  from manywolf.email_campaigns c
  join manywolf.email_campaign_snapshots s on s.campaign_id = c.id and s.workspace_id = c.workspace_id
  where c.id = p_id and manywolf.has_role(c.workspace_id, array['admin', 'editor', 'agent', 'viewer']);
  if v_out is null then
    raise exception 'Campanha não encontrada.' using errcode = 'P0002';
  end if;
  return v_out;
end
$$;

revoke all on function manywolf.email_campaign_content(uuid) from public, anon, authenticated, service_role;
grant execute on function manywolf.email_campaign_content(uuid) to authenticated;

commit;
