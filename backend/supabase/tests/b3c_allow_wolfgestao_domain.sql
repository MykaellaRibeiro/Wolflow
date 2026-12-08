-- Raiz wolfgestao.com liberada para envio (B3c, 20261216120000; decisão da dona de 19/10). Antes dela: PENDENTE.
-- Depois, pela email_domain_reserve como admin: (1) 'WolfGestao.com.' vira wolfgestao.com em 'creating' e repetir
-- volta a mesma linha; se o banco já tem um wolfgestao.com (o da prova da B3, em outro workspace), a recusa é a de
-- nome de outro workspace ("Este domínio não está disponível."), nunca a do bloqueio; (2) resend.com, resend.dev, os
-- subdomínios deles e os sufixos de teste continuam recusados com "Este domínio não pode ser usado para envio.", sem
-- linha criada; (3) uma versão, mesma assinatura e retorno, SECURITY DEFINER, search_path vazio e grants (authenticated
-- executa, anon não). Nada chama o Resend. Tudo num bloco que termina em raise: nada fica gravado.
do $$
declare
  v_tag text := 'mwteste' || substr(md5(random()::text), 1, 10);
  v_user uuid;
  v_w1 uuid;
  v_w2 uuid;
  v_row record;
  v_id uuid;
  v_name text;
  v_err text;
  v_taken boolean;
  v_n int;
begin
  -- antes da B3c: a email_domain_reserve ainda é a da B5.2b (md5 do prosrc com LF)
  if exists (select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve'
               and md5(replace(p.prosrc, E'\r\n', E'\n')) = '249def12da3ff6f8ebc91405462047c8') then
    raise exception 'PENDENTE: raiz wolfgestao.com liberada para envio ainda não aplicada (antes da 20261216120000)';
  end if;

  select u.id into v_user from auth.users u order by u.created_at limit 1;
  if v_user is null then raise exception 'FALHOU: nenhum usuário em auth.users para o teste'; end if;
  insert into manywolf.workspaces (name) values (v_tag || '_w1') returning id into v_w1;
  insert into manywolf.workspaces (name) values (v_tag || '_w2') returning id into v_w2;
  insert into manywolf.memberships (workspace_id, user_id, role) values (v_w1, v_user, 'admin'), (v_w2, v_user, 'admin');
  -- desde a B3e (20270107120000), a raiz wolfgestao.com só para o workspace autorizado
  if to_regclass('manywolf.email_domain_root_grants') is not null then
    insert into manywolf.email_domain_root_grants (workspace_id, root) values (v_w1, 'wolfgestao.com');
  end if;
  -- lido antes do role authenticated (a RLS esconderia a linha de outro workspace)
  v_taken := exists (select 1 from manywolf.email_domains d where d.name = 'wolfgestao.com');
  perform set_config('request.jwt.claims', json_build_object('sub', v_user, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- 1) a raiz wolfgestao.com não é mais bloqueada
  if not v_taken then
    select * into v_row from manywolf.email_domain_reserve(v_w1, 'WolfGestao.com.');
    if v_row.id is null or v_row.name is distinct from 'wolfgestao.com' or v_row.status is distinct from 'creating'
       or v_row.resend_domain_id is not null then
      raise exception 'FALHOU 1: reserva da raiz wolfgestao.com';
    end if;
    v_id := v_row.id;
    select * into v_row from manywolf.email_domain_reserve(v_w1, 'wolfgestao.com');
    if v_row.id is distinct from v_id then raise exception 'FALHOU 1: repetir não voltou a mesma linha'; end if;
  else
    begin
      perform manywolf.email_domain_reserve(v_w1, 'wolfgestao.com');
      raise exception 'FALHOU 1: wolfgestao.com aceito com o nome já em outro workspace';
    exception when sqlstate '22023' then
      get stacked diagnostics v_err = message_text;
      if v_err is distinct from 'Este domínio não está disponível.' then
        raise exception 'FALHOU 1: wolfgestao.com recusado por outro motivo: %', v_err;
      end if;
    end;
  end if;

  -- 2) os outros bloqueios continuam, com a mesma mensagem
  foreach v_name in array array['resend.com', 'mail.resend.com', 'resend.dev', 'x.resend.dev', 'news.cliente.local',
      'a.test', 'b.localhost', 'c.example', 'd.invalid', 'e.internal', '1.in-addr.arpa']::text[] loop
    begin
      perform manywolf.email_domain_reserve(v_w2, v_name);
      raise exception 'FALHOU 2: nome % aceito', v_name;
    exception when sqlstate '22023' then
      get stacked diagnostics v_err = message_text;
      if v_err is distinct from 'Este domínio não pode ser usado para envio.' then
        raise exception 'FALHOU 2: nome % recusado por outro motivo: %', v_name, v_err;
      end if;
    end;
  end loop;
  reset role;
  if exists (select 1 from manywolf.email_domains d where d.workspace_id = v_w2) then
    raise exception 'FALHOU 2: linha criada com nome bloqueado';
  end if;

  -- 3) uma versão, assinatura, retorno, atributos e grants de antes
  select count(*) into v_n from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve';
  if v_n <> 1 or not exists (
       select 1 from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'manywolf' and p.proname = 'email_domain_reserve' and p.prosecdef
         and p.proconfig = array['search_path=""']
         and pg_catalog.pg_get_function_identity_arguments(p.oid) = 'p_workspace_id uuid, p_name text'
         and pg_catalog.pg_get_function_result(p.oid)
           = 'TABLE(id uuid, name text, status text, resend_domain_id text)') then
    raise exception 'FALHOU 3: versões ou atributos (% versões)', v_n;
  end if;
  if not has_function_privilege('authenticated', 'manywolf.email_domain_reserve(uuid, text)', 'execute')
     or has_function_privilege('anon', 'manywolf.email_domain_reserve(uuid, text)', 'execute') then
    raise exception 'FALHOU 3: grants';
  end if;

  raise exception 'OK: B3c: a raiz wolfgestao.com é aceita pela email_domain_reserve (ou, já em outro workspace, recusada só como nome indisponível); resend.com, resend.dev, subdomínios deles e os sufixos de teste continuam bloqueados com a mesma mensagem e sem linha; versão, assinatura, atributos e grants (rollback proposital)';
end
$$;
