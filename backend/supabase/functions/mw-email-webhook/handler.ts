// Eventos do Resend (B3 do e-mail, decisões da dona de 16/10), com a verificação Svix e o banco injetados para teste.
// - POST só; corpo lido até o fim pelo readBody do _shared (1 MB, prazo absoluto de 60 s desde a entrada: 408, 413);
// - assinatura Svix (svix-id, svix-timestamp, svix-signature) conferida sobre os BYTES recebidos (B3e: o npm:svix
//   decodifica o corpo antes da HMAC, o que tira o BOM e troca UTF-8 inválido), tolerância de 5 min como no Svix; o corpo
//   só é decodificado depois; inválida, vencida ou sem cabeçalho: 401 e nada é gravado;
// - eventos tratados: email.delivered, email.opened, email.clicked, email.bounced, email.complained e email.suppressed;
//   outro tipo, ou sem email_id: 200 ignorado. Do payload só saem o tipo, a data, o email_id, o tipo do bounce e o link
//   do clique sem query nem fragmento (nunca IP, aparelho, assunto ou endereço);
// - email_event_ingest (só service_role) acha o destinatário pelo resend_email_id gravado no envio, nunca pelo payload,
//   e é idempotente pelo svix-id (o mesmo evento 2 vezes = 1 linha);
// - com a assinatura válida nunca 500: entrada recusada pelo banco (22023) responde 200 ignorado; banco fora do ar
//   responde 503, para o Svix repetir o evento (a repetição é idempotente); B3e: a RPC tem DB_CALL_MS com AbortSignal e,
//   sem resposta no prazo, 503.
// Log só com códigos (tipo do evento, resultado e o código do erro pelo errorInfo do _shared): nunca o corpo, o
// endereço, o link nem o segredo.
import { BODY_DEADLINE_MS, errorInfo, isObj, readBody } from "../_shared/http.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Ingest = {
  p_svix_id: string;
  p_type: EventType;
  p_resend_email_id: string;
  p_occurred_at: string;
  p_bounce_type: string | null;
  p_link_url: string | null;
};
export type Deps = {
  secret: string;
  // sobre os bytes recebidos: lança se a assinatura não confere ou o horário passou da tolerância; devolve o JSON (null
  // se o corpo assinado não for JSON)
  verify: (body: Uint8Array, headers: Record<string, string>) => Promise<unknown>;
  ingest: (args: Ingest, signal: AbortSignal) => Promise<RpcResult>;
  log: (entry: Record<string, unknown>) => void;
  now?: () => number;
  // prazo da RPC (padrão DB_CALL_MS); o teste injeta um curto
  dbCallMs?: number;
};

// o mesmo prazo de chamada ao banco das Edges do Instagram
export const DB_CALL_MS = 10_000;
const TOLERANCE_S = 5 * 60;

export type EventType = "delivered" | "opened" | "clicked" | "bounced" | "complained" | "suppressed";
const TYPES: Record<string, EventType> = {
  "email.delivered": "delivered",
  "email.opened": "opened",
  "email.clicked": "clicked",
  "email.bounced": "bounced",
  "email.complained": "complained",
  "email.suppressed": "suppressed",
};
const SVIX_ID = /^[A-Za-z0-9_-]{1,100}$/;
const EMAIL_ID = /^[A-Za-z0-9-]{1,100}$/;
const RESULTS = ["applied", "duplicate", "ignored"];

const reply = (status: number, resultado: string) =>
  new Response(JSON.stringify({ resultado }), { status, headers: { "content-type": "application/json" } });

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const deadlineAt = (deps.now ?? Date.now)() + BODY_DEADLINE_MS;
    const requestId = crypto.randomUUID();
    if (req.method !== "POST") return reply(405, "metodo");
    if (!deps.secret) {
      deps.log({ msg: "mw-email-webhook: sem segredo", requestId });
      return reply(503, "indisponivel");
    }
    const body = await readBody(req, Math.max(0, deadlineAt - (deps.now ?? Date.now)()));
    if (body.status === 408) return reply(408, "prazo");
    if (body.status === 413) return reply(413, "grande");
    if (body.status !== 200) return reply(400, "corpo");

    const headers = {
      "svix-id": req.headers.get("svix-id") ?? "",
      "svix-timestamp": req.headers.get("svix-timestamp") ?? "",
      "svix-signature": req.headers.get("svix-signature") ?? "",
    };
    let payload: unknown;
    try {
      payload = await deps.verify(body.bytes, headers);
    } catch {
      deps.log({ msg: "mw-email-webhook: assinatura recusada", requestId });
      return reply(401, "assinatura");
    }

    // daqui em diante a assinatura vale: nunca 500
    const event = parseEvent(headers["svix-id"], payload);
    if (!event) {
      deps.log({ msg: "mw-email-webhook: ignorado", requestId, tipo: eventType(payload) });
      return reply(200, "ignorado");
    }
    // B3e: até DB_CALL_MS; no prazo, a chamada é abortada (a rejeição dela é tratada aqui) e o Svix repete
    const ctrl = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    const late = new Promise<"prazo">((resolve) => {
      timer = setTimeout(() => {
        ctrl.abort();
        resolve("prazo");
      }, deps.dbCallMs ?? DB_CALL_MS);
    });
    const call = Promise.resolve()
      .then(() => deps.ingest(event, ctrl.signal))
      .catch((err): RpcResult => ({ data: null, error: err }));
    const res = await Promise.race([call, late]);
    clearTimeout(timer);
    if (res === "prazo") {
      deps.log({ msg: "mw-email-webhook: ingest sem resposta no prazo", requestId, tipo: event.p_type, codigo: "prazo" });
      return reply(503, "indisponivel");
    }
    if (res.error) {
      const info = errorInfo(res.error);
      deps.log({ msg: "mw-email-webhook: ingest falhou", requestId, tipo: event.p_type, ...info });
      return info.codigo === "22023" ? reply(200, "ignorado") : reply(503, "indisponivel");
    }
    const resultado = typeof res.data === "string" && RESULTS.includes(res.data) ? res.data : "desconhecido";
    deps.log({ msg: "mw-email-webhook: evento", requestId, tipo: event.p_type, resultado });
    return reply(200, resultado);
  };
}

