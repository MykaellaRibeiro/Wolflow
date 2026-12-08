// Domínio de envio de e-mail pelo Resend (B5.2 entrega 2), com banco e Resend injetados para teste. Toda ação leva
// ?workspace_id= e chama primeiro email_domain_access com o JWT do usuário (P0002, depois 42501); dali em diante vale
// só o workspace devolvido pelo banco. Escrita só pelas RPCs de service_role (decisão 007). Três ações pelo fim do
// caminho:
// - create ({ name }): email_domain_reserve (22023) → email_domain_claim_create (B5.2c) → POST /domains →
//   email_domain_attach. O Resend aceita 2 domínios com o mesmo nome no team, então só quem ganha o claim (first ou
//   retry) chama o Resend; busy (outra chamada há menos de 30 s, o duplo clique) responde 409 sem chamar. Timeout, 5xx
//   ou resposta inesperada deixam a linha em 'creating' (502); a nova tentativa (retry) procura pelo nome antes de
//   criar e vincula o que achar. Outro 4xx: o Resend não criou, a reserva é liberada. Domínio criado que não chegou a
//   ser vinculado (a linha mudou no meio) é apagado no Resend;
// - verify: email_domain_begin_verify; só chama o Resend com call_provider true (1 vez a cada 60 s). B3d: com a linha
//   já verified, não chama o verify (que voltaria a linha a pending pelo mark_verify) nem muda o rastreio (sem PATCH):
//   relê a linha (o begin trocou o verify_requested_at), GET do domínio, email_domain_apply_check (status e registros,
//   como o worker) e email_domain_set_tracking; a resposta traz o rastreio lido do GET (tracking). A set_tracking que
//   falha (42883 antes da 20270102120000) só vai para o log. O create grava o rastreio devolvido logo depois do attach.
//   B3d2: o número da leitura (email_domain_check_ticket) vem antes do GET e vai na apply_check e na set_tracking; o
//   rastreio só é gravado quando a apply_check devolve applied (stale: uma leitura mais nova já foi aplicada);
// - remove (3 passos, B5.4g): em 'creating', o claim antes (busy responde 409); email_domain_delete_begin trava a
//   linha, recusa com campanha agendada, em andamento ou pausada (400 com o texto, sem chamar o Resend) e grava a
//   marca removing_at; DELETE no Resend de todo domínio do team com o nome da linha (404 conta como removido); falha do
//   Resend (5xx, timeout, 429) → email_domain_delete_abort tira a marca e nada é removido (502; 429 com Retry-After);
//   tudo apagado → email_domain_delete (recusa de novo com campanha viva, última barreira). Se a Edge cair entre o
//   begin e o fim, a marca vence sozinha em 10 min (schedule e claim, B5.4a).
//   B5.4g2 (20261203120000): o begin devolve o token da tentativa e põe a linha em 'removing'; outra tentativa viva
//   recusa (PT409 → 409); abort, partial e finish levam o token. Falha antes de qualquer DELETE valer → abort (o
//   domínio volta a valer); depois de um DELETE 2xx ou 404, ou de um DELETE sem resposta → partial (a linha fica em
//   'removing', não verificada, e a próxima remoção apaga o que falta). begin true é o banco de antes da migration:
//   segue o caminho sem token.
// Log só com ids, etapa, status e o name do erro do Resend: nunca a chave, o corpo ou os registros.
import { BODY_DEADLINE_MS, corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";
import {
  errorName,
  isDomainLimit,
  isOk,
  isRegisteredAlready,
  parseDomain,
  parseList,
  type ResendClient,
  type ResendDomain,
  type ResendResponse,
  type ResendTracking,
} from "./resend.ts";

export type DbError = { code?: string; message: string };
export type RpcResult = { data: unknown; error: DbError | null };
// Cliente do usuário: chave anon + JWT, então auth.uid() vale em email_domain_access e email_domain_reserve
export type UserDb = {
  userId(): Promise<string | null>;
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
};
export type DomainRow = {
  id: string;
  name: string;
  status: string;
  resend_domain_id: string | null;
  records: unknown;
  // B3d: lido pelo Verificar de domínio verificado (index.ts seleciona sempre)
  verify_requested_at?: string | null;
};
// service_role: leitura da linha do workspace e as RPCs de escrita; domain lança em erro de banco
export type ServiceDb = {
  domain(workspaceId: string): Promise<DomainRow | null>;
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
};
export type Deps = {
  forUser(jwt: string): UserDb;
  service: ServiceDb;
  resend: ResendClient;
  log: (entry: Record<string, unknown>) => void;
  // relógio do prazo de leitura do corpo (o teste injeta); padrão Date.now
  now?: () => number;
};
type Cors = Record<string, string>;
type Ctx = { ws: string; db: UserDb; deps: Deps; cors: Cors; requestId: string; action: string; deadlineAt: number };
type Found = { found: ResendDomain | null; extras: string[] } | { fail: ResendResponse };
type Named = { ids: string[] } | { fail: ResendResponse };
// tentativa de remoção: token do begin; null no banco de antes da 20261203120000
type Attempt = { id: string; token: string | null };

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ACTIONS = ["create", "verify", "remove"];
// páginas de 100 no list do Resend antes de desistir do reconcile (o team é só do WolFlow)
export const MAX_LIST_PAGES = 10;
const DEFAULT_RETRY_AFTER = 60;
const MAX_RETRY_AFTER = 300;
export const MSG = {
  login: "Faça login para continuar.",
  invalid: "Requisição inválida.",
  badName: "Domínio inválido. Use um nome como news.suaempresa.com.br.",
  unavailable: "Este domínio não está disponível.",
  limit: "O limite de domínios de envio do WolFlow foi atingido. Avise o suporte.",
  rate: "Muitas tentativas. Tente de novo em instantes.",
  provider: "O provedor de e-mail não respondeu. Tente de novo em instantes.",
  none: "Este workspace não tem domínio de envio.",
  gone: "O domínio não existe mais no provedor. Remova e cadastre de novo.",
  changed: "O domínio mudou enquanto era removido. Tente de novo.",
  busy: "Este domínio já está sendo cadastrado. Aguarde alguns segundos e atualize a página.",
  busyRemove: "O domínio ainda está sendo cadastrado. Tente remover de novo em alguns segundos.",
  removing: "O domínio já está sendo removido. Aguarde alguns segundos e atualize a página.",
  changedCreate: "O domínio mudou enquanto era cadastrado. Atualize a página.",
  internal: "Não foi possível concluir agora. Tente de novo.",
  slow: "A requisição demorou demais.",
  tooLarge: "A requisição passa de 1 MB.",
};

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    // o prazo do readJson conta desde a entrada do pedido (B5.3c3)
    const deadlineAt = (deps.now ?? Date.now)() + BODY_DEADLINE_MS;
    const base = corsHeaders(req.headers.get("origin"));
    // o front lê o Retry-After do 429
    const cors: Cors = base["Access-Control-Allow-Origin"]
      ? { ...base, "Access-Control-Expose-Headers": "Retry-After" }
      : base;
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: "Método não permitido." }, 405, cors);

    const url = new URL(req.url);
    const action = url.pathname.split("/").filter(Boolean).pop() ?? "";
    const requestId = crypto.randomUUID();
    try {
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      if (!jwt) return json({ error: MSG.login }, 401, cors);
      const db = deps.forUser(jwt);
      if (!(await db.userId())) return json({ error: MSG.login }, 401, cors);
      if (!ACTIONS.includes(action)) return json({ error: "Ação não encontrada." }, 404, cors);

      // admin do workspace antes de ler o corpo; o workspace canônico vem do banco
      const workspaceParam = url.searchParams.get("workspace_id") ?? "";
      if (!UUID_RE.test(workspaceParam)) return json({ error: MSG.invalid }, 400, cors);
      const access = await db.rpc("email_domain_access", { p_workspace_id: workspaceParam });
      if (access.error) return rpcError(access.error, cors);
      if (typeof access.data !== "string" || !UUID_RE.test(access.data)) {
        throw new Error("email_domain_access sem workspace");
      }

      const ctx: Ctx = { ws: access.data, db, deps, cors, requestId, action, deadlineAt };
      if (action === "create") return await create(req, ctx);
      if (action === "verify") return await verify(ctx);
      return await remove(ctx);
    } catch (err) {
      deps.log({ msg: "mw-email-domain: erro", requestId, action, ...errorInfo(err) });
      return json({ error: MSG.internal }, 500, cors);
    }
  };
}

