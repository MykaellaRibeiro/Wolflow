// Verificador do domínio de envio (B5.2 entrega 3, decisão 007:5-6), com banco, Resend e relógio injetados para
// teste. Chamado pelo cron mw-email-worker a cada 5 min com o header x-mw-cron-secret: sem o segredo certo responde 401
// antes de qualquer RPC. Depois chama enqueue_email_domain_checks (a chave do bucket não deixa duplicar) e pega um
// email_domain_check por vez, só deste kind, até 20 por execução ou o fim do prazo. Ações:
// - verify (not_started): begin_verify (1 a cada 60 s por domínio, o mesmo do clique) → POST verify → mark_verify;
// - check: DMARC primeiro e independente do Resend (B5.4f: dmarc.ts → email_domain_set_dmarc; falha ao gravar só vai
//   para o log); depois GET do domínio → email_domain_apply_check com o verify_requested_at lido antes do GET (stale se
//   um verify começou no meio); aplicado, grava o rastreio do GET pela email_domain_set_tracking (B3d; falha só vai
//   para o log); 404 → email_domain_mark_missing. B3d2: o número da leitura (email_domain_check_ticket) vem antes do
//   GET e vai na apply_check e na set_tracking (no expire também): leitura mais antiga que terminar depois fica stale;
// - reconcile ('creating' há mais de 1 h): claim da B5.2c; busy reagenda em 60 s; first ou retry procura o nome no
//   Resend e vincula o primeiro (os outros com o nome são apagados) ou, sem nenhum, libera a reserva e avisa;
// - expire (nunca verificado, 7 dias): GET primeiro; verified ou partially_verified só aplica o status; senão apaga
//   no Resend todo domínio do team com o nome e chama email_domain_delete('expired'), que avisa.
// Resend: uma chamada por vez, no mínimo 500 ms entre elas; 429 reagenda no Retry-After sem gastar tentativa e encerra
// a execução; 5xx ou rede volta com retry (backoff do finish_job); outro 4xx é definitivo. Log só com ids, etapa e
// status: nunca o segredo, a chave, o nome do domínio ou os registros.
import { errorCode, errorInfo } from "../_shared/http.ts";
import {
  errorName,
  isOk,
  parseDomain,
  parseList,
  type ResendClient,
  type ResendResponse,
  type ResendTracking,
} from "../mw-email-domain/resend.ts";
import { dmarcStatus, type ResolveTxt } from "./dmarc.ts";

export type DbError = { code?: string; message: string };
export type RpcResult = { data: unknown; error: DbError | null };
export type Rpc = (fn: string, args: Record<string, unknown>) => Promise<RpcResult>;
export type DomainRow = {
  id: string;
  workspace_id: string;
  name: string;
  status: string;
  resend_domain_id: string | null;
  verify_requested_at: string | null;
};
export type LogFn = (level: "log" | "warn" | "error", entry: Record<string, unknown>) => void;
export type Config = { budgetMs: number; jobReserveMs: number; maxJobs: number; minGapMs: number };
export type Deps = {
  cronSecret: string;
  rpc: Rpc;
  // linha do domínio pelo id e pelo workspace do job (service_role); lança em erro de banco
  domain(id: string, workspaceId: string): Promise<DomainRow | null>;
  resend: ResendClient;
  // TXT do DNS para o DMARC (no ar, Deno.resolveDns com prazo); lança Deno.errors.NotFound quando não existe
  resolveTxt: ResolveTxt;
  log: LogFn;
  now: () => number;
  sleep: (ms: number) => Promise<void>;
  config?: Partial<Config>;
};
export type Job = { id: number; workspace_id: string | null; kind: string; payload: unknown; claim_token: string };
type Outcome =
  | { ok: true; note: string }
  | { ok: false; retry: boolean; error: string }
  | { rescheduleAt: Date; stop: boolean; note: string };
export type Summary = {
  requestId: string;
  enfileirados: number | null;
  pegos: number;
  concluidos: number;
  falhas: number;
  reagendados: number;
  not_owner: number;
  duracao_ms: number;
};

export const KIND = "email_domain_check";
export const DEFAULT_CONFIG: Config = { budgetMs: 45_000, jobReserveMs: 15_000, maxJobs: 20, minGapMs: 500 };
// páginas de 100 no list do Resend, como a mw-email-domain (handler.ts:61)
export const MAX_LIST_PAGES = 10;
const BUSY_RESCHEDULE_S = 60;
const DEFAULT_RETRY_AFTER_S = 60;
const MAX_RETRY_AFTER_S = 300;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ACTIONS = ["verify", "check", "reconcile", "expire"];
const RELEASED_MSG = (name: string) =>
  `O cadastro do domínio de envio ${name} não terminou. Cadastre de novo.`;
