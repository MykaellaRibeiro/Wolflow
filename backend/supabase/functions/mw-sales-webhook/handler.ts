// Entrada genérica de vendas (B20a, decisões do tech lead de 04/11), com o banco injetado para teste.
// - POST /functions/v1/mw-sales-webhook/<source_id> (uuid da fonte, criada pela sales_source_create); sem JWT;
// - corpo lido até o fim pelo readBody do _shared (1 MB, prazo de 60 s: 408, 413; responder antes de ler o corpo
//   inteiro trava o gateway), e no máximo 64 KB para a venda (413);
// - assinatura X-MW-Signature "t=<unix>,v1=<hex>", v1 = HMAC-SHA256(segredo da fonte, "<t>." + corpo cru), tolerância de
//   5 min para os 2 lados, comparação em tempo constante, conferida sobre os BYTES antes de decodificar o JSON; sem
//   cabeçalho, fora do formato, vencida, fonte inexistente ou desligada, ou que não confere: 401 e nada é gravado;
// - formato próprio (parseSale): event_id, order_id, status, amount_minor (centavos), currency, occurred_at, customer
//   (email, phone, name), utm e tracking; e-mail e telefone pelas regras da importação de contatos (normalizeEmail e
//   normalizePhone); campo fora do formato: 400 com o nome do campo (nunca o valor);
// - sales_ingest (só service_role): o workspace vem da fonte; idempotente pela entrega e pela venda;
// - com a assinatura válida nunca 500: 22023 do banco = 400; fonte desligada no meio (P0002) = 401; banco fora do ar ou
//   sem resposta em DB_CALL_MS = 503, para a plataforma repetir (a repetição é idempotente).
// Log só com códigos (resultado, o campo recusado e o código do erro pelo errorInfo do _shared): nunca o corpo, o
// segredo, o e-mail, o telefone nem o pedido.
import { BODY_DEADLINE_MS, errorInfo, isObj, readBody } from "../_shared/http.ts";
import { normalizeEmail, normalizeName, normalizePhone } from "../mw-contact-import/csv.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Ingest = {
  p_source_id: string;
  p_event_id: string;
  p_order_id: string;
  p_status: Status;
  p_amount_minor: number;
  p_currency: string;
  p_occurred_at: string;
  p_email: string | null;
  p_phone: string | null;
  p_name: string | null;
  p_utm: Record<string, string> | null;
  p_tracking: Record<string, string> | null;
};
export type Deps = {
  // segredo da fonte ligada: data = [{workspace_id, secret}] (vazio = inexistente ou desligada)
  secret: (sourceId: string, signal: AbortSignal) => Promise<RpcResult>;
  ingest: (args: Ingest, signal: AbortSignal) => Promise<RpcResult>;
  log: (entry: Record<string, unknown>) => void;
  now?: () => number;
  // prazo de cada RPC (padrão DB_CALL_MS); o teste injeta um curto
  dbCallMs?: number;
};

export const DB_CALL_MS = 10_000;
export const MAX_SALE_BYTES = 65_536;
const TOLERANCE_S = 5 * 60;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const SIGNATURE = /^t=([0-9]{1,12}),v1=([0-9a-f]{64})$/;
const ID = /^[!-~]{1,200}$/;
const STATUSES = ["pending", "paid", "refunded", "canceled", "chargeback"] as const;
export type Status = typeof STATUSES[number];
// B21: id = o utm_id (o código da campanha da B16b, ou o de outra ferramenta: passa como veio, o banco só resolve o nosso)
const UTM_KEYS = ["source", "medium", "campaign", "content", "term", "id"];
const TRACKING_KEYS = ["fbc", "fbp", "ip", "user_agent", "page_url"];
const MAX_AMOUNT = 100_000_000_000_000;
const RESULTS = ["created", "updated", "unchanged", "duplicate"];
// controle (C0, DEL e C1) em texto livre
// deno-lint-ignore no-control-regex
const CONTROL = /[\u0000-\u001f\u007f-\u009f]/;