async function create(req: Request, ctx: Ctx): Promise<Response> {
  const body = await readJson(req, Math.max(0, ctx.deadlineAt - (ctx.deps.now ?? Date.now)()));
  if (body.status === 408) return json({ error: MSG.slow }, 408, ctx.cors);
  if (body.status === 413) return json({ error: MSG.tooLarge }, 413, ctx.cors);
  const input = body.status === 200 && isObj(body.value) ? body.value : null;
  if (!input || typeof input.name !== "string") return json({ error: MSG.invalid }, 400, ctx.cors);
  const name = toAscii(input.name);
  if (!name) return json({ error: MSG.badName }, 400, ctx.cors);

  const reserved = await ctx.db.rpc("email_domain_reserve", { p_workspace_id: ctx.ws, p_name: name });
  if (reserved.error) return rpcError(reserved.error, ctx.cors);
  const row = Array.isArray(reserved.data) ? reserved.data[0] : null;
  if (!isObj(row) || typeof row.id !== "string" || typeof row.name !== "string" || row.status !== "creating") {
    throw new Error("email_domain_reserve sem linha em creating");
  }
  const reservation = { id: row.id, name: row.name };

  // só quem ganha o claim chama o Resend (B5.2c)
  const claim = await claimCall(ctx, reservation.id);
  if (claim === "busy") return json({ error: MSG.busy }, 409, ctx.cors);
  if (claim === "gone") {
    // outra chamada vinculou no meio: vale a linha como está
    const current = await ctx.deps.service.domain(ctx.ws);
    if (current && current.id === reservation.id && current.status !== "creating") {
      return json({ domain: view(current.id, current.name, current.status, current.records) }, 200, ctx.cors);
    }
    return json({ error: MSG.changedCreate }, 409, ctx.cors);
  }
  if (claim === "retry") {
    // tentativa anterior terminou sem vincular: o domínio pode já existir no Resend
    const r = await findByName(ctx, reservation.name);
    if ("fail" in r) return providerError(ctx, "resend_reconcile_failed", r.fail);
    if (r.found) {
      await removeExtras(ctx, r.extras);
      return await attach(ctx, reservation.id, r.found, 200);
    }
  }

  const res = await ctx.deps.resend.create(reservation.name);
  if (isOk(res.status)) {
    const domain = parseDomain(res.body);
    if (!domain || domain.name !== reservation.name) {
      // o Resend pode ter criado: a linha fica em 'creating' e a próxima tentativa reconcilia
      logProvider(ctx, "resend_create_unexpected", res);
      return json({ error: MSG.provider }, 502, ctx.cors);
    }
    return await attach(ctx, reservation.id, domain, 201);
  }
  if (isRegisteredAlready(res)) return await reconcileCreate(ctx, reservation);
  if (res.status === null || res.status >= 500) {
    logProvider(ctx, "resend_create_unknown", res);
    return json({ error: MSG.provider }, 502, ctx.cors);
  }

  // 4xx: o Resend não criou; a vaga do workspace e o nome voltam
  await release(ctx, reservation.id);
  if (res.status === 429) return rateLimited(ctx, res);
  if (isDomainLimit(res)) {
    logProvider(ctx, "resend_domain_limit", res);
    return json({ error: MSG.limit }, 409, ctx.cors);
  }
  if (res.status === 400 || res.status === 422) {
    logProvider(ctx, "resend_create_invalid", res);
    return json({ error: MSG.badName }, 400, ctx.cors);
  }
  logProvider(ctx, "resend_create_refused", res);
  return json({ error: MSG.provider }, 502, ctx.cors);
}