const encoder = new TextEncoder();

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (!deps.cronSecret || !(await secretMatches(req.headers.get("x-mw-cron-secret") ?? "", deps.cronSecret))) {
      return new Response("unauthorized", { status: 401 });
    }
    const { summary, error } = await runWorker(crypto.randomUUID(), deps);
    if (error) {
      deps.log("error", { msg: "mw-email-worker: erro", ...summary, ...errorInfo(error) });
      return Response.json({ ...summary, erro: "failed" }, { status: 500 });
    }
    deps.log("log", { msg: "mw-email-worker: resumo", ...summary });
    return Response.json(summary);
  };
}

export async function runWorker(requestId: string, deps: Deps): Promise<{ summary: Summary; error: unknown }> {
  const cfg = { ...DEFAULT_CONFIG, ...deps.config };
  const started = deps.now();
  const summary: Summary = {
    requestId,
    enfileirados: null,
    pegos: 0,
    concluidos: 0,
    falhas: 0,
    reagendados: 0,
    not_owner: 0,
    duracao_ms: 0,
  };
  const ctx: Ctx = { deps: { ...deps, resend: paced(deps.resend, deps.now, deps.sleep, cfg.minGapMs) }, requestId };

  try {
    // secundário: sem enqueue, os jobs que já estão na fila seguem
    const enq = await deps.rpc("enqueue_email_domain_checks", {});
    if (enq.error) {
      deps.log("error", {
        msg: "mw-email-worker: enqueue falhou",
        requestId,
        operacao: "enqueue_email_domain_checks",
        ...errorInfo(enq.error),
      });
    }
    else summary.enfileirados = typeof enq.data === "number" ? enq.data : null;

    let stop = false;
    while (!stop && summary.pegos < cfg.maxJobs && started + cfg.budgetMs - deps.now() > cfg.jobReserveMs) {
      const claimed = await call(ctx, "claim_jobs", { p_kinds: [KIND], p_limit: 1, p_per_workspace: 1 });
      const job = Array.isArray(claimed) ? claimed[0] as Job | undefined : undefined;
      if (!job) break;
      summary.pegos++;
      stop = await finish(ctx, job, await runJob(ctx, job), summary);
    }
  } catch (err) {
    summary.duracao_ms = deps.now() - started;
    return { summary, error: err };
  }
  summary.duracao_ms = deps.now() - started;
  return { summary, error: null };
}

type Ctx = { deps: Deps; requestId: string };

// conclui, falha ou reagenda; true = parar a execução (429 do Resend)
async function finish(ctx: Ctx, job: Job, outcome: Outcome, summary: Summary): Promise<boolean> {
  const base = { requestId: ctx.requestId, workspace_id: job.workspace_id, job_id: job.id };
  let res: unknown;
  if ("rescheduleAt" in outcome) {
    res = await call(ctx, "reschedule_job", {
      p_id: job.id,
      p_claim_token: job.claim_token,
      p_run_at: outcome.rescheduleAt.toISOString(),
    });
    if (res !== "not_owner") summary.reagendados++;
    ctx.deps.log("log", { msg: "mw-email-worker: reagendado", ...base, motivo: outcome.note });
  } else {
    res = await call(ctx, "finish_job", {
      p_id: job.id,
      p_claim_token: job.claim_token,
      p_ok: outcome.ok,
      p_error: outcome.ok ? null : outcome.error,
      p_retry: outcome.ok ? true : outcome.retry,
    });
    if (res !== "not_owner") {
      if (outcome.ok) summary.concluidos++;
      else summary.falhas++;
    }
    ctx.deps.log(outcome.ok ? "log" : "warn", {
      msg: outcome.ok ? "mw-email-worker: concluído" : "mw-email-worker: falhou",
      ...base,
      ...(outcome.ok ? { resultado: outcome.note } : { erro: outcome.error, resultado: res }),
    });
  }
  if (res === "not_owner") {
    summary.not_owner++;
    ctx.deps.log("warn", { msg: "mw-email-worker: not_owner", ...base });
  }
  return "rescheduleAt" in outcome && outcome.stop;
}

