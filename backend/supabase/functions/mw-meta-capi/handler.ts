// Envio das vendas pagas ao Meta (B20b), com banco, Meta e relógio injetados para teste. Só o cron mw-meta-capi chama
// (1 min, header x-mw-cron-secret conferido em tempo constante; sem ele ou errado: 401, nada é lido do banco). O corpo
// é lido até o fim antes de qualquer resposta (readBody do _shared; responder antes trava o gateway).
// Cada rodada: claim_jobs com o kind meta_capi (até CLAIM_LIMIT, todos em paralelo); para cada job:
// - meta_capi_prepare (pelo claim_token): closed, skipped (desligado, sem_aceite, sem_dado, mais_de_7_dias) e paused
//   já saem fechados ou estacionados pelo banco; send traz o pixel, o token (só na memória), o código de teste e a venda;
// - o evento montado e mandado (meta.ts), com prazo de META_CALL_MS e sem retry;
// - meta_capi_finish com sent, retry, failed ou paused (190) e só o código nosso.
// Falha do banco no prepare ou no finish: o job fica running e a claim_jobs o devolve à fila em 10 min (o Meta
// deduplica a repetição pelo event_id). Log só com requestId, job, os 8 primeiros do id da venda, ação, resultado e
// código: nunca o token, o e-mail, o telefone, o pedido, o rastreio nem o corpo do Meta.
import { BODY_DEADLINE_MS, errorInfo, isObj, readBody } from "../_shared/http.ts";
import { buildEvent, type Purchase, type SaleEvent, type SendOutcome } from "./meta.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Deps = {
  cronSecret: string;
  rpc(fn: string, args: Record<string, unknown>, signal: AbortSignal): Promise<RpcResult>;
  send(p: Purchase, signal: AbortSignal): Promise<SendOutcome>;
  log(entry: Record<string, unknown>): void;
  now?: () => number;
  dbCallMs?: number;
  metaCallMs?: number;
};
type Job = { id: number; claim_token: string };
type Outcome = "enviados" | "pulados" | "pausados" | "retentar" | "falhas" | "fechados" | "erros";

export const CLAIM_LIMIT = 10;
export const DB_CALL_MS = 10_000;
export const META_CALL_MS = 10_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const OUTCOMES: Outcome[] = ["enviados", "pulados", "pausados", "retentar", "falhas", "fechados", "erros"];

const reply = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  const now = deps.now ?? Date.now;
  return async (req) => {
    const deadlineAt = now() + BODY_DEADLINE_MS;
    if (req.method !== "POST") return reply(405, { error: "Use POST." });
    const body = await readBody(req, Math.max(0, deadlineAt - now()));
    if (body.status === 408) return reply(408, { error: "O corpo demorou demais." });
    const given = req.headers.get("x-mw-cron-secret");
    if (!deps.cronSecret || given === null || !(await secretMatches(given, deps.cronSecret))) {
      return reply(401, { error: "Não autorizado." });
    }
    const requestId = crypto.randomUUID();
    const claimed = await callDb((s) =>
      deps.rpc("claim_jobs", { p_kinds: ["meta_capi"], p_limit: CLAIM_LIMIT, p_per_workspace: CLAIM_LIMIT }, s),
      deps.dbCallMs);
    if (claimed === "prazo" || claimed.error) {
      deps.log({ msg: "mw-meta-capi: claim falhou", requestId,
        ...(claimed === "prazo" ? { codigo: "prazo" } : errorInfo(claimed.error)) });
      return reply(503, { error: "Indisponível." });
    }
    const jobs = (Array.isArray(claimed.data) ? claimed.data : []).filter((j): j is Job =>
      isObj(j) && Number.isSafeInteger(j.id) && typeof j.claim_token === "string" && UUID.test(j.claim_token)
    );
    const outcomes = await Promise.all(jobs.map((job) => processJob(deps, job, requestId)));
    const counts: Record<string, number> = { pegos: jobs.length };
    for (const o of OUTCOMES) counts[o] = outcomes.filter((x) => x === o).length;
    if (jobs.length > 0) deps.log({ msg: "mw-meta-capi: rodada", requestId, ...counts });
    return reply(200, counts);
  };
}