// nome já no Resend: domínio deste team criado numa tentativa anterior (timeout) ou numa chamada simultânea
async function reconcileCreate(ctx: Ctx, reservation: { id: string; name: string }): Promise<Response> {
  const r = await findByName(ctx, reservation.name);
  if ("fail" in r) return providerError(ctx, "resend_reconcile_failed", r.fail);
  if (r.found) {
    await removeExtras(ctx, r.extras);
    return await attach(ctx, reservation.id, r.found, 200);
  }
  await release(ctx, reservation.id);
  logProvider(ctx, "resend_name_elsewhere", { status: 403, body: null, retryAfter: null });
  return json({ error: MSG.unavailable }, 409, ctx.cors);
}

// attach só de 'creating'; false = a linha mudou no meio. Vinculada a este domínio: vale a linha. Vinculada a outro ou
// removida: este domínio sobraria no Resend e é apagado
async function attach(ctx: Ctx, id: string, domain: ResendDomain, status: number): Promise<Response> {
  const r = await ctx.deps.service.rpc("email_domain_attach", {
    p_id: id,
    p_resend_domain_id: domain.id,
    p_status: domain.status,
    p_records: domain.records,
  });
  if (r.error) throw r.error;
  if (r.data === true) {
    await setTracking(ctx, id, domain.tracking);
    return json({ domain: view(id, domain.name, domain.status, domain.records) }, status, ctx.cors);
  }
  const row = await ctx.deps.service.domain(ctx.ws);
  if (row && row.id === id && row.resend_domain_id === domain.id) {
    return json({ domain: view(row.id, row.name, row.status, row.records) }, 200, ctx.cors);
  }
  await removeExtras(ctx, [domain.id]);
  if (row && row.id === id && row.status !== "creating") {
    return json({ domain: view(row.id, row.name, row.status, row.records) }, 200, ctx.cors);
  }
  return json({ error: MSG.changedCreate }, 409, ctx.cors);
}