// exceção (banco) vira falha com retry
async function runJob(ctx: Ctx, job: Job): Promise<Outcome> {
  const p = job.payload as Record<string, unknown> | null;
  const id = typeof p?.email_domain_id === "string" ? p.email_domain_id : "";
  const action = typeof p?.action === "string" ? p.action : "";
  if (job.kind !== KIND || !UUID_RE.test(id) || !ACTIONS.includes(action) || !UUID_RE.test(job.workspace_id ?? "")) {
    return { ok: false, retry: false, error: "payload inválido" };
  }
  try {
    const row = await ctx.deps.domain(id, job.workspace_id as string);
    if (!row) return { ok: true, note: "sem linha" };
    if (action === "verify") return await verify(ctx, row);
    if (action === "check") return await check(ctx, row);
    if (action === "reconcile") return await reconcile(ctx, row);
    return await expire(ctx, row);
  } catch (err) {
    return { ok: false, retry: true, error: errorCode(err) };
  }
}

async function verify(ctx: Ctx, row: DomainRow): Promise<Outcome> {
  // o clique já pediu o verify, ou a linha mudou: nada a fazer
  if (row.status !== "not_started" || !row.resend_domain_id) return { ok: true, note: `verify em ${row.status}` };
  const begin = await ctx.deps.rpc("email_domain_begin_verify", { p_id: row.id });
  // P0002: removida no meio; 22023: voltou para creating (não acontece, mas não é falha)
  if (begin.error?.code === "P0002" || begin.error?.code === "22023") return { ok: true, note: "verify sem linha" };
  if (begin.error) throw begin.error;
  const b = Array.isArray(begin.data) ? begin.data[0] as Record<string, unknown> | undefined : undefined;
  if (typeof b?.call_provider !== "boolean") throw new Error("email_domain_begin_verify sem resposta");
  if (!b.call_provider) return { ok: true, note: "verify pedido há menos de 60 s" };

  const res = await ctx.deps.resend.verify(row.resend_domain_id);
  if (res.status === 404) {
    const now = await ctx.deps.domain(row.id, row.workspace_id);
    if (!now) return { ok: true, note: "sem linha" };
    return { ok: true, note: `missing ${await mark(ctx, "email_domain_mark_missing", { p_id: row.id, p_seen: now.verify_requested_at })}` };
  }
  if (!isOk(res.status)) return provider(ctx, "verify", res);
  const marked = await call(ctx, "email_domain_mark_verify", { p_id: row.id });
  return { ok: true, note: marked === true ? "verify pedido" : "verify sem linha" };
}

async function check(ctx: Ctx, row: DomainRow): Promise<Outcome> {
  if (row.status === "creating" || !row.resend_domain_id) return { ok: true, note: "check em creating" };
  const dmarc = await recordDmarc(ctx, row);
  // lido antes do GET: um verify que começar depois deixa o resultado stale
  const seen = row.verify_requested_at;
  const seq = await ticket(ctx, row.id);
  if (seq === null) return { ok: true, note: `sem linha; ${dmarc}` };
  const res = await ctx.deps.resend.get(row.resend_domain_id);
  if (res.status === 404) {
    return {
      ok: true,
      note: `missing ${await mark(ctx, "email_domain_mark_missing", { p_id: row.id, p_seen: seen })}; ${dmarc}`,
    };
  }
  if (!isOk(res.status)) return provider(ctx, "get", res);
  const domain = parseDomain(res.body);
  if (!domain || domain.id !== row.resend_domain_id) return { ok: false, retry: true, error: "Resend get: resposta inesperada" };
  const applied = await mark(ctx, "email_domain_apply_check", {
    p_id: row.id,
    p_seen: seen,
    p_status: domain.status,
    p_records: domain.records,
    p_seq: seq,
  });
  const tracking = applied === "applied" ? `; ${await recordTracking(ctx, row, domain.tracking, seq)}` : "";
  return { ok: true, note: `check ${applied} ${domain.status}; ${dmarc}${tracking}` };
}

// rastreio do domínio (B3d), como o GET devolveu: nunca lança; falha ao gravar (42883 antes da 20270102120000) só vai
// para o log e para a nota, só com o código
async function recordTracking(ctx: Ctx, row: DomainRow, t: ResendTracking, seq: number): Promise<string> {
  const r = await ctx.deps.rpc("email_domain_set_tracking", {
    p_id: row.id,
    p_workspace_id: row.workspace_id,
    p_subdomain: t.subdomain,
    p_open: t.open,
    p_click: t.click,
    p_seq: seq,
  });
  if (r.error) {
    ctx.deps.log("error", {
      msg: "mw-email-worker: rastreio não gravado",
      requestId: ctx.requestId,
      operacao: "email_domain_set_tracking",
      ...(r.error.code === "42883" ? { codigo: "42883" } : errorInfo(r.error)),
    });
    return "rastreio não gravado";
  }
  return `rastreio ${r.data === "applied" || r.data === "stale" || r.data === "gone" ? r.data : "?"}`;
}