async function processJob(deps: Deps, job: Job, requestId: string): Promise<Outcome> {
  const base = { requestId, job: job.id };
  const prep = await callDb((s) =>
    deps.rpc("meta_capi_prepare", { p_job_id: job.id, p_claim_token: job.claim_token }, s), deps.dbCallMs);
  if (prep === "prazo" || prep.error) {
    deps.log({ msg: "mw-meta-capi: prepare falhou", ...base,
      ...(prep === "prazo" ? { codigo: "prazo" } : errorInfo(prep.error)) });
    return "erros";
  }
  const p = isObj(prep.data) ? prep.data : {};
  const action = typeof p.action === "string" ? p.action : "";
  if (action === "skipped") {
    deps.log({ msg: "mw-meta-capi: pulado", ...base, motivo: typeof p.reason === "string" ? p.reason : "?" });
    return "pulados";
  }
  if (action === "paused") return "pausados";
  if (action === "closed" || action === "not_owner") return "fechados";
  const event = action === "send" ? saleEvent(p.event) : null;
  if (!event || typeof p.pixel_id !== "string" || typeof p.token !== "string") {
    deps.log({ msg: "mw-meta-capi: prepare fora do formato", ...base });
    return "erros";
  }
  const venda = event.event_id.slice(0, 8);

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(new DOMException("prazo", "TimeoutError")), deps.metaCallMs ?? META_CALL_MS);
  let out: SendOutcome;
  try {
    out = await deps.send({
      pixelId: p.pixel_id,
      token: p.token,
      testEventCode: typeof p.test_event_code === "string" ? p.test_event_code : null,
      event: await buildEvent(event, (deps.now ?? Date.now)()),
    }, ctrl.signal);
  } catch {
    out = { result: "retry", code: "rede:falha" };
  } finally {
    clearTimeout(timer);
  }

  const fin = await callDb((s) =>
    deps.rpc("meta_capi_finish", {
      p_job_id: job.id,
      p_claim_token: job.claim_token,
      p_result: out.result,
      p_error_code: out.result === "sent" ? null : out.code,
      p_fbtrace_id: out.result === "sent" ? out.fbtraceId : null,
    }, s), deps.dbCallMs);
  const codigo = out.result === "sent" ? undefined : out.code;
  if (fin === "prazo" || fin.error) {
    deps.log({ msg: "mw-meta-capi: finish falhou", ...base, venda, resultado: out.result, codigo,
      erro: fin === "prazo" ? "prazo" : errorInfo(fin.error).codigo });
    return "erros";
  }
  const final = typeof fin.data === "string" ? fin.data : "?";
  deps.log({ msg: "mw-meta-capi: envio", ...base, venda, resultado: out.result, final, codigo });
  if (final === "sent") return "enviados";
  if (final === "paused") return "pausados";
  if (final === "pending") return "retentar";
  if (final === "failed") return "falhas";
  return "fechados";
}

// a venda do prepare, conferida campo a campo (o banco é a fonte, mas o formato é contrato)
function saleEvent(v: unknown): SaleEvent | null {
  if (!isObj(v)) return null;
  const str = (x: unknown) => typeof x === "string" ? x : null;
  if (typeof v.event_id !== "string" || !UUID.test(v.event_id) || typeof v.event_time !== "string" ||
    !Number.isFinite(Date.parse(v.event_time)) || typeof v.amount_minor !== "number" ||
    !Number.isSafeInteger(v.amount_minor) || v.amount_minor < 0 || typeof v.currency !== "string" ||
    !/^[A-Z]{3}$/.test(v.currency) || typeof v.order_id !== "string") return null;
  return {
    event_id: v.event_id,
    event_time: v.event_time,
    email: str(v.email),
    phone: str(v.phone),
    contact_id: str(v.contact_id),
    fbc: str(v.fbc),
    fbp: str(v.fbp),
    ip: str(v.ip),
    user_agent: str(v.user_agent),
    page_url: str(v.page_url),
    amount_minor: v.amount_minor,
    currency: v.currency,
    order_id: v.order_id,
  };
}

// a RPC com prazo: no prazo, a chamada é abortada (a rejeição dela é tratada aqui)
async function callDb(
  call: (signal: AbortSignal) => Promise<RpcResult>,
  ms = DB_CALL_MS,
): Promise<RpcResult | "prazo"> {
  const ctrl = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<"prazo">((resolve) => {
    timer = setTimeout(() => {
      ctrl.abort();
      resolve("prazo");
    }, ms);
  });
  const res = await Promise.race([
    Promise.resolve().then(() => call(ctrl.signal)).catch((err): RpcResult => ({ data: null, error: err })),
    late,
  ]);
  clearTimeout(timer);
  return res;
}

// segredo do cron em tempo constante (SHA-256 dos 2 lados: o tamanho não vaza)
export async function secretMatches(given: string, expected: string): Promise<boolean> {
  const enc = new TextEncoder();
  const [a, b] = await Promise.all(
    [given, expected].map(async (x) => new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(x)))),
  );
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}