// first, retry, busy ou gone; outro valor é contrato quebrado
async function claimCall(ctx: Ctx, id: string): Promise<string> {
  const r = await ctx.deps.service.rpc("email_domain_claim_create", { p_id: id });
  if (r.error) throw r.error;
  if (typeof r.data !== "string" || !["first", "retry", "busy", "gone"].includes(r.data)) {
    throw new Error("email_domain_claim_create sem resposta");
  }
  return r.data;
}

// domínios do team com o nome de uma linha que não são o dela (corrida antiga ou create sem vínculo). Falha só vai
// para o log: o remove da linha apaga de novo todos com o nome
async function removeExtras(ctx: Ctx, ids: string[]): Promise<void> {
  for (const id of ids) {
    const res = await ctx.deps.resend.remove(id);
    if (!isOk(res.status) && res.status !== 404) logProvider(ctx, "resend_extra_remove_failed", res);
  }
}

async function verify(ctx: Ctx): Promise<Response> {
  const row = await ctx.deps.service.domain(ctx.ws);
  if (!row) return json({ error: MSG.none }, 404, ctx.cors);
  // B5.4g2: removendo ou removido pela metade não se verifica; o remover tenta de novo
  if (row.status === "removing") {
    return json({ domain: view(row.id, row.name, row.status, row.records), called_provider: false }, 200, ctx.cors);
  }
  const begin = await ctx.deps.service.rpc("email_domain_begin_verify", { p_id: row.id });
  if (begin.error) return rpcError(begin.error, ctx.cors);
  const b = Array.isArray(begin.data) ? begin.data[0] : null;
  if (!isObj(b) || typeof b.call_provider !== "boolean" || typeof b.status !== "string" || !row.resend_domain_id) {
    throw new Error("email_domain_begin_verify sem resposta");
  }
  if (!b.call_provider) {
    return json({ domain: view(row.id, row.name, b.status, row.records), called_provider: false }, 200, ctx.cors);
  }
  if (b.status === "verified") return await readVerified(ctx, row.id, row.resend_domain_id);

  const res = await ctx.deps.resend.verify(row.resend_domain_id);
  if (res.status === 404) {
    logProvider(ctx, "resend_verify_gone", res);
    return json({ error: MSG.gone }, 409, ctx.cors);
  }
  if (!isOk(res.status)) return providerError(ctx, "resend_verify_failed", res);
  const mark = await ctx.deps.service.rpc("email_domain_mark_verify", { p_id: row.id });
  if (mark.error) throw mark.error;
  if (mark.data !== true) return json({ error: MSG.none }, 404, ctx.cors);
  return json({ domain: view(row.id, row.name, "pending", row.records), called_provider: true }, 200, ctx.cors);
}