const reply = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  const now = deps.now ?? Date.now;
  return async (req) => {
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const requestId = crypto.randomUUID();
    if (req.method !== "POST") return reply(405, { error: "Use POST." });
    const parts = new URL(req.url).pathname.split("/").filter(Boolean);
    const sourceId = parts[parts.indexOf("mw-sales-webhook") + 1] ?? "";
    // o corpo inteiro antes de qualquer resposta
    const body = await readBody(req, Math.max(0, deadlineAt - now()));
    if (body.status === 408) return reply(408, { error: "O corpo demorou demais." });
    if (body.status === 413) return reply(413, { error: "Venda acima de 64 KB." });
    if (body.status !== 200) return reply(400, { error: "Corpo inválido." });
    if (body.bytes.length > MAX_SALE_BYTES) return reply(413, { error: "Venda acima de 64 KB." });
    if (parts.indexOf("mw-sales-webhook") < 0 || !UUID.test(sourceId)) return reply(404, { error: "Fonte não encontrada." });
    const fonte = sourceId.slice(0, 8);

    const sig = SIGNATURE.exec(req.headers.get("x-mw-signature") ?? "");
    const t = sig ? Number(sig[1]) : NaN;
    const n = Math.floor(now() / 1000);
    if (!sig || n - t > TOLERANCE_S || t > n + TOLERANCE_S) {
      deps.log({ msg: "mw-sales-webhook: assinatura recusada", requestId, fonte, codigo: sig ? "horario" : "cabecalho" });
      return reply(401, { error: "Assinatura inválida." });
    }
    const found = await callDb((signal) => deps.secret(sourceId, signal), deps.dbCallMs);
    if (found === "prazo" || found.error) {
      deps.log({ msg: "mw-sales-webhook: segredo indisponível", requestId, fonte,
        ...(found === "prazo" ? { codigo: "prazo" } : errorInfo(found.error)) });
      return reply(503, { error: "Indisponível. Tente de novo." });
    }
    const row = Array.isArray(found.data) ? found.data[0] : null;
    const secret = isObj(row) && typeof row.secret === "string" ? row.secret : "";
    if (!secret || !(await signatureOk(secret, sig[1], body.bytes, sig[2]))) {
      deps.log({ msg: "mw-sales-webhook: assinatura recusada", requestId, fonte, codigo: secret ? "hmac" : "fonte" });
      return reply(401, { error: "Assinatura inválida." });
    }

    // daqui em diante a assinatura vale: nunca 500
    let payload: unknown;
    try {
      payload = JSON.parse(new TextDecoder().decode(body.bytes));
    } catch {
      deps.log({ msg: "mw-sales-webhook: recusada", requestId, fonte, campo: "json" });
      return reply(400, { error: "JSON inválido." });
    }
    const sale = parseSale(sourceId, payload, now());
    if ("campo" in sale) {
      deps.log({ msg: "mw-sales-webhook: recusada", requestId, fonte, campo: sale.campo });
      return reply(400, { error: `Campo inválido: ${sale.campo}.` });
    }
    const res = await callDb((signal) => deps.ingest(sale, signal), deps.dbCallMs);
    if (res === "prazo") {
      deps.log({ msg: "mw-sales-webhook: ingest sem resposta no prazo", requestId, fonte, codigo: "prazo" });
      return reply(503, { error: "Indisponível. Tente de novo." });
    }
    if (res.error) {
      const info = errorInfo(res.error);
      deps.log({ msg: "mw-sales-webhook: ingest falhou", requestId, fonte, ...info });
      if (info.codigo === "22023") return reply(400, { error: "Venda inválida." });
      if (info.codigo === "P0002") return reply(401, { error: "Assinatura inválida." });
      return reply(503, { error: "Indisponível. Tente de novo." });
    }
    const data = isObj(res.data) ? res.data : {};
    const status = typeof data.status === "string" && RESULTS.includes(data.status) ? data.status : "desconhecido";
    const saleId = typeof data.sale_id === "string" && UUID.test(data.sale_id) ? data.sale_id : null;
    deps.log({ msg: "mw-sales-webhook: venda", requestId, fonte, resultado: status, status_venda: sale.p_status });
    return reply(200, { status, sale_id: saleId });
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

// HMAC-SHA256(segredo, "<t>." + corpo) em hex, comparado em tempo constante com o v1 do cabeçalho
export async function signatureOk(secret: string, t: string, bytes: Uint8Array, v1: string): Promise<boolean> {
  return sameText(await sign(secret, t, bytes), v1);
}

export async function sign(secret: string, t: string, bytes: Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" },
    false, ["sign"]);
  const prefix = new TextEncoder().encode(`${t}.`);
  const msg = new Uint8Array(prefix.length + bytes.length);
  msg.set(prefix);
  msg.set(bytes, prefix.length);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, msg));
  return Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");
}

