-- Tags e jobs com falha (B1.11): criar, renomear e apagar tag por papel, nome repetido exato e com outra caixa, outro
-- workspace, aplicar e remover sem efeito na repetição, apagar tirando as associações e mantendo o contato, tag em uso
-- por fluxo recusada; lista de jobs com falha só do workspace, com as colunas exatas e sem texto cru; reprocessamento
-- da mesma linha com uma tentativa, repetição sem efeito e recusas de envio, conta desconectada e kind desconhecido.
-- B1.11b: classe de espaço do envio manual no nome (create e rename), só referência real do grafo bloqueia apagar,
-- texto cauteloso para kind que envia à Meta, regra única de erro (P0002 antes de 42501 antes da validação) na
-- matriz das 7 RPCs, admin cria e remove, editor apaga, job running com claim_token sem efeito.
-- O usuário é um que já existe em auth.users; o papel dele em w1 muda entre as chamadas. As chamadas rodam como
-- authenticated; as conferências, como postgres. Não chama claim_jobs (pegaria job real). Termina em rollback.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid; v_w2 uuid;
  v_acc uuid; v_acc_off uuid; v_accb uuid;
  v_k1 uuid; v_k2 uuid; v_k3 uuid; v_kb uuid;
  v_t1 uuid; v_t2 uuid; v_t50 uuid; v_t3 uuid; v_t4 uuid; v_t5 uuid; v_t6 uuid; v_tb uuid;
  v_f uuid; v_v uuid; v_tr uuid;
  v_ja bigint; v_jb bigint; v_jc bigint; v_jd bigint; v_je bigint; v_jf bigint; v_jg bigint; v_jh bigint;
  v_ji bigint; v_jj bigint; v_jk bigint;
  v_e jsonb := '{}'::jsonb;
  v_b jsonb := '{}'::jsonb;
  v_name1 text; v_name2 text;
  v_seen jsonb := '{}'::jsonb;
  v_ren1 uuid; v_ren2 uuid; v_ren3 uuid; v_del1 uuid; v_del6 uuid;
  v_t1_before int;
  v_list jsonb; v_list2 jsonb;
  v_ra jsonb; v_ra2 jsonb; v_rb jsonb; v_rg jsonb;
  v_ja_after jsonb;
  v_jobs_before int;
  v_token uuid;
  v_fin text;
  v_n int;
  v_perm_create text := '42501 Sem permissão para criar tag neste workspace.';
  v_role_tag text := '42501 Seu papel neste workspace não permite editar tags.';
  v_tag_nf text := 'P0002 Tag não encontrada.';
  v_dup text := '23505 Já existe uma tag com esse nome.';
  v_bad_name text := '22023 O nome da tag precisa ter de 1 a 50 caracteres.';
  v_contact_nf text := 'P0002 Contato não encontrado.';
  v_role_mark text := '42501 Seu papel neste workspace não permite marcar contatos.';
  v_jobs_perm text := '42501 Sem permissão para ver as tarefas deste workspace.';
  v_job_nf text := 'P0002 Tarefa não encontrada.';
  v_send text := '22023 Esta tarefa envia mensagem ao contato e não é reprocessada: a mensagem pode ter chegado. '
    || 'Confira a conversa e, se precisar, envie de novo.';
  v_used text := '22023 Esta tag é usada no fluxo "%s". Tire a tag do fluxo antes de apagar.';
  -- B1.11b
  v_ws_nf text := 'P0002 Workspace não encontrado.';
  v_retry_role text := '42501 Seu papel neste workspace não permite reprocessar tarefas.';
  v_cautious text := 'Não confirmamos o envio. Confira a conversa no Instagram antes de reenviar.';
  v_ws text;
  v_t7 uuid; v_t8 uuid; v_ta uuid; v_te uuid;
  v_ren4 uuid; v_dele uuid; v_del7 uuid;
  v_jr bigint;
  v_jr_before jsonb;
  v_rr jsonb;
  v_graph jsonb;