// domínio já verificado (B3d): o estado real no Resend, gravado como o worker grava; nunca muda nada no Resend
async function readVerified(ctx: Ctx, id: string, resendId: string): Promise<Response> {
  // o begin_verify trocou o verify_requested_at: o valor novo é o que a apply_check confere
  const fresh = await ctx.deps.service.domain(ctx.ws);
  if (!fresh || fresh.id !== id) return json({ error: MSG.none }, 404, ctx.cors);
  // B3d2: o número desta leitura, antes do GET: uma leitura mais antiga que terminar depois fica stale
  const ticket = await ctx.deps.service.rpc("email_domain_check_ticket", { p_id: id });
  if (ticket.error) throw ticket.error;
  if (ticket.data === null) return json({ error: MSG.none }, 404, ctx.cors);
  if (typeof ticket.data !== "number") throw new Error("email_domain_check_ticket sem resposta");
  const seq = ticket.data;
  const got = await ctx.deps.resend.get(resendId);
  if (got.status === 404) {
    logProvider(ctx, "resend_get_gone", got);
    return json({ error: MSG.gone }, 409, ctx.cors);
  }
  if (!isOk(got.status)) return providerError(ctx, "resend_get_failed", got);
  const domain = parseDomain(got.body);
  if (!domain || domain.id !== resendId) {
    logProvider(ctx, "resend_get_unexpected", got);
    return json({ error: MSG.provider }, 502, ctx.cors);
  }
  const applied = await ctx.deps.service.rpc("email_domain_apply_check", {
    p_id: id,
    p_seen: fresh.verify_requested_at ?? null,
    p_status: domain.status,
    p_records: domain.records,
    p_seq: seq,
  });
  if (applied.error) throw applied.error;
  if (applied.data !== "applied" && applied.data !== "stale" && applied.data !== "gone") {
    throw new Error("email_domain_apply_check sem resposta");
  }
  if (applied.data === "applied") await setTracking(ctx, id, domain.tracking, seq);
  return json({
    domain: view(id, fresh.name, domain.status, domain.records),
    called_provider: true,
    tracking: trackingView(domain),
  }, 200, ctx.cors);
}

// grava o rastreio lido do Resend; falha (42883: banco de antes da 20270102120000) só vai para o log. seq: o número
// da leitura aplicada (B3d2); o create não leva número
async function setTracking(ctx: Ctx, id: string, t: ResendTracking, seq?: number): Promise<void> {
  const r = await ctx.deps.service.rpc("email_domain_set_tracking", {
    p_id: id,
    p_workspace_id: ctx.ws,
    p_subdomain: t.subdomain,
    p_open: t.open,
    p_click: t.click,
    ...(seq === undefined ? {} : { p_seq: seq }),
  });
  if (!r.error) return;
  ctx.deps.log({
    msg: "mw-email-domain: rastreio não gravado",
    requestId: ctx.requestId,
    action: ctx.action,
    ...(r.error.code === "42883" ? { codigo: "42883" } : errorInfo(r.error)),
  });
}

// ativo: subdomínio, abertura e clique ligados e o CNAME de rastreio verificado no Resend
function trackingView(domain: ResendDomain): Record<string, unknown> {
  const cname = domain.records.find((r) => r.record === "Tracking")?.status ?? null;
  const { subdomain, open, click } = domain.tracking;
  return {
    subdomain,
    open,
    click,
    cname_status: cname,
    active: subdomain !== null && open === true && click === true && cname === "verified",
  };
}