// o evento do Resend reduzido ao que o banco grava; null = tipo fora da lista ou sem email_id
export function parseEvent(svixId: string, payload: unknown): Ingest | null {
  if (!SVIX_ID.test(svixId) || !isObj(payload) || typeof payload.type !== "string") return null;
  const type = TYPES[payload.type];
  const data = isObj(payload.data) ? payload.data : null;
  if (!type || !data || typeof data.email_id !== "string" || !EMAIL_ID.test(data.email_id)) return null;
  const at = typeof payload.created_at === "string" ? Date.parse(payload.created_at) : NaN;
  const bounce = isObj(data.bounce) && typeof data.bounce.type === "string" && /^[A-Za-z]{1,30}$/.test(data.bounce.type)
    ? data.bounce.type
    : null;
  return {
    p_svix_id: svixId,
    p_type: type,
    p_resend_email_id: data.email_id,
    p_occurred_at: new Date(Number.isFinite(at) ? at : Date.now()).toISOString(),
    p_bounce_type: type === "bounced" ? bounce : null,
    p_link_url: type === "clicked" && isObj(data.click) ? cleanLink(data.click.link) : null,
  };
}

// link do clique sem query nem fragmento (podem levar token ou e-mail); só http(s) e até 2048 caracteres
export function cleanLink(value: unknown): string | null {
  if (typeof value !== "string" || value.length > 4096) return null;
  try {
    const u = new URL(value);
    if (u.protocol !== "https:" && u.protocol !== "http:") return null;
    u.search = "";
    u.hash = "";
    u.username = "";
    u.password = "";
    const out = u.toString();
    return out.length <= 2048 && !/\s/.test(out) ? out : null;
  } catch {
    return null;
  }
}

// tipo do evento para o log, só da lista; o resto vira "outro"
function eventType(payload: unknown): string {
  return isObj(payload) && typeof payload.type === "string" && payload.type in TYPES ? payload.type : "outro";
}

// Verificação Svix sobre os bytes recebidos (o mesmo esquema do npm:svix: HMAC-SHA256 com a chave do segredo whsec_,
// sobre "<svix-id>.<timestamp>." seguido do corpo, em base64; uma das assinaturas v1 do cabeçalho tem de conferir;
// tolerância de 5 min para os 2 lados). Segredo fora do formato: null (a Edge responde 503 "sem segredo").
export function svixVerifier(secret: string, now: () => number = Date.now): Deps["verify"] | null {
  let key: Uint8Array;
  try {
    const raw = secret.startsWith("whsec_") ? secret.slice("whsec_".length) : secret;
    if (!raw) return null;
    key = Uint8Array.from(atob(raw), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
  const hmacKey = crypto.subtle.importKey("raw", new Uint8Array(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return async (bytes, headers) => {
    const id = headers["svix-id"] ?? "";
    const ts = headers["svix-timestamp"] ?? "";
    const sigs = headers["svix-signature"] ?? "";
    if (!id || !sigs || !/^[0-9]{1,12}$/.test(ts)) throw new Error("cabeçalhos do Svix ausentes");
    const t = Number(ts);
    const n = Math.floor(now() / 1000);
    if (n - t > TOLERANCE_S || t > n + TOLERANCE_S) throw new Error("horário fora da tolerância");
    const prefix = new TextEncoder().encode(`${id}.${t}.`);
    const msg = new Uint8Array(prefix.length + bytes.length);
    msg.set(prefix);
    msg.set(bytes, prefix.length);
    const mac = new Uint8Array(await crypto.subtle.sign("HMAC", await hmacKey, msg));
    const expected = btoa(String.fromCharCode(...mac));
    const ok = sigs.split(" ").some((v) => {
      const [version, sig] = v.split(",");
      return version === "v1" && typeof sig === "string" && sameText(sig, expected);
    });
    if (!ok) throw new Error("assinatura não confere");
    // só depois da assinatura o corpo vira texto (o TextDecoder tira o BOM e troca UTF-8 inválido por U+FFFD)
    try {
      return JSON.parse(new TextDecoder().decode(bytes)) as unknown;
    } catch {
      return null;
    }
  };
}

// comparação em tempo constante para textos do mesmo tamanho
function sameText(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