begin
  -- a classe de espaço do envio manual (20260930130000_mw_b3_3b_manual_send_fixes.sql:48), caractere a caractere
  v_ws := chr(9) || chr(10) || chr(11) || chr(12) || chr(13) || ' ' || chr(160) || chr(5760)
    || (select string_agg(chr(c), '' order by c) from generate_series(8192, 8202) c)
    || chr(8232) || chr(8233) || chr(8239) || chr(8287) || chr(12288) || chr(65279);
  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;

  -- montagem, como postgres e antes do jwt: w1 com o usuário editor, w2 sem ele
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'editor');
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w1, v_tag || '_ig1') returning id into v_acc;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id, status) values (v_w1, v_tag || '_ig2', 'disconnected')
  returning id into v_acc_off;
  insert into manywolf.ig_accounts (workspace_id, ig_user_id) values (v_w2, v_tag || '_igb') returning id into v_accb;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || 'k1') returning id into v_k1;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || 'k2') returning id into v_k2;
  insert into manywolf.contacts (workspace_id, username) values (v_w1, v_tag || 'k3') returning id into v_k3;
  insert into manywolf.contacts (workspace_id, username) values (v_w2, v_tag || 'kb') returning id into v_kb;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'usada no rascunho') returning id into v_t3;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'usada na versão ativa') returning id into v_t4;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'usada em run vivo') returning id into v_t5;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'só em fluxo arquivado') returning id into v_t6;
  insert into manywolf.tags (workspace_id, name) values (v_w2, 'de w2') returning id into v_tb;

  -- t3 no rascunho (em maiúsculas) de fluxo em rascunho
  insert into manywolf.flows (workspace_id, name, draft_graph)
  values (v_w1, 'Fluxo rascunho', jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('id', 'a1',
    'type', 'action', 'data', jsonb_build_object('kind', 'add_tag', 'tag_id', upper(v_t3::text))))))
  returning id into v_f;
  -- t4 na condição da versão ativa de fluxo ativo
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'Fluxo ativo', 'active') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('id', 'c1',
    'type', 'condition', 'data', jsonb_build_object('rules', jsonb_build_array(jsonb_build_object('field', 'tag',
    'op', 'has', 'value', v_t4)))))))
  returning id into v_v;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  -- t5 na versão de um run esperando resposta, com o fluxo já arquivado
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'Fluxo arquivado com run', 'active')
  returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('id', 'a1',
    'type', 'action', 'data', jsonb_build_object('kind', 'remove_tag', 'tag_id', v_t5)))))
  returning id into v_v;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc) returning id into v_tr;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
    current_node_id)
  values (v_w1, v_v, v_tr, v_k3, v_tag || '_run_vivo', 'waiting_input', 'a1');
  update manywolf.flows set status = 'archived', archived_at = now() where id = v_f;
  -- t6 no rascunho e na versão de fluxo arquivado, só com run concluído: pode apagar
  insert into manywolf.flows (workspace_id, name, status, draft_graph)
  values (v_w1, 'Fluxo arquivado', 'active', jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object(
    'id', 'a1', 'type', 'action', 'data', jsonb_build_object('kind', 'add_tag', 'tag_id', v_t6)))))
  returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('id', 'a1',
    'type', 'action', 'data', jsonb_build_object('kind', 'add_tag', 'tag_id', v_t6)))))
  returning id into v_v;
  insert into manywolf.flow_triggers (workspace_id, flow_id, flow_version_id, kind, ig_account_id)
  values (v_w1, v_f, v_v, 'ig_comment', v_acc) returning id into v_tr;
  insert into manywolf.flow_runs (workspace_id, flow_version_id, trigger_id, contact_id, source_ref, status,
    current_node_id, finished_at)
  values (v_w1, v_v, v_tr, v_k3, v_tag || '_run_fim', 'completed', 'a1', now());
  update manywolf.flows set status = 'archived', archived_at = now() where id = v_f;

  -- jobs: payload e last_error com SEGREDO e v_tag, que nunca podem sair na lista
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'ig_token_refresh', jsonb_build_object('ig_account_id', v_acc, 'x', 'SEGREDO'), v_tag || '_ja', 'dead',
    5, 'a Meta recusou a renovação (HTTP 400, código 190)')
  returning id into v_ja;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'ig_media_sync', jsonb_build_object('ig_account_id', v_acc), v_tag || '_jb', 'failed', 2,
    'falha de rede: TypeError')
  returning id into v_jb;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'ig_token_refresh', jsonb_build_object('ig_account_id', v_acc_off), v_tag || '_jc', 'dead', 5,
    'tentativas esgotadas: worker não finalizou')
  returning id into v_jc;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'run_flow', jsonb_build_object('run_id', gen_random_uuid()), v_tag || '_jd', 'dead', 5,
    'SEGREDO texto da mensagem ' || v_tag)
  returning id into v_jd;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'send_manual_message', jsonb_build_object('message_id', gen_random_uuid()), v_tag || '_je', 'dead', 5,
    'SEGREDO token ' || v_tag)
  returning id into v_je;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts)
  values (v_w1, 'ig_media_sync', jsonb_build_object('ig_account_id', v_acc), v_tag || '_jf', 'done', 1)
  returning id into v_jf;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status)
  values (v_w1, 'ig_token_refresh', jsonb_build_object('ig_account_id', v_acc), v_tag || '_jg', 'pending')
  returning id into v_jg;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w2, 'ig_token_refresh', jsonb_build_object('ig_account_id', v_accb), v_tag || '_jh', 'dead', 5, 'x')
  returning id into v_jh;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (null, 'process_event', jsonb_build_object('webhook_event_id', 1), v_tag || '_ji', 'dead', 5, 'x')
  returning id into v_ji;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'mwteste_kind', jsonb_build_object('ig_account_id', v_acc), v_tag || '_jj', 'dead', 5,
    'SEGREDO ' || v_tag)
  returning id into v_jj;
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, last_error)
  values (v_w1, 'ig_media_sync', jsonb_build_object('ig_account_id', v_acc), v_tag || '_jk', 'dead', 5,
    'a Meta recusou a leitura dos posts (HTTP 500, código nenhum)')
  returning id into v_jk;
  -- job em execução, com o claim de um worker
  insert into manywolf.jobs (workspace_id, kind, payload, dedupe_key, status, attempts, locked_at, claim_token)
  values (v_w1, 'ig_token_refresh', jsonb_build_object('ig_account_id', v_acc), v_tag || '_jr', 'running', 1, now(),
    gen_random_uuid())
  returning id into v_jr;

  -- 1. editor: cria, renomeia e recusas de nome, outro workspace e marcação
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;
  v_t1 := manywolf.create_tag(v_w1, 'VIP');
  v_t2 := manywolf.create_tag(v_w1, '  Lead quente  ');
  v_t50 := manywolf.create_tag(v_w1, repeat('b', 50));
  select t.name into v_name2 from manywolf.tags t where t.id = v_t2;
  begin perform manywolf.create_tag(v_w1, 'VIP'); v_e := v_e || '{"dup_exato": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dup_exato', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w1, ' vip '); v_e := v_e || '{"dup_caixa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('dup_caixa', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w1, '   '); v_e := v_e || '{"vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('vazio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w1, null); v_e := v_e || '{"nulo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('nulo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w1, repeat('a', 51)); v_e := v_e || '{"longo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('longo', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w2, 'X'); v_e := v_e || '{"cria_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_tb, 'X'); v_e := v_e || '{"renomeia_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_tb); v_e := v_e || '{"apaga_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(gen_random_uuid(), 'X'); v_e := v_e || '{"renomeia_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_t2, 'vip'); v_e := v_e || '{"renomeia_dup": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_dup', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_t2, ''); v_e := v_e || '{"renomeia_vazio": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_vazio', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(v_k1, v_t1); v_e := v_e || '{"editor_marca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('editor_marca', sqlstate || ' ' || sqlerrm); end;
  -- B1.11b: só espaço da classe recusado; espaço invisível nas pontas ou no meio não cria duplicata visual
  begin perform manywolf.create_tag(v_w1, v_ws); v_e := v_e || '{"cria_so_espaco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_so_espaco', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w1, chr(160) || 'VIP' || chr(9)); v_e := v_e || '{"cria_dup_invisivel": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_dup_invisivel', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_t2, v_ws); v_e := v_e || '{"renomeia_so_espaco": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_so_espaco', sqlstate || ' ' || sqlerrm); end;
  begin
    perform manywolf.rename_tag(v_t50, chr(12288) || 'Lead' || chr(160) || chr(10) || 'quente' || chr(65279));
    v_e := v_e || '{"renomeia_dup_invisivel": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_dup_invisivel', sqlstate || ' ' || sqlerrm); end;
  v_ren4 := manywolf.rename_tag(v_t50, v_ws || 'Morno' || v_ws);
  v_ren1 := manywolf.rename_tag(v_t1, 'VIP ouro');
  -- só a caixa muda na mesma tag: não é repetido
  v_ren2 := manywolf.rename_tag(v_t1, 'vip OURO');
  select t.name into v_name1 from manywolf.tags t where t.id = v_t1;
  reset role;

  -- B1.11b: workspace de que o usuário não é membro → P0002 (antes, 42501)
  if v_e is distinct from jsonb_build_object('dup_exato', v_dup, 'dup_caixa', v_dup, 'vazio', v_bad_name,
       'nulo', v_bad_name, 'longo', v_bad_name, 'cria_w2', v_ws_nf, 'renomeia_w2', v_tag_nf, 'apaga_w2', v_tag_nf,
       'renomeia_inexistente', v_tag_nf, 'renomeia_dup', v_dup, 'renomeia_vazio', v_bad_name,
       'editor_marca', v_role_mark, 'cria_so_espaco', v_bad_name, 'cria_dup_invisivel', v_dup,
       'renomeia_so_espaco', v_bad_name, 'renomeia_dup_invisivel', v_dup) then
    raise exception 'FALHOU 1: recusas do editor %', v_e;
  end if;
  if v_t1 is null or v_t2 is null or v_t50 is null or v_name2 is distinct from 'Lead quente'
     or v_ren1 is distinct from v_t1 or v_ren2 is distinct from v_t1 or v_name1 is distinct from 'vip OURO'
     or v_ren4 is distinct from v_t50 or (select t.name from manywolf.tags t where t.id = v_t50) is distinct from 'Morno'
     or (select t.name from manywolf.tags t where t.id = v_t2) is distinct from 'Lead quente'
     or (select count(*) from manywolf.tags t where t.workspace_id = v_w1) <> 7
     or (select count(*) from manywolf.tags t where t.workspace_id = v_w2) <> 1
     or (select t.name from manywolf.tags t where t.id = v_tb) is distinct from 'de w2' then
    raise exception 'FALHOU 1: tags do editor';
  end if;
  -- t1 também no rascunho de um fluxo de w2: não bloqueia apagar em w1
  insert into manywolf.flows (workspace_id, name, draft_graph)
  values (v_w2, 'Fluxo de outro workspace', jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('id',
    'a1', 'type', 'action', 'data', jsonb_build_object('kind', 'add_tag', 'tag_id', v_t1)))));

  -- 2. agent: marca e desmarca com repetição sem efeito; não cria, não renomeia, não apaga
  v_e := '{}'::jsonb;
  update manywolf.memberships m set role = 'agent' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_b := v_b || jsonb_build_object('add_k1_t1', manywolf.add_contact_tag(v_k1, v_t1));
  v_b := v_b || jsonb_build_object('add_k1_t1_de_novo', manywolf.add_contact_tag(v_k1, v_t1));
  v_b := v_b || jsonb_build_object('add_k2_t1', manywolf.add_contact_tag(v_k2, v_t1));
  v_b := v_b || jsonb_build_object('add_k1_t2', manywolf.add_contact_tag(v_k1, v_t2));
  v_b := v_b || jsonb_build_object('remove_k1_t2', manywolf.remove_contact_tag(v_k1, v_t2));
  v_b := v_b || jsonb_build_object('remove_k1_t2_de_novo', manywolf.remove_contact_tag(v_k1, v_t2));
  -- B1.11b: false só quando o contato não tinha a tag; tag de outro workspace é P0002 (antes, false)
  v_b := v_b || jsonb_build_object('remove_k2_t2_sem_tag', manywolf.remove_contact_tag(v_k2, v_t2));
  begin perform manywolf.remove_contact_tag(v_k1, v_tb); v_e := v_e || '{"desmarca_tag_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca_tag_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.remove_contact_tag(v_k1, gen_random_uuid()); v_e := v_e || '{"desmarca_tag_inexistente": "ok"}';
  exception when others then
    v_e := v_e || jsonb_build_object('desmarca_tag_inexistente', sqlstate || ' ' || sqlerrm);
  end;
  begin perform manywolf.add_contact_tag(v_kb, v_t1); v_e := v_e || '{"marca_contato_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca_contato_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(v_k1, v_tb); v_e := v_e || '{"marca_tag_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca_tag_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(gen_random_uuid(), v_t1); v_e := v_e || '{"marca_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca_inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.remove_contact_tag(v_kb, v_t1); v_e := v_e || '{"desmarca_contato_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca_contato_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(v_w1, 'Y'); v_e := v_e || '{"agent_cria": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent_cria', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_t1, 'Y'); v_e := v_e || '{"agent_renomeia": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent_renomeia', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_t50); v_e := v_e || '{"agent_apaga": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent_apaga', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.list_failed_jobs(v_w1); v_e := v_e || '{"agent_lista_jobs": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent_lista_jobs', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_ja); v_e := v_e || '{"agent_reprocessa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('agent_reprocessa', sqlstate || ' ' || sqlerrm); end;
  -- lista de tags pela RLS existente: as de w1, nenhuma de w2
  v_seen := v_seen || jsonb_build_object('agent_w1', (select count(*) from manywolf.tags t where t.workspace_id = v_w1),
    'agent_w2', (select count(*) from manywolf.tags t where t.workspace_id = v_w2));
  reset role;

  if v_b is distinct from '{"add_k1_t1": true, "add_k1_t1_de_novo": false, "add_k2_t1": true, "add_k1_t2": true,
       "remove_k1_t2": true, "remove_k1_t2_de_novo": false, "remove_k2_t2_sem_tag": false}'::jsonb then
    raise exception 'FALHOU 2: aplicar e remover %', v_b;
  end if;
  -- B1.11b: membro sem papel de admin no reprocessar → 42501 (antes, P0002)
  if v_e is distinct from jsonb_build_object('marca_contato_w2', v_contact_nf, 'marca_tag_w2', v_tag_nf,
       'marca_inexistente', v_contact_nf, 'desmarca_contato_w2', v_contact_nf, 'agent_cria', v_perm_create,
       'agent_renomeia', v_role_tag, 'agent_apaga', v_role_tag, 'agent_lista_jobs', v_jobs_perm,
       'agent_reprocessa', v_retry_role, 'desmarca_tag_w2', v_tag_nf, 'desmarca_tag_inexistente', v_tag_nf) then
    raise exception 'FALHOU 2: recusas do agent %', v_e;
  end if;
  if (select count(*) from manywolf.contact_tags ct where ct.workspace_id = v_w1) <> 2
     or (select count(*) from manywolf.contact_tags ct
         where ct.workspace_id = v_w1 and ct.tag_id = v_t1 and ct.contact_id in (v_k1, v_k2)) <> 2
     or (select count(*) from manywolf.contact_tags ct where ct.workspace_id = v_w2 or ct.tag_id = v_tb) <> 0
     or (select count(*) from manywolf.tags t where t.workspace_id = v_w1) <> 7 then
    raise exception 'FALHOU 2: associações ou tags depois do agent';
  end if;
  -- sem associação duplicada e o contato com a tag no workspace certo
  if (select count(*) from manywolf.contact_tags ct where ct.contact_id = v_k1 and ct.tag_id = v_t1) <> 1 then
    raise exception 'FALHOU 2: associação repetida';
  end if;

  -- 3. viewer: lê tags, não mexe em nada
  v_e := '{}'::jsonb;
  update manywolf.memberships m set role = 'viewer' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.create_tag(v_w1, 'Z'); v_e := v_e || '{"cria": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_t1, 'Z'); v_e := v_e || '{"renomeia": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_t50); v_e := v_e || '{"apaga": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(v_k2, v_t2); v_e := v_e || '{"marca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.remove_contact_tag(v_k1, v_t1); v_e := v_e || '{"desmarca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.list_failed_jobs(v_w1); v_e := v_e || '{"lista_jobs": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_jobs', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_ja); v_e := v_e || '{"reprocessa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa', sqlstate || ' ' || sqlerrm); end;
  -- B1.11b, matriz: o mesmo membro sem papel com objeto de outro workspace ou inexistente recebe P0002, não 42501
  begin perform manywolf.create_tag(v_w2, 'Z'); v_e := v_e || '{"cria_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.create_tag(gen_random_uuid(), 'Z'); v_e := v_e || '{"cria_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria_inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_tb, 'Z'); v_e := v_e || '{"renomeia_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_tb); v_e := v_e || '{"apaga_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(gen_random_uuid()); v_e := v_e || '{"apaga_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(v_kb, v_t2); v_e := v_e || '{"marca_contato_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca_contato_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(v_k1, v_tb); v_e := v_e || '{"marca_tag_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca_tag_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.remove_contact_tag(v_kb, v_t2); v_e := v_e || '{"desmarca_contato_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca_contato_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.remove_contact_tag(v_k1, v_tb); v_e := v_e || '{"desmarca_tag_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca_tag_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.list_failed_jobs(v_w2); v_e := v_e || '{"lista_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_jh); v_e := v_e || '{"reprocessa_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_ji); v_e := v_e || '{"reprocessa_sem_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_sem_workspace', sqlstate || ' ' || sqlerrm); end;
  v_seen := v_seen || jsonb_build_object('viewer_w1', (select count(*) from manywolf.tags t where t.workspace_id = v_w1),
    'viewer_contact_tags', (select count(*) from manywolf.contact_tags ct where ct.workspace_id = v_w1));
  reset role;

  -- B1.11b: reprocessar como membro sem papel → 42501 (antes, P0002)
  if v_e is distinct from jsonb_build_object('cria', v_perm_create, 'renomeia', v_role_tag, 'apaga', v_role_tag,
       'marca', v_role_mark, 'desmarca', v_role_mark, 'lista_jobs', v_jobs_perm, 'reprocessa', v_retry_role,
       'cria_w2', v_ws_nf, 'cria_inexistente', v_ws_nf, 'renomeia_w2', v_tag_nf, 'apaga_w2', v_tag_nf,
       'apaga_inexistente', v_tag_nf, 'marca_contato_w2', v_contact_nf, 'marca_tag_w2', v_tag_nf,
       'desmarca_contato_w2', v_contact_nf, 'desmarca_tag_w2', v_tag_nf, 'lista_w2', v_ws_nf, 'reprocessa_w2', v_job_nf,
       'reprocessa_sem_workspace', v_job_nf) then
    raise exception 'FALHOU 3: recusas do viewer %', v_e;
  end if;

  -- 4. editor não vê jobs
  v_e := '{}'::jsonb;
  update manywolf.memberships m set role = 'editor' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  begin perform manywolf.list_failed_jobs(v_w1); v_e := v_e || '{"lista_jobs": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_jobs', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_ja); v_e := v_e || '{"reprocessa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa', sqlstate || ' ' || sqlerrm); end;
  -- B1.11b: editor apaga tag livre e não desmarca contato
  v_te := manywolf.create_tag(v_w1, 'Editor apaga');
  v_dele := manywolf.delete_tag(v_te);
  begin perform manywolf.remove_contact_tag(v_k1, v_t1); v_e := v_e || '{"desmarca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca', sqlstate || ' ' || sqlerrm); end;
  reset role;
  -- B1.11b: reprocessar como membro sem papel → 42501 (antes, P0002)
  if v_e is distinct from jsonb_build_object('lista_jobs', v_jobs_perm, 'reprocessa', v_retry_role,
       'desmarca', v_role_mark) then
    raise exception 'FALHOU 4: jobs para o editor %', v_e;
  end if;
  if v_te is null or v_dele is distinct from v_te or exists (select 1 from manywolf.tags t where t.id = v_te)
     or (select count(*) from manywolf.contact_tags ct where ct.contact_id = v_k1 and ct.tag_id = v_t1) <> 1 then
    raise exception 'FALHOU 4: editor apagando tag';
  end if;

  -- 5. admin: marca, renomeia, apaga tag em uso (recusa) e livre; lista e reprocessa jobs
  v_e := '{}'::jsonb;
  select count(*) into v_t1_before from manywolf.contact_tags ct where ct.tag_id = v_t1;
  select count(*) into v_jobs_before from manywolf.jobs j where j.workspace_id = v_w1;
  select to_jsonb(j) into v_jr_before from manywolf.jobs j where j.id = v_jr;
  -- B1.11b: t7 só em campos que não são referência de tag (id de nó, texto, set_field com tag_id, notify, regra de
  -- outro field), no rascunho e na versão ativa de fluxo ativo: pode apagar. t8 em maiúsculas com espaço numa regra
  -- de tag da versão ativa de fluxo pausado: bloqueia. Rascunhos fora do formato não quebram a busca
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'uuid solto') returning id into v_t7;
  insert into manywolf.tags (workspace_id, name) values (v_w1, 'regra em maiúsculas') returning id into v_t8;
  v_graph := jsonb_build_object('nodes', jsonb_build_array(
    jsonb_build_object('id', v_t7, 'type', 'send_message', 'data', jsonb_build_object('text', 'código ' || v_t7)),
    jsonb_build_object('id', 'a1', 'type', 'action', 'data', jsonb_build_object('kind', 'set_field', 'field_key', 'x',
      'tag_id', v_t7, 'value', v_t7)),
    jsonb_build_object('id', 'a2', 'type', 'action', 'data', jsonb_build_object('kind', 'notify', 'message', v_t7)),
    jsonb_build_object('id', 'c1', 'type', 'condition', 'data', jsonb_build_object('rules', jsonb_build_array(
      jsonb_build_object('field', 'nome', 'op', 'has', 'value', v_t7))))));
  insert into manywolf.flows (workspace_id, name, status, draft_graph)
  values (v_w1, 'Fluxo com uuid solto', 'active', v_graph) returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph) values (v_w1, v_f, 1, v_graph)
  returning id into v_v;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  insert into manywolf.flows (workspace_id, name, status) values (v_w1, 'Fluxo pausado', 'paused') returning id into v_f;
  insert into manywolf.flow_versions (workspace_id, flow_id, version, graph)
  values (v_w1, v_f, 1, jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('id', 'c1',
    'type', 'condition', 'data', jsonb_build_object('rules', jsonb_build_array(jsonb_build_object('field', 'tag',
    'op', 'not_has', 'value', ' ' || upper(v_t8::text) || ' ')))))))
  returning id into v_v;
  update manywolf.flows set active_version_id = v_v where id = v_f;
  insert into manywolf.flows (workspace_id, name, draft_graph)
  values (v_w1, 'Fluxo malformado 1', '{"nodes": "texto"}'::jsonb),
    (v_w1, 'Fluxo malformado 2', jsonb_build_object('nodes', jsonb_build_array(1, 'a', jsonb_build_array(v_t8),
      jsonb_build_object('type', 'condition', 'data', jsonb_build_object('rules', v_t8)),
      jsonb_build_object('type', 'condition', 'data', jsonb_build_object('rules', jsonb_build_array(v_t8, 2))),
      jsonb_build_object('type', 'action', 'data', jsonb_build_array(v_t8)))));
  update manywolf.memberships m set role = 'admin' where m.workspace_id = v_w1 and m.user_id = v_user;
  set local role authenticated;
  v_b := jsonb_build_object('admin_add_k1_t2', manywolf.add_contact_tag(v_k1, v_t2));
  -- B1.11b: admin cria (nome com a classe de espaço nas pontas e no meio) e remove tag de contato
  v_ta := manywolf.create_tag(v_w1, v_ws || 'Criada' || chr(9) || chr(160) || 'pelo' || chr(8233) || 'admin' || v_ws);
  v_b := v_b || jsonb_build_object('admin_add_k2_t2', manywolf.add_contact_tag(v_k2, v_t2));
  v_b := v_b || jsonb_build_object('admin_remove_k2_t2', manywolf.remove_contact_tag(v_k2, v_t2));
  v_del7 := manywolf.delete_tag(v_t7);
  begin perform manywolf.delete_tag(v_t8); v_e := v_e || '{"apaga_referencia_maiuscula": "ok"}';
  exception when others then
    v_e := v_e || jsonb_build_object('apaga_referencia_maiuscula', sqlstate || ' ' || sqlerrm);
  end;
  -- B1.11b: job em execução com claim_token: sem efeito
  v_rr := manywolf.retry_job(v_jr);
  v_ren3 := manywolf.rename_tag(v_t2, 'Lead frio');
  begin perform manywolf.delete_tag(v_t3); v_e := v_e || '{"apaga_rascunho": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_rascunho', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_t4); v_e := v_e || '{"apaga_versao_ativa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_versao_ativa', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_t5); v_e := v_e || '{"apaga_run_vivo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_run_vivo', sqlstate || ' ' || sqlerrm); end;
  v_del6 := manywolf.delete_tag(v_t6);
  v_del1 := manywolf.delete_tag(v_t1);
  begin perform manywolf.delete_tag(v_t1); v_e := v_e || '{"apaga_de_novo": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga_de_novo', sqlstate || ' ' || sqlerrm); end;

  select jsonb_agg(to_jsonb(x)) into v_list from manywolf.list_failed_jobs(v_w1) x;
  begin perform manywolf.list_failed_jobs(v_w2); v_e := v_e || '{"lista_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_jh); v_e := v_e || '{"reprocessa_w2": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_w2', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_ji); v_e := v_e || '{"reprocessa_sem_workspace": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_sem_workspace', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(-1); v_e := v_e || '{"reprocessa_inexistente": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_inexistente', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_jd); v_e := v_e || '{"reprocessa_run_flow": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_run_flow', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_je); v_e := v_e || '{"reprocessa_envio_manual": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa_envio_manual', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_jc); v_e := v_e || '{"reprocessa_conta_desconectada": "ok"}';
  exception when others then
    v_e := v_e || jsonb_build_object('reprocessa_conta_desconectada', sqlstate || ' ' || sqlerrm);
  end;
  begin perform manywolf.retry_job(v_jj); v_e := v_e || '{"reprocessa_kind_desconhecido": "ok"}';
  exception when others then
    v_e := v_e || jsonb_build_object('reprocessa_kind_desconhecido', sqlstate || ' ' || sqlerrm);
  end;
  v_ra := manywolf.retry_job(v_ja);
  reset role;
  select to_jsonb(j) into v_ja_after from manywolf.jobs j where j.id = v_ja;
  set local role authenticated;
  v_ra2 := manywolf.retry_job(v_ja);
  v_rb := manywolf.retry_job(v_jb);
  v_rg := manywolf.retry_job(v_jg);
  select jsonb_agg(to_jsonb(x)) into v_list2 from manywolf.list_failed_jobs(v_w1) x;
  reset role;

  -- 5a. tags do admin
  if v_e - array['lista_w2', 'reprocessa_w2', 'reprocessa_sem_workspace', 'reprocessa_inexistente',
       'reprocessa_run_flow', 'reprocessa_envio_manual', 'reprocessa_conta_desconectada', 'reprocessa_kind_desconhecido']
     is distinct from jsonb_build_object('apaga_rascunho', format(v_used, 'Fluxo rascunho'),
       'apaga_versao_ativa', format(v_used, 'Fluxo ativo'), 'apaga_run_vivo', format(v_used, 'Fluxo arquivado com run'),
       'apaga_de_novo', v_tag_nf, 'apaga_referencia_maiuscula', format(v_used, 'Fluxo pausado')) then
    raise exception 'FALHOU 5a: apagar %', v_e;
  end if;
  if v_b is distinct from '{"admin_add_k1_t2": true, "admin_add_k2_t2": true, "admin_remove_k2_t2": true}'::jsonb
     or v_ren3 is distinct from v_t2
     or (select t.name from manywolf.tags t where t.id = v_t2) is distinct from 'Lead frio' then
    raise exception 'FALHOU 5a: admin marca e renomeia';
  end if;
  -- B1.11b: admin cria com o nome normalizado; uuid solto não bloqueia; referência real em maiúsculas bloqueia
  if v_ta is null or (select t.name from manywolf.tags t where t.id = v_ta) is distinct from 'Criada pelo admin'
     or v_del7 is distinct from v_t7 or exists (select 1 from manywolf.tags t where t.id = v_t7)
     or not exists (select 1 from manywolf.tags t where t.id = v_t8) then
    raise exception 'FALHOU 5a: admin cria, uuid solto ou referência em maiúsculas';
  end if;
  -- B1.11b: job running com claim_token não muda
  if v_rr is distinct from jsonb_build_object('job_id', v_jr, 'requeued', false)
     or (select to_jsonb(j) from manywolf.jobs j where j.id = v_jr) is distinct from v_jr_before
     or v_jr_before->>'status' is distinct from 'running' or v_jr_before->>'claim_token' is null then
    raise exception 'FALHOU 5a: job running % %', v_rr, v_jr_before;
  end if;
  if v_t1_before <> 2 or v_del1 is distinct from v_t1 or v_del6 is distinct from v_t6
     or exists (select 1 from manywolf.tags t where t.id in (v_t1, v_t6))
     or (select count(*) from manywolf.tags t where t.id in (v_t3, v_t4, v_t5, v_t2, v_t50)) <> 5
     or (select count(*) from manywolf.contact_tags ct where ct.tag_id = v_t1) <> 0
     or (select count(*) from manywolf.contacts c where c.id in (v_k1, v_k2, v_k3)) <> 3
     or (select string_agg(ct.contact_id::text || ':' || ct.tag_id::text, ',')
         from manywolf.contact_tags ct where ct.workspace_id = v_w1) is distinct from v_k1 || ':' || v_t2 then
    raise exception 'FALHOU 5a: apagar tirou associações ou contato errado';
  end if;
  if v_seen is distinct from '{"agent_w1": 7, "agent_w2": 0, "viewer_w1": 7, "viewer_contact_tags": 2}'::jsonb then
    raise exception 'FALHOU 5a: lista de tags pela RLS %', v_seen;
  end if;

  -- 5b. lista: só w1, só dead e failed, mais recentes primeiro, colunas exatas, sem texto cru
  if jsonb_array_length(v_list) <> 7
     or (select bool_and((select array_agg(k order by k) from jsonb_object_keys(e) k)
                         = array['attempts', 'can_retry', 'failed_at', 'id', 'kind', 'reason', 'status'])
         from jsonb_array_elements(v_list) e) is not true
     or (select array_agg((e->>'id')::bigint order by o) from jsonb_array_elements(v_list) with ordinality x(e, o))
        is distinct from array[v_jk, v_jj, v_je, v_jd, v_jc, v_jb, v_ja]
     or strpos(v_list::text, 'SEGREDO') > 0 or strpos(v_list::text, v_tag || '_') > 0
     or strpos(v_list::text, 'Meta recusou') > 0 or strpos(v_list::text, 'código') > 0
     or strpos(v_list::text, 'falha de rede') > 0 or strpos(v_list::text, 'tentativas esgotadas') > 0 then
    raise exception 'FALHOU 5b: formato da lista %', v_list;
  end if;
  if (select jsonb_object_agg(e->>'id', jsonb_build_array(e->>'kind', e->>'status', (e->>'attempts')::int,
        e->>'reason', (e->>'can_retry')::boolean))
      from jsonb_array_elements(v_list) e)
     is distinct from jsonb_build_object(
       v_ja::text, jsonb_build_array('ig_token_refresh', 'dead', 5, 'O acesso ao Instagram expirou. Reconecte a conta.',
         true),
       v_jb::text, jsonb_build_array('ig_media_sync', 'failed', 2, 'Não conseguimos falar com o Instagram.', true),
       v_jc::text, jsonb_build_array('ig_token_refresh', 'dead', 5, 'O processamento travou e as tentativas acabaram.',
         false),
       -- B1.11b: kind que envia à Meta com o texto cauteloso (antes, "não foi enviada" e "não pôde continuar")
       v_jd::text, jsonb_build_array('run_flow', 'dead', 5, v_cautious, false),
       v_je::text, jsonb_build_array('send_manual_message', 'dead', 5, v_cautious, false),
       v_jj::text, jsonb_build_array('mwteste_kind', 'dead', 5, 'A tarefa falhou.', false),
       v_jk::text, jsonb_build_array('ig_media_sync', 'dead', 5, 'O Instagram recusou o pedido.', true)) then
    raise exception 'FALHOU 5b: motivos e can_retry %', v_list;
  end if;
  -- B1.11b: o texto cauteloso vale para qualquer last_error de kind que envia; os outros kinds como antes
  if manywolf.job_failure_text('run_flow', 'tentativas esgotadas: worker não finalizou') is distinct from v_cautious
     or manywolf.job_failure_text('send_manual_message', 'a Meta recusou o envio (HTTP 400, código 190)')
        is distinct from v_cautious
     or manywolf.job_failure_text('send_manual_message', null) is distinct from v_cautious
     or manywolf.job_failure_text('ig_token_refresh', null) is distinct from 'Não foi possível renovar o acesso ao Instagram.'
     or manywolf.job_failure_text('ig_media_sync', 'tentativas esgotadas: worker não finalizou')
        is distinct from 'O processamento travou e as tentativas acabaram.' then
    raise exception 'FALHOU 5b: job_failure_text';
  end if;

  -- 5c. recusas do reprocessamento, com os jobs intactos
  -- B1.11b: workspace de que o usuário não é membro → P0002 (antes, 42501)
  if v_e - array['apaga_rascunho', 'apaga_versao_ativa', 'apaga_run_vivo', 'apaga_de_novo', 'apaga_referencia_maiuscula']
     is distinct from jsonb_build_object('lista_w2', v_ws_nf, 'reprocessa_w2', v_job_nf,
       'reprocessa_sem_workspace', v_job_nf, 'reprocessa_inexistente', v_job_nf, 'reprocessa_run_flow', '22023 ' || v_cautious,
       'reprocessa_envio_manual', '22023 ' || v_cautious,
       'reprocessa_conta_desconectada', '22023 A conta do Instagram precisa ser reconectada antes de reprocessar.',
       'reprocessa_kind_desconhecido', '22023 Esta tarefa não pode ser reprocessada.') then
    raise exception 'FALHOU 5c: recusas %', v_e;
  end if;
  if (select string_agg(j.status || ':' || j.attempts || ':' || j.max_attempts, ',' order by j.id)
      from manywolf.jobs j where j.id in (v_jc, v_jd, v_je, v_jh, v_ji, v_jj))
     is distinct from 'dead:5:5,dead:5:5,dead:5:5,dead:5:5,dead:5:5,dead:5:5' then
    raise exception 'FALHOU 5c: job recusado mudou';
  end if;

  -- 5d. reprocessar: a mesma linha volta a pending com uma tentativa; repetição e job pending sem efeito; nenhum job novo
  if v_ra is distinct from jsonb_build_object('job_id', v_ja, 'requeued', true)
     or v_ra2 is distinct from jsonb_build_object('job_id', v_ja, 'requeued', false)
     or v_rb is distinct from jsonb_build_object('job_id', v_jb, 'requeued', true)
     or v_rg is distinct from jsonb_build_object('job_id', v_jg, 'requeued', false) then
    raise exception 'FALHOU 5d: retornos % % % %', v_ra, v_ra2, v_rb, v_rg;
  end if;
  if (select count(*) from manywolf.jobs j
      where j.id = v_ja and j.status = 'pending' and j.attempts = 5 and j.max_attempts = 6 and j.next_run_at <= now()
        and j.locked_at is null and j.claim_token is null and j.dedupe_key = v_tag || '_ja'
        and j.payload = jsonb_build_object('ig_account_id', v_acc, 'x', 'SEGREDO') and j.kind = 'ig_token_refresh'
        and j.workspace_id = v_w1) <> 1
     or (select to_jsonb(j) from manywolf.jobs j where j.id = v_ja) is distinct from v_ja_after
     or (select j.status || ':' || j.attempts || ':' || j.max_attempts from manywolf.jobs j where j.id = v_jb)
        is distinct from 'pending:2:3'
     or (select j.status || ':' || j.attempts || ':' || j.max_attempts from manywolf.jobs j where j.id = v_jg)
        is distinct from 'pending:0:5'
     or (select count(*) from manywolf.jobs j where j.workspace_id = v_w1) <> v_jobs_before then
    raise exception 'FALHOU 5d: linha reprocessada';
  end if;
  if jsonb_array_length(v_list2) <> 5
     or exists (select 1 from jsonb_array_elements(v_list2) e where (e->>'id')::bigint in (v_ja, v_jb)) then
    raise exception 'FALHOU 5d: lista depois do reprocessamento %', v_list2;
  end if;

  -- 5e. uma execução só: o claim como o claim_jobs faz (20260924195257_mw_b1_8a2_fix_review.sql:34-36,54-55) e a falha
  -- com retry volta a dead
  if (select count(*) from manywolf.jobs j
      where j.id = v_ja and j.status = 'pending' and j.next_run_at <= now() and j.attempts < j.max_attempts) <> 1 then
    raise exception 'FALHOU 5e: o claim_jobs não pegaria o job';
  end if;
  v_token := gen_random_uuid();
  update manywolf.jobs j
  set status = 'running', locked_at = now(), attempts = j.attempts + 1, claim_token = v_token
  where j.id = v_ja;
  v_fin := manywolf.finish_job(v_ja, v_token, false, 'falha de rede: TypeError', true);
  if v_fin is distinct from 'dead'
     or (select j.status || ':' || j.attempts || ':' || j.max_attempts from manywolf.jobs j where j.id = v_ja)
        is distinct from 'dead:6:6' then
    raise exception 'FALHOU 5e: depois da tentativa extra % (esperado dead)', v_fin;
  end if;

  -- 6. quem não é membro
  v_e := '{}'::jsonb;
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text,
    true);
  set local role authenticated;
  begin perform manywolf.create_tag(v_w1, 'N'); v_e := v_e || '{"cria": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('cria', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.rename_tag(v_t2, 'N'); v_e := v_e || '{"renomeia": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('renomeia', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.delete_tag(v_t2); v_e := v_e || '{"apaga": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('apaga', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.add_contact_tag(v_k2, v_t2); v_e := v_e || '{"marca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('marca', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.remove_contact_tag(v_k1, v_t2); v_e := v_e || '{"desmarca": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('desmarca', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.list_failed_jobs(v_w1); v_e := v_e || '{"lista_jobs": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('lista_jobs', sqlstate || ' ' || sqlerrm); end;
  begin perform manywolf.retry_job(v_jk); v_e := v_e || '{"reprocessa": "ok"}';
  exception when others then v_e := v_e || jsonb_build_object('reprocessa', sqlstate || ' ' || sqlerrm); end;
  v_n := (select count(*) from manywolf.tags t where t.workspace_id = v_w1);
  reset role;
  -- B1.11b: não-membro → P0002 também em criar e listar (antes, 42501)
  if v_e is distinct from jsonb_build_object('cria', v_ws_nf, 'renomeia', v_tag_nf, 'apaga', v_tag_nf,
       'marca', v_contact_nf, 'desmarca', v_contact_nf, 'lista_jobs', v_ws_nf, 'reprocessa', v_job_nf)
     or v_n <> 0
     or (select j.status from manywolf.jobs j where j.id = v_jk) is distinct from 'dead'
     or (select t.name from manywolf.tags t where t.id = v_t2) is distinct from 'Lead frio' then
    raise exception 'FALHOU 6: não-membro % (tags vistas: %)', v_e, v_n;
  end if;

  -- 7. índice, permissões e versões
  if not exists (select 1 from pg_indexes i where i.schemaname = 'manywolf' and i.tablename = 'tags'
                 and i.indexname = 'tags_workspace_lower_name_key' and i.indexdef ~* 'unique') then
    raise exception 'FALHOU 7: índice único';
  end if;
  if has_function_privilege('anon', 'manywolf.create_tag(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.rename_tag(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.delete_tag(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.add_contact_tag(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.remove_contact_tag(uuid, uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.list_failed_jobs(uuid)', 'execute')
     or has_function_privilege('anon', 'manywolf.retry_job(bigint)', 'execute')
     or has_function_privilege('anon', 'manywolf.job_failure_text(text, text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.job_failure_text(text, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.create_tag(uuid, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.rename_tag(uuid, text)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.delete_tag(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.add_contact_tag(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.remove_contact_tag(uuid, uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.list_failed_jobs(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'manywolf.retry_job(bigint)', 'execute')
     or has_table_privilege('authenticated', 'manywolf.jobs', 'select')
     or has_table_privilege('authenticated', 'manywolf.tags', 'insert')
     or has_table_privilege('authenticated', 'manywolf.contact_tags', 'insert') then
    raise exception 'FALHOU 7: permissões';
  end if;
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf'
    and p.proname in ('create_tag', 'rename_tag', 'delete_tag', 'add_contact_tag', 'remove_contact_tag',
      'list_failed_jobs', 'retry_job')
    and p.prosecdef and p.proconfig = array['search_path=""'];
  if v_n <> 7
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf'
           and p.proname in ('create_tag', 'rename_tag', 'delete_tag', 'add_contact_tag', 'remove_contact_tag',
             'list_failed_jobs', 'retry_job', 'job_failure_text')) <> 8
     or not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'manywolf' and p.proname = 'job_failure_text' and not p.prosecdef
                      and p.proconfig = array['search_path=""']) then
    raise exception 'FALHOU 7: versões';
  end if;
  -- B1.11b: mesmas assinaturas e retornos da B1.11; funções internas novas, uma versão, fora do alcance do cliente
  if pg_get_function_result('manywolf.create_tag(uuid, text)'::regprocedure) <> 'uuid'
     or pg_get_function_result('manywolf.rename_tag(uuid, text)'::regprocedure) <> 'uuid'
     or pg_get_function_result('manywolf.delete_tag(uuid)'::regprocedure) <> 'uuid'
     or pg_get_function_result('manywolf.add_contact_tag(uuid, uuid)'::regprocedure) <> 'boolean'
     or pg_get_function_result('manywolf.remove_contact_tag(uuid, uuid)'::regprocedure) <> 'boolean'
     or pg_get_function_result('manywolf.job_failure_text(text, text)'::regprocedure) <> 'text'
     or pg_get_function_result('manywolf.list_failed_jobs(uuid)'::regprocedure)
        <> 'TABLE(id bigint, kind text, status text, attempts integer, failed_at timestamp with time zone, reason text, can_retry boolean)'
     or pg_get_function_result('manywolf.retry_job(bigint)'::regprocedure) <> 'jsonb' then
    raise exception 'FALHOU 7: assinatura ou retorno mudou';
  end if;
  if (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'manywolf' and p.proname in ('tag_name_normalize', 'flow_graph_uses_tag')
        and not p.prosecdef and p.proconfig = array['search_path=""']) <> 2
     or (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'manywolf' and p.proname in ('tag_name_normalize', 'flow_graph_uses_tag')) <> 2
     or has_function_privilege('anon', 'manywolf.tag_name_normalize(text)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.tag_name_normalize(text)', 'execute')
     or has_function_privilege('anon', 'manywolf.flow_graph_uses_tag(jsonb, uuid)', 'execute')
     or has_function_privilege('authenticated', 'manywolf.flow_graph_uses_tag(jsonb, uuid)', 'execute') then
    raise exception 'FALHOU 7: funções internas';
  end if;
  -- grafo fora do formato não é referência
  if manywolf.flow_graph_uses_tag('{"nodes": "x"}'::jsonb, v_t8) or manywolf.flow_graph_uses_tag('[1, 2]'::jsonb, v_t8)
     or manywolf.flow_graph_uses_tag('"texto"'::jsonb, v_t8)
     or not manywolf.flow_graph_uses_tag(jsonb_build_object('nodes', jsonb_build_array(jsonb_build_object('type',
          'action', 'data', jsonb_build_object('kind', 'remove_tag', 'tag_id', upper(v_t8::text))))), v_t8) then
    raise exception 'FALHOU 7: flow_graph_uses_tag';
  end if;

  raise exception 'OK: tags criadas pelo editor com nome aparado, repetido exato e com outra caixa, vazio, nulo e 51 recusados, 50 aceito, renomear com troca de caixa na mesma tag, outro workspace e inexistente recusados, agent e viewer sem criar, renomear ou apagar, editor e viewer sem marcar, agent e admin marcando e desmarcando com repetição sem efeito, contato e tag de outro workspace recusados, tags pela RLS só de w1, tag em rascunho, versão ativa e run vivo recusada com o nome do fluxo, fluxo arquivado com run concluído e fluxo de outro workspace não bloqueiam, apagar tirou as associações e manteve os contatos, lista de jobs só do admin e só de w1 com dead e failed, colunas exatas, ordem, motivos fixos e can_retry, sem SEGREDO, dedupe, last_error nem payload, reprocessar a mesma linha com max_attempts = attempts + 1, repetição e job pending sem efeito, nenhum job novo, run_flow, envio manual, conta desconectada, kind desconhecido, outro workspace e sem workspace recusados sem mudar o job, tentativa extra única voltando a dead, não-membro recusado em tudo, índice, permissões e versões; B1.11b: classe de espaço do envio manual em criar e renomear (só espaço e duplicata invisível recusados, pontas aparadas, meio num espaço), admin cria e remove, editor apaga e não desmarca, uuid solto e grafo fora do formato não bloqueiam, referência de tag em maiúsculas bloqueia, texto cauteloso para run_flow e envio manual, matriz das 7 RPCs com P0002 para outro workspace, inexistente e não-membro e 42501 para membro sem papel, tag de outro workspace no remover P0002 e contato sem a tag false, job running com claim_token sem efeito, assinaturas e retornos iguais e funções internas fechadas passaram (rollback proposital)';
end
$$;