async function remove(ctx: Ctx): Promise<Response> {
  const row = await ctx.deps.service.domain(ctx.ws);
  if (!row) return json({ error: MSG.none }, 404, ctx.cors);

  if (row.status === "creating") {
    // reserva sem vínculo: com o claim, nenhum create chama o Resend enquanto o remove procura e apaga
    const claim = await claimCall(ctx, row.id);
    if (claim === "busy") return json({ error: MSG.busyRemove }, 409, ctx.cors);
    if (claim === "gone") return json({ error: MSG.changed }, 409, ctx.cors);
  }
  // 1) begin: campanha viva (400) e outra tentativa viva (409) recusam aqui, antes de qualquer chamada ao Resend
  const begin = await ctx.deps.service.rpc("email_domain_delete_begin", { p_workspace_id: ctx.ws, p_domain_id: row.id });
  if (begin.error) return rpcError(begin.error, ctx.cors);
  // token da tentativa (B5.4g2); true = banco de antes da 20261203120000
  const token = begin.data === true ? null : begin.data;
  if (token !== null && (typeof token !== "string" || !UUID_RE.test(token))) {
    throw new Error("email_domain_delete_begin sem resposta");
  }
  const attempt: Attempt = { id: row.id, token };

  // 2) todo domínio do team com o nome (o nome é único no banco e o team é só do WolFlow), mais o id da linha
  const named = await idsByName(ctx, row.name);
  if ("fail" in named) return await stopRemove(ctx, attempt, false, "resend_reconcile_failed", named.fail);
  const ids = [...new Set([...(row.resend_domain_id ? [row.resend_domain_id] : []), ...named.ids])];
  // algum DELETE pode ter valido (2xx, 404 ou sem resposta): daí em diante a linha não volta a valer
  let touched = false;
  for (const id of ids) {
    const res = await ctx.deps.resend.remove(id);
    if (isOk(res.status) || res.status === 404) {
      touched = true;
      continue;
    }
    return await stopRemove(ctx, attempt, touched || res.status === null, "resend_remove_failed", res);
  }
  const reason = row.status === "creating" && ids.length === 0 ? "released" : "removed";

  // 3) delete: leva a linha e a marca; campanha viva ainda recusa (última barreira); token de outra tentativa 409
  const del = token === null
    ? await ctx.deps.service.rpc("email_domain_delete", { p_id: row.id, p_reason: reason })
    : await ctx.deps.service.rpc("email_domain_delete_finish", {
      p_workspace_id: ctx.ws,
      p_domain_id: row.id,
      p_token: token,
      p_reason: reason,
    });
  if (del.error) return rpcError(del.error, ctx.cors);
  // released recusado: a linha saiu de 'creating' (create simultâneo vinculou); removed false: já não existia
  if (del.data !== true && reason === "released") return json({ error: MSG.changed }, 409, ctx.cors);
  return json({ removed: true }, 200, ctx.cors);
}

// ids de todos os domínios do team com o nome exato, pelo list paginado inteiro (o Resend aceita nome repetido)
async function idsByName(ctx: Ctx, name: string): Promise<Named> {
  const ids: string[] = [];
  let after: string | null = null;
  for (let page = 0; page < MAX_LIST_PAGES; page++) {
    const res = await ctx.deps.resend.list(after);
    if (!isOk(res.status)) return { fail: res };
    const list = parseList(res.body);
    if (!list) return { fail: { ...res, status: 502 } };
    for (const d of list.data) if (d.name === name) ids.push(d.id);
    if (!list.hasMore || list.data.length === 0) return { ids };
    after = list.data[list.data.length - 1].id;
  }
  // mais domínios do que as páginas lidas: sem certeza, nada é liberado
  return { fail: { status: 502, body: null, retryAfter: null } };
}

// achou pelo nome → get do primeiro para ter os registros (o list não traz); os outros com o mesmo nome são extras
async function findByName(ctx: Ctx, name: string): Promise<Found> {
  const named = await idsByName(ctx, name);
  if ("fail" in named) return named;
  if (named.ids.length === 0) return { found: null, extras: [] };
  const [first, ...extras] = named.ids;
  const got = await ctx.deps.resend.get(first);
  if (!isOk(got.status)) return { fail: got };
  const domain = parseDomain(got.body);
  return domain && domain.name === name ? { found: domain, extras } : { fail: { ...got, status: 502 } };
}