// DMARC do domínio (B5.4f): nunca lança; o resultado vai para a nota do job (só o status, nunca o nome)
async function recordDmarc(ctx: Ctx, row: DomainRow): Promise<string> {
  const status = await dmarcStatus(row.name, ctx.deps.resolveTxt);
  const r = await ctx.deps.rpc("email_domain_set_dmarc", { p_id: row.id, p_workspace_id: row.workspace_id, p_status: status });
  if (r.error) {
    ctx.deps.log("error", {
      msg: "mw-email-worker: dmarc não gravado",
      requestId: ctx.requestId,
      operacao: "email_domain_set_dmarc",
      ...errorInfo(r.error),
    });
    return `dmarc ${status} não gravado`;
  }
  return `dmarc ${status} ${r.data === "applied" || r.data === "kept" || r.data === "gone" ? r.data : "?"}`;
}

async function reconcile(ctx: Ctx, row: DomainRow): Promise<Outcome> {
  if (row.status !== "creating") return { ok: true, note: `reconcile em ${row.status}` };
  const claim = await call(ctx, "email_domain_claim_create", { p_id: row.id });
  if (claim === "busy") {
    return { rescheduleAt: new Date(ctx.deps.now() + BUSY_RESCHEDULE_S * 1000), stop: false, note: "claim busy" };
  }
  if (claim === "gone") return { ok: true, note: "claim gone" };
  if (claim !== "first" && claim !== "retry") throw new Error("email_domain_claim_create sem resposta");

  const named = await idsByName(ctx, row.name);
  if ("fail" in named) return provider(ctx, "list", named.fail);
  if (named.ids.length === 0) {
    const released = await call(ctx, "email_domain_delete", { p_id: row.id, p_reason: "released" });
    if (released !== true) return { ok: true, note: "release recusado: a linha mudou" };
    const n = await ctx.deps.rpc("notify_workspace", {
      p_workspace_id: row.workspace_id,
      p_kind: "email_domain_released",
      p_body: RELEASED_MSG(row.name),
    });
    if (n.error) {
      ctx.deps.log("error", {
        msg: "mw-email-worker: aviso falhou",
        requestId: ctx.requestId,
        operacao: "notify_workspace",
        ...errorInfo(n.error),
      });
    }
    return { ok: true, note: "reserva liberada" };
  }

  const [first, ...extras] = named.ids;
  const got = await ctx.deps.resend.get(first);
  if (!isOk(got.status)) return provider(ctx, "get", got);
  const domain = parseDomain(got.body);
  if (!domain || domain.name !== row.name) return { ok: false, retry: true, error: "Resend get: resposta inesperada" };
  await removeExtras(ctx, extras);
  const attached = await call(ctx, "email_domain_attach", {
    p_id: row.id,
    p_resend_domain_id: domain.id,
    p_status: domain.status,
    p_records: domain.records,
  });
  if (attached === true) return { ok: true, note: "vinculado" };
  // a linha mudou no meio: vinculada a este domínio vale; senão ele sobraria no Resend
  const now = await ctx.deps.domain(row.id, row.workspace_id);
  if (now?.resend_domain_id === domain.id) return { ok: true, note: "já vinculado" };
  await removeExtras(ctx, [domain.id]);
  return { ok: true, note: "a linha mudou: domínio apagado" };
}