// comparação em tempo constante para textos do mesmo tamanho
function sameText(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

const text = (v: unknown, max: number): v is string =>
  typeof v === "string" && v.length >= 1 && v.length <= max && !CONTROL.test(v);

// objeto opcional só com as chaves permitidas e valores texto; chave desconhecida ou valor fora: null (campo inválido)
function strings(v: unknown, keys: string[], max: number): Record<string, string> | null | undefined {
  if (v === undefined || v === null) return undefined;
  if (!isObj(v)) return null;
  const out: Record<string, string> = {};
  for (const [k, value] of Object.entries(v)) {
    if (!keys.includes(k) || !text(value, max)) return null;
    out[k] = value;
  }
  return Object.keys(out).length ? out : undefined;
}

// a venda no formato próprio, já normalizada para a sales_ingest; {campo} = o primeiro campo fora do formato.
// Chave desconhecida no topo é ignorada (a plataforma pode mandar mais); dentro de customer, utm e tracking, recusada
export function parseSale(sourceId: string, payload: unknown, nowMs: number): Ingest | { campo: string } {
  if (!isObj(payload)) return { campo: "corpo" };
  const p = payload;
  if (typeof p.event_id !== "string" || !ID.test(p.event_id)) return { campo: "event_id" };
  if (typeof p.order_id !== "string" || !ID.test(p.order_id)) return { campo: "order_id" };
  if (typeof p.status !== "string" || !(STATUSES as readonly string[]).includes(p.status)) return { campo: "status" };
  if (typeof p.amount_minor !== "number" || !Number.isSafeInteger(p.amount_minor) || p.amount_minor < 0 ||
    p.amount_minor > MAX_AMOUNT) return { campo: "amount_minor" };
  if (typeof p.currency !== "string" || !/^[A-Z]{3}$/.test(p.currency)) return { campo: "currency" };
  const at = typeof p.occurred_at === "string" && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(p.occurred_at) &&
      /(Z|[+-]\d{2}:\d{2})$/.test(p.occurred_at)
    ? Date.parse(p.occurred_at)
    : NaN;
  // com fuso explícito; de 2000 até 1 dia à frente do relógio daqui
  if (!Number.isFinite(at) || at < Date.UTC(2000, 0, 1) || at > nowMs + 86_400_000) return { campo: "occurred_at" };

  let email: string | null = null;
  let phone: string | null = null;
  let name: string | null = null;
  if (p.customer !== undefined && p.customer !== null) {
    if (!isObj(p.customer)) return { campo: "customer" };
    // chave desconhecida: o campo é "customer" (o nome da chave vem de fora e não vai para a resposta nem para o log)
    for (const k of Object.keys(p.customer)) if (!["email", "phone", "name"].includes(k)) return { campo: "customer" };
    const c = p.customer;
    if (c.email !== undefined && c.email !== null && c.email !== "") {
      email = typeof c.email === "string" ? normalizeEmail(c.email) : null;
      if (!email) return { campo: "customer.email" };
    }
    if (c.phone !== undefined && c.phone !== null && c.phone !== "") {
      phone = typeof c.phone === "string" && c.phone.length <= 40 ? normalizePhone(c.phone) : null;
      if (!phone) return { campo: "customer.phone" };
    }
    if (c.name !== undefined && c.name !== null && c.name !== "") {
      name = typeof c.name === "string" && !CONTROL.test(c.name) ? normalizeName(c.name) : null;
      if (name !== null && name.length > 200) name = null;
      if (!name) return { campo: "customer.name" };
    }
  }
  const utm = strings(p.utm, UTM_KEYS, 200);
  if (utm === null) return { campo: "utm" };
  const tracking = strings(p.tracking, TRACKING_KEYS, 2048);
  if (tracking === null) return { campo: "tracking" };

  return {
    p_source_id: sourceId,
    p_event_id: p.event_id,
    p_order_id: p.order_id,
    p_status: p.status as Status,
    p_amount_minor: p.amount_minor,
    p_currency: p.currency,
    p_occurred_at: new Date(at).toISOString(),
    p_email: email,
    p_phone: phone,
    p_name: name,
    p_utm: utm ?? null,
    p_tracking: tracking ?? null,
  };
}