// falha do Resend no meio do remove, responde o erro do provedor. Nada apagado: abort tira a marca e o domínio volta a
// valer. Algum DELETE pode ter valido (B5.4g2): partial tira só a marca e a linha fica em 'removing'. Sem token (banco
// de antes da 20261203120000): o abort de antes. Falha ao gravar só vai para o log (a marca vence sozinha em 10 min;
// a linha continua em 'removing')
async function stopRemove(ctx: Ctx, a: Attempt, touched: boolean, step: string, res: ResendResponse): Promise<Response> {
  const fn = a.token !== null && touched ? "email_domain_delete_partial" : "email_domain_delete_abort";
  const args = { p_workspace_id: ctx.ws, p_domain_id: a.id, ...(a.token === null ? {} : { p_token: a.token }) };
  const r = await ctx.deps.service.rpc(fn, args);
  if (r.error) {
    const msg = fn === "email_domain_delete_partial" ? "mw-email-domain: partial não gravado" : "mw-email-domain: abort não gravado";
    ctx.deps.log({ msg, requestId: ctx.requestId, action: ctx.action, ...errorInfo(r.error) });
  }
  return providerError(ctx, step, res);
}

async function release(ctx: Ctx, id: string): Promise<void> {
  const r = await ctx.deps.service.rpc("email_domain_delete", { p_id: id, p_reason: "released" });
  if (r.error) throw r.error;
}

function providerError(ctx: Ctx, step: string, res: ResendResponse): Response {
  if (res.status === 429) return rateLimited(ctx, res);
  logProvider(ctx, step, res);
  return json({ error: MSG.provider }, 502, ctx.cors);
}

function rateLimited(ctx: Ctx, res: ResendResponse): Response {
  logProvider(ctx, "resend_rate_limited", res);
  const seconds = Math.min(Math.max(res.retryAfter ?? DEFAULT_RETRY_AFTER, 1), MAX_RETRY_AFTER);
  return json({ error: MSG.rate, retry_after: seconds }, 429, { ...ctx.cors, "Retry-After": String(seconds) });
}

function logProvider(ctx: Ctx, step: string, res: ResendResponse): void {
  ctx.deps.log({
    msg: "mw-email-domain: Resend",
    requestId: ctx.requestId,
    action: ctx.action,
    workspace_id: ctx.ws,
    step,
    resend_status: res.status,
    resend_error: errorName(res.body),
  });
}

function view(id: string, name: string, status: string, records: unknown): Record<string, unknown> {
  return { id, name, status, records };
}

// IDN para punycode pelo parser de URL; recusa o que mudaria o host (credencial, porta, caminho)
export function toAscii(input: string): string | null {
  const name = input.trim();
  if (name === "" || name.length > 253 || /[\s/\\@:?#%[\]]/.test(name)) return null;
  try {
    return new URL(`http://${name}`).hostname;
  } catch {
    return null;
  }
}

// erros com texto para o usuário escrito nas RPCs; o resto vira 500 sem detalhe
// B5.3c3b (revisão do bd3bd7d): do erro do banco só chega ao usuário texto nosso, de uma lista fechada por código (os
// raise das RPCs que passam por aqui: email_domain_access, email_domain_reserve e email_domain_begin_verify,
// migrations 20261005120000 e 20261005190000; email_domain_delete_begin e email_domain_delete, 20261031120000, B5.4g); qualquer outro texto (ex.: "permission denied for table manywolf.x" do
// PostgREST) vira o texto fixo do código. PT409: email_domain_delete_begin e email_domain_delete_finish (B5.4g2)
export const DB_TEXTS: Record<string, string[]> = {
  PT409: [MSG.removing],
  P0002: ["Workspace não encontrado.", "Domínio de envio não encontrado."],
  "42501": ["Só o admin do workspace pode gerenciar o domínio de envio."],
  "22023": [
    "Domínio inválido. Use um nome como news.suaempresa.com.br.", "Este domínio não pode ser usado para envio.",
    "Este workspace já tem um domínio de envio. Remova o atual para cadastrar outro.",
    "Este domínio não está disponível.", "O domínio ainda está sendo cadastrado. Tente de novo em instantes.",
    "Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.",
  ],
};

function rpcError(error: DbError, cors: Cors): Response {
  const code = error.code;
  const message = error.message;
  const ours = (fixed: string) => (code && DB_TEXTS[code]?.includes(message) ? message : fixed);
  if (code === "P0002") return json({ error: ours("Não encontrado.") }, 404, cors);
  if (code === "42501") return json({ error: ours("Você não tem permissão para isso.") }, 403, cors);
  if (code === "22023") return json({ error: ours(MSG.invalid) }, 400, cors);
  if (code === "PT409") return json({ error: ours(MSG.removing) }, 409, cors);
  throw error;
}