async function expire(ctx: Ctx, row: DomainRow): Promise<Outcome> {
  if (row.status === "creating" || !row.resend_domain_id) return { ok: true, note: "expire em creating" };
  const seen = row.verify_requested_at;
  const seq = await ticket(ctx, row.id);
  if (seq === null) return { ok: true, note: "sem linha" };
  const got = await ctx.deps.resend.get(row.resend_domain_id);
  if (isOk(got.status)) {
    const domain = parseDomain(got.body);
    // verificou no último instante: grava o status (verified_at) e o expire não vale mais
    if (domain && (domain.status === "verified" || domain.status === "partially_verified")) {
      const applied = await mark(ctx, "email_domain_apply_check", {
        p_id: row.id,
        p_seen: seen,
        p_status: domain.status,
        p_records: domain.records,
        p_seq: seq,
      });
      return { ok: true, note: `expire cancelado: ${applied} ${domain.status}` };
    }
  } else if (got.status !== 404) {
    return provider(ctx, "get", got);
  }

  const named = await idsByName(ctx, row.name);
  if ("fail" in named) return provider(ctx, "list", named.fail);
  for (const id of new Set([row.resend_domain_id, ...named.ids])) {
    const res = await ctx.deps.resend.remove(id);
    if (!isOk(res.status) && res.status !== 404) return provider(ctx, "remove", res);
  }
  const deleted = await call(ctx, "email_domain_delete", { p_id: row.id, p_reason: "expired" });
  return { ok: true, note: deleted === true ? "expirado" : "expire recusado: a linha mudou" };
}

// ids de todos os domínios do team com o nome exato, pelo list paginado inteiro. Cópia de
// mw-email-domain/handler.ts:295-309 (unificar na próxima mudança da mw-email-domain: item L.34)
async function idsByName(ctx: Ctx, name: string): Promise<{ ids: string[] } | { fail: ResendResponse }> {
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
  // mais domínios do que as páginas lidas: sem certeza, nada é liberado nem apagado
  return { fail: { status: 502, body: null, retryAfter: null } };
}

// falha só vai para o log: o remove da linha apaga de novo todos com o nome
async function removeExtras(ctx: Ctx, ids: string[]): Promise<void> {
  for (const id of ids) {
    const res = await ctx.deps.resend.remove(id);
    if (!isOk(res.status) && res.status !== 404) {
      ctx.deps.log("warn", {
        msg: "mw-email-worker: Resend",
        requestId: ctx.requestId,
        step: "extra_remove_failed",
        resend_status: res.status,
        resend_error: errorName(res.body),
      });
    }
  }
}

// número da leitura (B3d2), pedido antes do GET; nulo: a linha não existe mais
async function ticket(ctx: Ctx, id: string): Promise<number | null> {
  const t = await call(ctx, "email_domain_check_ticket", { p_id: id });
  if (t === null) return null;
  if (typeof t !== "number") throw new Error("email_domain_check_ticket sem resposta");
  return t;
}

// apply_check e mark_missing: applied, stale ou gone; outro valor é contrato quebrado
async function mark(ctx: Ctx, fn: string, args: Record<string, unknown>): Promise<string> {
  const r = await call(ctx, fn, args);
  if (r !== "applied" && r !== "stale" && r !== "gone") throw new Error(`${fn} sem resposta`);
  return r;
}

// 429: reagenda no Retry-After (1 a 300 s) e encerra; 5xx ou rede: retry; outro 4xx: definitivo
function provider(ctx: Ctx, step: string, res: ResendResponse): Outcome {
  const detail = `Resend ${step}: HTTP ${res.status ?? "rede"}${errorName(res.body) ? ` ${errorName(res.body)}` : ""}`;
  if (res.status === 429) {
    const s = Math.min(Math.max(res.retryAfter ?? DEFAULT_RETRY_AFTER_S, 1), MAX_RETRY_AFTER_S);
    return { rescheduleAt: new Date(ctx.deps.now() + s * 1000), stop: true, note: detail };
  }
  return { ok: false, retry: res.status === null || res.status >= 500, error: detail };
}

async function call(ctx: Ctx, fn: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await ctx.deps.rpc(fn, args);
  if (error) throw error;
  return data;
}

// uma chamada ao Resend por vez, com pelo menos minGapMs entre o início de uma e o da seguinte
export function paced(
  client: ResendClient,
  now: () => number,
  sleep: (ms: number) => Promise<void>,
  minGapMs: number,
): ResendClient {
  let last = -Infinity;
  const wrap = <A extends unknown[]>(fn: (...a: A) => Promise<ResendResponse>) => async (...a: A) => {
    const wait = last + minGapMs - now();
    if (wait > 0) await sleep(wait);
    last = now();
    return await fn(...a);
  };
  return {
    create: wrap(client.create),
    list: wrap(client.list),
    get: wrap(client.get),
    verify: wrap(client.verify),
    remove: wrap(client.remove),
  };
}

// tempo constante também no tamanho: compara os SHA-256 (32 bytes) dos dois lados, byte a byte, sem sair no meio
export async function secretMatches(given: string, expected: string): Promise<boolean> {
  const [a, b] = await Promise.all([given, expected].map(async (s) =>
    new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(s)))
  ));
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}
